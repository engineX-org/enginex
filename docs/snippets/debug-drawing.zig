const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const m = e.math;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

// ANCHOR: draw
fn drawProbe(world: *ecs.World, pos: Vec3, velocity: Vec3, bounds: m3.Aabb) void {
    const dbg = e.debug.of(world);
    dbg.line(pos, pos.add(Vec3.v(0, 1, 0)), .{ .color = .rgb(1, 0, 0) });
    dbg.arrow(pos, pos.add(velocity), .{});
    dbg.box(bounds, .{ .depth_test = false });
    dbg.orientedBox(pos, Vec3.v(0.5, 0.5, 0.5), m3.Quat.identity, .{ .ticks = 60 });
    dbg.sphere(pos, 2, .{});
    dbg.circle2d(m.v2(40, 30), 24, .{});
}
// ANCHOR_END: draw

// ANCHOR: system
const Agent = struct { pos: Vec3 };

fn drawAgent(d: e.debug.Draw, agent: *const Agent) void {
    d.cross(agent.pos, 0.5, .{});
}

fn drawAgents(q: ecs.Query(.{Agent}), list: ecs.Res(e.debug.List)) void {
    q.parEachCtx(list.get().from(), drawAgent);
}

fn installAgents(world: *ecs.World) void {
    e.debug.install(world);
    world.addSystem(.update, drawAgents);
}
// ANCHOR_END: system

// ANCHOR: overlay
pub const Game = struct {
    pub fn editorOverlay(_: *Game, world: *ecs.World) void {
        const d = e.debug.of(world);
        _ = e.nav3d.drawMesh(world, d, .{});
    }
};
// ANCHOR_END: overlay

test "debug drawing: shapes land in the world's list, and a world no run draws gets none" {
    if (!e.debug.compiled) return error.SkipZigTest;
    _ = &Game.editorOverlay;
    var shapes: e.debug.Shapes = .{};
    defer shapes.deinit();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .debug = &shapes };
    defer link.deinit();
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = &link });
    defer world.deinit();
    const bounds: m3.Aabb = .{ .min = Vec3.v(0, 0, 0), .max = Vec3.v(1, 1, 1) };
    drawProbe(&world, Vec3.v(0, 0, 0), Vec3.v(1, 0, 0), bounds);
    try std.testing.expect(e.debug.lines(&world, .d3).len > 12);
    try std.testing.expect(e.debug.lines(&world, .d2).len > 0);

    var scratch = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer scratch.deinit();
    drawProbe(&scratch, Vec3.v(0, 0, 0), Vec3.v(1, 0, 0), bounds);
    try std.testing.expectEqual(@as(usize, 0), e.debug.lines(&scratch, .d3).len);

    shapes.enabled = false;
    e.debug.clear(&world);
    drawProbe(&world, Vec3.v(0, 0, 0), Vec3.v(1, 0, 0), bounds);
    try std.testing.expectEqual(@as(usize, 0), e.debug.lines(&world, .d3).len);
}

test "debug drawing: a parallel system gives the same list for 0 and 4 workers" {
    if (!e.debug.compiled) return error.SkipZigTest;
    var counts: [2]usize = undefined;
    for ([_]u32{ 0, 4 }, 0..) |threads, i| {
        var shapes: e.debug.Shapes = .{};
        defer shapes.deinit();
        var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .debug = &shapes };
        defer link.deinit();
        var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = threads, .link = &link });
        defer world.deinit();
        installAgents(&world);
        for (0..3000) |n| _ = world.spawn(.{Agent{ .pos = Vec3.v(@floatFromInt(n), 0, 0) }});
        world.update(1.0 / 60.0);
        counts[i] = e.debug.lines(&world, .d3).len;
    }
    try std.testing.expectEqual(@as(usize, 3000 * 3), counts[0]);
    try std.testing.expectEqual(counts[0], counts[1]);
}
