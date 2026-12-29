const anim = @import("../anim/anim.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const skel2d = @import("../skel2d.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const transform = @import("../transform.zig");
const c = ig.c;
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const host_mod = @import("host.zig");
const skel2d_edit = @import("skel2d_edit.zig");
const Skel2dEditor = @import("Skel2dEditor.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Doc = doc_mod.Doc;
const Edit = skel2d_edit.Edit;
const Influences = skel2d_edit.Influences;
const Scratch = test_scratch.Scratch;
const Vec2 = m.Vec2;

const example_dir = "examples/skel2d/assets";
const dt: f32 = 1.0 / 60.0;

fn registry() scene.Registry {
    return scene.Registry.init(.{transform.Transform2D} ++ skel2d.components ++ anim.components);
}

const arm_clips =
    \\.{
    \\    .version = 1,
    \\    .clips = .{
    \\        .{ .name = "bend", .duration = 1, .tracks = .{
    \\            .{ .bone = "lower", .rotate = .{ .{ .t = 0, .angle = 1.5707964 }, .{ .t = 1, .angle = 1.5707964 } } },
    \\        } },
    \\    },
    \\}
    \\
;

const arm_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "arm", .components = .{
    \\            .Transform2D = .{},
    \\            .Skeleton2D = .{ .rig = "r/built.skel2d", .clips = "r/arm.clips2d", .clip = "bend" },
    \\        } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform2D = .{} } },
    \\    },
    \\}
    \\
;

const strip_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "strip", .components = .{
    \\            .Transform2D = .{ .pos = .{ 100, 50 }, .scale = .{ 2, 2 } },
    \\            .Skeleton2D = .{ .rig = "r/strip.skel2d" },
    \\        } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform2D = .{} } },
    \\    },
    \\}
    \\
;

const hero_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 3, .name = "hero", .components = .{
    \\            .Transform2D = .{},
    \\            .Skeleton2D = .{ .rig = "rig/hero.skel2d", .clips = "rig/hero.clips2d" },
    \\            .AnimGraph = .{ .asset = "rig/hero.animgraph" },
    \\        } },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: ecs.World,
    shapes: debug.Shapes = .{},
    link: ecs.RunLink = .{ .gpa = alloc },
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    disk: scene.DiskSource,
    files: scene.LayeredSource,
    root: scene.data.Root,

    fn load(g: *Game, text: []const u8) !void {
        g.link.debug = &g.shapes;
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = g.disk.source() });
        skel2d.install(&g.world, .{ .source = g.disk.source(), .root = g.root });
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        g.loaded = try scene.loadBytes(&g.world, &g.prefabs, "scenes/t.scene", z, .{});
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        g.loaded.deinit();
        g.world.deinit();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

const Fx = struct {
    game: *Game,
    doc: Doc,
    ctx: *c.ImGuiContext,
    con: Console,
    panel: Skel2dEditor,
    loaded: *RunAssets,

    fn open(o: struct { dir: []const u8, scene_text: []const u8, select: u32 }) !*Fx {
        return openIn(.{ .dir = o.dir, .scene_text = o.scene_text, .select = o.select, .game_dir = o.dir, .root = .source });
    }

    fn openIn(o: struct { dir: []const u8, scene_text: []const u8, select: u32, game_dir: []const u8, root: scene.data.Root }) !*Fx {
        const r = try alloc.create(Fx);
        errdefer alloc.destroy(r);
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.disk = .{ .root = o.game_dir };
        r.game.root = o.root;
        r.game.reg = registry();
        r.game.shapes = .{};
        r.loaded = try RunAssets.create(.{ .gpa = alloc });
        errdefer r.loaded.destroy();
        if (o.root == .assets) r.loaded.files.setRoot(o.game_dir);
        r.game.link = .{ .gpa = alloc, .assets = r.loaded };
        r.game.files = .{ .first = scene.Source.none, .second = r.game.disk.source() };
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source(), .keep_unknown = true });
        try r.game.load(o.scene_text);
        r.doc = Doc.init(alloc, host_mod.Host.from(Game, r.game), .{ .scene_path = "scenes/t.scene", .source_dir = o.dir, .console = &r.con });
        r.con = .{};
        r.panel = .{ .console = &r.con };
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1500, 1000);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        r.doc.select(o.select);
        for (0..3) |_| r.frame();
        return r;
    }

    fn close(r: *Fx) void {
        c.igDestroyContext(r.ctx);
        r.doc.deinit();
        r.game.loaded.deinit();
        r.game.world.deinit();
        r.game.link.deinit();
        r.loaded.destroy();
        r.game.shapes.deinit();
        r.game.prefabs.deinit();
        alloc.destroy(r.game);
        alloc.destroy(r);
    }

    fn frame(r: *Fx) void {
        c.igNewFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1500, 1000), 0);
        if (c.igBegin("Skeleton 2D", null, c.ImGuiWindowFlags_NoSavedSettings)) r.panel.body(&r.doc);
        c.igEnd();
        c.igEndFrame();
    }

    fn settle(r: *Fx) void {
        r.frame();
        r.frame();
    }

    fn rectOf(r: *const @This(), key: []const u8) ![4]f32 {
        return r.panel.rect(key) orelse {
            log.err("the panel drew no widget called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
    }

    fn click(r: *Fx, key: []const u8) !void {
        const q = try r.rectOf(key);
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn press(r: *Fx, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn typeIn(r: *Fx, key: []const u8, chars: [:0]const u8) !void {
        try r.click(key);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        r.press(c.ImGuiKey_A);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
        r.press(c.ImGuiKey_Enter);
    }

    fn pick(r: *Fx, key: []const u8, option: []const u8) !void {
        try r.click(key);
        var buf: [96]u8 = undefined;
        try r.click(try std.mem.print(&buf, "opt:{s}", .{option}));
    }

    fn stroke(r: *Fx, from: Vec2, via: []const Vec2) !void {
        try expect(r.panel.mouseDown(.{ .doc = &r.doc, .world = from, .zoom = 1, .more = false }));
        for (via) |p| r.panel.mouseDrag(&r.doc, p, 1);
        r.panel.mouseUp(&r.doc);
        r.settle();
    }

    fn edit(r: *Fx) !Edit {
        return Edit.open(&r.doc, r.panel.openPath());
    }

    fn text(r: *Fx) ![]u8 {
        return (try r.edit()).text();
    }
};

fn canonical(path: []const u8, source: []const u8) ![]u8 {
    var store = scene.Store(skel2d.Rig).init(alloc, scene.Source.none);
    defer store.deinit();
    const z = try scene.dupeZ(alloc, source);
    defer alloc.free(z);
    var diag: scene.Diag = .{};
    var rig: skel2d.Rig = undefined;
    store.parseText(path, z, &rig, &diag) catch |err| {
        log.err("{s}\n", .{diag.message()});
        return err;
    };
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try skel2d.writeRig(&out.writer, &rig);
    return out.toOwnedSlice();
}

fn near(want: f32, got: f32) !void {
    try std.testing.expectApproxEqAbs(want, got, 1e-4);
}

fn expectWeights(v: skel2d.SkinVertex, bones: []const u32, weights: []const f32) !void {
    try std.testing.expectEqualSlices(u32, bones, v.bones);
    try expectEqual(weights.len, v.weights.len);
    for (weights, v.weights) |want, got| try near(want, got);
}

const built_path = "r/built.skel2d";

test "skel2d editor: a two-bone rig built in the panel on a mesh from nothing saves, loads again and bends like the engine's arm" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write("r/arm.clips2d", arm_clips);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = arm_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();

    try r.click("create");
    try expectEqualStrings(built_path, r.panel.openPath());
    try expectEqual(@as(usize, 1), r.panel.shown.bones);

    try r.click("bone:0");
    try r.typeIn("bone_name", "upper");
    try r.typeIn("bone_tx", "10");
    try r.click("add_bone");
    try expectEqual(@as(?usize, 1), r.panel.bone);
    try r.typeIn("bone_name", "lower");
    try r.typeIn("bone_tx", "10");

    try r.typeIn("part_name", "arm");
    try r.typeIn("part_x", "5");
    try r.typeIn("part_y", "0");
    try r.typeIn("part_w", "10");
    try r.typeIn("part_h", "4");
    try r.typeIn("part_cols", "1");
    try r.typeIn("part_rows", "1");
    try r.click("add_part");
    try expectEqual(@as(usize, 4), r.panel.shown.vertices);

    const rig = try (try r.edit()).value();
    try r.click("bind_part");
    for (rig.parts[0].vertices) |v| try expectWeights(v, &.{1}, &.{1});
    try r.click("auto_part");
    const near_w: f32 = 41.0 / 57.0;
    try expectWeights(rig.parts[0].vertices[0], &.{0}, &.{1});
    try expectWeights(rig.parts[0].vertices[1], &.{1}, &.{1});
    try expectWeights(rig.parts[0].vertices[2], &.{ 0, 1 }, &.{ near_w, 1 - near_w });
    try expectWeights(rig.parts[0].vertices[3], &.{ 1, 0 }, &.{ near_w, 1 - near_w });

    try r.click("tool:vertices");
    try expect(r.panel.mouseDown(.{ .doc = &r.doc, .world = .{ .x = 5, .y = 0.5 }, .zoom = 1, .more = false }));
    r.panel.mouseUp(&r.doc);
    r.settle();
    try expectEqual(@as(usize, 1), r.panel.pickedVertices().len);
    try expectEqual(@as(u32, 0), r.panel.pickedVertices()[0].vertex);
    try r.pick("va:0", "lower");
    try r.typeIn("vw:0:1", "0.5");
    try expectWeights(rig.parts[0].vertices[0], &.{ 0, 1 }, &.{ 0.5, 0.5 });

    try expect(!r.panel.shown.problem);
    try expect((try r.edit()).dirty());
    const reloads = r.doc.reloads;
    try r.click("save");
    try expect(!(try r.edit()).dirty());
    try expect(r.doc.reloads != reloads);

    const saved = try s.read(built_path);
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".{ .name = \"upper\", .tip = .{ 10, 0 } },\n        .{ .name = \"lower\", .parent = \"upper\", .pos = .{ 10, 0 }, .tip = .{ 10, 0 } },") != null);
    try expect(std.mem.find(u8, saved, ".{ .pos = .{ 5, 0 }, .uv = .{ 0, 0 }, .bones = .{ 0, 1 }, .weights = .{ 0.5, 0.5 } },") != null);
    const again = try canonical(built_path, saved);
    defer alloc.free(again);
    try expectEqualStrings(saved, again);

    const w = r.doc.world();
    const arm = r.doc.entity(1).?;
    for (0..3) |_| w.update(dt);
    var d = (try skel2d.deform(alloc, w, arm, 1)).?;
    defer d.deinit(alloc);
    try near(7.5, d.vertices[0].pos.x);
    try near(-2.5, d.vertices[0].pos.y);
    try near(10, d.vertices[1].pos.x);
    try near(5, d.vertices[1].pos.y);
    try near(near_w * 5 + (1 - near_w) * 6, d.vertices[2].pos.x);
    try near(near_w * 4 + (1 - near_w) * -5, d.vertices[2].pos.y);
    try near(near_w * 6 + (1 - near_w) * 15, d.vertices[3].pos.x);
    try near(near_w * 5 + (1 - near_w) * 4, d.vertices[3].pos.y);

    r.panel.setPreview("bend", 0.5);
    r.settle();
    try expect(r.panel.shown.previewing);
    try near(1, r.panel.shown.duration);
    const lower = r.panel.boneWorld(&r.doc, 1).?;
    try near(10, lower[0].x);
    try near(0, lower[0].y);
    try near(10, lower[1].x);
    try near(10, lower[1].y);
    const moved = r.panel.vertexWorld(&r.doc, 0, 1).?;
    try near(10, moved.x);
    try near(5, moved.y);
    try expect(!r.panel.wantsMouse(&r.doc));
}

const strip_path = "r/strip.skel2d";

const one_bone =
    \\.{
    \\    .version = 1,
    \\    .bones = .{
    \\        .{ .name = "root" },
    \\    },
    \\}
    \\
;

fn makeStrip(r: *Fx) !Edit {
    const e = try r.edit();
    _ = try e.addBone("b", 0, .{ .x = 20, .y = 0 }, .{ .x = 20, .y = 0 });
    _ = try e.addPart("strip", m.Rect.r(0, -2, 40, 4), 8, 1);
    return e;
}

fn copyInfluences(rig: *const skel2d.Rig, out: *std.ArrayList(Influences)) !void {
    out.clearRetainingCapacity();
    for (rig.parts) |p| for (p.vertices) |v| try out.append(alloc, Influences.of(v));
}

test "skel2d editor: a brush stroke changes the weights inside the brush only, and leaves every vertex normalised" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write(strip_path, one_bone);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = strip_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();
    const e = try makeStrip(r);
    const rig = try e.value();
    r.settle();

    try r.click("tool:paint");
    try r.click("bone:1");
    try r.typeIn("brush_radius", "6");
    try r.typeIn("brush_strength", "0.5");
    try expect(r.panel.wantsMouse(&r.doc));

    var before: std.ArrayList(Influences) = .empty;
    defer before.deinit(alloc);
    var after: std.ArrayList(Influences) = .empty;
    defer after.deinit(alloc);
    try copyInfluences(rig, &before);
    const text_before = try r.text();
    defer alloc.free(text_before);
    const undo_before = r.doc.undo_stack.items.len;

    const dabs = [_]Vec2{ .{ .x = 20, .y = 0 }, .{ .x = 24, .y = 0 }, .{ .x = 28, .y = 0 } };
    var world: [3]Vec2 = undefined;
    for (dabs, &world) |p, *o| o.* = .{ .x = 100 + 2 * p.x, .y = 50 + 2 * p.y };
    try r.stroke(world[0], world[1..]);
    try expectEqual(undo_before + 1, r.doc.undo_stack.items.len);
    try copyInfluences(rig, &after);

    var changed: usize = 0;
    for (rig.parts[0].vertices, before.items, after.items) |v, was, now| {
        var reach = std.math.inf(f32);
        for (dabs) |p| reach = @min(reach, v.pos.dist(p));
        try near(1, now.sum());
        try expectEqual(@as(f32, 1), was.weightOf(0));
        if (reach >= 6) {
            try expect(std.meta.eql(was, now));
            continue;
        }
        if (reach < 3) {
            try expect(now.weightOf(1) > 0.2);
            changed += 1;
        }
        try near(1 - now.weightOf(1), now.weightOf(0));
    }
    try expect(changed >= 3);
    const text_after = try r.text();
    defer alloc.free(text_after);
    try expect(!std.mem.eql(u8, text_before, text_after));

    try r.doc.undo();
    const undone = try r.text();
    defer alloc.free(undone);
    try expectEqualStrings(text_before, undone);
    try r.doc.redo();
    const redone = try r.text();
    defer alloc.free(redone);
    try expectEqualStrings(text_after, redone);

    try r.pick("brush_mode", "subtract");
    try r.stroke(world[0], &.{});
    for (rig.parts[0].vertices, after.items) |v, was| {
        const now = Influences.of(v);
        try near(1, now.sum());
        if (v.pos.dist(dabs[0]) >= 6) try expect(std.meta.eql(was, now)) else try expect(now.weightOf(1) <= was.weightOf(1));
    }
    try copyInfluences(rig, &after);

    try r.pick("brush_mode", "smooth");
    try r.stroke(world[2], &.{});
    var smoothed = false;
    for (rig.parts[0].vertices, after.items) |v, was| {
        const now = Influences.of(v);
        try near(1, now.sum());
        if (v.pos.dist(dabs[2]) >= 6) try expect(std.meta.eql(was, now)) else if (!std.meta.eql(was, now)) {
            smoothed = true;
        }
    }
    try expect(smoothed);
}

test "skel2d editor: every kind of edit is one undo step, and undoes and redoes to the same file bytes" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write(strip_path, one_bone);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = strip_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();
    const e = try r.edit();
    const d = &r.doc;

    var texts: std.ArrayList([]u8) = .empty;
    defer {
        for (texts.items) |t| alloc.free(t);
        texts.deinit(alloc);
    }
    try texts.append(alloc, try r.text());
    const base = d.undo_stack.items.len;
    const Step = enum { add_bone, add_child, add_leaf, rename, set_bone, add_part, bind, auto, weight, parent, drag_joint, drag_tip, add_by_click, paint, delete_keep, delete_all, delete_part };
    for (std.enums.values(Step)) |step| {
        switch (step) {
            .add_bone => try expectEqual(@as(usize, 1), try e.addBone("a", 0, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 0 })),
            .add_child => try expectEqual(@as(usize, 2), try e.addBone("b", 1, .{ .x = 20, .y = 0 }, .{ .x = 10, .y = 0 })),
            .add_leaf => try expectEqual(@as(usize, 3), try e.addBone("", null, .{ .x = 0, .y = 30 }, .{ .x = 0, .y = 5 })),
            .rename => try e.renameBone(1, "mid"),
            .set_bone => try e.setBone(.{ .bone = 3, .pose = .{ .pos = .{ .x = 4, .y = 30 }, .rot = 0.5, .scale = .{ .x = 2, .y = 1 }, .tip = .{ .x = 6, .y = 0 } }, .merge = false }),
            .add_part => try expectEqual(@as(usize, 0), try e.addPart("strip", m.Rect.r(0, -2, 40, 4), 8, 1)),
            .bind => try e.bind(0, &.{ 0, 1, 9, 10 }, 1),
            .auto => try e.autoWeight(0, null),
            .weight => try e.setWeight(0, 4, 3, 0.3),
            .parent => try expectEqual(@as(usize, 2), try e.setParent(1, 3)),
            .drag_joint => {
                r.panel.setTool(d, .bones);
                const joint = r.panel.boneWorld(d, 1).?[0];
                try r.stroke(joint, &.{ joint.add(.{ .x = 6, .y = 2 }), joint.add(.{ .x = 12, .y = 8 }) });
            },
            .drag_tip => {
                const tip = r.panel.boneWorld(d, 1).?[1];
                try r.stroke(tip, &.{ tip.add(.{ .x = 3, .y = 9 }), tip.add(.{ .x = -4, .y = 20 }) });
            },
            .add_by_click => {
                r.panel.setTool(d, .add);
                r.panel.bone = 0;
                try r.stroke(.{ .x = 60, .y = 90 }, &.{.{ .x = 80, .y = 110 }});
                try expectEqual(@as(?usize, 4), r.panel.bone);
            },
            .paint => {
                r.panel.setTool(d, .paint);
                r.panel.bone = 0;
                try r.stroke(.{ .x = 140, .y = 50 }, &.{ .{ .x = 150, .y = 50 }, .{ .x = 160, .y = 50 } });
            },
            .delete_keep => try e.deleteBone(1, .reparent, .keep),
            .delete_all => try e.deleteBone(1, .delete, .keep),
            .delete_part => try e.deletePart(0),
        }
        try d.closeEdit();
        const now = try r.text();
        errdefer alloc.free(now);
        if (std.mem.eql(u8, now, texts.items[texts.items.len - 1])) {
            log.err("the edit '{s}' changed nothing\n", .{@tagName(step)});
            return error.TestUnexpectedResult;
        }
        if (d.undo_stack.items.len != base + texts.items.len) {
            log.err("the edit '{s}' made {d} undo steps\n", .{ @tagName(step), d.undo_stack.items.len - (base + texts.items.len - 1) });
            return error.TestUnexpectedResult;
        }
        const reread = try canonical(strip_path, now);
        defer alloc.free(reread);
        try expectEqualStrings(now, reread);
        try texts.append(alloc, now);
    }
    const rig = try e.value();
    try expectEqual(@as(usize, 2), rig.bones.len);
    try expectEqual(@as(usize, 0), rig.parts.len);

    var i = texts.items.len - 1;
    while (i > 0) : (i -= 1) {
        try d.undo();
        const t = try r.text();
        defer alloc.free(t);
        try expectEqualStrings(texts.items[i - 1], t);
    }
    try expectEqual(base, d.undo_stack.items.len);
    for (texts.items[1..]) |want| {
        try d.redo();
        const t = try r.text();
        defer alloc.free(t);
        try expectEqualStrings(want, t);
    }
    try expect((try r.edit()).dirty());
}

test "skel2d editor: a bone that changes its parent or goes keeps the mesh bound and the other bones where they were" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write(strip_path, one_bone);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = strip_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();
    const e = try r.edit();
    _ = try e.addBone("a", 0, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 0 });
    _ = try e.addBone("b", 1, .{ .x = 20, .y = 5 }, .{ .x = 10, .y = 0 });
    _ = try e.addBone("c", null, .{ .x = 30, .y = -5 }, .{ .x = 10, .y = 0 });
    try e.setBone(.{ .bone = 3, .pose = .{ .pos = .{ .x = 30, .y = -5 }, .rot = 1, .tip = .{ .x = 0, .y = 10 } }, .merge = false });
    _ = try e.addPart("strip", m.Rect.r(0, -2, 40, 4), 4, 1);
    try e.autoWeight(0, null);
    const rig = try e.value();

    var buf: [skel2d.max_bones]skel2d.Affine = undefined;
    const b_before = skel2d_edit.restWorlds(rig, &buf)[2];
    try expectEqual(@as(usize, 2), try e.setParent(1, 3));
    try expectEqualStrings("c", rig.bones[1].name);
    try expectEqualStrings("a", rig.bones[2].name);
    try expectEqualStrings("b", rig.bones[3].name);
    try expectEqualStrings("c", rig.bones[2].parent);
    const b_after = skel2d_edit.restWorlds(rig, &buf)[3];
    inline for (.{ "a", "b", "c", "d", "tx", "ty" }) |f| try near(@field(b_before, f), @field(b_after, f));
    for (rig.parts[0].vertices) |v| for (v.bones) |bone| try expect(bone < rig.bones.len);
    try std.testing.expectError(error.NotAllowed, e.setParent(1, 3));

    try e.deleteBone(2, .reparent, .keep);
    try expectEqual(@as(usize, 3), rig.bones.len);
    try expectEqualStrings("c", rig.bones[2].parent);
    const b_kept = skel2d_edit.restWorlds(rig, &buf)[2];
    inline for (.{ "a", "b", "c", "d", "tx", "ty" }) |f| try near(@field(b_before, f), @field(b_kept, f));
    for (rig.parts[0].vertices) |v| {
        try expect(v.bones.len > 0);
        for (v.bones) |bone| try expect(bone < rig.bones.len);
        try near(1, Influences.of(v).sum());
    }

    try e.deleteBone(1, .delete, .keep);
    try expectEqual(@as(usize, 1), rig.bones.len);
    for (rig.parts[0].vertices) |v| try expectWeights(v, &.{0}, &.{1});
    try std.testing.expectError(error.NotAllowed, e.deleteBone(0, .reparent, .keep));

    var diag: scene.Diag = .{};
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    _ = try skel2d.compileRig(arena.allocator(), strip_path, rig, &diag);
}

fn copyExample(dir: []const u8, path: []const u8) ![]u8 {
    var buf: [512]u8 = undefined;
    const from = try std.mem.printSentinel(&buf, "{s}/{s}", .{ example_dir, path }, 0);
    const bytes = fileio.readFile(from) orelse return error.TestUnexpectedResult;
    errdefer fileio.alloc.free(bytes);
    var to_buf: [512]u8 = undefined;
    const to = try std.mem.printSentinel(&to_buf, "{s}/{s}", .{ dir, path }, 0);
    fileio.makeParentDirs(to);
    if (!fileio.writeFile(to, bytes)) return error.TestUnexpectedResult;
    return bytes;
}

test "skel2d editor: the rigs of the example open in the panel and save to their own bytes" {
    var s = try Scratch.init();
    defer s.deinit();
    const hero = try copyExample(s.path(), "rig/hero.skel2d");
    defer fileio.alloc.free(hero);
    const clips = try copyExample(s.path(), "rig/hero.clips2d");
    defer fileio.alloc.free(clips);
    const plate = try copyExample(s.path(), "rig/plate.skel2d");
    defer fileio.alloc.free(plate);
    const hero_graph = try copyExample(s.path(), "rig/hero.animgraph");
    defer fileio.alloc.free(hero_graph);

    const r = try Fx.open(.{ .dir = s.path(), .scene_text = hero_scene, .select = 3 });
    defer r.close();
    defer r.panel.reset();
    try expectEqualStrings("rig/hero.skel2d", r.panel.openPath());
    try expectEqual(@as(usize, 11), r.panel.shown.bones);
    try expectEqual(@as(usize, 93), r.panel.shown.vertices);
    try expect(!r.panel.shown.problem);
    try expect(r.panel.rect("bone:10") != null);
    try expect(r.panel.rect("opt:walk") == null);
    try r.click("clip");
    try expect(r.panel.rect("opt:walk") != null);
    try r.click("opt:walk");
    try expectEqualStrings("walk", r.panel.previewClip());

    const text = try r.text();
    defer alloc.free(text);
    try expectEqualStrings(hero, text);
    try r.click("save");
    const saved = try s.read("rig/hero.skel2d");
    defer fileio.alloc.free(saved);
    try expectEqualStrings(hero, saved);
    try expect(r.doc.undo_stack.items.len == 0);

    const pe = try Edit.open(&r.doc, "rig/plate.skel2d");
    const plate_text = try pe.text();
    defer alloc.free(plate_text);
    try expectEqualStrings(plate, plate_text);

    try expectEqualStrings("", r.panel.problems());
    const e = try r.edit();
    const arm = skel2d_edit.boneNamed(try e.value(), "arm_r_up").?;
    try e.deleteBone(arm, .reparent, .keep);
    r.settle();
    try expect(r.panel.shown.problem);
    try expect(std.mem.find(u8, r.panel.problems(), "rig/hero.animgraph: the mask 'right_arm' names the bone 'arm_r_up'") != null);
    try expect(std.mem.find(u8, r.panel.problems(), "rig/hero.clips2d") != null);
    try expect(std.mem.find(u8, r.panel.problems(), "names the bone 'arm_r_up', which the rig does not have") != null);
    try expect(r.panel.rect("clip") != null);
    try r.doc.undo();
    r.settle();
    try expectEqualStrings("", r.panel.problems());
}

const asset_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "strip", .components = .{
    \\            .Transform2D = .{},
    \\            .Skeleton2D = .{ .rig = "rig/kept.skel2d" },
    \\        } },
    \\    },
    \\}
    \\
;

test "skel2d editor: a rig of a game that keeps its rigs in the asset folder is saved where the game reads it" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "rig/kept.skel2d";
    try s.write("assets/" ++ path, one_bone);
    var ab: [64]u8 = undefined;
    const assets_dir = try std.mem.print(&ab, "{s}/assets", .{s.path()});

    const r = try Fx.openIn(.{ .dir = s.path(), .scene_text = asset_scene, .select = 1, .game_dir = assets_dir, .root = .assets });
    defer r.close();
    defer r.panel.reset();
    try expectEqualStrings(path, r.panel.openPath());
    try expectEqual(@as(usize, 1), r.panel.shown.bones);
    const e = try r.edit();
    _ = try e.addBone("tail", 0, .{ .x = 8, .y = 0 }, .{ .x = 4, .y = 0 });
    const want = try r.text();
    defer alloc.free(want);
    try r.click("save");

    const read = r.game.disk.source().read(alloc, path) orelse return error.TestUnexpectedResult;
    defer alloc.free(read);
    try expectEqualStrings(want, read);
    var sb: [512]u8 = undefined;
    try expect(!fileio.exists(try s.pathOf(&sb, path)));
    const loaded = try r.doc.world().resource(skel2d.Assets).?.load(path, "");
    try expectEqual(@as(usize, 2), loaded.rig.names.len);
    try expectEqualStrings("tail", loaded.rig.names[1]);
}

fn countColor(lines: []const debug.Line, col: m.Color) usize {
    const want = [4]u8{ @intFromFloat(@round(col.r * 255)), @intFromFloat(@round(col.g * 255)), @intFromFloat(@round(col.b * 255)), @intFromFloat(@round(col.a * 255)) };
    var n: usize = 0;
    for (lines) |l| {
        if (std.mem.eql(u8, &l.color, &want)) n += 1;
    }
    return n;
}

test "skel2d editor: the Scene view shows the bones, the selected bone and its weights, for the selected entity only" {
    if (comptime !debug.compiled) return error.SkipZigTest;
    var s = try Scratch.init();
    defer s.deinit();
    try s.write(strip_path, one_bone);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = strip_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();
    const e = try makeStrip(r);
    try e.bind(0, &.{ 8, 17 }, 1);
    r.settle();
    const w = r.doc.world();

    r.game.shapes.frameDone();
    r.panel.overlayFor(&r.doc, 1);
    var f = r.game.shapes.collect();
    try expectEqual(@as(usize, 0), f.of(.{ .dim = .d2, .scene_view = false }).len);
    var lines = f.of(.{ .dim = .d2, .scene_view = true });
    try expectEqual(r.panel.shown.segments, lines.len);
    try expect(countColor(lines, Skel2dEditor.col_bone) >= 2 * 12);
    try expectEqual(@as(usize, 0), countColor(lines, Skel2dEditor.col_selected));
    try expectEqual(@as(usize, 18 * 5), countColor(lines, Skel2dEditor.col_vertex));
    try expectEqual(@as(usize, 0), countColor(lines, Skel2dEditor.weightColor(1)));

    try r.click("bone:1");
    r.game.shapes.frameDone();
    r.panel.overlayFor(&r.doc, 1);
    f = r.game.shapes.collect();
    lines = f.of(.{ .dim = .d2, .scene_view = true });
    try expectEqual(@as(usize, 12 + 5), countColor(lines, Skel2dEditor.col_selected));
    try expectEqual(@as(usize, 2 * 5), countColor(lines, Skel2dEditor.weightColor(1)));
    try expectEqual(@as(usize, 16 * 5), countColor(lines, Skel2dEditor.weightColor(0)));
    var joint = false;
    for (lines) |l| {
        if (@abs(l.a[0] - 140) < 1e-3 and @abs(l.a[1] - 50) < 1e-3 and @abs(l.b[0] - 180) < 1e-3 and @abs(l.b[1] - 50) < 1e-3) joint = true;
    }
    try expect(joint);

    r.doc.select(2);
    r.settle();
    r.game.shapes.frameDone();
    r.panel.overlayFor(&r.doc, 1);
    try expectEqual(@as(usize, 0), r.game.shapes.collect().of(.{ .dim = .d2, .scene_view = true }).len);
    try expectEqual(@as(usize, 0), r.panel.shown.segments);
    debug.clear(w);
    r.game.shapes.frameDone();
}

fn clickBone(r: *Fx, name: []const u8) !void {
    const bone = skel2d_edit.boneNamed(try (try r.edit()).value(), name).?;
    var key: [24]u8 = undefined;
    try r.click(try std.mem.print(&key, "bone:{d}", .{bone}));
}

const WavedArms = struct { right: f32, left: f32 };

fn waveArms(r: *Fx, right_arm: []const u8) !WavedArms {
    const w = &r.game.world;
    const ent = r.doc.selectedEntity().?;
    w.update(dt);
    const g = w.get(anim.AnimGraph, ent).?;
    const compiled = g.rt.compiled orelse return error.TestUnexpectedResult;
    if (g.rt.binding == null) return error.TestUnexpectedResult;
    g.setFloat(compiled.param("wave").?, 1);
    for (0..10) |_| w.update(dt);
    const s = w.get(skel2d.Skeleton2D, ent).?;
    return .{ .right = (s.boneLocal(right_arm) orelse return error.TestUnexpectedResult).angle(), .left = s.boneLocal("arm_l_up").?.angle() };
}

const other_rig_clips =
    \\.{
    \\    .version = 1,
    \\    .clips = .{
    \\        .{ .name = "turn", .duration = 1, .tracks = .{
    \\            .{ .bone = "arm_r_up", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 1 } } },
    \\            .{ .bone = "plate", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 1 } } },
    \\        } },
    \\    },
    \\}
    \\
;

test "skel2d editor: renaming a bone renames it in the clips and the mask of the rig, and undo puts the three files back" {
    var s = try Scratch.init();
    defer s.deinit();
    const hero = try copyExample(s.path(), "rig/hero.skel2d");
    defer fileio.alloc.free(hero);
    const clips = try copyExample(s.path(), "rig/hero.clips2d");
    defer fileio.alloc.free(clips);
    const hero_graph = try copyExample(s.path(), "rig/hero.animgraph");
    defer fileio.alloc.free(hero_graph);
    try s.write("rig/other.clips2d", other_rig_clips);

    const r = try Fx.open(.{ .dir = s.path(), .scene_text = hero_scene, .select = 3 });
    defer r.close();
    defer r.panel.reset();
    try clickBone(r, "arm_r_up");
    const steps = r.doc.undo_stack.items.len;
    try r.typeIn("bone_name", "arm_right");
    try expectEqual(steps + 1, r.doc.undo_stack.items.len);
    try expectEqualStrings("Rename bone: wrote rig/hero.skel2d, rig/hero.clips2d, rig/hero.animgraph", r.doc.fileReport());
    const bone_renamed = try std.mem.replaceOwned(u8, alloc, hero, ".{ .name = \"arm_r_up\", .parent", ".{ .name = \"arm_right\", .parent");
    defer alloc.free(bone_renamed);
    try s.expectReplaced(.{ .rel = "rig/hero.skel2d", .original = bone_renamed, .old = ".parent = \"arm_r_up\"", .new = ".parent = \"arm_right\"" });
    try s.expectReplaced(.{ .rel = "rig/hero.clips2d", .original = clips, .old = "arm_r_up", .new = "arm_right" });
    try s.expectReplaced(.{ .rel = "rig/hero.animgraph", .original = hero_graph, .old = "arm_r_up", .new = "arm_right" });
    try s.expectFile("rig/other.clips2d", other_rig_clips);
    try expect(!(try r.edit()).dirty());

    try r.click("save");
    try r.doc.reloadFiles();
    r.settle();
    try expectEqualStrings("", r.panel.problems());
    r.panel.setPreview("wave", 0.5);
    r.settle();
    try expect(r.panel.shown.previewing);
    r.panel.setPreview("", 0);
    var arms = try waveArms(r, "arm_right");
    try std.testing.expectApproxEqAbs(@as(f32, 2.6), arms.right, 0.01);
    try expect(@abs(arms.left) < 0.1);

    try r.doc.undo();
    r.settle();
    try expectEqualStrings("Undo Rename bone: restored rig/hero.skel2d, rig/hero.clips2d, rig/hero.animgraph", r.doc.fileReport());
    try s.expectFile("rig/hero.skel2d", hero);
    try s.expectFile("rig/hero.clips2d", clips);
    try s.expectFile("rig/hero.animgraph", hero_graph);
    try expectEqualStrings("", r.panel.problems());
    try expect(!(try r.edit()).dirty());
    arms = try waveArms(r, "arm_r_up");
    try std.testing.expectApproxEqAbs(@as(f32, 2.6), arms.right, 0.01);

    try r.doc.redo();
    r.settle();
    try s.expectReplaced(.{ .rel = "rig/hero.clips2d", .original = clips, .old = "arm_r_up", .new = "arm_right" });
    try s.expectReplaced(.{ .rel = "rig/hero.animgraph", .original = hero_graph, .old = "arm_r_up", .new = "arm_right" });
    try expectEqualStrings("", r.panel.problems());
    try s.expectFile("rig/other.clips2d", other_rig_clips);
}

test "skel2d editor: deleting a bone asks before it drops the bone's tracks and mask entries, and undo puts them back" {
    var s = try Scratch.init();
    defer s.deinit();
    const hero = try copyExample(s.path(), "rig/hero.skel2d");
    defer fileio.alloc.free(hero);
    const clips = try copyExample(s.path(), "rig/hero.clips2d");
    defer fileio.alloc.free(clips);
    const hero_graph = try copyExample(s.path(), "rig/hero.animgraph");
    defer fileio.alloc.free(hero_graph);

    const r = try Fx.open(.{ .dir = s.path(), .scene_text = hero_scene, .select = 3 });
    defer r.close();
    defer r.panel.reset();
    try clickBone(r, "arm_r_up");
    try r.click("delete_all");
    try expect(r.panel.rect("delete_drop") != null);
    try expectEqual(@as(usize, 11), r.panel.shown.bones);
    try r.click("delete_cancel");
    try expect(r.panel.rect("delete_drop") == null);
    try expectEqual(@as(usize, 11), r.panel.shown.bones);

    try r.click("delete_all");
    try r.click("delete_stale");
    try expectEqual(@as(usize, 9), r.panel.shown.bones);
    try expect(std.mem.find(u8, r.panel.problems(), "the mask 'right_arm' names the bone 'arm_r_up'") != null);
    try expect(std.mem.find(u8, r.panel.problems(), "rig/hero.clips2d") != null);
    try s.expectFile("rig/hero.skel2d", hero);
    try s.expectFile("rig/hero.clips2d", clips);
    try s.expectFile("rig/hero.animgraph", hero_graph);
    try r.doc.undo();
    r.settle();
    try expectEqual(@as(usize, 11), r.panel.shown.bones);
    try expectEqualStrings("", r.panel.problems());

    try clickBone(r, "arm_r_up");
    try r.click("delete_all");
    const steps = r.doc.undo_stack.items.len;
    try r.click("delete_drop");
    try expectEqual(steps + 1, r.doc.undo_stack.items.len);
    try expectEqual(@as(usize, 9), r.panel.shown.bones);
    try expectEqualStrings("Delete bone: wrote rig/hero.skel2d, rig/hero.clips2d, rig/hero.animgraph", r.doc.fileReport());
    try expectEqualStrings("", r.panel.problems());
    const clips_now = try s.read("rig/hero.clips2d");
    defer fileio.alloc.free(clips_now);
    try expect(std.mem.find(u8, clips_now, "arm_r_") == null);
    try expect(std.mem.find(u8, clips_now, "        .{ .name = \"wave\", .duration = 1 },\n") != null);
    try expect(std.mem.find(u8, clips_now, ".{ .bone = \"arm_l_up\", .rotate = .{ .{ .t = 0, .angle = 0.06 }") != null);
    const graph_now = try s.read("rig/hero.animgraph");
    defer fileio.alloc.free(graph_now);
    try expect(std.mem.find(u8, graph_now, "arm_r_up") == null);
    try expect(std.mem.find(u8, graph_now, ".{ .name = \"right_arm\", .joints = .{} }") != null);

    try r.doc.reloadFiles();
    r.settle();
    try expectEqualStrings("", r.panel.problems());
    const w = &r.game.world;
    w.update(dt);
    try expect(w.get(skel2d.Skeleton2D, r.doc.selectedEntity().?).?.boneLocal("spine") != null);
    try expect(w.get(anim.AnimGraph, r.doc.selectedEntity().?).?.rt.binding != null);

    try r.doc.undo();
    r.settle();
    try s.expectFile("rig/hero.skel2d", hero);
    try s.expectFile("rig/hero.clips2d", clips);
    try s.expectFile("rig/hero.animgraph", hero_graph);
    try expectEqual(@as(usize, 11), r.panel.shown.bones);
    try expectEqualStrings("", r.panel.problems());
    const arms = try waveArms(r, "arm_r_up");
    try std.testing.expectApproxEqAbs(@as(f32, 2.6), arms.right, 0.01);
}

const len_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "len", .components = .{
    \\            .Transform2D = .{},
    \\            .Skeleton2D = .{ .rig = "r/len.skel2d", .clips = "r/len.clips2d" },
    \\        } },
    \\    },
    \\}
    \\
;

const len_rig =
    \\.{
    \\    .version = 1,
    \\    .bones = .{
    \\        .{ .name = "root" },
    \\        .{ .name = "long", .parent = "root" },
    \\        .{ .name = "short", .parent = "root" },
    \\    },
    \\}
    \\
;

const len_clips =
    \\.{
    \\    .version = 1,
    \\    .clips = .{
    \\        .{ .name = "c", .tracks = .{
    \\            .{ .bone = "long", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 2, .angle = 1 } } },
    \\            .{ .bone = "short", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 1 } }, .rotate_interp = .step },
    \\        } },
    \\    },
    \\}
    \\
;

const len_clips_after =
    \\.{
    \\    .version = 1,
    \\    .clips = .{
    \\        .{ .name = "c", .duration = 2, .tracks = .{
    \\            .{ .bone = "short", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 1 } }, .rotate_interp = .step },
    \\        } },
    \\    },
    \\}
    \\
;

test "skel2d editor: a clip that took its length from a dropped track keeps that length" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write("r/len.skel2d", len_rig);
    try s.write("r/len.clips2d", len_clips);
    const r = try Fx.open(.{ .dir = s.path(), .scene_text = len_scene, .select = 1 });
    defer r.close();
    defer r.panel.reset();
    const e = try r.edit();
    try e.deleteBone(1, .reparent, .drop);
    r.settle();
    try s.expectFile("r/len.clips2d", len_clips_after);
    try expectEqualStrings("", r.panel.problems());
    r.panel.setPreview("c", 0);
    r.settle();
    try std.testing.expectApproxEqAbs(@as(f32, 2), r.panel.shown.duration, 1e-6);
    try r.doc.undo();
    try s.expectFile("r/len.clips2d", len_clips);
}
