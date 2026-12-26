//! The scene editor. A game opts in from its `main`:
//!
//!     if (comptime e.build_options.editor) {
//!         if (hasFlag(args, "editor")) return e.editor.run(app_game, app_config, .{
//!             .host = e.editor.Host.from(Game, &game),
//!             .scene_path = "scenes/chapter1.scene",
//!         });
//!     }
//!
//! `run` hosts the app loop: the window shows the editor's panels (Hierarchy, Scene, Game, Inspector,
//! Assets, Console, Profiler) in a docking layout, the game's frame is drawn through its render graph
//! into the Scene and Game views, and the game ticks only while Play is on. The document
//! (`doc.zig`) holds every edit, and `host.zig` is what the game provides.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const sapp = sokol.app;
const app = @import("../app.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const loop = @import("../loop.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const c = ig.c;
const debug = @import("../debug.zig");
const transform = @import("../transform.zig");

pub const console = @import("console.zig");
pub const context = @import("context.zig");
pub const doc = @import("doc.zig");
pub const fields = @import("fields.zig");
pub const gizmo = @import("gizmo.zig");
pub const host = @import("host.zig");
pub const id_check = @import("id_check.zig");

const focus = @import("focus.zig");

const inspector = @import("inspector.zig");

const panels = @import("panels.zig");

const state = @import("state.zig");

pub const cam3 = @import("cam3.zig");

const anim_debug = @import("anim_debug.zig");
const anim_editor = @import("anim_editor.zig");
const check = @import("check.zig");
const graph_panel = @import("graph_panel.zig");
const scene3 = @import("scene3.zig");
const skel2d_editor = @import("skel2d_editor.zig");
const tabs = @import("tabs.zig");
const view3d = @import("view3d.zig");
const viewport = @import("viewport.zig");
const bonemap_editor = if (profile.has3d) @import("bonemap_editor.zig") else struct {};
const navigation = @import("navigation.zig");

pub const Host = host.Host;
pub const SceneRefs = host.SceneRefs;
pub const Rebuild = host.Rebuild;
pub const ContextRequest = context.Request;
pub const DrawStyle = context.DrawStyle;
pub const Shape = host.Shape;
pub const ShapeKind = host.ShapeKind;
pub const ShapeList = host.ShapeList;
pub const Doc = doc.Doc;
pub const ScriptHook = @import("session.zig").Hook;
pub const Session = @import("session.zig").Session;
pub const Options = state.Options;

const Editor = state.Editor;

var ed: Editor = undefined;
var ed_ready = false;

/// Hands the editor what a game provides once it exists: its host, and the hook when `Options.script` is
/// `.from_game`. The runner calls it after `create`, before the editor's init.
pub fn bind(o: struct { host: ?Host, script: ?ScriptHook }) void {
    if (o.host) |h| ed.opts.host = h;
    if (ed.opts.script == .from_game) {
        ed.opts.script = .{ .hook = o.script orelse @panic("editor: Options.script is .from_game, but the game has no editorScript or it returned no hook") };
    }
}

/// Runs the game inside the editor window. Returns the exit code like `app.runGame`.
///
/// With `config.offscreen`, a session that a script or the editor check drives runs with no window, on
/// Metal and Vulkan: an image stands in for a window of `width` x `height` points, and screenshots
/// read it. It has two pixels per point with `config.high_dpi` and one without, whatever the display.
/// A session with no script says so and opens a window.
pub fn run(g: loop.Game, config: app.Config, opts: Options) u8 {
    ed = .{ .gpa = fileio.alloc, .doc = undefined, .opts = opts, .grid = opts.grid };
    ed_ready = true;
    loop.editor_hooks = .{
        .ctx = &ed,
        .init = hookInit,
        .shutdown = hookShutdown,
        .event = hookEvent,
        .ticking = hookTicking,
        .frame = hookFrame,
        .afterRender = hookAfterRender,
        .scripted = scripted(opts),
        .logger = .{ .func = console.sokolLog },
    };
    gfx.editor_mode = true;
    var cfg = config;
    cfg.headless = false;
    cfg.lockstep = false;
    const k: i32 = if (cfg.high_dpi) offscreen_pixels_per_point else 1;
    cfg.shot_size = if (cfg.offscreen) .{ .w = cfg.width * k, .h = cfg.height * k } else null;
    cfg.loading_frame = false;
    return (g).run(cfg);
}

const offscreen_pixels_per_point = 2;

fn scripted(opts: Options) bool {
    return check.enabled() or opts.script != .none or opts.script3 != null;
}

fn self(ctx: *anyopaque) *Editor {
    return @ptrCast(@alignCast(ctx));
}

// ---------------------------------------------------------------------------- setup

fn hookInit(ctx: *anyopaque) void {
    const e = self(ctx);
    gfx.postFrame = postFrame;
    gfx.shot_format = gfx.windowFormat();
    sokol.imgui.setup(.{ .logger = .{ .func = sokol.log.func } });

    const io = ig.io();
    io.*.ConfigFlags |= c.ImGuiConfigFlags_DockingEnable | c.ImGuiConfigFlags_NavEnableKeyboard;
    // The 3D Scene view has no widget to hold a drag, so a window moves by its title bar only.
    io.*.ConfigWindowsMoveFromTitleBarOnly = true;
    // The layout of the panels is the user's, kept in the user data folder (platform/paths.zig).
    var pb: [512]u8 = undefined;
    const path = fileio.userPath(&pb, "imgui.ini");
    const n = @min(path.len, e.ini_path.len - 1);
    @memcpy(e.ini_path[0..n], path[0..n]);
    e.ini_path[n] = 0;
    if (scripted(e.opts)) {
        io.*.IniFilename = null;
        c.igLoadIniSettingsFromDisk(&e.ini_path);
    } else io.*.IniFilename = &e.ini_path;
    styleUp();

    e.doc = doc.Doc.init(e.gpa, e.opts.boundHost(), .{
        .scene_path = e.opts.scene_path,
        .source_dir = e.opts.source_dir,
        .new_entity_components = e.opts.new_entity_components,
    });
    panels.scanAssets(e);
    console.info("editor: {s}/{s}, layout in {s}", .{ e.opts.source_dir, e.opts.scene_path, path });
}

fn hookShutdown(ctx: *anyopaque) void {
    const e = self(ctx);
    sokol.imgui.shutdown();
    e.doc.deinit();
    for (e.assets.items) |s| e.gpa.free(s);
    e.assets.deinit(e.gpa);
    for (e.style_files.items) |s| e.gpa.free(s);
    e.style_files.deinit(e.gpa);
    for (e.textures.items) |s| e.gpa.free(s);
    e.textures.deinit(e.gpa);
    for (e.panoramas.items) |s| e.gpa.free(s);
    e.panoramas.deinit(e.gpa);
    for (e.sounds.items) |s| e.gpa.free(s);
    e.sounds.deinit(e.gpa);
    e.tab_cams.deinit(e.gpa);
    e.tab_cams3.deinit(e.gpa);
    e.hits3.deinit(e.gpa);
    e.items.deinit(e.gpa);
}

fn styleUp() void {
    c.igStyleColorsDark(null);
    const st = c.igGetStyle();
    st.*.WindowRounding = 0;
    st.*.FrameRounding = 3;
    st.*.TabRounding = 3;
    st.*.ScrollbarRounding = 3;
    st.*.WindowBorderSize = 1;
    st.*.FramePadding = ig.v2(5, 3);
    st.*.ItemSpacing = ig.v2(6, 4);
}

fn hookTicking(ctx: *anyopaque) bool {
    return self(ctx).doc.mode == .playing;
}

fn hookEvent(ctx: *anyopaque, ev: *const sapp.Event) bool {
    const e = self(ctx);
    _ = sokol.imgui.handleEvent(ev.*);
    const t = ev.type;
    const is_key = t == .KEY_DOWN or t == .KEY_UP;
    const is_pointer = t == .MOUSE_DOWN or t == .MOUSE_UP or t == .MOUSE_MOVE or t == .MOUSE_SCROLL or t == .MOUSE_ENTER or t == .MOUSE_LEAVE;
    if (t == .CHAR) return true;
    if (is_pointer) return true;
    if (is_key) {
        // The game hears the keys while it runs, unless a text box has them.
        if (e.doc.mode == .playing and !ig.io().*.WantTextInput) return false;
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------- a frame

/// The context preview joins the world canvas the game just recorded; only the Scene view draws it.
fn hookAfterRender(ctx: *anyopaque) void {
    const e = self(ctx);
    e.doc.previewAnimatorsEnd();
    if (comptime profile.has3d) context.attach3D(e.doc.context);
    const cx = e.doc.context orelse return;
    cx.draw(e.opts.boundHost(), gfx.layer(e.opts.world_layer));
}

fn hookFrame(ctx: *anyopaque, dt: f64) void {
    const e = self(ctx);
    const window = gfx.windowSize();
    sokol.imgui.newFrame(.{
        .width = window.w,
        .height = window.h,
        .delta_time = dt,
        .dpi_scale = gfx.windowScale(),
    });
    if (comptime profile.has3d) view3d.beginFrame();
    e.frame_no += 1;
    e.cam.step(&e.cam_move, @floatCast(dt));
    e.cam3_move.step(&e.cam3, @floatCast(dt));
    // World transforms follow the edits (a parent was moved, a drag), so the views draw them right.
    if (e.doc.mode == .edit) {
        const w = e.doc.world();
        transform.ensureGlobals2D(w);
        transform.propagate2D(w);
        if (w.resource(transform.Installed3D) != null) {
            transform.ensureGlobals3D(w);
            transform.propagate3D(w);
        }
    }
    tabs.applyRequests(e);
    navigation.applyRequests(e);
    if (check.enabled()) check.step(e);
    runScript(e);
    runScript3(e);
    if (e.freeze_preview) gfx.frame_dt = 0;
    // An edit ends when no widget holds it any more.
    if (!c.igIsAnyItemActive() and e.drag == null and !e.gz.active) e.report("edit", e.doc.closeEdit());
    e.report("list", e.doc.list(&e.items));
    e.is3d = profile.has3d and scene3.is3d(e);
    reportLoad(e);
    shortcuts(e);
    mainMenu(e);
    pathDialog(e);
    dockHost(e);

    panels.hierarchy(e);
    viewport.sceneView(e);
    viewport.gameView(e);
    inspector.draw(e);
    panels.assets(e);
    panels.stylePanel(e);
    panels.consolePanel(e);
    panels.profilerPanel(e);
    graph_panel.draw(e);
    anim_debug.draw(e);
    anim_editor.draw(e);
    skel2d_editor.draw(e);
    if (comptime profile.has3d) bonemap_editor.draw(e);
    e.doc.previewAnimators(if (e.freeze_preview) 0 else dt);
}

const script_start: u32 = 130;

fn runScript(e: *Editor) void {
    const hook = e.opts.script.active() orelse return;
    var session = Session{ .ed = e };
    hook.step(hook.ctx, &session, e.frame_no);
}

/// The 3D session of `Options.script3`. Frames count from `script_start`.
fn runScript3(e: *Editor) void {
    if (comptime !profile.has3d) return;
    const sc = e.opts.script3 orelse return;
    var pb: [600]u8 = undefined;
    if (e.frame_no < script_start) return;
    if (sc.context_file) |file| return runContextScript3(e, sc.dir, file);
    switch (e.frame_no - script_start) {
        5 => c.igSetWindowFocusStr("Scene"),
        10 => {
            e.show_grid = false;
            e.show_outlines = false;
            e.doc.select(null);
        },
        60 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_normal.png", .{sc.dir}) catch return),
        65 => {
            e.doc.select(sc.select);
            e.scroll_hierarchy_to = sc.select;
            e.gizmo_op = .translate;
            viewport.frameSelected(e);
            e.cam3_move.finish(&e.cam3);
        },
        100 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_translate.png", .{sc.dir}) catch return),
        105 => e.gizmo_op = .rotate,
        140 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_rotate.png", .{sc.dir}) catch return),
        145 => e.gizmo_op = .scale,
        180 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_scale.png", .{sc.dir}) catch return),
        185 => {
            e.gizmo_op = .translate;
            e.show_grid = true;
            e.show_outlines = true;
            if (sc.light != 0) e.doc.select(sc.light);
            const pv = e.cam3.pivot();
            e.cam3.dist = 14;
            e.cam3.eye = pv.sub(e.cam3.forward().scale(e.cam3.dist));
        },
        225 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_overlays.png", .{sc.dir}) catch return),
        230 => c.igSetWindowFocusStr("Game"),
        260 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_overlays_on.png", .{sc.dir}) catch return),
        265 => {
            e.show_grid = false;
            e.show_outlines = false;
        },
        295 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_overlays_off.png", .{sc.dir}) catch return),
        320 => app.requestQuit(0),
        else => {},
    }
}

/// The context session of `Script3.context_file`: the file in a tab without and with its context in
/// the Scene view, then the Game view with the context on and off.
fn runContextScript3(e: *Editor, dir: []const u8, file: []const u8) void {
    var pb: [600]u8 = undefined;
    switch (e.frame_no - script_start) {
        5 => c.igSetWindowFocusStr("Scene"),
        10 => {
            e.doc.setContextOn(.{ .on = false });
            tabs.open(e, file);
        },
        // Far enough back to see what lies around the file.
        20 => {
            e.show_grid = false;
            e.cam3.dist = 16;
            e.cam3.eye = e.cam3.pivot().sub(e.cam3.forward().scale(e.cam3.dist));
        },
        70 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_context_off.png", .{dir}) catch return),
        75 => e.doc.setContextOn(.{ .on = true }),
        125 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_context_on.png", .{dir}) catch return),
        130 => c.igSetWindowFocusStr("Game"),
        165 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_context_on.png", .{dir}) catch return),
        170 => e.doc.setContextOn(.{ .on = false }),
        205 => gfx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_context_off.png", .{dir}) catch return),
        230 => app.requestQuit(0),
        else => {},
    }
}

/// Warnings of the scene load go to the console, once per load.
fn reportLoad(e: *Editor) void {
    const loaded = e.doc.refs().loaded;
    const id = @intFromPtr(loaded.entities.ptr) ^ loaded.entities.len;
    if (id == e.last_load_id) return;
    e.last_load_id = id;
    for (loaded.warnings) |w| console.add(.warn, w);
}

fn shortcuts(e: *Editor) void {
    const io = ig.io();
    if (io.*.WantTextInput) return;
    const d = &e.doc;
    if (c.igIsKeyChordPressed(ig.ctrlShiftChord(c.ImGuiKey_Z)) or c.igIsKeyChordPressed(ig.ctrlChord(c.ImGuiKey_Y))) {
        e.report("redo", d.redo());
    } else if (c.igIsKeyChordPressed(ig.ctrlChord(c.ImGuiKey_Z))) {
        e.report("undo", d.undo());
    }
    if (c.igIsKeyChordPressed(ig.ctrlChord(c.ImGuiKey_S))) saveScene(e);
    // F brings the selection to the middle of the Scene view and zooms to fit it.
    if (c.igIsKeyPressed(c.ImGuiKey_F) and !io.*.KeyCtrl and !io.*.KeySuper) viewport.frameSelected(e);
    if (e.is3d and !e.flying and !io.*.KeyCtrl and !io.*.KeySuper and !io.*.KeyAlt) {
        if (c.igIsKeyPressed(c.ImGuiKey_W)) e.gizmo_op = .translate;
        if (c.igIsKeyPressed(c.ImGuiKey_E)) e.gizmo_op = .rotate;
        if (c.igIsKeyPressed(c.ImGuiKey_R)) e.gizmo_op = .scale;
        if (c.igIsKeyPressed(c.ImGuiKey_X)) e.gizmo_world = !e.gizmo_world;
    }
    if (d.editable()) {
        if (c.igIsKeyChordPressed(ig.ctrlChord(c.ImGuiKey_D))) {
            if (d.selected) |s| {
                if (d.duplicateEntity(s)) |n| e.scroll_hierarchy_to = n else |err| e.report("duplicate", err);
            }
        }
        if (c.igIsKeyPressed(c.ImGuiKey_Delete) or c.igIsKeyPressed(c.ImGuiKey_Backspace)) {
            if (d.selected) |s| e.report("delete", d.deleteEntity(s));
        }
        if (c.igIsKeyPressed(c.ImGuiKey_F2)) {
            if (d.selected) |sel| {
                if (d.entity(sel)) |ent| panels.beginRename(e, ent, sel);
            }
        }
    }
}

fn saveScene(e: *Editor) void {
    e.report("save", e.doc.save());
}

fn mainMenu(e: *Editor) void {
    if (!c.igBeginMainMenuBar()) return;
    defer c.igEndMainMenuBar();
    const d = &e.doc;
    if (c.igBeginMenu("File")) {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("New scene", null, false, d.editable())) {
            tabs.requestNew(e);
        }
        c.igSeparator();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Save", "Ctrl+S", false, d.editable())) saveScene(e);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Save as...", null, false, d.editable() and !d.isPrefabTab())) e.askPath(.save_as, 0);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Save selection as scene...", null, false, d.editable() and d.selected != null)) e.askPath(.save_selection, d.selected.?);
        c.igSeparator();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Rescan assets", null, false, true)) panels.scanAssets(e);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Reload files from disk", null, false, d.editable())) e.report("reload files", d.reloadFiles());
        c.igEndMenu();
    }
    if (c.igBeginMenu("Edit")) {
        var ub: [96]u8 = undefined;
        var rb: [96]u8 = undefined;
        const ul = ig.labelf(&ub, "Undo {s}", .{d.undoLabel() orelse ""});
        const rl = ig.labelf(&rb, "Redo {s}", .{d.redoLabel() orelse ""});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(ul.ptr, "Ctrl+Z", false, d.canUndo())) e.report("undo", d.undo());
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(rl.ptr, "Ctrl+Shift+Z", false, d.canRedo())) e.report("redo", d.redo());
        c.igSeparator();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Duplicate", "Ctrl+D", false, d.editable() and d.selected != null)) {
            if (d.duplicateEntity(d.selected.?)) |n| e.scroll_hierarchy_to = n else |err| e.report("duplicate", err);
        }
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Delete", "Del", false, d.editable() and d.selected != null)) e.report("delete", d.deleteEntity(d.selected.?));
        navigation.menuItem(e);
        c.igEndMenu();
    }
    if (c.igBeginMenu("View")) {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        _ = c.igMenuItemBoolPtr("Grid", null, &e.show_grid, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        _ = c.igMenuItemBoolPtr("Outlines", null, &e.show_outlines, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (debug.compiled and navigation.present(e)) _ = c.igMenuItemBoolPtr("Navigation mesh", null, &e.show_nav, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Frame selection", "F", false, d.selected != null)) viewport.frameSelected(e);
        c.igSeparator();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Reset layout", null, false, true)) e.reset_layout = true;
        c.igEndMenu();
    }
}

/// The file name dialog of Save as and Save selection as scene.
fn pathDialog(e: *Editor) void {
    if (e.path_dialog == .none) return;
    const title: [:0]const u8 = if (e.path_dialog == .save_as) "Save scene as" else "Save selection as scene";
    if (e.path_open_request) {
        _ = c.igOpenPopup(title.ptr, 0);
        e.path_open_request = false;
    }
    if (!c.igBeginPopupModal(title.ptr, null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        if (!e.path_open_request) e.path_dialog = .none;
        return;
    }
    defer c.igEndPopup();
    c.igTextUnformatted("File below the source folder, ending in .scene");
    c.igSetNextItemWidth(360);
    if (c.igIsWindowAppearing()) c.igSetKeyboardFocusHere();
    const enter = c.igInputText("##path", &e.path_buf, e.path_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
    const ok = c.igButton("Save") or enter;
    c.igSameLine();
    const cancel = c.igButton("Cancel");
    if (ok) {
        const path = std.mem.sliceTo(&e.path_buf, 0);
        switch (e.path_dialog) {
            .save_as => e.report("save as", e.doc.saveAs(path)),
            .save_selection => {
                if (e.doc.saveSelectionAsScene(e.path_sid, path)) |sid| e.scroll_hierarchy_to = sid else |err| e.report("save selection as scene", err);
            },
            .none => {},
        }
        e.path_dialog = .none;
        c.igCloseCurrentPopup();
    } else if (cancel) {
        e.path_dialog = .none;
        c.igCloseCurrentPopup();
    }
}

// ---------------------------------------------------------------------------- toolbar and docking

fn toolbar(e: *Editor) void {
    const d = &e.doc;
    c.igSetCursorPos(ig.v2(8, 6));
    switch (d.mode) {
        .edit => {
            if (c.igButton("  Play  ")) e.report("play", d.play());
        },
        .playing, .paused => {
            if (c.igButton("  Stop  ")) d.stop();
            c.igSameLine();
            const toggle_label = if (d.mode == .paused) " Resume " else " Pause ";
            if (c.igButton(toggle_label)) d.setPaused(.{ .paused = d.mode == .playing });
        },
    }
    c.igSameLine();
    c.igTextUnformatted("|");
    c.igSameLine();
    if (profile.has3d and e.is3d) {
        gizmoControls(e);
    } else {
        _ = c.igCheckbox("Grid", &e.show_grid);
        c.igSameLine();
        c.igSetNextItemWidth(70);
        _ = c.igDragFloatEx("##grid", &e.grid, 1, 1, 512, "%.0f", 0);
        if (c.igIsItemHovered(0)) c.igSetTooltip("Grid step in world units. Hold Ctrl (Cmd) while dragging to snap to it.");
    }
    c.igSameLine();
    _ = c.igCheckbox("Snap", &e.snap_always);
    c.igSameLine();
    _ = c.igCheckbox("Outlines", &e.show_outlines);
    if (comptime debug.compiled) {
        c.igSameLine();
        _ = c.igCheckbox("Debug", &debug.enabled);
        if (c.igIsItemHovered(0)) c.igSetTooltip("Debug shapes of the game and its modules (enginex.debug), in the Scene and Game views.");
        if (navigation.present(e)) {
            c.igSameLine();
            _ = c.igCheckbox("Nav mesh", &e.show_nav);
            if (c.igIsItemHovered(0)) c.igSetTooltip("The polygons of the navigation mesh, in the Scene view only. A selected NavAgent3D shows its path with or without it.");
        }
    }
    contextControls(e);
    c.igSameLine();
    c.igTextUnformatted("|");
    c.igSameLine();
    const state_text: []const u8 = switch (d.mode) {
        .edit => "editing",
        .playing => "playing",
        .paused => "paused",
    };
    ig.textColoredf(ig.v4(0.7, 0.7, 0.75, 1), "{s}{s}  {s}", .{ d.activePath(), if (d.dirty or d.anyDataDirty()) "*" else "", state_text });
    const st = std.mem.sliceTo(&e.status, 0);
    if (st.len > 0) {
        c.igSameLine();
        ig.textColoredf(ig.v4(1, 0.82, 0.35, 1), "{s}", .{st});
    }
}

/// The 3D Scene view's tools: the gizmo mode (W, E, R), its space (X) and the grid.
fn gizmoControls(e: *Editor) void {
    const tools = [3]struct { op: gizmo.Op, label: [:0]const u8, tip: [:0]const u8 }{
        .{ .op = .translate, .label = "Move##gizmo_move", .tip = "Move (W)" },
        .{ .op = .rotate, .label = "Rotate##gizmo_rotate", .tip = "Rotate (E)" },
        .{ .op = .scale, .label = "Scale##gizmo_scale", .tip = "Scale (R)" },
    };
    for (tools) |t| {
        const on = e.gizmo_op == t.op;
        if (on) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
        if (c.igButton(t.label.ptr)) e.gizmo_op = t.op;
        if (on) c.igPopStyleColor();
        if (c.igIsItemHovered(0)) c.igSetTooltip(t.tip.ptr);
        c.igSameLine();
    }
    const space_label = if (e.gizmo_world) "Global##gizmo_space" else "Local##gizmo_space";
    if (c.igButton(space_label)) e.gizmo_world = !e.gizmo_world;
    if (c.igIsItemHovered(0)) c.igSetTooltip("Gizmo axes follow the world or the entity (X). Hold Ctrl (Cmd) to snap.");
    c.igSameLine();
    _ = c.igCheckbox("Grid##grid3", &e.show_grid);
}

/// The context preview: a switch for all tabs, and a choice of scene when several instance the file.
fn contextControls(e: *Editor) void {
    const d = &e.doc;
    const cands = d.contextCandidates(d.active_tab);
    const none = cands.len == 0;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (none) c.igBeginDisabled(true);
    var on = d.context_on;
    if (c.igCheckbox("Context", &on)) d.setContextOn(.{ .on = on });
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
        var tb: [240]u8 = undefined;
        const tip = if (d.tabContext()) |p|
            ig.labelf(&tb, "The scene that instances this file, greyed out behind it: {s}. Not selectable, not in the Hierarchy, never saved.", .{p})
        else
            ig.labelf(&tb, "No scene instances this file, so there is no context to show.", .{});
        c.igSetTooltip(tip.ptr);
    }
    if (cands.len > 1) {
        c.igSameLine();
        c.igSetNextItemWidth(150);
        var pb: [96]u8 = undefined;
        const cur = d.tabContext() orelse "(none)";
        if (c.igBeginCombo("##context_scene", ig.labelf(&pb, "{s}", .{std.Io.Dir.path.basename(cur)}).ptr, 0)) {
            for (cands, 0..) |p, k| {
                var tb2: [320]u8 = undefined;
                var lb: [320]u8 = undefined;
                if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{d.contextLabel(d.active_tab, k, &tb2)}).ptr, std.mem.eql(u8, p, cur), 0, ig.v2(0, 0))) e.report("context", d.setTabContext(p));
            }
            c.igEndCombo();
        }
    }
    var nb: [80]u8 = undefined;
    const note = d.contextNote(&nb);
    if (note.len > 0) {
        c.igSameLine();
        var lb: [96]u8 = undefined;
        c.igTextDisabled("%s", ig.labelf(&lb, "{s}", .{note}).ptr);
    }
    if (none) c.igEndDisabled();
}

fn dockHost(e: *Editor) void {
    const vp = c.igGetMainViewport();
    c.igSetNextWindowPos(vp.*.WorkPos, 0);
    c.igSetNextWindowSize(vp.*.WorkSize, 0);
    c.igPushStyleVar(c.ImGuiStyleVar_WindowRounding, 0);
    c.igPushStyleVar(c.ImGuiStyleVar_WindowBorderSize, 0);
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const flags = c.ImGuiWindowFlags_NoTitleBar | c.ImGuiWindowFlags_NoCollapse | c.ImGuiWindowFlags_NoResize | c.ImGuiWindowFlags_NoMove |
        c.ImGuiWindowFlags_NoDocking | c.ImGuiWindowFlags_NoBringToFrontOnFocus | c.ImGuiWindowFlags_NoNavFocus | c.ImGuiWindowFlags_NoScrollbar;
    _ = c.igBegin("##dock_host", null, flags);
    c.igPopStyleVar();
    c.igPopStyleVar();
    c.igPopStyleVar();
    toolbar(e);
    c.igSetCursorPos(ig.v2(0, 36));
    const id = c.igGetID("EditorDock");
    const avail = c.igGetContentRegionAvail();
    if (e.reset_layout) {
        ig.igDockBuilderRemoveNode(id);
        e.reset_layout = false;
    }
    if (ig.igDockBuilderGetNode(id) == null) buildLayout(id, avail, e.split_views);
    _ = c.igDockSpaceEx(id, ig.v2(0, 0), 0, null);
    c.igEnd();
}

/// The first-run layout: Hierarchy left, Scene and Game in the middle, Inspector right, Assets,
/// Console and Profiler below. Docked state the user changes is saved in imgui.ini and wins after.
fn buildLayout(id: c.ImGuiID, size: ig.ImVec2, split_views: bool) void {
    _ = ig.igDockBuilderAddNodeEx(id, ig.dock_node_flag_dockspace);
    ig.igDockBuilderSetNodeSize(id, size);
    var left: c.ImGuiID = 0;
    var rest: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(id, c.ImGuiDir_Left, 0.18, &left, &rest);
    var right: c.ImGuiID = 0;
    var mid: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(rest, c.ImGuiDir_Right, 0.26, &right, &mid);
    var right_low: c.ImGuiID = 0;
    var right_top: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(right, c.ImGuiDir_Down, 0.5, &right_low, &right_top);
    var bottom: c.ImGuiID = 0;
    var center: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(mid, c.ImGuiDir_Down, 0.27, &bottom, &center);
    ig.igDockBuilderDockWindow("Hierarchy", left);
    var game = center;
    if (split_views) _ = ig.igDockBuilderSplitNode(center, c.ImGuiDir_Right, 0.5, &game, &center);
    ig.igDockBuilderDockWindow("Scene", center);
    ig.igDockBuilderDockWindow("Game", game);
    ig.igDockBuilderDockWindow("Inspector", right_top);
    ig.igDockBuilderDockWindow("Assets", bottom);
    ig.igDockBuilderDockWindow("Console", bottom);
    ig.igDockBuilderDockWindow("Profiler", bottom);
    ig.igDockBuilderDockWindow("Render Graph", bottom);
    ig.igDockBuilderDockWindow("Animation Graph", right_low);
    ig.igDockBuilderFinish(id);
}

// ---------------------------------------------------------------------------- drawing the interface

/// Called by `gfx.endFrame` after the views are drawn: the interface goes into the window, and into
/// the screenshot image when one was asked for.
fn postFrame(_: ?*anyopaque, shot: gfx.ShotTarget) void {
    sokol.imgui.flush();
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0.07, .g = 0.07, .b = 0.08, .a = 1 } };
    // sokol_imgui draws once per frame, so on the frame of a screenshot (Metal) the interface goes
    // into the screenshot image and the window shows an empty frame for that one frame.
    if (shot.att) |att| {
        var at = sg.Attachments{};
        at.colors[0] = att;
        if (shot.depth) |dv| at.depth_stencil = dv;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sokol.imgui.draw();
        sg.endPass();
        if (!shot.window) return;
        sg.beginPass(.{ .action = pa, .swapchain = gfx.frameSwapchain() });
        sg.endPass();
        return;
    }
    sg.beginPass(.{ .action = pa, .swapchain = gfx.frameSwapchain() });
    sokol.imgui.draw();
    if (shot.gl_path) |p| gfx.captureNow(p);
    sg.endPass();
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
    _ = @import("pickers_tests.zig");
    if (profile.has3d) _ = @import("tests3d.zig");
    _ = @import("quality_tests.zig");
    _ = @import("anim_debug_tests.zig");
    _ = @import("nav2d_tests.zig");
    _ = @import("anim_editor_tests.zig");
    _ = @import("skel2d_editor_tests.zig");
    if (profile.has3d) _ = @import("bonemap_editor_tests.zig");
}
