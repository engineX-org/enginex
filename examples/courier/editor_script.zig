//! Courier's scripted editor session (`zig build courier-check -- --editor --editor-shots=<dir>`): the pictures
//! the README shows. The editor calls `step` once per frame; this file knows Courier's scene (which
//! entity is the floor, where the hero's capsule is) and the engine only offers the `Session`.
//!
//! The session is a check too (`zig build test-courier-editor`): every edit it makes must show in the
//! document, every picture must be written, and the pictures it takes in pairs must differ or be equal
//! as the pair says. At the end it presses Play: the Hierarchy must list the entities the game spawns in code
//! under Runtime, one of them must select into the Inspector, the physics must have the collision layers of
//! `project.zon`, and Stop must empty the section. Project Settings must then show a box for each pair of
//! Courier's collision layers. It ends with exit code 1 when one of these fails.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Layer = @import("components.zig").Layer;
const m = e.math;

const shot_names = [_][]const u8{
    "graph_light_mask",
    "graph_material",
    "editor_default",
    "editor_selected",
    "editor_moved",
    "editor_floor",
    "editor_prefab_tab",
    "editor_capsule",
    "editor_menu",
    "editor_subscene_alone",
    "editor_subscene_context",
    "editor_game_context_on",
    "editor_game_context_off",
    "editor_runtime",
};

const min_changed_pixels = 200;
const glow_reach_pixels: f32 = 96;
const context_share: f32 = 0.25;
const selection_color = m.Color.rgba(1, 220.0 / 255.0, 60.0 / 255.0, 1);
const marker_color = m.Color.rgba(200.0 / 255.0, 120.0 / 255.0, 1, 1);
const min_corner_texels = 9;

pub const Script = struct {
    dir: []const u8,
    select: ?u32 = null,
    /// A scene id with terrain, selected for `editor_floor.png` (the Inspector shows its style).
    floor: ?u32 = null,
    /// The prefab file opened in a tab for `editor_prefab_tab.png`.
    prefab: []const u8 = "prefabs/lantern.scene",
    /// A scene id whose Collider2D is shown, and whose Hierarchy row gets the right-click menu.
    capsule: ?u32 = null,
    /// A scene file below the main scene's, opened in a tab (it has a context scene).
    sub_scene: []const u8 = "scenes/mine.scene",
    /// A scene id of `sub_scene` the view is centred on (zoom 20%); 0 leaves the camera as it is.
    sub_focus: u32 = 0,
    sub_view: struct { center: m.Vec2, zoom: f32 } = .{ .center = .{ .x = 1376.8572, .y = 1053 }, .zoom = 0.35 },

    /// The entity the script created for the rebuild timing.
    timing: ?u32 = null,
    ok: bool = true,
    selected_view: ?[4]f32 = null,
    selected_outline_px: ?WindowOutline = null,
    moved_from: ?m.Rect = null,
    moved_rect: ?[4]f32 = null,
    subscene_view: ?[4]f32 = null,
    game_view: ?[4]f32 = null,

    const WindowOutline = struct { corners: [4][2]f32, at: [2]f32 };

    pub fn hook(self: *Script) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(sc: *Script, comptime fmt: []const u8, args: anytype) void {
        log.err("courier: editor session FAIL: " ++ fmt ++ "\n", args);
        sc.ok = false;
    }

    fn resolve(sc: *Script, s: *e.editor.Session) void {
        inline for (.{ .{ &sc.select, "signpost 1" }, .{ &sc.floor, "parade yard" }, .{ &sc.capsule, "hero" } }) |want| {
            if (want[0].* == null) want[0].* = s.idNamed(want[1]) orelse {
                log.err("courier: the editor session finds no entity called '{s}' in the scene\n", .{want[1]});
                @panic("the scripted editor session names an entity the scene does not have");
            };
        }
    }

    fn shot(sc: *const Script, s: *e.editor.Session, name: []const u8) void {
        var pb: [600]u8 = undefined;
        const path = std.mem.print(&pb, "{s}/{s}.png", .{ sc.dir, name }) catch return;
        e.fileio.makeParentDirs(path);
        s.screenshot(path);
    }

    fn move(sc: *Script, s: *e.editor.Session) void {
        const id = sc.select.?;
        const d = s.doc();
        const p = d.getField(m.Vec2, id, "Transform2D", "pos") catch |err| return sc.fail("entity {d} has no position to move: {s}", .{ id, @errorName(err) });
        const to: m.Vec2 = .{ .x = p.x + 96, .y = p.y - 48 };
        sc.moved_from = sc.boundsOf(s);
        d.setPos(.{ .sid = id, .pos = to }) catch |err| return sc.fail("cannot move entity {d}: {s}", .{ id, @errorName(err) });
        d.closeEdit() catch |err| return sc.fail("cannot end the move: {s}", .{@errorName(err)});
        const now = d.getField(m.Vec2, id, "Transform2D", "pos") catch |err| return sc.fail("entity {d} lost its position: {s}", .{ id, @errorName(err) });
        if (now.x != to.x or now.y != to.y) sc.fail("entity {d} is at {d}, {d} after the move, want {d}, {d}", .{ id, now.x, now.y, to.x, to.y });
    }

    fn boundsOf(sc: *const Script, s: *e.editor.Session) ?m.Rect {
        const f = s.doc().focusOf(sc.select.?) orelse return null;
        return f.bounds;
    }

    fn outlineOf(sc: *Script, s: *e.editor.Session) ?WindowOutline {
        const d = s.doc();
        const id = sc.select.?;
        const shapes = d.shapesOf(d.entity(id) orelse return null);
        const at = e.transform.computeWorld2D(d.world(), d.entity(id).?) orelse return null;
        for (shapes.slice()) |shape| {
            if (shape.kind == .marker) sc.fail("entity {d} draws a sprite and still has a marker", .{id});
            if (shape.kind != .sprite or shape.geom != .quad) continue;
            var out: WindowOutline = .{ .corners = undefined, .at = s.sceneViewPoint(at.pos) orelse return null };
            for (shape.geom.quad, &out.corners) |corner, *px| px.* = s.sceneViewPoint(corner) orelse return null;
            return out;
        }
        return null;
    }

    fn checkOutline(sc: *Script) void {
        const o = sc.selected_outline_px orelse return sc.fail("the selected entity had no outline of its sprite for editor_selected.png", .{});
        const img = sc.read("editor_selected") orelse return;
        defer img.deinit();
        for (o.corners) |px| {
            const n = img.texelsLike(.{ .at = .{ .x = px[0], .y = px[1] }, .radius = 4, .scale = 1, .color = selection_color, .tolerance = 16 });
            log.debug("courier: editor session: {d} texels of the selection colour at the sprite's corner {d:.0}, {d:.0}\n", .{ n, px[0], px[1] });
            if (n < min_corner_texels) sc.fail("editor_selected.png has {d} texels of the selection colour at the sprite's corner {d:.0}, {d:.0}, want at least {d}", .{ n, px[0], px[1], min_corner_texels });
        }
        const cross = img.texelsLike(.{ .at = .{ .x = o.at[0], .y = o.at[1] }, .radius = 10, .scale = 1, .color = marker_color, .tolerance = 24 });
        if (cross != 0) sc.fail("editor_selected.png has {d} texels of the marker colour at the transform of the selected sprite, want none", .{cross});
    }

    fn moveRect(sc: *const Script, s: *e.editor.Session) ?[4]f32 {
        const from = sc.moved_from orelse return null;
        const to = sc.boundsOf(s) orelse return null;
        const lo = s.sceneViewPoint(.{ .x = @min(from.pos.x, to.pos.x), .y = @min(from.pos.y, to.pos.y) }) orelse return null;
        const hi = s.sceneViewPoint(.{ .x = @max(from.pos.x + from.size.x, to.pos.x + to.size.x), .y = @max(from.pos.y + from.size.y, to.pos.y + to.size.y) }) orelse return null;
        return .{ lo[0] - glow_reach_pixels, lo[1] - glow_reach_pixels, hi[0] - lo[0] + 2 * glow_reach_pixels, hi[1] - lo[1] + 2 * glow_reach_pixels };
    }

    fn growFloor(sc: *Script, s: *e.editor.Session) void {
        const id = sc.floor.?;
        const d = s.doc();
        if (sc.timing) |t| {
            if (d.entity(t) != null) sc.fail("the deleted entity {d} is still in the scene", .{t});
        }
        var tiles = d.getField(m.Rect, id, "Solid", "tiles") catch |err| return sc.fail("the floor {d} has no Solid.tiles: {s}", .{ id, @errorName(err) });
        tiles.size.y += 1;
        d.setField(id, "Solid", "tiles", tiles) catch |err| return sc.fail("cannot set the tiles of the floor {d}: {s}", .{ id, @errorName(err) });
        const now = d.getField(m.Rect, id, "Solid", "tiles") catch |err| return sc.fail("the floor {d} lost its Solid.tiles: {s}", .{ id, @errorName(err) });
        if (now.size.y != tiles.size.y) sc.fail("the floor {d} is {d} tiles high after the edit, want {d}", .{ id, now.size.y, tiles.size.y });
    }

    fn selectSpawned(sc: *Script, s: *e.editor.Session) void {
        const h = &s.ed.hierarchy;
        log.debug("courier: editor session: the Runtime section lists {d} entities and draws {d} rows\n", .{ h.runtime_total, h.runtime_drawn });
        if (h.runtime_total == 0 or h.runtime_rows_len == 0) return sc.fail("the Hierarchy lists {d} entities under Runtime during Play and draws {d} rows, want the ones the game spawns in code", .{ h.runtime_total, h.runtime_drawn });
        s.doc().selectRuntime(h.runtime_rows[0].e);
    }

    fn read(sc: *Script, name: []const u8) ?e.gfx.Rgba {
        var pb: [600]u8 = undefined;
        const path = std.mem.printSentinel(&pb, "{s}/{s}.png", .{ sc.dir, name }, 0) catch {
            sc.fail("the path of {s}.png is too long", .{name});
            return null;
        };
        return e.gfx.readImageFile(path) orelse {
            sc.fail("the picture {s} was not written", .{path});
            return null;
        };
    }

    fn compare(sc: *Script, o: struct { a: []const u8, b: []const u8, view: ?[4]f32, what: []const u8, same: bool, only: ?[4]f32 = null, share: f32 = 0 }) void {
        const rect = o.view orelse return sc.fail("the {s} view was not visible for {s}.png", .{ o.what, o.a });
        const a = sc.read(o.a) orelse return;
        defer a.deinit();
        const b = sc.read(o.b) orelse return;
        defer b.deinit();
        const n = a.differingIn(b, rect) orelse return sc.fail("{s}.png and {s}.png differ in size", .{ o.a, o.b });
        log.debug("courier: editor session: {d} pixels of the {s} view differ between {s}.png and {s}.png\n", .{ n, o.what, o.a, o.b });
        if (o.only) |r| {
            const x0 = @max(rect[0], r[0]);
            const y0 = @max(rect[1], r[1]);
            const x1 = @min(rect[0] + rect[2], r[0] + r[2]);
            const y1 = @min(rect[1] + rect[3], r[1] + r[3]);
            const inside = a.differingIn(b, .{ x0, y0, @max(x1 - x0, 0), @max(y1 - y0, 0) }) orelse 0;
            log.debug("courier: editor session: {d} of them lie in the {d:.0} x {d:.0} pixels at {d:.0}, {d:.0} around the edit\n", .{ inside, @max(x1 - x0, 0), @max(y1 - y0, 0), x0, y0 });
            if (inside != n) sc.fail("{d} pixels of the {s} view differ between {s}.png and {s}.png away from the edit, want none", .{ n - inside, o.what, o.a, o.b });
        }
        if (o.same and n != 0) sc.fail("the {s} view differs in {d} pixels between {s}.png and {s}.png, want none", .{ o.what, n, o.a, o.b });
        const want: usize = @max(min_changed_pixels, @as(usize, @intFromFloat(rect[2] * rect[3] * o.share)));
        if (!o.same and n < want) sc.fail("the {s} view differs in only {d} pixels between {s}.png and {s}.png, want at least {d}", .{ o.what, n, o.a, o.b, want });
    }

    fn finish(sc: *Script, s: *e.editor.Session) u8 {
        if (s.doc().tabs.items.len != 3) sc.fail("{d} tabs are open at the end, want the scene, the prefab and the sub-scene", .{s.doc().tabs.items.len});
        for (shot_names) |name| {
            const img = sc.read(name) orelse continue;
            img.deinit();
        }
        if (sc.ok) sc.checkOutline();
        if (sc.ok) {
            sc.compare(.{ .a = "editor_selected", .b = "editor_moved", .view = sc.selected_view, .what = "Scene", .same = false, .only = sc.moved_rect orelse [4]f32{ 0, 0, 0, 0 } });
            sc.compare(.{ .a = "editor_subscene_alone", .b = "editor_subscene_context", .view = sc.subscene_view, .what = "Scene", .same = false, .share = context_share });
            sc.compare(.{ .a = "editor_game_context_on", .b = "editor_game_context_off", .view = sc.game_view, .what = "Game", .same = true });
        }
        if (sc.ok) log.debug("courier: editor session ok\n", .{});
        return if (sc.ok) 0 else 1;
    }
};

/// The Render Graph panel floats over the first frames; the editor shots start after it.
const script_start: u32 = 130;

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const sc: *Script = @ptrCast(@alignCast(ctx.?));
    if (frame < script_start) return graphStep(s, frame, sc);
    switch (frame - script_start) {
        0 => {
            s.hideGraphPanel();
            sc.resolve(s);
        },
        45 => sc.shot(s, "editor_default"),
        60 => s.selectAndFrame(sc.select.?),
        100 => s.freezePreview(.{ .frozen = true }),
        110 => {
            sc.shot(s, "editor_selected");
            sc.selected_view = s.sceneViewRect();
            sc.selected_outline_px = sc.outlineOf(s);
        },
        115 => sc.move(s),
        150 => {
            sc.shot(s, "editor_moved");
            sc.moved_rect = sc.moveRect(s);
        },
        152 => s.freezePreview(.{ .frozen = false }),
        // Rebuild timings (they are logged: "scene rebuilt in N ms").
        155 => sc.timing = s.doc().createEntity(.{ .name = "timing" }) catch |err| blk: {
            sc.fail("cannot create an entity: {s}", .{@errorName(err)});
            break :blk null;
        },
        160 => if (sc.timing) |id| s.doc().deleteEntities(&.{id}) catch |err| sc.fail("cannot delete entity {d}: {s}", .{ id, @errorName(err) }),
        165 => sc.growFloor(s),
        // A floor with its style: the Inspector shows the style's textures and colours.
        170 => s.selectAndFrame(sc.floor.?),
        175 => s.scrollInspectorTo("Terrain"),
        210 => sc.shot(s, "editor_floor"),
        // A prefab in its own tab.
        215 => s.openTab(sc.prefab),
        260 => sc.shot(s, "editor_prefab_tab"),
        265 => s.switchTab(0),
        // The capsule's two points have IDs of their own: the Inspector shows both.
        270 => {
            s.selectAndFrame(sc.capsule.?);
            s.scrollInspectorTo("Collider2D");
        },
        300 => sc.shot(s, "editor_capsule"),
        // The right-click menu of the hero's row, with Open scene open.
        305 => s.openRowMenu(.{ .sid = sc.capsule.?, .submenu = true }),
        325 => sc.shot(s, "editor_menu"),
        330 => s.closeRowMenu(),
        // A sub-scene in a tab: exactly its file, then with its context.
        340 => {
            s.setContext(.{ .on = false });
            s.openTab(sc.sub_scene);
        },
        350 => if (sc.sub_focus != 0) s.centerOn(sc.sub_focus, 0.2) else s.setCamera(.{ .center = sc.sub_view.center, .zoom = sc.sub_view.zoom }),
        375 => s.freezePreview(.{ .frozen = true }),
        385 => {
            sc.shot(s, "editor_subscene_alone");
            sc.subscene_view = s.sceneViewRect();
        },
        390 => s.setContext(.{ .on = true }),
        435 => sc.shot(s, "editor_subscene_context"),
        // The Game view with the context on and off: the two pictures are the same.
        440 => s.focusWindow("Game"),
        465 => {
            sc.shot(s, "editor_game_context_on");
            sc.game_view = s.gameViewRect();
        },
        470 => s.setContext(.{ .on = false }),
        495 => sc.shot(s, "editor_game_context_off"),
        500 => {
            s.setContext(.{ .on = true });
            s.freezePreview(.{ .frozen = false });
            s.focusWindow("Scene");
        },
        505 => s.switchTab(0),
        510 => s.report("play", s.doc().play()),
        540 => sc.selectSpawned(s),
        560 => {
            if (s.doc().runtimeSelected() == null) sc.fail("no entity of the Runtime section is selected during Play", .{});
            if (s.ed.inspector.marks.rect("runtime") == null) sc.fail("the Inspector does not show the selected entity of the Runtime section", .{});
            sc.shot(s, "editor_runtime");
            const file = s.ed.project_settings.value.collisionMatrix(Layer) catch return sc.fail("project.zon names a collision layer Courier lacks", .{});
            const physics = s.doc().world().resource(e.physics2d.Physics2D) orelse return sc.fail("the world of Play has no 2D physics", .{});
            if (!std.mem.eql(u64, &file.rows, &physics.masks)) sc.fail("the physics of Play does not have the collision layers of project.zon", .{});
        },
        565 => s.doc().stop(),
        585 => {
            if (s.ed.hierarchy.runtime_total != 0) sc.fail("the Hierarchy still lists {d} entities under Runtime after Stop", .{s.ed.hierarchy.runtime_total});
            s.showProjectSettings(.{ .on = true });
        },
        588 => s.focusWindow("Project Settings"),
        595 => for (std.enums.values(Layer)) |a| {
            for (std.enums.values(Layer)) |b| {
                var kb: [64]u8 = undefined;
                const box = std.mem.print(&kb, "collide:{s}:{s}", .{ @tagName(a), @tagName(b) }) catch continue;
                if (s.projectSettingsRect(box) == null) sc.fail("Project Settings has no box for the layers {s} and {s}", .{ @tagName(a), @tagName(b) });
            }
        },
        600 => s.quit(sc.finish(s)),
        else => {},
    }
}

/// Two pictures of the Render Graph panel: the light mask target, and a material being edited.
fn graphStep(s: *e.editor.Session, frame: u32, sc: *Script) void {
    switch (frame) {
        20 => s.selectGraphTarget("lit"),
        80 => sc.shot(s, "graph_light_mask"),
        100 => {
            s.selectGraphPass("post");
            s.setMaterialParam(.{ .material = "materials/post.material", .field = "vignette", .vals = &.{0.85} });
            s.setMaterialParam(.{ .material = "materials/post.material", .field = "grain", .vals = &.{0.12} });
            s.setMaterialParam(.{ .material = "materials/post.material", .field = "darkness", .vals = &.{0.55} });
            s.selectGraphTarget("post");
        },
        125 => sc.shot(s, "graph_material"),
        else => {},
    }
}
