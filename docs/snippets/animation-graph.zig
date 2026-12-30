const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const anim = e.anim;
const World = e.ecs.World;
const Entity = e.ecs.Entity;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
    .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" },
    .{ .path = "anim/hero.animgraph", .bytes = @embedFile("animation-graph.animgraph") },
    .{ .path = "anim/broken.animgraph", .bytes =
    \\.{
    \\    .version = 1,
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "Idle-loop" } } },
    \\        .{ .id = 2, .kind = .{ .layer = .{ .input = 1 } } },
    \\        .{ .id = 3, .kind = .{ .layer = .{ .input = 1 } } },
    \\        .{ .id = 4, .kind = .{ .output = .{ .layers = .{ 2, 3 } } } },
    \\    },
    \\    .output = 4,
    \\}
    },
};

// ANCHOR: game
const Params = struct { speed: anim.graph.ParamHandle, jump: anim.graph.ParamHandle };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        const c = try ctx.world.resource(anim.Anim).?.loadGraph("anim/hero.animgraph");
        ctx.world.insertResource(Params{ .speed = c.param("speed").?, .jump = c.param("jump").? });
    }
};

fn spawnHero(w: *World) Entity {
    return w.spawn(.{
        e.transform.Transform3D{},
        r3.Mesh3D{ .mesh = "hero.glb" },
        r3.Animator3D{},
        anim.AnimGraph{ .asset = "anim/hero.animgraph" },
    });
}

fn drive(w: *World, hero: Entity, speed: f32, jump: bool) void {
    const p = w.resource(Params).?;
    const g = w.get(anim.AnimGraph, hero).?;
    g.setFloat(p.speed, speed);
    if (jump) g.trigger(p.jump);
}

fn swung(w: *World, cursor: *e.ecs.Events(anim.Event).Cursor) bool {
    for (w.resource(e.ecs.Events(anim.Event)).?.read(cursor)) |ev| {
        if (ev.kind == .graph_event and std.mem.eql(u8, ev.name, "swing")) return true;
    }
    return false;
}
// ANCHOR_END: game

const options: e.app.Options = .{ .name = "animation-graph-doc", .files = &files, .assets = false, .audio = false };

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    h.ctx.assets.files.setRoot("assets/3d");
    return h;
}

fn state(w: *World, hero: Entity, buf: []u8) []const u8 {
    const c = w.resource(anim.Anim).?.loadGraph("anim/hero.animgraph") catch unreachable;
    var out = std.Io.Writer.fixed(buf);
    w.get(anim.AnimGraph, hero).?.statePath(c, &out) catch unreachable;
    return out.buffered();
}

test "animation graph: a trigger moves the machine to the jump state and its exit time brings it back" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnHero(w);
    var buf: [64]u8 = undefined;
    drive(w, hero, 3.2, false);
    h.tick(10);
    try std.testing.expectEqualStrings("ground", state(w, hero, &buf));
    drive(w, hero, 3.2, true);
    h.tick(5);
    try std.testing.expectEqualStrings("jump", state(w, hero, &buf));
    h.tick(240);
    try std.testing.expectEqualStrings("ground", state(w, hero, &buf));
}

test "animation graph: a clip event of a layer arrives as an anim.Event once the layer has weight" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnHero(w);
    const upper = (try w.resource(anim.Anim).?.loadGraph("anim/hero.animgraph")).param("upper").?;
    var fired = false;
    var cursor: e.ecs.Events(anim.Event).Cursor = .{};
    for (0..60) |_| {
        h.tick(1);
        fired = fired or swung(w, &cursor);
    }
    try std.testing.expect(!fired);
    w.get(anim.AnimGraph, hero).?.setFloat(upper, 1);
    for (0..240) |_| {
        h.tick(1);
        fired = fired or swung(w, &cursor);
    }
    try std.testing.expect(fired);
}

test "animation graph: the logic hash is the same for 0 and 4 workers" {
    var hashes: [2]u64 = undefined;
    for ([_]u32{ 0, 4 }, &hashes) |workers, *out| {
        var h = try e.app.Harness(Game).initWorkers(std.testing.allocator, options, workers);
        defer h.deinit();
        h.ctx.assets.files.setRoot("assets/3d");
        const w = h.ctx.world;
        const hero = spawnHero(w);
        for (0..120) |i| {
            drive(w, hero, @as(f32, @floatFromInt(i)) / 40, i == 60);
            h.tick(1);
        }
        var sh: e.math.det.StateHash = .{};
        w.get(anim.AnimGraph, hero).?.hashInto(&sh);
        out.* = sh.final();
    }
    try std.testing.expectEqual(hashes[0], hashes[1]);
}

test "animation graph format: a node with two parents is refused with the reason" {
    e.log.expectErr(.{});
    defer _ = e.log.endExpectedErr();
    var h = try open();
    defer h.deinit();
    const an = h.ctx.world.resource(anim.Anim).?;
    try std.testing.expectError(error.InvalidGraph, an.loadGraph("anim/broken.animgraph"));
    try std.testing.expect(std.mem.find(u8, an.diag.message(), "node 1 has more than one parent") != null);
}
