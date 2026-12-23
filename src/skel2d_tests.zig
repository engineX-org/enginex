const std = @import("std");
const ecs = @import("ecs/ecs.zig");
const scene = @import("scene/scene.zig");
const tr = @import("transform.zig");
const anim = @import("anim/anim.zig");
const skel2d = @import("skel2d.zig");

const alloc = std.testing.allocator;
const Entity = ecs.Entity;
const dt: f32 = 1.0 / 60.0;

const arm_rig =
    \\.{
    \\    .version = 1,
    \\    .bones = .{
    \\        .{ .name = "root" },
    \\        .{ .name = "upper", .parent = "root", .tip = .{ 10, 0 } },
    \\        .{ .name = "lower", .parent = "upper", .pos = .{ 10, 0 }, .tip = .{ 10, 0 } },
    \\    },
    \\    .parts = .{
    \\        .{ .name = "arm", .indices = .{ 0, 1, 2, 2, 1, 3 }, .vertices = .{
    \\            .{ .pos = .{ 5, 0 }, .bones = .{ 1, 2 }, .weights = .{ 0.5, 0.5 } },
    \\            .{ .pos = .{ 5, 4 }, .bones = .{ 1, 2 }, .weights = .{ 1, 3 } },
    \\            .{ .pos = .{ 15, 0 }, .bones = .{2}, .weights = .{7} },
    \\            .{ .pos = .{ 15, 4 }, .bones = .{ 2, 1 }, .weights = .{ 1, 0 } },
    \\        } },
    \\    },
    \\}
    \\
;

const arm_clips =
    \\.{
    \\    .version = 1,
    \\    .clips = .{
    \\        .{ .name = "idle", .duration = 1, .tracks = .{
    \\            .{ .bone = "upper", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 0 } } },
    \\        } },
    \\        .{ .name = "bend", .duration = 1, .tracks = .{
    \\            .{ .bone = "lower", .rotate = .{ .{ .t = 0, .angle = 1.5707964 }, .{ .t = 1, .angle = 1.5707964 } } },
    \\        } },
    \\        .{ .name = "flip", .duration = 1, .tracks = .{
    \\            .{ .bone = "lower", .rotate = .{ .{ .t = 0, .angle = 3.1415927 }, .{ .t = 1, .angle = 3.1415927 } } },
    \\        } },
    \\        .{ .name = "swing", .duration = 1, .tracks = .{
    \\            .{ .bone = "upper", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 1 } } },
    \\            .{ .bone = "lower", .translate = .{ .{ .t = 0, .v = .{ 10, 0 } }, .{ .t = 1, .v = .{ 10, 6 } } } },
    \\        } },
    \\        .{ .name = "turned", .duration = 1, .tracks = .{
    \\            .{ .bone = "upper", .rotate = .{ .{ .t = 0, .angle = 0.8 }, .{ .t = 1, .angle = 0.8 } } },
    \\        } },
    \\    },
    \\}
    \\
;

const arm_graph =
    \\.{
    \\    .version = 1,
    \\    .params = .{.{ .name = "speed" }},
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "idle" } } },
    \\        .{ .id = 2, .kind = .{ .clip = .{ .clip = "turned" } } },
    \\        .{ .id = 3, .kind = .{ .blend1d = .{ .param = "speed", .entries = .{ .{ .node = 1, .at = 0 }, .{ .node = 2, .at = 1 } } } } },
    \\        .{ .id = 4, .kind = .{ .state = .{ .name = "move", .motion = 3 } } },
    \\        .{ .id = 5, .kind = .{ .machine = .{ .entry = 4, .states = .{4}, .transitions = .{} } } },
    \\        .{ .id = 6, .kind = .{ .layer = .{ .input = 5 } } },
    \\        .{ .id = 7, .kind = .{ .output = .{ .layers = .{6} } } },
    \\    },
    \\    .output = 7,
    \\}
    \\
;

const bad_rigs = [_]struct { path: []const u8, text: [:0]const u8, message: []const u8 }{
    .{ .path = "r/b_none.skel2d", .text = ".{ .version = 1 }", .message = "the rig has no bones" },
    .{ .path = "r/b_parent.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\", .parent = \"b\" }, .{ .name = \"b\" } } }", .message = "its parent 'b' is not an earlier bone" },
    .{ .path = "r/b_zero.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .indices = .{ 0, 0, 0 }, .vertices = .{.{ .bones = .{0}, .weights = .{0} }} }} }", .message = "the weights sum to 0" },
    .{ .path = "r/b_bone.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .indices = .{ 0, 0, 0 }, .vertices = .{.{ .bones = .{3}, .weights = .{1} }} }} }", .message = "bone 3 does not exist" },
    .{ .path = "r/b_five.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .indices = .{ 0, 0, 0 }, .vertices = .{.{ .bones = .{ 0, 0, 0, 0, 0 }, .weights = .{ 1, 1, 1, 1, 1 } }} }} }", .message = "has 5 bones, at most 4" },
    .{ .path = "r/b_nobone.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .indices = .{ 0, 0, 0 }, .vertices = .{.{}} }} }", .message = "has no bone" },
    .{ .path = "r/b_idx.skel2d", .text = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .indices = .{ 0, 0, 5 }, .vertices = .{.{ .bones = .{0}, .weights = .{1} }} }} }", .message = "index 5 is outside its 1 vertices" },
};

const layer_graph =
    \\.{
    \\    .version = 1,
    \\    .masks = .{.{ .name = "top", .joints = .{"upper"}, .children = false }},
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "bend" } } },
    \\        .{ .id = 2, .kind = .{ .clip = .{ .clip = "turned" } } },
    \\        .{ .id = 3, .kind = .{ .layer = .{ .input = 1 } } },
    \\        .{ .id = 4, .kind = .{ .layer = .{ .input = 2, .mask = "top" } } },
    \\        .{ .id = 5, .kind = .{ .output = .{ .layers = .{ 3, 4 } } } },
    \\    },
    \\    .output = 5,
    \\}
    \\
;

const event_graph =
    \\.{
    \\    .version = 1,
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "idle", .events = .{.{ .t = 0.5, .name = "hit" }} } } },
    \\        .{ .id = 2, .kind = .{ .layer = .{ .input = 1 } } },
    \\        .{ .id = 3, .kind = .{ .output = .{ .layers = .{2} } } },
    \\    },
    \\    .output = 3,
    \\}
    \\
;

var files_storage: [7 + bad_rigs.len]scene.EmbeddedFile = undefined;
var embedded_storage: scene.EmbeddedSource = undefined;
var ready = false;

fn embedded() *const scene.EmbeddedSource {
    if (!ready) {
        files_storage[0] = .{ .path = "r/arm.skel2d", .bytes = arm_rig };
        files_storage[1] = .{ .path = "r/arm.clips2d", .bytes = arm_clips };
        files_storage[2] = .{ .path = "r/arm.animgraph", .bytes = arm_graph };
        files_storage[3] = .{ .path = "r/bad.clips2d", .bytes = ".{ .version = 1, .clips = .{ .{ .name = \"x\", .tracks = .{.{ .bone = \"nope\", .rotate = .{.{ .t = 1, .angle = 0 }} }} } } }" };
        files_storage[4] = .{ .path = "r/late.clips2d", .bytes = ".{ .version = 1, .clips = .{ .{ .name = \"x\", .duration = 1, .tracks = .{.{ .bone = \"upper\", .rotate = .{ .{ .t = 0.5, .angle = 0 }, .{ .t = 0.5, .angle = 1 } } }} } } }" };
        files_storage[5] = .{ .path = "r/layers.animgraph", .bytes = layer_graph };
        files_storage[6] = .{ .path = "r/events.animgraph", .bytes = event_graph };
        for (bad_rigs, 0..) |b, i| files_storage[7 + i] = .{ .path = b.path, .bytes = b.text };
        embedded_storage = .{ .files = &files_storage };
        ready = true;
    }
    return &embedded_storage;
}

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(.{tr.Transform2D} ++ skel2d.components ++ anim.components);
        reg_ready = true;
    }
    return &reg_storage;
}

fn sceneText(clip: []const u8, graph: []const u8, count: u32) ![:0]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (1..count + 1) |i| {
        try out.writer.print(".{{ .id = {d}, .name = \"arm{d}\", .components = .{{ .Transform2D = .{{}}, .Skeleton2D = .{{ .rig = \"r/arm.skel2d\", .clips = \"r/arm.clips2d\", .clip = \"{s}\", .speed = {d} }}", .{ i, i, clip, 0.5 + @as(f32, @floatFromInt(i)) * 0.25 });
        if (graph.len > 0) try out.writer.print(", .AnimGraph = .{{ .asset = \"{s}\" }}", .{graph});
        try out.writer.writeAll(" } },\n");
    }
    try out.writer.writeAll("} }\n");
    return scene.loader_dupeZ(alloc, out.written());
}

const Fx = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    tick: u32 = 0,

    fn create(clip: []const u8, graph: []const u8, count: u32, threads: u32) !*Fx {
        const text = try sceneText(clip, graph, count);
        defer alloc.free(text);
        const f = try alloc.create(Fx);
        errdefer alloc.destroy(f);
        f.world = try ecs.World.init(alloc, .{ .threads = threads });
        f.prefabs = scene.Prefabs.init(alloc, registry(), embedded().source());
        f.tick = 0;
        anim.install(&f.world, .{ .registry = registry(), .source = embedded().source() });
        skel2d.install(&f.world, .{ .source = embedded().source() });
        var diag: scene.Diag = .{};
        f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", text, .{ .diag = &diag }) catch |e| {
            std.debug.print("{s}\n", .{diag.message()});
            return e;
        };
        return f;
    }

    fn destroy(f: *Fx) void {
        f.loaded.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        alloc.destroy(f);
    }

    fn arm(f: *Fx, id: u32) Entity {
        return f.loaded.find(id).?;
    }

    fn step(f: *Fx, n: u32) void {
        for (0..n) |_| {
            f.world.update(dt);
            f.tick += 1;
        }
    }

    fn skeleton(f: *Fx, id: u32) *skel2d.Skeleton2D {
        return f.world.get(skel2d.Skeleton2D, f.arm(id)).?;
    }

    fn vertices(f: *Fx, id: u32) !skel2d.Deformed {
        return (try skel2d.deform(alloc, &f.world, f.arm(id), 1)).?;
    }
};

fn near(want: f32, got: f32) !void {
    try std.testing.expectApproxEqAbs(want, got, 1e-4);
}

test "skel2d: a vertex weighted half and half lands halfway between its two bones, whatever the weights sum to" {
    const f = try Fx.create("bend", "", 1, 0);
    defer f.destroy();
    f.step(3);
    var d = try f.vertices(1);
    defer d.deinit(alloc);
    try near(7.5, d.vertices[0].pos.x);
    try near(-2.5, d.vertices[0].pos.y);
    try near(0.25 * 5 + 0.75 * 6, d.vertices[1].pos.x);
    try near(0.25 * 4 + 0.75 * -5, d.vertices[1].pos.y);
    try near(10, d.vertices[2].pos.x);
    try near(5, d.vertices[2].pos.y);
    try near(6, d.vertices[3].pos.x);
    try near(5, d.vertices[3].pos.y);
}

test "skel2d: at rest every vertex is where the file puts it" {
    const f = try Fx.create("idle", "", 1, 0);
    defer f.destroy();
    f.step(2);
    var d = try f.vertices(1);
    defer d.deinit(alloc);
    const want = [_][2]f32{ .{ 5, 0 }, .{ 5, 4 }, .{ 15, 0 }, .{ 15, 4 } };
    for (want, d.vertices) |w, v| {
        try near(w[0], v.pos.x);
        try near(w[1], v.pos.y);
    }
    for (d.turn) |t| for ([_]f32{ 1, 0, 0, 1 }, t) |a, b| try near(a, b);
}

test "skel2d: the normal of a vertex turns with its bone, a half turn flips it" {
    const f = try Fx.create("flip", "", 1, 0);
    defer f.destroy();
    f.step(2);
    var d = try f.vertices(1);
    defer d.deinit(alloc);
    for ([_]f32{ -1, 0, 0, -1 }, d.turn[2]) |a, b| try near(a, b);
}

test "skel2d: a bone follows the clip at the tick, not at the clock" {
    const f = try Fx.create("swing", "", 1, 0);
    defer f.destroy();
    f.step(30);
    const speed = f.skeleton(1).speed;
    const upper = f.skeleton(1).boneLocal("upper").?;
    try std.testing.expectApproxEqAbs(0.5 * speed, upper.angle(), 2e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5 * speed), f.skeleton(1).time, 1e-4);
}

test "skel2d: the graph blends two clips into the pose between them" {
    const f = try Fx.create("", "r/arm.animgraph", 1, 0);
    defer f.destroy();
    f.step(1);
    const g = f.world.get(anim.AnimGraph, f.arm(1)).?;
    const c = g.rt.compiled.?;
    g.setFloat(c.param("speed").?, 0.5);
    f.step(5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), f.skeleton(1).boneLocal("upper").?.angle(), 1e-3);
    g.setFloat(c.param("speed").?, 0);
    f.step(2);
    try std.testing.expectApproxEqAbs(@as(f32, 0), f.skeleton(1).boneLocal("upper").?.angle(), 1e-3);
    g.setFloat(c.param("speed").?, 1);
    f.step(2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), f.skeleton(1).boneLocal("upper").?.angle(), 1e-3);
}

fn run(threads: u32, hashes: *std.ArrayList(u64)) !void {
    const f = try Fx.create("swing", "r/arm.animgraph", 40, threads);
    defer f.destroy();
    f.step(1);
    const g = f.world.get(anim.AnimGraph, f.arm(3)).?;
    const c = g.rt.compiled.?;
    for (0..90) |i| {
        if (i == 20) g.setFloat(c.param("speed").?, 0.3);
        if (i == 50) g.setFloat(c.param("speed").?, 1);
        f.step(1);
        try hashes.append(alloc, skel2d.vertexHash(&f.world));
    }
}

test "skel2d: a replay skins the same vertices on every tick, with no workers and with several" {
    var a: std.ArrayList(u64) = .empty;
    defer a.deinit(alloc);
    var b: std.ArrayList(u64) = .empty;
    defer b.deinit(alloc);
    var c: std.ArrayList(u64) = .empty;
    defer c.deinit(alloc);
    try run(0, &a);
    try run(0, &b);
    try run(4, &c);
    try std.testing.expectEqualSlices(u64, a.items, b.items);
    try std.testing.expectEqualSlices(u64, a.items, c.items);
    try std.testing.expect(a.items[0] != a.items[60]);
}

test "skel2d: a saved scene resumes the animation bit for bit" {
    const f = try Fx.create("swing", "", 2, 0);
    defer f.destroy();
    f.step(17);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&f.world, &f.prefabs, &out.writer, .{});
    const text = try scene.loader_dupeZ(alloc, out.written());
    defer alloc.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, ".Skeleton2D") != null);

    var w2 = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w2.deinit();
    var p2 = scene.Prefabs.init(alloc, registry(), embedded().source());
    defer p2.deinit();
    anim.install(&w2, .{ .registry = registry(), .source = embedded().source() });
    skel2d.install(&w2, .{ .source = embedded().source() });
    var l2 = try scene.loadBytes(&w2, &p2, "s2.scene", text, .{});
    defer l2.deinit();
    f.step(1);
    w2.update(dt);
    try std.testing.expectEqual(skel2d.vertexHash(&f.world), skel2d.vertexHash(&w2));
}

test "skel2d: files that do not hold together are refused with a message" {
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    anim.install(&w, .{ .registry = registry(), .source = embedded().source() });
    skel2d.install(&w, .{ .source = embedded().source() });
    const as = w.resource(skel2d.Assets).?;
    for (bad_rigs) |b| {
        try std.testing.expectError(error.InvalidRig, as.load(b.path, ""));
        try std.testing.expect(std.mem.indexOf(u8, as.message(), b.message) != null);
    }
    try std.testing.expectError(error.InvalidClips, as.load("r/arm.skel2d", "r/bad.clips2d"));
    try std.testing.expect(std.mem.indexOf(u8, as.message(), "'nope'") != null);
    try std.testing.expectError(error.InvalidClips, as.load("r/arm.skel2d", "r/late.clips2d"));
    try std.testing.expectError(error.FileNotFound, as.load("r/none.skel2d", ""));
    const ok = try as.load("r/arm.skel2d", "r/arm.clips2d");
    try std.testing.expectEqual(ok, try as.load("r/arm.skel2d", "r/arm.clips2d"));
}

test "skel2d: a masked layer of the graph moves its bones and leaves the others to the layer below" {
    const f = try Fx.create("", "r/layers.animgraph", 1, 0);
    defer f.destroy();
    f.step(4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), f.skeleton(1).boneLocal("upper").?.angle(), 1e-3);
    const lower = f.skeleton(1).boneLocal("lower").?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.8 + 1.5707964), lower.angle(), 1e-3);
}

fn hitsThisTick(f: *Fx) u32 {
    var n: u32 = 0;
    for (f.world.resource(anim.AnimEvents).?.all()) |ev| {
        if (ev.kind == .graph_event and std.mem.eql(u8, ev.name, "hit") and ev.entity.toBits() == f.arm(1).toBits()) n += 1;
    }
    return n;
}

test "skel2d: a clip event of a 2D graph is in AnimEvents on the tick its key is crossed, as for a graph stepped on its own" {
    const f = try Fx.create("", "r/events.animgraph", 1, 0);
    defer f.destroy();
    const an = f.world.resource(anim.Anim).?;
    const c = try an.loadGraph("r/events.animgraph");
    const b = try anim.graph.Binding.fromDurations(alloc, c, &.{.{ .name = "idle", .duration = 1 }});
    defer b.deinit(alloc);
    var alone: anim.AnimGraph = .{};
    var want: u32 = 0;
    var t: u32 = 1;
    while (t < 120 and want == 0) : (t += 1) {
        anim.graph.step(&alone, c, b, dt);
        if (alone.rt.fired_n > 0) want = t;
    }
    try std.testing.expect(want > 0);
    var seen: u32 = 0;
    for (1..120) |i| {
        f.step(1);
        if (hitsThisTick(f) > 0 and seen == 0) seen = @intCast(i);
    }
    try std.testing.expectEqual(want, seen);
}

test "skel2d: a character has its first pose before its first tick, from a clip and from a graph" {
    const f = try Fx.create("bend", "", 1, 0);
    defer f.destroy();
    var d = try f.vertices(1);
    defer d.deinit(alloc);
    try near(7.5, d.vertices[0].pos.x);
    try near(-2.5, d.vertices[0].pos.y);
    const g = try Fx.create("", "r/layers.animgraph", 1, 0);
    defer g.destroy();
    var dg = try g.vertices(1);
    defer dg.deinit(alloc);
    try std.testing.expectEqual(@as(u32, 0), g.skeleton(1).rt.ticks);
    g.step(1);
    var after = try g.vertices(1);
    defer after.deinit(alloc);
    for (dg.vertices, after.vertices) |a, b| {
        try std.testing.expectApproxEqAbs(a.pos.x, b.pos.x, 0.05);
        try std.testing.expectApproxEqAbs(a.pos.y, b.pos.y, 0.05);
    }
}

const gfx = @import("gfx.zig");
const lights2d = @import("lights2d.zig");
const sprite2d = @import("sprite2d.zig");

fn expectLightsBeforeDraws(w: *ecs.World) !void {
    var lone = try ecs.World.init(alloc, .{ .threads = 0 });
    defer lone.deinit();
    lights2d.install(&lone);
    try std.testing.expectEqual(@as(usize, 2), w.render_hooks.items.len);
    try std.testing.expect(w.render_hooks.items[0] == lone.render_hooks.items[0]);
    const pos = @import("math.zig").v2(10, 20);
    _ = w.spawn(.{ tr.Transform2D{ .pos = pos }, tr.GlobalTransform2D{ .pos = pos }, lights2d.PointLight2D{} });
    gfx.lights.clearRetainingCapacity();
    ecs.runRenderHooks(1);
    try std.testing.expectEqual(@as(usize, 1), gfx.lights.items.len);
    gfx.lights.clearRetainingCapacity();
}

test "sprite2d: a world that installs only sprite2d gathers its 2D lights before its sprites draw" {
    const was = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was;
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    sprite2d.install(&w);
    try expectLightsBeforeDraws(&w);
}

test "skel2d: a world that installs only skel2d gathers its 2D lights before its skeletons draw" {
    const was = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was;
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    anim.install(&w, .{ .registry = registry(), .source = embedded().source() });
    skel2d.install(&w, .{ .source = embedded().source() });
    try expectLightsBeforeDraws(&w);
}
