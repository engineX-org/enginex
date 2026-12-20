//! Editor tests of the 3D Scene view. A small 3D game (cubes, a rotated and scaled parent, a light, a
//! trigger box) is opened in the document, and the real Scene view is drawn in a headless Dear ImGui
//! context that is fed mouse and key events frame by frame: the tests click, drag the gizmo, fly the
//! camera and check what the document and the world hold afterwards. Names start with "editor:".
const std = @import("std");
const stm = @import("sokol").time;
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const fileio = @import("../fileio.zig");
const m3 = @import("../math3d.zig");
const tr = @import("../transform.zig");
const gfx = @import("../gfx.zig");
const p3 = @import("../physics3d/physics3d.zig");
const r3d_comps = @import("../r3d/components.zig");
const r3d_render = @import("../r3d/render.zig");
const r3d_assets = @import("../r3d/assets.zig");
const host_mod = @import("host.zig");
const doc_mod = @import("doc.zig");
const state = @import("state.zig");
const ig = @import("ig.zig");
const c = ig.c;
const viewport = @import("viewport.zig");
const view3d = @import("view3d.zig");
const scene3 = @import("scene3.zig");
const cam3 = @import("cam3.zig");
const gizmo = @import("gizmo.zig");
const panels = @import("panels.zig");
const context_mod = @import("context.zig");
const tabs = @import("tabs.zig");
const inspector = @import("inspector.zig");

const alloc = std.testing.allocator;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const ImVec2 = ig.ImVec2;

const Layer = enum { world, trigger };
const Collider = p3.Layers(Layer).Collider3D;

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(r3d_comps.scene_components ++ .{ tr.ChildOf, Collider });
        reg_ready = true;
    }
    return &reg_storage;
}

/// Ids: 1 and 6 are cubes that overlap along the view (6 is behind 1), 2 is a parent turned a quarter
/// about y and scaled by two with the cube 3 below it, 4 a point light, 5 a trigger box, 7 the ground.
const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box a", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 0 } },
    \\            .MeshRenderer = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 2, .name = "pivot", .components = .{
    \\            .Transform3D = .{ .pos = .{ 6, 0, 2 }, .rot = .{ 0, 0.70710677, 0, 0.70710677 }, .scale = .{ 2, 2, 2 } },
    \\        } },
    \\        .{ .id = 3, .name = "box b", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 0 } },
    \\            .ChildOf = .{ .parent = 2 },
    \\            .MeshRenderer = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 4, .name = "lamp", .components = .{
    \\            .Transform3D = .{ .pos = .{ -5, 3, 0 } },
    \\            .PointLight = .{ .range = 5 },
    \\        } },
    \\        .{ .id = 5, .name = "zone", .components = .{
    \\            .Transform3D = .{ .pos = .{ -5, 1, -4 } },
    \\            .Collider3D = .{ .shape = .{ .box = .{ 1, 1, 1 } }, .layer = .trigger, .is_trigger = true },
    \\        } },
    \\        .{ .id = 6, .name = "box c", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, -0.4 } },
    \\            .MeshRenderer = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 7, .name = "ground", .components = .{
    \\            .Transform3D = .{ .scale = .{ 20, 1, 20 } },
    \\            .MeshRenderer = .{ .mesh = "builtin:ground" },
    \\        } },
    \\    },
    \\}
    \\
;

/// Two scenes that instance prefabs/cube.scene, each somewhere else and turned; a floor, a box and a
/// sun around it.
fn ctxScene(comptime at: []const u8, comptime rot: []const u8, comptime box: []const u8) [:0]const u8 {
    return ".{\n    .version = 1,\n    .entities = .{\n" ++
        "        .{ .id = 1, .name = \"floor\", .components = .{ .Transform3D = .{ .scale = .{ 20, 1, 20 } }, .MeshRenderer = .{ .mesh = \"builtin:ground\" } } },\n" ++
        "        .{ .id = 2, .name = \"box\", .components = .{ .Transform3D = .{ .pos = " ++ box ++ " }, .MeshRenderer = .{ .mesh = \"builtin:cube\" } } },\n" ++
        "        .{ .id = 3, .name = \"sun\", .components = .{ .Transform3D = .{ .rot = .{ -0.3046, -0.38145, -0.13475, 0.8623 } }, .DirectionalLight = .{} } },\n" ++
        "        .{ .id = 4, .name = \"inst\", .prefab = \"prefabs/cube.scene\", .components = .{ .Transform3D = .{ .pos = " ++ at ++ ", .rot = " ++ rot ++ " } } },\n" ++
        "    },\n}\n";
}

const ctx_scene_a = ctxScene(".{ 6, 0, 2 }", ".{ 0, 0.70710677, 0, 0.70710677 }", ".{ 0, 0.5, 0 }");
const ctx_scene_b = ctxScene(".{ -3, 1, 0 }", ".{ 0, 0, 0, 1 }", ".{ 1, 0.5, 1 }");

const prefab_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/cube.scene", .bytes =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{},
    \\    .MeshRenderer = .{ .mesh = "builtin:cube" },
    \\} }
    },
    .{ .path = "scenes/t3.scene", .bytes = ctx_scene_a },
    .{ .path = "scenes/other.scene", .bytes = ctx_scene_b },
    .{ .path = "prefabs/lamp.scene", .bytes =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{},
    \\    .PointLight = .{ .range = 5 },
    \\} }
    },
};

const Game3 = struct {
    /// On the heap, and a new one on every reload, as a game that rebuilds its state does: a pointer to
    /// the old world is a pointer to freed memory.
    world: *ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    source: scene.EmbeddedSource = .{ .files = &prefab_files },

    fn create(g: *Game3, text: []const u8) !void {
        const w = try alloc.create(ecs.World);
        errdefer alloc.destroy(w);
        w.* = try ecs.World.init(alloc, .{ .threads = 0 });
        g.world = w;
        tr.install3D(g.world);
        r3d_render.install(g.world);
        const z = try scene.loader_dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(g.world, &g.prefabs, "scenes/t3.scene", z, .{ .diag = &diag }) catch |err| {
            std.debug.print("{s}\n", .{diag.message()});
            return err;
        };
        // Models are resolved and world transforms computed by a tick, as the game's frames do.
        g.world.update(0);
    }

    fn destroy(g: *Game3) void {
        g.loaded.deinit();
        g.world.deinit();
        alloc.destroy(g.world);
    }

    pub fn editorWorld(g: *Game3) *ecs.World {
        return g.world;
    }
    pub fn editorScene(g: *Game3) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game3, bytes: []const u8) void {
        // The new world is made before the old one is freed, so it never lands at the old address.
        const old_world = g.world;
        var old_loaded = g.loaded;
        g.create(bytes) catch @panic("the editor handed over a scene that does not load");
        old_loaded.deinit();
        old_world.deinit();
        alloc.destroy(old_world);
    }
};

const source_dir = ".zig-cache/editor_test3d";

/// The document of the 3D game and the headless Dear ImGui context the Scene view is drawn in.
const Harness = struct {
    game: *Game3,
    ed: *state.Editor,
    ctx: *c.ImGuiContext,
    was_headless: bool,
    /// Draw the Hierarchy too, as the editor's frame does.
    hierarchy: bool = false,
    /// Draw the Inspector too.
    inspector: bool = false,

    fn init(text: []const u8) !*Harness {
        if (!clock_ready) {
            stm.setup();
            clock_ready = true;
        }
        const h = try alloc.create(Harness);
        errdefer alloc.destroy(h);
        ig.dpi_override = 1;
        h.was_headless = gfx.headless;
        gfx.headless = true;
        h.game = try alloc.create(Game3);
        h.game.source = .{ .files = &prefab_files };
        h.game.prefabs = scene.Prefabs.init(alloc, registry(), h.game.source.source());
        try h.game.create(text);
        h.ed = try alloc.create(state.Editor);
        h.ed.* = .{
            .gpa = alloc,
            .doc = undefined,
            .opts = .{ .host = host_mod.Host.from(Game3, h.game), .scene_path = "scenes/t3.scene", .source_dir = source_dir, .new_entity_components = &.{"Transform3D"} },
            .grid = 1,
        };
        h.ed.doc = doc_mod.Doc.init(alloc, h.ed.opts.host, .{ .scene_path = "scenes/t3.scene", .source_dir = source_dir, .new_entity_components = &.{"Transform3D"} });
        h.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1000, 700);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigWindowsMoveFromTitleBarOnly = true;
        h.settle();
        return h;
    }

    fn deinit(h: *Harness) void {
        c.igDestroyContext(h.ctx);
        h.ed.doc.deinit();
        h.ed.hits3.deinit(alloc);
        h.ed.items.deinit(alloc);
        h.ed.tab_cams.deinit(alloc);
        h.ed.tab_cams3.deinit(alloc);
        h.game.destroy();
        h.game.prefabs.deinit();
        alloc.destroy(h.game);
        alloc.destroy(h.ed);
        r3d_assets.unloadAll();
        ig.dpi_override = null;
        gfx.headless = h.was_headless;
        alloc.destroy(h);
    }

    /// One frame of the editor as `hookFrame` runs it, with the Scene view as the only panel.
    fn frame(h: *Harness) void {
        const ed = h.ed;
        c.igNewFrame();
        view3d.beginFrame();
        const w = ed.doc.world();
        if (ed.doc.mode == .edit) {
            tr.ensureGlobals3D(w);
            tr.propagate3D(w);
        }
        ed.cam3_move.step(&ed.cam3, 1.0 / 60.0);
        if (!c.igIsAnyItemActive() and ed.drag == null and !ed.gz.active) ed.report("edit", ed.doc.closeEdit());
        tabs.applyRequests(ed);
        context_mod.attach3D(ed.doc.context);
        ed.doc.list(&ed.items) catch {};
        ed.is3d = scene3.is3d(ed);
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1000, 700), 0);
        viewport.sceneView(ed);
        if (h.hierarchy) {
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(300, 400), 0);
            panels.hierarchy(ed);
        }
        if (h.inspector) {
            c.igSetNextWindowPos(ig.v2(600, 0), 0);
            c.igSetNextWindowSize(ig.v2(400, 700), 0);
            inspector.draw(ed);
        }
        c.igEndFrame();
    }

    fn settle(h: *Harness) void {
        for (0..3) |_| h.frame();
    }

    fn sid(h: *Harness, name: []const u8) u32 {
        var q = h.game.world.query(.{ scene.Name, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(scene.Name), ch.slice(scene.SceneId)) |n, s| if (std.mem.eql(u8, n.str, name)) return s.id;
        }
        return 0;
    }

    fn local(h: *Harness, sid_: u32) tr.Transform3D {
        return h.ed.doc.getTransform3D(sid_) catch unreachable;
    }

    fn world(h: *Harness, sid_: u32) tr.GlobalTransform3D {
        return tr.computeWorld3(h.game.world, h.ed.doc.entity(sid_).?).?;
    }

    // ---- input: events are queued, then a frame or two runs them

    fn mouseTo(h: *Harness, p: ImVec2) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), p.x, p.y);
        h.frame();
        h.frame();
    }

    fn button(h: *Harness, b: c_int, down: bool) void {
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), b, down);
        h.frame();
        h.frame();
    }

    fn key(h: *Harness, k: c.ImGuiKey, down: bool) void {
        c.ImGuiIO_AddKeyEvent(ig.io(), k, down);
        h.frame();
    }

    fn click(h: *Harness, p: ImVec2) void {
        h.mouseTo(p);
        h.button(0, true);
        h.button(0, false);
    }

    /// Moves the pointer along a straight line, a frame per step.
    fn dragTo(h: *Harness, from: ImVec2, to: ImVec2, steps: usize) void {
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            c.ImGuiIO_AddMousePosEvent(ig.io(), from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t);
            h.frame();
            h.frame();
        }
    }

    /// Where world point `p` is in the window now.
    fn screen(h: *Harness, p: Vec3) ImVec2 {
        return view3d.screenPos(h.ed, p).?;
    }

    /// Puts the camera where the tests expect it: in front of the cubes, close enough that a cube is
    /// large on the screen.
    fn placeCamera(h: *Harness) void {
        h.ed.cam3 = .{ .eye = Vec3.v(1.47, 1.83, 4.04), .yaw = 0.35, .pitch = -0.3, .dist = 4.5 };
        h.settle();
    }

    /// The whole scene in view, every object small.
    fn wideCamera(h: *Harness) void {
        h.ed.cam3 = .{ .eye = Vec3.v(2, 5.3, 13.1), .yaw = 0, .pitch = -0.35, .dist = 14 };
        h.settle();
    }

    /// A click point on the screen that is on box a and away from the gizmo's axes: a lower corner.
    fn cubeSpot(h: *Harness) ImVec2 {
        return h.screen(Vec3.v(0.3, 0.9, 0.5));
    }

    /// Finds how far along the screen direction `dir` from `origin` the pointer is over the gizmo's
    /// handle, by moving it out in small steps.
    fn handleAt(h: *Harness, origin: ImVec2, dir: ImVec2) ?ImVec2 {
        var off: f32 = 18;
        while (off < 80) : (off += 3) {
            const p = ImVec2{ .x = origin.x + dir.x * off, .y = origin.y + dir.y * off };
            h.mouseTo(p);
            if (gizmo.isOver()) return p;
        }
        return null;
    }
};

var clock_ready = false;

fn expectNear(want: f32, got: f32, eps: f32) !void {
    if (@abs(want - got) > eps) {
        std.debug.print("expected {d:.5}, got {d:.5}\n", .{ want, got });
        return error.TestExpectedApprox;
    }
}

fn expectVec(want: Vec3, got: Vec3, eps: f32) !void {
    try expectNear(want.x, got.x, eps);
    try expectNear(want.y, got.y, eps);
    try expectNear(want.z, got.z, eps);
}

fn norm2(a: ImVec2, b: ImVec2) ImVec2 {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const l = @sqrt(dx * dx + dy * dy);
    return .{ .x = dx / l, .y = dy / l };
}

// ---------------------------------------------------------------------------- tests

test "editor: a 3D scene opens in the 3D Scene view, framed whole, and the view is not saved" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    try std.testing.expect(h.ed.is3d);
    try std.testing.expect(h.ed.cam3_placed);
    // Everything that has a position is inside the panel on the first view.
    for (h.ed.items.items) |it| {
        const g = h.world(it.sid);
        const p = view3d.screenPos(h.ed, g.pos) orelse return error.BehindTheCamera;
        try std.testing.expect(p.x > h.ed.scene.pos.x and p.x < h.ed.scene.pos.x + h.ed.scene.size.x);
        try std.testing.expect(p.y > h.ed.scene.pos.y and p.y < h.ed.scene.pos.y + h.ed.scene.size.y);
    }
    // The Scene view draws from the editor camera; the camera is no part of the document.
    const req = gfx.viewRequest(1);
    try std.testing.expect(req.view3d != null);
    try expectVec(h.ed.cam3.eye, req.view3d.?.pos, 1e-6);
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    h.ed.cam3.eye = h.ed.cam3.eye.add(Vec3.v(1, 2, 3));
    h.settle();
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: a click picks the model under the cursor, a light, and a collider without a mesh" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.wideCamera();
    h.click(h.screen(Vec3.v(0, 0.5, 0.5)));
    try std.testing.expectEqual(@as(?u32, h.sid("box a")), h.ed.doc.selected);
    h.click(h.screen(Vec3.v(6, 1, 2)));
    try std.testing.expectEqual(@as(?u32, h.sid("box b")), h.ed.doc.selected);
    // The light has no extent: its icon is picked.
    h.click(h.screen(Vec3.v(-5, 3, 0)));
    try std.testing.expectEqual(@as(?u32, h.sid("lamp")), h.ed.doc.selected);
    // The trigger box has a shape and no model.
    h.click(h.screen(Vec3.v(-5, 1, -4)));
    try std.testing.expectEqual(@as(?u32, h.sid("zone")), h.ed.doc.selected);
    // Empty sky selects nothing.
    h.click(.{ .x = h.ed.scene.pos.x + 30, .y = h.ed.scene.pos.y + 30 });
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.selected);
}

test "editor: clicking the same spot again cycles through what lies behind it" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const spot = h.cubeSpot();
    const a = h.sid("box a");
    const cc = h.sid("box c");
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, a), h.ed.doc.selected);
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, cc), h.ed.doc.selected);
    // Past the cube behind come the ground, then the first again.
    var seen_a = false;
    for (0..4) |_| {
        h.click(spot);
        if (h.ed.doc.selected.? == a) seen_a = true;
    }
    try std.testing.expect(seen_a);
    // The Hierarchy follows the selection.
    try std.testing.expectEqual(h.ed.doc.selected, h.ed.scroll_hierarchy_to);
}

/// Drags the translate handle of the selection `px` pixels along the screen direction of world `axis`.
fn dragAxis(h: *Harness, sid: u32, axis: Vec3, px: f32) !void {
    const origin_w = h.world(sid).pos;
    const o = h.screen(origin_w);
    const dir = norm2(o, h.screen(origin_w.add(axis)));
    const grab = h.handleAt(o, dir) orelse return error.NoGizmoHandle;
    h.button(0, true);
    try std.testing.expect(gizmo.isUsing());
    h.dragTo(grab, .{ .x = grab.x + dir.x * px, .y = grab.y + dir.y * px }, 8);
    h.button(0, false);
    try std.testing.expect(!gizmo.isUsing());
}

test "editor: dragging the translate gizmo moves the local transform and is one undo step" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    try std.testing.expectEqual(@as(?u32, a), h.ed.doc.selected);
    const before = h.local(a);
    const steps_before = h.ed.doc.undo_stack.items.len;
    try dragAxis(h, a, Vec3.right, 70);
    const after = h.local(a);
    // Along the world x axis only, by a visible amount; rotation and scale untouched.
    try std.testing.expect(after.pos.x - before.pos.x > 0.3);
    try expectNear(before.pos.y, after.pos.y, 1e-4);
    try expectNear(before.pos.z, after.pos.z, 1e-4);
    try expectVec(before.scale, after.scale, 0);
    try std.testing.expect(before.rot.approx(after.rot, 0));
    // The whole drag is one step, and one undo gives the position back.
    try std.testing.expectEqual(steps_before + 1, h.ed.doc.undo_stack.items.len);
    try std.testing.expect(h.ed.doc.dirty);
    try h.ed.doc.undo();
    try expectVec(before.pos, h.local(a).pos, 0);
    try h.ed.doc.redo();
    try expectVec(after.pos, h.local(a).pos, 0);
}

test "editor: the gizmo edits the local transform of a child under a rotated and scaled parent" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.wideCamera();
    const b = h.sid("box b");
    const parent = h.world(h.sid("pivot"));
    h.click(h.screen(Vec3.v(6, 1, 2)));
    try std.testing.expectEqual(@as(?u32, b), h.ed.doc.selected);
    const local_before = h.local(b);
    const world_before = h.world(b);
    try dragAxis(h, b, Vec3.right, 60);
    const local_after = h.local(b);
    const world_after = h.world(b);
    const dw = world_after.pos.sub(world_before.pos);
    // In the global space the world position moved along x only.
    try std.testing.expect(dw.x > 0.2);
    try expectNear(0, dw.y, 1e-3);
    try expectNear(0, dw.z, 1e-3);
    // The parent turns the world x axis into the local z axis and doubles every length: the local
    // change is the world change taken through the inverse of the parent, whatever the gizmo did.
    const dl = local_after.pos.sub(local_before.pos);
    const want = parent.rot.conjugate().rotate(dw);
    try expectVec(.{ .x = want.x / parent.scale.x, .y = want.y / parent.scale.y, .z = want.z / parent.scale.z }, dl, 1e-4);
    try expectNear(0, dl.x, 1e-3);
    try expectNear(0, dl.y, 1e-3);
    try std.testing.expect(@abs(dl.z) > 0.1);
    // Rotation and scale were left alone.
    try expectVec(local_before.scale, local_after.scale, 0);
    try std.testing.expect(local_before.rot.approx(local_after.rot, 0));
}

test "editor: the gizmo rotates and scales, with snapping on Ctrl" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    // Rotate: the ring drag turns the box about one axis; with Ctrl the angle is a multiple of 15 degrees.
    h.ed.gizmo_op = .rotate;
    h.settle();
    const o = h.screen(h.world(a).pos);
    var grab: ?ImVec2 = null;
    var ang: f32 = 0;
    // The rings are circles around the origin: find a point on one.
    search: while (ang < std.math.tau) : (ang += 0.3) {
        var r: f32 = 40;
        while (r < 70) : (r += 3) {
            const p = ImVec2{ .x = o.x + @cos(ang) * r, .y = o.y + @sin(ang) * r };
            h.mouseTo(p);
            if (gizmo.isOver()) {
                grab = p;
                break :search;
            }
        }
    }
    const g = grab orelse return error.NoGizmoHandle;
    h.key(c.ImGuiMod_Super, true);
    h.button(0, true);
    // A quarter turn of the pointer around the origin.
    const rad = @sqrt((g.x - o.x) * (g.x - o.x) + (g.y - o.y) * (g.y - o.y));
    const a0 = std.math.atan2(g.y - o.y, g.x - o.x);
    var i: usize = 1;
    while (i <= 6) : (i += 1) {
        const t = a0 + 0.25 * @as(f32, @floatFromInt(i));
        c.ImGuiIO_AddMousePosEvent(ig.io(), o.x + @cos(t) * rad, o.y + @sin(t) * rad);
        h.frame();
        h.frame();
    }
    h.button(0, false);
    h.key(c.ImGuiMod_Super, false);
    const rot = h.local(a).rot;
    // The angle of the turn: 2 acos(w), in degrees, a multiple of the snap step.
    const deg = std.math.radiansToDegrees(2 * std.math.acos(std.math.clamp(@abs(rot.w), 0, 1)));
    try std.testing.expect(deg > 1);
    try expectNear(0, @mod(deg + view3d.snap_rotate_deg / 2, view3d.snap_rotate_deg) - view3d.snap_rotate_deg / 2, 0.05);
    // Position and scale did not change.
    try expectVec(Vec3.v(0, 0, 0), h.local(a).pos, 1e-5);
    try expectVec(Vec3.one, h.local(a).scale, 1e-5);
}

test "editor: a gizmo drag is refused while the game runs or the document is read only" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    h.ed.doc.mode = .paused;
    h.settle();
    const before = h.local(a);
    const steps = h.ed.doc.undo_stack.items.len;
    const o = h.screen(h.world(a).pos);
    const dir = norm2(o, h.screen(h.world(a).pos.add(Vec3.right)));
    var off: f32 = 20;
    while (off < 70) : (off += 5) {
        h.mouseTo(.{ .x = o.x + dir.x * off, .y = o.y + dir.y * off });
        h.button(0, true);
        h.dragTo(.{ .x = o.x + dir.x * off, .y = o.y + dir.y * off }, .{ .x = o.x + dir.x * (off + 40), .y = o.y + dir.y * (off + 40) }, 4);
        h.button(0, false);
    }
    try expectVec(before.pos, h.local(a).pos, 0);
    try std.testing.expectEqual(steps, h.ed.doc.undo_stack.items.len);
    try std.testing.expect(!h.ed.gz.active);
}

test "editor: a moved object is saved and comes back from the file" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    try dragAxis(h, a, Vec3.right, 70);
    const moved = h.local(a).pos;
    try h.ed.doc.save();
    // The file the editor wrote holds the change: a game built from it has the box there.
    var pb: [256]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pb, "{s}/scenes/t3.scene", .{source_dir}, 0);
    const bytes = fileio.readFile(path) orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(bytes);
    var other = try alloc.create(Game3);
    defer alloc.destroy(other);
    other.source = .{ .files = &prefab_files };
    other.prefabs = scene.Prefabs.init(alloc, registry(), other.source.source());
    try other.create(bytes);
    defer other.prefabs.deinit();
    defer other.destroy();
    var found = false;
    var q = other.world.query(.{ scene.Name, tr.Transform3D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.Transform3D)) |n, t| {
            if (std.mem.eql(u8, n.str, "box a")) {
                found = true;
                try expectVec(moved, t.pos, 1e-5);
            }
        }
    }
    try std.testing.expect(found);
    // And the same text comes out when the document reloads its scene.
    try h.ed.doc.rebuild();
    try expectVec(moved, h.local(a).pos, 1e-5);
}

test "editor: right mouse flies the camera, Alt and left orbits, the wheel dollies, middle pans" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const empty = ImVec2{ .x = h.ed.scene.pos.x + 400, .y = h.ed.scene.pos.y + 200 };
    h.mouseTo(empty);
    // Fly: W moves along the view, the mouse turns it.
    const eye0 = h.ed.cam3.eye;
    const fwd0 = h.ed.cam3.forward();
    const yaw0 = h.ed.cam3.yaw;
    h.button(1, true);
    h.key(c.ImGuiKey_W, true);
    for (0..30) |_| h.frame();
    h.key(c.ImGuiKey_W, false);
    try std.testing.expect(h.ed.flying);
    const moved = h.ed.cam3.eye.sub(eye0);
    try std.testing.expect(moved.dot(fwd0) > 1.0);
    c.ImGuiIO_AddMousePosEvent(ig.io(), empty.x + 100, empty.y);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.cam3.yaw < yaw0 - 0.1);
    // The wheel while flying changes the speed, not the position.
    const speed0 = h.ed.cam3.speed;
    c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, 2);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.cam3.speed > speed0);
    h.button(1, false);
    try std.testing.expect(!h.ed.flying);

    // Alt and left drag orbit: the pivot stays.
    const pivot0 = h.ed.cam3.pivot();
    h.mouseTo(empty);
    h.key(c.ImGuiMod_Alt, true);
    h.button(0, true);
    h.dragTo(empty, .{ .x = empty.x + 80, .y = empty.y + 20 }, 6);
    h.button(0, false);
    h.key(c.ImGuiMod_Alt, false);
    try expectVec(pivot0, h.ed.cam3.pivot(), 1e-3);
    try std.testing.expect(h.ed.cam3.eye.sub(eye0).length() > 0.5);
    // Nothing was selected or moved by the camera drags.
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.selected);

    // The wheel dollies toward the cursor.
    const d0 = h.ed.cam3.dist;
    c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, 3);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.cam3.dist < d0);

    // A middle drag pans: the view direction stays and the eye slides.
    const f1 = h.ed.cam3.forward();
    const e1 = h.ed.cam3.eye;
    h.button(2, true);
    h.dragTo(empty, .{ .x = empty.x + 60, .y = empty.y }, 5);
    h.button(2, false);
    try expectVec(f1, h.ed.cam3.forward(), 1e-5);
    try std.testing.expect(h.ed.cam3.eye.sub(e1).length() > 0.05);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: focus frames the selection with a short eased move" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.placeCamera();
    const b = h.sid("box b");
    h.ed.doc.select(b);
    viewport.frameSelected(h.ed);
    try std.testing.expect(h.ed.cam3_move.active());
    const start = h.ed.cam3.eye;
    h.frame();
    try std.testing.expect(h.ed.cam3.eye.sub(start).length() > 0);
    for (0..20) |_| h.frame();
    try std.testing.expect(!h.ed.cam3_move.active());
    // The box is in the middle of the panel, whole.
    const c0 = h.screen(h.world(b).pos.add(Vec3.v(0, 1, 0)));
    const mid = ImVec2{ .x = h.ed.scene.pos.x + h.ed.scene.size.x / 2, .y = h.ed.scene.pos.y + h.ed.scene.size.y / 2 };
    try std.testing.expect(@abs(c0.x - mid.x) < 4 and @abs(c0.y - mid.y) < 4);
    // The distance is the same on every try: a second F changes nothing.
    const e = h.ed.cam3.eye;
    viewport.frameSelected(h.ed);
    for (0..20) |_| h.frame();
    try expectVec(e, h.ed.cam3.eye, 1e-4);
}

test "editor: a prefab dropped into the 3D view lands where the cursor ray meets the ground" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.wideCamera();
    // Over the ground, away from every object.
    const p = h.screen(Vec3.v(3, 0, 5));
    const proj = view3d.Proj.init(h.ed.cam3, h.ed.scene.pos, h.ed.scene.size);
    const at = view3d.dropPoint(h.ed, proj, p);
    try expectVec(Vec3.v(3, 0, 5), at, 5e-3);
    const sid = try h.ed.doc.instantiatePrefab3("prefabs/cube.scene", at);
    try expectVec(at, h.local(sid).pos, 1e-5);
    // Over the top of a cube the drop sits on its surface.
    const top = view3d.dropPoint(h.ed, proj, h.screen(Vec3.v(0, 1.0, 0.1)));
    try expectNear(1.0, top.y, 0.02);
}

test "editor: the Game view asks for the same image whatever the Scene view overlays show" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.wideCamera();
    h.ed.doc.select(h.sid("lamp"));
    for ([2]bool{ true, false }) |on| {
        h.ed.show_grid = on;
        h.ed.show_outlines = on;
        h.settle();
        // Slot 0 is the game view; the editor never gives it a camera of its own.
        c.igNewFrame();
        view3d.beginFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(600, 400), 0);
        viewport.gameView(h.ed);
        c.igEndFrame();
        const game = gfx.viewRequest(0);
        try std.testing.expect(game.view3d == null);
        try std.testing.expectEqual(@as(f32, 0), game.zoom_px);
        try std.testing.expect(gfx.viewRequest(1).view3d != null);
    }
}

test "editor: a 2D scene keeps the 2D Scene view" {
    if (!clock_ready) {
        stm.setup();
        clock_ready = true;
    }
    const reg2 = scene.Registry.init(.{ tr.Transform2D, tr.ChildOf });
    var stub: struct {
        world: ecs.World,
        prefabs: scene.Prefabs,
        loaded: scene.LoadResult,
        source: scene.EmbeddedSource = .{ .files = &.{} },
        pub fn editorWorld(s: *@This()) *ecs.World {
            return &s.world;
        }
        pub fn editorScene(s: *@This()) host_mod.SceneRefs {
            return .{ .prefabs = &s.prefabs, .loaded = &s.loaded };
        }
        pub fn editorReload(s: *@This(), bytes: []const u8) void {
            _ = s;
            _ = bytes;
        }
    } = undefined;
    stub.source = .{ .files = &.{} };
    stub.world = try ecs.World.init(alloc, .{ .threads = 0 });
    defer stub.world.deinit();
    stub.prefabs = scene.Prefabs.init(alloc, &reg2, stub.source.source());
    defer stub.prefabs.deinit();
    const text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 5, 5 } } } } } }\n";
    const z = try scene.loader_dupeZ(alloc, text);
    defer alloc.free(z);
    stub.loaded = try scene.loadBytes(&stub.world, &stub.prefabs, "scenes/t2.scene", z, .{});
    defer stub.loaded.deinit();
    var ed: state.Editor = .{ .gpa = alloc, .doc = undefined, .opts = .{ .host = host_mod.Host.from(@TypeOf(stub), &stub), .scene_path = "scenes/t2.scene", .new_entity_components = &.{"Transform2D"} }, .grid = 16 };
    ed.doc = doc_mod.Doc.init(alloc, ed.opts.host, .{ .scene_path = "scenes/t2.scene", .source_dir = source_dir });
    defer ed.doc.deinit();
    defer ed.items.deinit(alloc);
    try ed.doc.list(&ed.items);
    try std.testing.expect(!scene3.is3d(&ed));
}

const inst_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/lamp.scene" },
    \\        .{ .id = 2, .name = "a", .components = .{ .Transform3D = .{}, .MeshRenderer = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 3, .name = "b", .components = .{ .Transform3D = .{}, .MeshRenderer = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 4, .name = "c", .components = .{ .Transform3D = .{}, .MeshRenderer = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 5, .name = "d", .components = .{ .Transform3D = .{}, .MeshRenderer = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 6, .name = "e", .components = .{ .Transform3D = .{}, .MeshRenderer = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

test "editor: Open scene in a row menu opens the tab after the tree is drawn, with other tabs open" {
    var h = try Harness.init(inst_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.settle();
    const n = h.ed.items.items.len;
    try std.testing.expect(n >= 6);
    tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    tabs.request(h.ed, "prefabs/lamp.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 3), h.ed.doc.tabCount());
    tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 0), h.ed.doc.active_tab);
    try std.testing.expectEqual(n, h.ed.items.items.len);

    // The right-click menu of the instance row, Open scene open: the first entry is the lamp file.
    h.ed.script_menu = 1;
    h.ed.script_submenu = true;
    h.frame();
    h.frame();
    const mp = ig.io().*.MousePos;
    h.mouseTo(ig.v2(mp.x + 30, mp.y + 16));
    h.dragTo(ig.v2(mp.x + 30, mp.y + 16), ig.v2(mp.x + 330, mp.y + 16), 20);
    h.button(0, true);
    h.button(0, false);
    h.settle();

    try std.testing.expectEqualStrings("prefabs/lamp.scene", h.ed.doc.activePath());
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);
    try std.testing.expectEqual(@as(usize, 3), h.ed.doc.tabCount());
}

/// Builds the frames the Game view (slot 0) and the Scene view (slot 1) would draw, as `gfx` does.
fn buildViews(h: *Harness) struct { game_camera: usize, game_context: usize, scene_camera: usize, scene_context: usize } {
    r3d_render.beginFrame(h.game.world, .{}, 1);
    r3d_render.prepareView(0, null);
    const g = .{ r3d_render.cameraDraws(), r3d_render.contextDraws() };
    r3d_render.prepareView(1, h.ed.cam3.view3d());
    return .{ .game_camera = g[0], .game_context = g[1], .scene_camera = r3d_render.cameraDraws(), .scene_context = r3d_render.contextDraws() };
}

fn writeDisk(path: []const u8, bytes: []const u8) !void {
    var pb: [256]u8 = undefined;
    const full = try std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ source_dir, path }, 0);
    fileio.makeParentDirs(full);
    if (!fileio.writeFile(full, bytes)) return error.TestUnexpectedResult;
}

fn contextBox(h: *Harness) ?tr.GlobalTransform3D {
    const cx = h.ed.doc.context orelse return null;
    var q = cx.world.query(.{ scene.Name, tr.GlobalTransform3D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.GlobalTransform3D)) |n, g| if (std.mem.eql(u8, n.str, "box")) return g;
    }
    return null;
}

test "editor: a 3D file instanced by a scene shows that scene dimmed around it, in the Scene view only" {
    try writeDisk("scenes/t3.scene", ctx_scene_a);
    try writeDisk("scenes/other.scene", ctx_scene_b);
    var h = try Harness.init(ctx_scene_a);
    defer h.deinit();
    // The main scene has none; the prefab opens with the scene that instances it.
    try std.testing.expect(h.ed.doc.context == null);
    tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    try std.testing.expect(h.ed.is3d);
    const cx = h.ed.doc.context orelse return error.NoContext;
    try std.testing.expect(cx.is3d);
    try std.testing.expectEqualStrings("scenes/t3.scene", cx.path);

    // The tab is its file: one instance in the Hierarchy, none of the context's entities.
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    try std.testing.expect(std.mem.indexOf(u8, before, "floor") == null);

    // The instance the tab stands for is left out and the rest is placed so the file's root (the
    // origin) is where the instance was: it sat at (6, 0, 2) turned a quarter about y.
    var inst_roots: usize = 0;
    var pq = cx.world.query(.{scene.PrefabLink}).chunks();
    while (pq.next()) |ch| inst_roots += ch.entities().len;
    try std.testing.expectEqual(@as(usize, 0), inst_roots);
    const w_inst = (tr.Transform3D{ .pos = Vec3.v(6, 0, 2), .rot = .{ .x = 0, .y = 0.70710677, .z = 0, .w = 0.70710677 } }).matrix();
    const want = w_inst.inverseAffine().transformPoint(Vec3.v(0, 0.5, 0));
    try expectVec(want, contextBox(h).?.pos, 1e-4);

    // The Scene view's frame has the context's models, the Game view's has not.
    const on = buildViews(h);
    try std.testing.expect(on.scene_context > 0);
    try std.testing.expectEqual(@as(usize, 0), on.game_context);
    try std.testing.expect(on.scene_camera > 0);

    // The Game view's frame is the same with the switch on and off.
    h.ed.doc.setContextOn(false);
    h.settle();
    try std.testing.expect(h.ed.doc.context == null);
    const off = buildViews(h);
    try std.testing.expectEqual(@as(usize, 0), off.scene_context);
    try std.testing.expectEqual(on.game_camera, off.game_camera);
    try std.testing.expectEqual(on.scene_camera, off.scene_camera);
    try std.testing.expectEqual(@as(usize, 0), off.game_context);
    h.ed.doc.setContextOn(true);
    h.settle();
    try std.testing.expect(buildViews(h).scene_context > 0);

    // The document is untouched by it, and saving writes none of it.
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: a click on the context selects nothing, and the chooser switches the scene" {
    try writeDisk("scenes/t3.scene", ctx_scene_a);
    try writeDisk("scenes/other.scene", ctx_scene_b);
    var h = try Harness.init(ctx_scene_a);
    defer h.deinit();
    tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 2), h.ed.doc.contextCandidates(h.ed.doc.active_tab).len);
    h.ed.cam3 = .{ .eye = Vec3.v(0, 6, 9), .yaw = 0, .pitch = -0.5, .dist = 11 };
    h.settle();

    // The context's box is on screen under the pointer, and a click there picks nothing.
    const at = contextBox(h).?.pos;
    const spot = h.screen(at);
    try std.testing.expect(spot.x > h.ed.scene.pos.x and spot.x < h.ed.scene.pos.x + h.ed.scene.size.x);
    h.ed.doc.select(h.ed.items.items[0].sid);
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.selected);
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);

    // The other scene puts the instance elsewhere: the box lands at another place.
    try h.ed.doc.setTabContext("scenes/other.scene");
    h.settle();
    try std.testing.expectEqualStrings("scenes/other.scene", h.ed.doc.context.?.path);
    const w_inst = (tr.Transform3D{ .pos = Vec3.v(-3, 1, 0) }).matrix();
    try expectVec(w_inst.inverseAffine().transformPoint(Vec3.v(1, 0.5, 1)), contextBox(h).?.pos, 1e-4);
    try std.testing.expect(buildViews(h).scene_context > 0);
}

test "editor: adding a component in the Inspector survives the game building a new world" {
    var h = try Harness.init(scene_text);
    defer h.deinit();
    h.inspector = true;
    const pivot = h.sid("pivot");
    h.ed.doc.selected = pivot;
    h.settle();
    const light = for (h.ed.doc.reg.entries, 0..) |en, i| {
        if (std.mem.eql(u8, en.name, "PointLight")) break i;
    } else return error.NoPointLight;
    try std.testing.expect(inspector.ui.add_button.x > 0);
    h.click(inspector.ui.add_button);
    try std.testing.expect(inspector.ui.add_option[light].x > 0);
    const before = h.game.world;
    h.click(inspector.ui.add_option[light]);
    try std.testing.expect(h.game.world != before);
    try std.testing.expect(h.game.world.has(r3d_comps.PointLight, h.ed.doc.entity(pivot).?));
}
