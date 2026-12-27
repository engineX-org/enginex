const debug = @import("../debug.zig");
const det = @import("../det.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const phys = @import("../physics2d/components.zig");
const profile = @import("../profile.zig");
const std = @import("std");
const steering = @import("steering.zig");
const tr = @import("../transform.zig");

const Vec2 = m.Vec2;
const SteerAgent = steering.SteerAgent;
const SteerGoal = steering.SteerGoal;
const Transform2D = tr.Transform2D;
const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;

pub const Report = struct {
    min_gap: f32 = std.math.inf(f32),
    hash: u64 = 0,
    arrived: u32 = 0,
    last_moving: u32 = 0,
};

fn newWorld(workers: u32) !ecs.World {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = workers, .draw = null });
    steering.install(&w, .{ .seed = 7 });
    return w;
}

fn spawn2d(w: *ecs.World, pos: Vec2, goal: ?Vec2, agent: SteerAgent) ecs.Entity {
    const e = w.spawn(.{ Transform2D{ .pos = pos }, agent });
    if (goal) |g| w.add(e, SteerGoal{ .kind = .arrive, .point = g, .slowing_radius = 3, .stopping_distance = 0.3 });
    return e;
}

fn run2d(w: *ecs.World, ents: []const ecs.Entity, ticks: u32) Report {
    var rep: Report = .{};
    var h: det.StateHash = .{};
    for (0..ticks) |tick| {
        w.update(dt);
        for (ents, 0..) |a, i| {
            const pa = w.get(Transform2D, a).?.pos;
            const aa = w.get(SteerAgent, a).?;
            h.update(pa);
            h.update(aa.rt.out);
            h.update(aa.rt.safe);
            if (aa.rt.out.length() > 0.05) rep.last_moving = @intCast(tick);
            for (ents[i + 1 ..]) |b| {
                const pb = w.get(Transform2D, b).?.pos;
                const gap = pa.dist(pb) - aa.radius - w.get(SteerAgent, b).?.radius;
                rep.min_gap = @min(rep.min_gap, gap);
            }
        }
    }
    rep.hash = h.final();
    for (ents) |e| {
        if (w.get(SteerGoal, e)) |g| rep.arrived += @intFromBool(g.arrived());
    }
    return rep;
}

const Crossing = struct { ents: [16]ecs.Entity = undefined };

fn spawnCrossing(w: *ecs.World, at: Vec2) Crossing {
    var c: Crossing = .{};
    for (0..8) |i| {
        const f: f32 = @floatFromInt(i);
        const y = (f - 3.5) * 1.2;
        c.ents[i] = spawn2d(w, at.add(.{ .x = -10, .y = y }), at.add(.{ .x = 10, .y = y + 0.6 }), .{});
        c.ents[8 + i] = spawn2d(w, at.add(.{ .x = 10, .y = y + 0.6 }), at.add(.{ .x = -10, .y = y }), .{});
    }
    return c;
}

fn crossing(workers: u32, at: Vec2) !Report {
    var w = try newWorld(workers);
    defer w.deinit();
    const c = spawnCrossing(&w, at);
    return run2d(&w, &c.ents, 1200);
}

test "steering: two groups cross a corridor, keep their distance and all arrive" {
    const r = try crossing(0, .{});
    log.debug("steering: crossing min_gap={d:.4} arrived={d}/16 last_moving={d}\n", .{ r.min_gap, r.arrived, r.last_moving });
    try std.testing.expect(r.min_gap >= -0.02);
    try std.testing.expectEqual(@as(u32, 16), r.arrived);
}

test "steering: the same crossing far from the origin at negative coordinates keeps the distance too" {
    const r = try crossing(0, .{ .x = -30000, .y = -12000 });
    try std.testing.expect(r.min_gap >= -0.05);
    try std.testing.expectEqual(@as(u32, 16), r.arrived);
}

test "steering: without avoidance the same crossing overlaps, so the check above is sensitive" {
    var w = try newWorld(0);
    defer w.deinit();
    var ents: [16]ecs.Entity = undefined;
    for (0..8) |i| {
        const f: f32 = @floatFromInt(i);
        const y = (f - 3.5) * 1.2;
        ents[i] = spawn2d(&w, .{ .x = -10, .y = y }, .{ .x = 10, .y = y + 0.6 }, .{ .avoid = false });
        ents[8 + i] = spawn2d(&w, .{ .x = 10, .y = y + 0.6 }, .{ .x = -10, .y = y }, .{ .avoid = false });
    }
    const r = run2d(&w, &ents, 1200);
    try std.testing.expect(r.min_gap < -0.5);
}

test "steering: the state is the same for 0 and 4 workers and for two runs, and is pinned" {
    const a = try crossing(0, .{});
    const b = try crossing(0, .{});
    const c = try crossing(4, .{});
    const d = try crossing(9, .{});
    log.debug("steering: crossing state hash 0x{x:0>16}\n", .{a.hash});
    try std.testing.expectEqual(a.hash, b.hash);
    try std.testing.expectEqual(a.hash, c.hash);
    try std.testing.expectEqual(a.hash, d.hash);
    try std.testing.expectEqual(pinned_crossing_hash, a.hash);
}

const pinned_crossing_hash: u64 = 0x930ece6418fdc98a;

test "steering: arrive stops inside the stopping distance and does not oscillate" {
    var w = try newWorld(0);
    defer w.deinit();
    const goal = Vec2{ .x = 30, .y = 5 };
    const e = spawn2d(&w, .{ .x = 0, .y = 0 }, goal, .{});
    var inside_since: ?u32 = null;
    var prev_d: f32 = std.math.inf(f32);
    var reversals: u32 = 0;
    for (0..900) |tick| {
        w.update(dt);
        const p = w.get(Transform2D, e).?.pos;
        const d = p.dist(goal);
        if (d > prev_d + 1e-4 and inside_since == null) reversals += 1;
        prev_d = d;
        if (d <= 0.3 and inside_since == null) inside_since = @intCast(tick);
        if (inside_since != null) try std.testing.expect(d <= 0.3 + 1e-3);
    }
    try std.testing.expect(inside_since != null);
    try std.testing.expectEqual(@as(u32, 0), reversals);
    try std.testing.expect(w.get(SteerGoal, e).?.arrived());
    try std.testing.expectEqual(@as(f32, 0), w.get(SteerAgent, e).?.rt.out.length());
}

test "steering: arrive leaves again when the target moves away, and a seek overshoots where arrive does not" {
    var w = try newWorld(0);
    defer w.deinit();
    const target = w.spawn(.{Transform2D{ .pos = .{ .x = 10, .y = 0 } }});
    const e = spawn2d(&w, .{}, null, .{});
    var g: SteerGoal = .{ .kind = .arrive, .stopping_distance = 0.3 };
    g.goToEntity(target);
    w.add(e, g);
    for (0..600) |_| w.update(dt);
    try std.testing.expect(w.get(SteerGoal, e).?.arrived());
    w.get(Transform2D, target).?.pos = .{ .x = 10, .y = 8 };
    for (0..600) |_| w.update(dt);
    try std.testing.expect(w.get(Transform2D, e).?.pos.dist(.{ .x = 10, .y = 8 }) <= 0.3 + 1e-3);
    w.get(SteerGoal, e).?.goTo(.{ .x = -4, .y = 2 });
    try std.testing.expect(!w.get(SteerGoal, e).?.arrived());
    for (0..600) |_| w.update(dt);
    try std.testing.expect(w.get(SteerGoal, e).?.arrived());
    try std.testing.expect(w.get(Transform2D, e).?.pos.dist(.{ .x = -4, .y = 2 }) <= 0.3 + 1e-3);

    var w2 = try newWorld(0);
    defer w2.deinit();
    const s = spawn2d(&w2, .{}, null, .{});
    w2.add(s, SteerGoal{ .kind = .seek, .point = .{ .x = 10, .y = 0 } });
    var passed = false;
    for (0..300) |_| {
        w2.update(dt);
        if (w2.get(Transform2D, s).?.pos.x > 10.05) passed = true;
    }
    try std.testing.expect(passed);
}

fn headOn(workers: u32, offset: f32, speed: f32) !Report {
    var w = try newWorld(workers);
    defer w.deinit();
    const ents = [_]ecs.Entity{
        spawn2d(&w, .{ .x = -12, .y = 0 }, .{ .x = 12, .y = 0 }, .{ .max_speed = speed }),
        spawn2d(&w, .{ .x = 12, .y = offset }, .{ .x = -12, .y = offset }, .{ .max_speed = speed }),
    };
    const r = run2d(&w, &ents, 1500);
    return r;
}

test "steering: head-on pairs, even exactly on one line, pass each other and arrive" {
    for ([_]f32{ 0, 0.001, 0.2 }) |offset| {
        for ([_]f32{ 1.5, 3, 6 }) |speed| {
            const r = try headOn(0, offset, speed);
            log.debug("steering: head-on offset={d} speed={d} min_gap={d:.3} arrived={d}/2 last_moving={d}\n", .{ offset, speed, r.min_gap, r.arrived, r.last_moving });
            try std.testing.expectEqual(@as(u32, 2), r.arrived);
            try std.testing.expect(r.min_gap >= -0.02);
        }
    }
}

test "steering: four agents meeting at the centre from the four sides all get through" {
    var w = try newWorld(0);
    defer w.deinit();
    const dirs = [_]Vec2{ .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = -1, .y = 0 }, .{ .x = 0, .y = -1 } };
    var ents: [4]ecs.Entity = undefined;
    for (dirs, 0..) |d, i| ents[i] = spawn2d(&w, d.scale(-10), d.scale(10), .{});
    const r = run2d(&w, &ents, 1500);
    try std.testing.expectEqual(@as(u32, 4), r.arrived);
    try std.testing.expect(r.min_gap >= -0.02);
}

test "steering: an agent with more priority is deflected less than the one it meets" {
    var w = try newWorld(0);
    defer w.deinit();
    const heavy = spawn2d(&w, .{ .x = -12, .y = 0 }, .{ .x = 12, .y = 0 }, .{ .priority = 20 });
    const light = spawn2d(&w, .{ .x = 12, .y = 0 }, .{ .x = -12, .y = 0 }, .{ .priority = 1 });
    var heavy_dev: f32 = 0;
    var light_dev: f32 = 0;
    var min_gap: f32 = std.math.inf(f32);
    for (0..1500) |_| {
        w.update(dt);
        const ph = w.get(Transform2D, heavy).?.pos;
        const pl = w.get(Transform2D, light).?.pos;
        heavy_dev = @max(heavy_dev, @abs(ph.y));
        light_dev = @max(light_dev, @abs(pl.y));
        min_gap = @min(min_gap, ph.dist(pl) - 1.0);
    }
    log.debug("steering: priority 20 vs 1 deviation heavy={d:.3} light={d:.3} min_gap={d:.3}\n", .{ heavy_dev, light_dev, min_gap });
    try std.testing.expect(heavy_dev * 4 < light_dev);
    try std.testing.expect(min_gap >= -0.02);
    try std.testing.expect(w.get(SteerGoal, heavy).?.arrived() and w.get(SteerGoal, light).?.arrived());
}

test "steering: agents that do not share layers pass through each other" {
    var w = try newWorld(0);
    defer w.deinit();
    var ents: [2]ecs.Entity = undefined;
    ents[0] = spawn2d(&w, .{ .x = -12, .y = 0 }, .{ .x = 12, .y = 0 }, .{ .layers = 1, .mask = 1 });
    ents[1] = spawn2d(&w, .{ .x = 12, .y = 0 }, .{ .x = -12, .y = 0 }, .{ .layers = 2, .mask = 2 });
    const r = run2d(&w, &ents, 900);
    try std.testing.expect(r.min_gap < -0.9);
    try std.testing.expectEqual(@as(u32, 2), r.arrived);
}

test "steering: an agent that does not avoid is walked around by the one that does, which takes all the effort" {
    var w = try newWorld(0);
    defer w.deinit();
    const stubborn = spawn2d(&w, .{ .x = -12, .y = 0.3 }, .{ .x = 12, .y = 0.3 }, .{ .avoid = false });
    const polite = spawn2d(&w, .{ .x = 12, .y = 0 }, .{ .x = -12, .y = 0 }, .{});
    var min_gap: f32 = std.math.inf(f32);
    var stubborn_dev: f32 = 0;
    for (0..1500) |_| {
        w.update(dt);
        const a = w.get(Transform2D, stubborn).?.pos;
        stubborn_dev = @max(stubborn_dev, @abs(a.y - 0.3));
        min_gap = @min(min_gap, a.dist(w.get(Transform2D, polite).?.pos) - 1.0);
    }
    try std.testing.expect(stubborn_dev < 1e-3);
    try std.testing.expect(min_gap >= -0.05);
}

test "steering: wander is the same on every run and worker count and keeps moving" {
    const Out = struct { hash: u64, travelled: f32 };
    const f = struct {
        fn go(workers: u32) !Out {
            var w = try newWorld(workers);
            defer w.deinit();
            var ents: [20]ecs.Entity = undefined;
            for (&ents, 0..) |*e, i| {
                const f32i: f32 = @floatFromInt(i);
                e.* = spawn2d(&w, .{ .x = f32i * 3, .y = -f32i }, null, .{});
                w.add(e.*, SteerGoal{ .kind = .wander });
            }
            var h: det.StateHash = .{};
            var travelled: f32 = 0;
            for (0..600) |_| {
                w.update(dt);
                for (ents) |e| h.update(w.get(Transform2D, e).?.pos);
            }
            for (ents, 0..) |e, i| {
                const f32i: f32 = @floatFromInt(i);
                travelled += w.get(Transform2D, e).?.pos.dist(.{ .x = f32i * 3, .y = -f32i });
            }
            return .{ .hash = h.final(), .travelled = travelled };
        }
    }.go;
    const a = try f(0);
    const b = try f(0);
    const c = try f(5);
    try std.testing.expectEqual(a.hash, b.hash);
    try std.testing.expectEqual(a.hash, c.hash);
    try std.testing.expect(a.travelled > 20 * 5);
    try std.testing.expect(steering.noise(1, ecs.Entity.null_entity, 3) != steering.noise(1, ecs.Entity.null_entity, 4));
}

test "steering: with a body the safe velocity goes to the body and the transform is left to physics" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = w.spawn(.{ Transform2D{}, phys.Body2D{ .kind = .kinematic }, SteerAgent{}, SteerGoal{ .kind = .seek, .point = .{ .x = 100, .y = 0 } } });
    for (0..10) |_| w.update(dt);
    try std.testing.expect(w.get(phys.Body2D, e).?.velocity.x > 1);
    try std.testing.expectEqual(@as(f32, 0), w.get(Transform2D, e).?.pos.x);
}

test "steering: the desired velocity of an agent without a goal is followed, limited to the maximum speed" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = spawn2d(&w, .{}, null, .{ .max_speed = 2, .max_acceleration = 0, .desired = .{ .x = 50, .y = 0 } });
    w.update(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 2), w.get(SteerAgent, e).?.rt.out.x, 1e-4);
}

test "steering: a wide world of 300 agents keeps its grid capacity from tick to tick" {
    var w = try newWorld(2);
    defer w.deinit();
    var ents: [300]ecs.Entity = undefined;
    for (&ents, 0..) |*e, i| {
        const f: f32 = @floatFromInt(i);
        e.* = spawn2d(&w, .{ .x = f * 17 - 2000, .y = @as(f32, @floatFromInt((i * 31) % 700)) - 350 }, .{ .x = -f * 5, .y = 0 }, .{});
    }
    w.update(dt);
    const s = w.resource(steering.Steering).?;
    const cap = s.grid.cap_cells;
    for (0..30) |_| w.update(dt);
    try std.testing.expectEqual(cap, s.grid.cap_cells);
    try std.testing.expectEqual(@as(u32, 300), s.agents);
}

test {
    if (comptime profile.has3d) _ = @import("tests3d.zig");
}

fn dense(workers: u32, per_group: u32, spacing: f32, extra: SteerAgent) !Report {
    var w = try newWorld(workers);
    defer w.deinit();
    var ents: [128]ecs.Entity = undefined;
    var n: usize = 0;
    const rows = per_group / 2;
    for (0..per_group) |i| {
        const col: f32 = @floatFromInt(i / rows);
        const row: f32 = @floatFromInt(i % rows);
        const y = 350 + (row - @as(f32, @floatFromInt(rows)) * 0.5) * spacing;
        var a = extra;
        a.radius = 9;
        a.max_speed = 110;
        ents[n] = spawn2d(&w, .{ .x = 60 + col * spacing, .y = y }, .{ .x = 1140 - col * spacing, .y = y }, a);
        n += 1;
        ents[n] = spawn2d(&w, .{ .x = 1140 - col * spacing, .y = y + 3 }, .{ .x = 60 + col * spacing, .y = y + 3 }, a);
        n += 1;
    }
    return run2d(&w, ents[0..n], 1500);
}

test "steering: a dense crowd of 80 agents in 20 lanes crosses and every agent arrives" {
    const r = try dense(0, 40, 36, .{ .max_acceleration = 500, .max_neighbors = 16, .time_horizon = 2 });
    log.debug("steering: dense crowd min_gap={d:.3} arrived={d}/80\n", .{ r.min_gap, r.arrived });
    try std.testing.expectEqual(@as(u32, 80), r.arrived);
    try std.testing.expect(r.min_gap >= -0.18);
}

fn crowd(workers: u32) !u64 {
    var w = try newWorld(workers);
    defer w.deinit();
    for (0..3000) |i| {
        const x: f32 = @floatFromInt((i % 100) * 3);
        const y: f32 = @floatFromInt((i / 100) * 3);
        _ = spawn2d(&w, .{ .x = x, .y = y }, .{ .x = 300 - x, .y = 90 - y }, .{ .max_speed = 4 });
    }
    var h: det.StateHash = .{};
    for (0..120) |_| w.update(dt);
    var it = w.query(.{ Transform2D, SteerAgent }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(SteerAgent)) |t, a| {
            h.update(t.pos);
            h.update(a.rt.out);
        }
    }
    return h.final();
}

test "steering: a crowd of 3000 agents, more than one worker piece, gets the same state for 0, 3 and 9 workers" {
    const a = try crowd(0);
    try std.testing.expectEqual(a, try crowd(3));
    try std.testing.expectEqual(a, try crowd(9));
    try std.testing.expectEqual(a, try crowd(0));
}

test "steering: with the game flag every agent draws its radius, range and both velocities, and without it nothing is drawn" {
    if (!debug.compiled) return error.SkipZigTest;
    var shapes: debug.Shapes = .{};
    defer shapes.deinit();
    var list: ecs.RenderList = .{ .gpa = alloc, .debug = &shapes };
    defer list.deinit();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 2, .draw = &list });
    defer w.deinit();
    steering.install(&w, .{ .debug_draw = false });
    _ = spawn2d(&w, .{ .x = 0, .y = 0 }, .{ .x = 50, .y = 0 }, .{});
    _ = spawn2d(&w, .{ .x = 20, .y = 0 }, .{ .x = -30, .y = 0 }, .{});
    w.update(dt);
    try std.testing.expectEqual(@as(usize, 0), debug.lines(&w, .d2).len);
    w.resource(steering.Steering).?.debug_draw = true;
    w.update(dt);
    const per_agent = 2 * 32 + 2 * 3;
    try std.testing.expectEqual(@as(usize, 2 * per_agent), debug.lines(&w, .d2).len);
}

fn converge(workers: u32, starts: []const Vec2, target: Vec2, stop: f32, queue_after: f32) !Report {
    var w = try newWorld(workers);
    defer w.deinit();
    var ents: [32]ecs.Entity = undefined;
    for (starts, 0..) |pos, i| {
        ents[i] = w.spawn(.{
            Transform2D{ .pos = pos },
            SteerAgent{ .radius = 9, .max_speed = 110, .max_acceleration = 600, .time_horizon = 1.5, .max_neighbors = 8, .queue_after = queue_after },
            SteerGoal{ .kind = .arrive, .point = target, .slowing_radius = stop + 1, .stopping_distance = stop },
        });
    }
    return run2d(&w, ents[0..starts.len], 1500);
}

const corner_target = Vec2{ .x = 1180, .y = 590 };
const corner_starts = [_]Vec2{
    .{ .x = 60, .y = 60 },
    .{ .x = 60, .y = 360 },
    .{ .x = 1200, .y = 60 },
    .{ .x = 60, .y = 660 },
    .{ .x = 700, .y = 60 },
    .{ .x = 300, .y = 360 },
};

test "steering: six agents that arrive late at a target held by the others settle too" {
    const r = try converge(0, &corner_starts, corner_target, 28, 4);
    log.debug("steering: six on one target min_gap={d:.3} arrived={d}/6 last_moving={d}\n", .{ r.min_gap, r.arrived, r.last_moving });
    try std.testing.expectEqual(@as(u32, 6), r.arrived);
    try std.testing.expect(r.last_moving < 1200);
    try std.testing.expect(r.min_gap >= -0.2);
}

fn ring(comptime n: usize) [n]Vec2 {
    var out: [n]Vec2 = undefined;
    for (0..n) |i| {
        const a = m.tau * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        out[i] = corner_target.add(.{ .x = 320 * @cos(a), .y = 320 * @sin(a) });
    }
    return out;
}

test "steering: a crowd of 20 on one target that holds fewer settles, and 0 and 4 workers agree" {
    const starts = ring(20);
    const a = try converge(0, &starts, corner_target, 28, 4);
    const b = try converge(4, &starts, corner_target, 28, 4);
    log.debug("steering: crowd of 20 on one target min_gap={d:.3} arrived={d}/20 last_moving={d} hash 0x{x:0>16}\n", .{ a.min_gap, a.arrived, a.last_moving, a.hash });
    try std.testing.expectEqual(@as(u32, 20), a.arrived);
    try std.testing.expect(a.last_moving < 1200);
    try std.testing.expect(a.min_gap >= -0.2);
    try std.testing.expectEqual(a.hash, b.hash);
    const six0 = try converge(0, &corner_starts, corner_target, 28, 4);
    const six4 = try converge(4, &corner_starts, corner_target, 28, 4);
    try std.testing.expectEqual(six0.hash, six4.hash);
}

test "steering: a shorter queue_after settles the six agents sooner and a longer one later" {
    const quick = try converge(0, &corner_starts, corner_target, 28, 1);
    const normal = try converge(0, &corner_starts, corner_target, 28, 4);
    const slow = try converge(0, &corner_starts, corner_target, 28, 8);
    log.debug("steering: settled at tick quick={d} normal={d} slow={d} arrived {d} {d} {d}\n", .{ quick.last_moving, normal.last_moving, slow.last_moving, quick.arrived, normal.arrived, slow.arrived });
    try std.testing.expectEqual(@as(u32, 6), quick.arrived);
    try std.testing.expectEqual(@as(u32, 6), slow.arrived);
    try std.testing.expect(quick.last_moving < normal.last_moving);
    try std.testing.expect(normal.last_moving < slow.last_moving);
}
