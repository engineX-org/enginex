const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const nav2d = @import("nav2d.zig");
const phys = @import("../physics2d/components.zig");
const std = @import("std");
const steering = @import("../steering/steering.zig");

const Vec2 = m.Vec2;
const Transform2D = phys.Transform2D;
const Body2D = phys.Body2D;
const alloc = std.testing.allocator;

const Layer = enum { world };
const Collider = phys.Collider2D(Layer);

const radius: f32 = 9;
const dt: f32 = 1.0 / 60.0;

fn wallBody(w: *ecs.World, o: nav2d.Obstacle) ecs.Entity {
    return w.spawn(.{ Transform2D{ .pos = o.pos, .rot = o.rot }, Body2D{ .kind = .static }, Collider{ .shape = o.shape, .layer = .world } });
}

fn buildRoom(w: *ecs.World, gap: f32) void {
    const g = nav2d.geometry;
    _ = wallBody(w, g.wall(0, 0, 400, 10));
    _ = wallBody(w, g.wall(0, 290, 400, 300));
    _ = wallBody(w, g.wall(0, 0, 10, 300));
    _ = wallBody(w, g.wall(390, 0, 400, 300));
    _ = wallBody(w, g.wall(190, 10, 210, 150 - gap / 2));
    _ = wallBody(w, g.wall(190, 150 + gap / 2, 210, 290));
    _ = wallBody(w, g.circle(100, 150, 20));
}

fn setup(w: *ecs.World) void {
    nav2d.install(w, .{});
    nav2d.bakeFrom(w, Layer);
    _ = w.spawn(.{nav2d.NavMesh2D{ .agent_radius = radius }});
}

fn walkTo(w: *ecs.World, agent: ecs.Entity, ticks: u32) void {
    var i: u32 = 0;
    while (i < ticks) : (i += 1) {
        w.update(dt);
        const na = w.get(nav2d.NavAgent2D, agent).?;
        const t = w.get(Transform2D, agent).?;
        t.pos = t.pos.add(na.desired_velocity.scale(dt));
        if (na.state == .arrived or na.state == .blocked) break;
    }
}

fn clearance(w: *ecs.World, agent: ecs.Entity, worst: *f32, obstacles: []const nav2d.Obstacle) void {
    const p = w.get(Transform2D, agent).?.pos;
    worst.* = @min(worst.*, nav2d.geometry.minSdf(obstacles, p));
}

fn obstaclesOf(w: *ecs.World, out: *std.ArrayList(nav2d.Obstacle)) !void {
    try nav2d.geometry.collectStatic(w, Layer, alloc, out);
}

test "nav2d: an agent walks through the door around a pillar and keeps its radius from the walls" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    buildRoom(&w, 40);
    setup(&w);
    var na: nav2d.NavAgent2D = .{ .speed = 120, .stopping_distance = 6, .corner_reach = 1 };
    na.setTarget(.{ .x = 350, .y = 150 });
    const agent = w.spawn(.{ Transform2D{ .pos = .{ .x = 40, .y = 150 } }, na });

    var obstacles: std.ArrayList(nav2d.Obstacle) = .empty;
    defer obstacles.deinit(alloc);
    try obstaclesOf(&w, &obstacles);
    var worst: f32 = std.math.inf(f32);
    var i: u32 = 0;
    while (i < 900) : (i += 1) {
        w.update(dt);
        const a = w.get(nav2d.NavAgent2D, agent).?;
        const t = w.get(Transform2D, agent).?;
        t.pos = t.pos.add(a.desired_velocity.scale(dt));
        clearance(&w, agent, &worst, obstacles.items);
        if (a.state == .arrived) break;
    }
    const a = w.get(nav2d.NavAgent2D, agent).?;
    try std.testing.expectEqual(nav2d.AgentState.arrived, a.state);
    try std.testing.expect(w.get(Transform2D, agent).?.pos.dist(.{ .x = 350, .y = 150 }) < 8);
    try std.testing.expect(worst >= radius - 0.1);
}

test "nav2d: a gap narrower than the agent blocks it and a gap just wide enough does not" {
    for ([_]struct { gap: f32, passes: bool }{ .{ .gap = 17, .passes = false }, .{ .gap = 19, .passes = true } }) |c| {
        var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
        defer w.deinit();
        buildRoom(&w, c.gap);
        setup(&w);
        var na: nav2d.NavAgent2D = .{ .speed = 120, .stopping_distance = 6 };
        na.setTarget(.{ .x = 350, .y = 60 });
        const agent = w.spawn(.{ Transform2D{ .pos = .{ .x = 40, .y = 60 } }, na });
        walkTo(&w, agent, 1200);
        const state = w.get(nav2d.NavAgent2D, agent).?.state;
        try std.testing.expectEqual(if (c.passes) nav2d.AgentState.arrived else nav2d.AgentState.blocked, state);
    }
}

test "nav2d: a door that closes and opens again bakes the mesh again and changes the way" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    buildRoom(&w, 40);
    setup(&w);
    var na: nav2d.NavAgent2D = .{ .speed = 120, .stopping_distance = 6 };
    na.setTarget(.{ .x = 350, .y = 150 });
    const agent = w.spawn(.{ Transform2D{ .pos = .{ .x = 40, .y = 60 } }, na });
    w.update(dt);
    const baked = nav2d.rebakeCount(&w);
    try std.testing.expectEqual(@as(u32, 1), baked);
    try std.testing.expectEqual(nav2d.PathStatus.found, w.get(nav2d.NavAgent2D, agent).?.rt.path.status);
    w.update(dt);
    try std.testing.expectEqual(baked, nav2d.rebakeCount(&w));

    const door = wallBody(&w, nav2d.geometry.wall(190, 130, 210, 170));
    w.update(dt);
    try std.testing.expectEqual(baked + 1, nav2d.rebakeCount(&w));
    walkTo(&w, agent, 1200);
    try std.testing.expectEqual(nav2d.AgentState.blocked, w.get(nav2d.NavAgent2D, agent).?.state);

    w.destroy(door);
    w.get(Transform2D, agent).?.pos = .{ .x = 40, .y = 60 };
    w.get(nav2d.NavAgent2D, agent).?.rt.has_path = false;
    walkTo(&w, agent, 1200);
    try std.testing.expectEqual(baked + 2, nav2d.rebakeCount(&w));
    try std.testing.expectEqual(nav2d.AgentState.arrived, w.get(nav2d.NavAgent2D, agent).?.state);
}

fn walkHash(workers: u32) !u64 {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = workers, .draw = null });
    defer w.deinit();
    buildRoom(&w, 30);
    setup(&w);
    var list: [8]ecs.Entity = undefined;
    for (&list, 0..) |*e, i| {
        var na: nav2d.NavAgent2D = .{ .speed = 90 + @as(f32, @floatFromInt(i)) * 7, .stopping_distance = 6 };
        na.setTarget(.{ .x = 350, .y = 40 + @as(f32, @floatFromInt(i)) * 30 });
        e.* = w.spawn(.{ Transform2D{ .pos = .{ .x = 40, .y = 40 + @as(f32, @floatFromInt(i)) * 30 } }, na });
    }
    var h = std.hash.Wyhash.init(0);
    var i: u32 = 0;
    while (i < 400) : (i += 1) {
        w.update(dt);
        for (list) |e| {
            const a = w.get(nav2d.NavAgent2D, e).?;
            const t = w.get(Transform2D, e).?;
            t.pos = t.pos.add(a.desired_velocity.scale(dt));
            h.update(std.mem.asBytes(&t.pos));
        }
    }
    return h.final();
}

test "nav2d: paths and agent positions are the same for 0, 1 and 4 workers and on a second run" {
    const a = try walkHash(0);
    try std.testing.expectEqual(a, try walkHash(0));
    try std.testing.expectEqual(a, try walkHash(1));
    try std.testing.expectEqual(a, try walkHash(4));
}

test "nav2d: a saved mesh loads back with the same paths, and damaged bytes are refused" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    buildRoom(&w, 40);
    setup(&w);
    var baked = try nav2d.bakeWorld(&w, Layer, alloc, .{ .agent_radius = radius });
    defer baked.deinit();
    const blob = try baked.save(alloc);
    defer alloc.free(blob);

    try nav2d.setBlob(&w, blob);
    var p: nav2d.Path = .{};
    try std.testing.expect(nav2d.findPath(&w, .{ .x = 40, .y = 60 }, .{ .x = 350, .y = 250 }, &p));
    try std.testing.expectEqual(nav2d.PathStatus.found, p.status);
    var q = try nav2d.Query.init(alloc, &baked);
    defer q.deinit();
    var p2: nav2d.Path = .{};
    q.findPath(.{ .x = 40, .y = 60 }, .{ .x = 350, .y = 250 }, &p2);
    try std.testing.expectEqualSlices(Vec2, p.slice(), p2.slice());

    try std.testing.expectError(error.BadBlob, nav2d.Mesh.load(alloc, blob[0 .. blob.len - 1]));
    try std.testing.expectError(error.BadBlob, nav2d.Mesh.load(alloc, blob[0..10]));
    const bad = try alloc.dupe(u8, blob);
    defer alloc.free(bad);
    bad[bad.len / 2] ^= 0x40;
    try std.testing.expectError(error.BadBlob, nav2d.Mesh.load(alloc, bad));
    bad[bad.len / 2] ^= 0x40;
    bad[0] ^= 1;
    try std.testing.expectError(error.BadBlob, nav2d.Mesh.load(alloc, bad));
}

test "nav2d: nearestPoint pulls a point out of a wall and a raycast stops at the wall" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    buildRoom(&w, 40);
    setup(&w);
    w.update(dt);
    const inside_wall = nav2d.nearestPoint(&w, .{ .x = 200, .y = 60 }).?;
    try std.testing.expect(inside_wall.x < 190 - radius + 0.5 and inside_wall.x > 190 - radius - 0.5);
    const hit = nav2d.raycast(&w, .{ .x = 40, .y = 60 }, .{ .x = 350, .y = 60 }).?;
    try std.testing.expect(@abs(hit.x - (190 - radius)) < 1.5);
    try std.testing.expect(nav2d.raycast(&w, .{ .x = 40, .y = 250 }, .{ .x = 150, .y = 250 }) == null);
}

test "nav2d: steering takes the desired velocity of the agent and every agent reaches the target through the door" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    buildRoom(&w, 40);
    setup(&w);
    steering.install(&w, .{ .seed = 1 });
    var list: [6]ecs.Entity = undefined;
    for (&list, 0..) |*e, i| {
        var na: nav2d.NavAgent2D = .{ .speed = 100, .stopping_distance = 30 };
        na.setTarget(.{ .x = 350, .y = 150 });
        e.* = w.spawn(.{
            Transform2D{ .pos = .{ .x = 40, .y = 50 + @as(f32, @floatFromInt(i)) * 40 } },
            steering.SteerAgent{ .radius = radius, .max_speed = 100, .max_acceleration = 600 },
            na,
        });
    }
    var i: u32 = 0;
    while (i < 1500) : (i += 1) w.update(dt);
    for (list) |e| {
        try std.testing.expectEqual(nav2d.AgentState.arrived, w.get(nav2d.NavAgent2D, e).?.state);
        try std.testing.expect(w.get(Transform2D, e).?.pos.x > 300);
    }
}

test "nav2d: the bake survives thousands of random overlapping and degenerate layouts" {
    const rep = nav2d.fuzz.run(alloc, 1, 1500);
    if (rep.failure) |f| {
        log.err("nav2d fuzz: seed {?d} failed with {s} after {d} cases\n", .{ rep.failed_seed, @errorName(f), rep.cases });
        nav2d.fuzz.describe(alloc, rep.failed_seed.?);
    }
    try std.testing.expect(rep.failure == null);
    try std.testing.expectEqual(@as(u32, 1500), rep.cases);
}
