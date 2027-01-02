//! What a game's scripted editor session may do. `Options.script` (`--editor-shots=<dir>` in the
//! examples) is a hook the editor calls once per frame with a `Session`; the game decides which
//! entities to select, which panels to open and when to take pictures, so the engine names no
//! component or file of any game.
//!
//!     fn step(ctx: ?*anyopaque, s: *editor.Session, frame: u32) void {
//!         switch (frame) {
//!             40 => s.screenshot("shots/default.png"),
//!             60 => s.selectAndFrame(3),
//!             100 => s.quit(0),
//!             else => {},
//!         }
//!     }
//!
//! `frame` counts editor frames from 0. The Render Graph panel starts floating, and stays so until
//! the script calls `hideGraphPanel`; a script that photographs other panels hides it first.
const cam3 = @import("cam3.zig");
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const focus = @import("focus.zig");
const GraphPanel = @import("GraphPanel.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const m = @import("../math.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const sapp = @import("sokol").app;
const scene = @import("../scene/scene.zig");
const state = @import("state.zig");
const std = @import("std");

pub const Hook = struct {
    ctx: ?*anyopaque = null,
    step: *const fn (ctx: ?*anyopaque, session: *Session, frame: u32) void,
};

pub const Session = struct {
    ed: *Editor,

    pub const View = enum(u1) { game = 0, scene = 1 };

    /// The modifier keys held during an event of `mouse` or `key`.
    pub const Mods = struct {
        shift: bool = false,
        ctrl: bool = false,
        alt: bool = false,
        super: bool = false,

        fn bits(mods: Mods) u32 {
            var out: u32 = 0;
            if (mods.shift) out |= sapp.modifier_shift;
            if (mods.ctrl) out |= sapp.modifier_ctrl;
            if (mods.alt) out |= sapp.modifier_alt;
            if (mods.super) out |= sapp.modifier_super;
            return out;
        }
    };

    pub fn doc(s: Session) *doc_mod.Doc {
        return &s.ed.doc;
    }

    /// Logs a failed edit, as the editor does for the user's own edits.
    pub fn report(s: Session, what: []const u8, r: doc_mod.Error!void) void {
        s.ed.report(what, r);
    }

    /// Saves the whole window to `path` (a PNG) at the end of this frame.
    pub fn screenshot(s: Session, path: []const u8) void {
        s.ed.gx.requestScreenshot(path);
    }

    /// The scene id of the first entity of the active tab's world called `name`, or null. A script names
    /// its entities with it: the ids of a scene change when the scene is edited, the names stay.
    pub fn idNamed(s: Session, name: []const u8) ?u32 {
        const scope = s.ed.doc.refs().loaded.scope;
        var it = s.ed.doc.world().query(.{ scene.Name, scene.SceneId }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(scene.Name), ch.slice(scene.SceneId)) |n, sid| if (sid.scope == scope and std.mem.eql(u8, n.str, name)) return sid.id;
        }
        return null;
    }

    pub fn select(s: Session, sid: u32) void {
        s.ed.doc.select(sid);
    }

    /// Selects `sid`, scrolls the Hierarchy to it and brings it to the middle of the Scene view.
    pub fn selectAndFrame(s: Session, sid: u32) void {
        s.ed.doc.select(sid);
        s.ed.hierarchy.scroll_to = sid;
        s.ed.viewport.frameSelected(s.ed);
        focus.finish(&s.ed.viewport.cam, &s.ed.viewport.cam_move);
    }

    /// Centres the Scene view on `sid` at once, with `zoom` when given.
    /// Puts the 2D Scene view's camera at `center` with `zoom` without animating; a camera move in progress is cancelled.
    pub fn setCamera(s: Session, o: struct { center: m.Vec2, zoom: f32 }) void {
        s.ed.viewport.cam = .{ .center = o.center, .zoom = o.zoom };
        s.ed.viewport.cam_move.cancel();
    }

    pub fn centerOn(s: Session, sid: u32, zoom: ?f32) void {
        if (zoom) |z| s.ed.viewport.cam.zoom = z;
        s.ed.viewport.focusEntity(.{ .ed = s.ed, .sid = sid, .fit = false });
        focus.finish(&s.ed.viewport.cam, &s.ed.viewport.cam_move);
    }

    /// The Inspector scrolls to the component of this name on the next frame.
    pub fn scrollInspectorTo(s: Session, component: []const u8) void {
        const n = @min(component.len, s.ed.inspector.scroll_to.len - 1);
        @memcpy(s.ed.inspector.scroll_to[0..n], component[0..n]);
        s.ed.inspector.scroll_to[n] = 0;
    }

    /// Opens a scene or prefab file in a tab, or switches to it when it is open.
    pub fn openTab(s: Session, path: []const u8) void {
        s.ed.tabs.open(s.ed, path);
    }

    pub fn switchTab(s: Session, index: usize) void {
        s.ed.tabs.switchTo(s.ed, index);
    }

    pub fn setContext(s: Session, o: struct { on: bool }) void {
        s.ed.doc.setContextOn(.{ .on = o.on });
    }

    /// Gives an ImGui window (by title, such as "Game" or "Scene") the focus.
    pub fn focusWindow(_: Session, title: [:0]const u8) void {
        ig.c.igSetWindowFocusStr(title.ptr);
    }

    /// Opens or closes the Project Settings panel. It draws once it is open and has the focus (`focusWindow`).
    pub fn showProjectSettings(s: Session, o: struct { on: bool }) void {
        if (o.on) s.ed.panels.insert(.project_settings) else s.ed.panels.remove(.project_settings);
    }

    /// Where the Project Settings panel drew the widget `widget` last frame, in ImGui points (x, y, w, h), or null.
    /// The box of two collision layers is "collide:<layer>:<layer>".
    pub fn projectSettingsRect(s: Session, widget: []const u8) ?[4]f32 {
        return s.ed.project_settings.w.rect(widget);
    }

    /// Opens the right-click menu of the Hierarchy row of `sid`, with its Open scene submenu open or not.
    pub fn openRowMenu(s: Session, o: struct { sid: u32, submenu: bool }) void {
        s.ed.hierarchy.script_menu = o.sid;
        s.ed.hierarchy.script_submenu = o.submenu;
    }

    pub fn closeRowMenu(s: Session) void {
        s.ed.hierarchy.script_close_menu = true;
    }

    /// The Render Graph panel floats over the editor (so it can be photographed) until `hideGraphPanel`.
    pub fn hideGraphPanel(s: Session) void {
        s.ed.graph_panel.script_hidden = true;
        s.ed.graph_panel.scripted = false;
    }

    /// Switches a pass of the render graph on or off, as its checkbox in the panel does.
    pub fn setGraphPassEnabled(s: Session, o: struct { name: []const u8, on: bool }) void {
        const h = s.ed.gx.graphHost() orelse return;
        for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, o.name)) {
            _ = GraphPanel.setPassEnabled(.{ .h = h, .pass = i, .on = o.on });
        };
    }

    /// Where the panel drew the target preview last frame, in window pixels (x, y, w, h), or null.
    pub fn graphPreviewRect(s: Session) ?[4]f32 {
        const r = s.ed.graph_panel.preview;
        return if (r[2] > 0 and r[3] > 0) r else null;
    }

    /// Where the Scene view drew its picture last frame, in window pixels (x, y, w, h), or null when it is not shown.
    pub fn sceneViewRect(s: Session) ?[4]f32 {
        const p = s.ed.viewport.scene;
        if (!p.visible) return null;
        const k = s.ed.dpi();
        return .{ p.pos.x * k, p.pos.y * k, p.size.x * k, p.size.y * k };
    }

    /// Where the 2D Scene view draws the world point `at`, in window pixels like `sceneViewRect`. The
    /// point may lie outside the view. Null when the view is not shown.
    pub fn sceneViewPoint(s: Session, at: m.Vec2) ?[2]f32 {
        const p = s.ed.viewport.scene;
        if (!p.visible) return null;
        const k = s.ed.dpi();
        const q = p.toScreen(s.ed.viewport.cam, at);
        return .{ q.x * k, q.y * k };
    }

    pub fn setGameSize(s: Session, size: state.GameSize) void {
        s.ed.viewport.game_size = size;
    }

    /// Hands the editor one window event, as the app loop does: the editor takes it, passes it to the
    /// running game, or both. A session with no window drops the events of the devices and takes these.
    fn send(s: Session, ev: *const sapp.Event) void {
        const in = s.ed.game_input.?;
        const live = in.live;
        in.live = true;
        defer in.live = live;
        if (!Editor.hookEvent(s.ed, ev)) in.onEvent(ev);
    }

    /// Moves the mouse to the window pixel `at`, then presses `button` or lets it go. The Game view is
    /// under the mouse from the frame after the move.
    pub fn mouse(s: Session, o: struct { at: [2]f32, button: input.Mouse = .left, down: bool, mods: Mods = .{} }) void {
        var ev = std.mem.zeroes(sapp.Event);
        ev.mouse_x = o.at[0];
        ev.mouse_y = o.at[1];
        ev.modifiers = o.mods.bits();
        ev.mouse_button = switch (o.button) {
            .left => .LEFT,
            .right => .RIGHT,
            .middle => .MIDDLE,
        };
        for ([_]sapp.EventType{ .MOUSE_MOVE, if (o.down) .MOUSE_DOWN else .MOUSE_UP }) |t| {
            ev.type = t;
            s.send(&ev);
        }
    }

    /// Moves the mouse to the window pixel `at` and turns the wheel by `steps`; a positive step scrolls up.
    pub fn wheel(s: Session, o: struct { at: [2]f32, steps: f32 }) void {
        var ev = std.mem.zeroes(sapp.Event);
        ev.mouse_x = o.at[0];
        ev.mouse_y = o.at[1];
        ev.type = .MOUSE_MOVE;
        s.send(&ev);
        ev.type = .MOUSE_SCROLL;
        ev.scroll_y = o.steps;
        s.send(&ev);
    }

    /// Presses `key` or lets it go. The running game gets it while the game has the keyboard
    /// (`Editor.syncKeyboard`), and the editor otherwise.
    pub fn key(s: Session, o: struct { key: input.Key, down: bool, mods: Mods = .{} }) void {
        var ev = std.mem.zeroes(sapp.Event);
        ev.type = if (o.down) .KEY_DOWN else .KEY_UP;
        ev.key_code = o.key;
        ev.modifiers = o.mods.bits();
        s.send(&ev);
    }

    /// Types `chars` (UTF-8) into the text field of the editor that has the focus. Nothing takes them
    /// while the game has the keyboard.
    pub fn text(s: Session, chars: []const u8) void {
        var ev = std.mem.zeroes(sapp.Event);
        ev.type = .CHAR;
        const view = std.unicode.Utf8View.init(chars) catch return s.ed.console.err("text: the characters are not UTF-8", .{});
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            ev.char_code = cp;
            s.send(&ev);
        }
    }

    /// The widget of the editor that the keyboard focus is on, as a number that changes when the focus
    /// moves to another widget; 0 when none has it.
    pub fn focusedWidget(_: Session) u32 {
        return ig.igGetFocusID();
    }

    /// Where the Game view shows the game's window, in window pixels (x, y, w, h), or null when it is not shown.
    pub fn gameViewRect(s: Session) ?[4]f32 {
        const p = s.ed.viewport.game;
        if (!p.visible) return null;
        const k = s.ed.dpi();
        return .{ p.pos.x * k, p.pos.y * k, p.size.x * k, p.size.y * k };
    }

    /// Turns the camera preview of the Scene view on or off. `camera` is the scene id of the camera it shows,
    /// or null for the camera the game shows.
    pub fn setPreview(s: Session, o: struct { on: bool, camera: ?u32 = null }) void {
        s.ed.camera_preview.on = o.on;
        s.ed.camera_preview.pick = o.camera;
    }

    /// Where the Scene view drew the picture of the camera preview last frame, without the bars around it, in
    /// window pixels (x, y, w, h). Null while the Scene view shows the editor camera.
    pub fn previewRect(s: Session) ?[4]f32 {
        const shown = s.ed.camera_preview.shown orelse return null;
        const k = s.ed.dpi();
        return .{ shown.pos.x * k, shown.pos.y * k, shown.size.x * k, shown.size.y * k };
    }

    pub fn setCamera3(s: Session, cam: cam3.Cam) void {
        s.ed.view3d.cam_move.finish(&s.ed.view3d.cam);
        s.ed.view3d.cam = cam;
    }

    /// With `out_dir` the file and its stamp go to `<out_dir>/<asset>` and the asset folder is not written.
    pub fn bakeNavigation(s: Session, out_dir: ?[]const u8) void {
        s.ed.navigation.bakeAndReport(s.ed, .{ .out_dir = out_dir });
    }

    pub fn showNavigation(s: Session, o: struct { on: bool }) void {
        s.ed.navigation.show = o.on;
    }

    pub fn showSceneOverlays(s: Session, o: struct { on: bool }) void {
        s.ed.show_grid = o.on;
        s.ed.show_outlines = o.on;
    }

    /// Shows or hides what the 3D Scene view draws over the picture for lights, cameras, fog volumes, decals,
    /// probes and empty entities.
    pub fn showSceneIcons(s: Session, o: struct { on: bool }) void {
        s.ed.show_icons = o.on;
    }

    /// The Scene and Game views stop asking for a picture, as if they were tabs behind another panel.
    pub fn hideViews(s: Session, hidden: bool) void {
        s.ed.gx.view_hidden = @splat(hidden);
    }

    /// One view stops asking for a picture while its panel stays where it is: the other view is then
    /// the only one the frame draws.
    pub fn hideView(s: Session, o: struct { view: View, hidden: bool }) void {
        s.ed.gx.view_hidden[@backingInt(o.view)] = o.hidden;
    }

    /// Stops the clock of what moves while the scene is edited (particles, sprite animators), so two
    /// frames show the same picture.
    pub fn freezePreview(s: Session, o: struct { frozen: bool }) void {
        s.ed.freeze_preview = o.frozen;
    }

    /// Lays the panels out as on a first run, with the Game view beside the Scene view instead of in a
    /// tab behind it, so every frame draws both.
    pub fn splitViews(s: Session) void {
        s.ed.split_views = true;
        s.ed.reset_layout = true;
    }

    pub fn selectGraphTarget(s: Session, name: []const u8) void {
        s.ed.graph_panel.selectTarget(name);
    }

    pub fn selectGraphPass(s: Session, name: []const u8) void {
        const h = s.ed.gx.graphHost() orelse return;
        s.ed.graph_panel.selectPass(h, name);
    }

    /// Sets a parameter of a material of the render graph, as the panel's slider would.
    pub fn setMaterialParam(s: Session, o: struct { material: []const u8, field: []const u8, vals: []const f32 }) void {
        const h = s.ed.gx.graphHost() orelse return;
        _ = h.setMaterialParam(.{ .material = o.material, .field = o.field, .vals = o.vals });
    }

    pub fn quit(s: Session, code: u8) void {
        if (s.ed.app_run) |r| r.requestQuit(code);
    }
};
