const det = @import("../det.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const nav3d = @import("../nav3d/nav3d.zig");
const p3 = @import("../physics3d/physics3d.zig");
const std = @import("std");
const steering = @import("steering.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const alloc = std.testing.allocator;
const no_rot: m3.Quat = .{};
const dt: f32 = 1.0 / 60.0;
const agent_radius: f32 = 0.4;

const settings: nav3d.BakeSettings = .{ .cell_size = 0.1, .cell_height = 0.1, .agent_radius = agent_radius, .agent_height = 1.8, .max_climb = 0.3 };

fn bakeDoor(door: f32) !nav3d.BakeResult {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    const half = (10 - door * 0.5) * 0.5;
    try g.addBox(Vec3.v(-(door * 0.5 + half), 2, 0), no_rot, Vec3.v(half, 2, 0.2));
    try g.addBox(Vec3.v(door * 0.5 + half, 2, 0), no_rot, Vec3.v(half, 2, 0.2));
    return nav3d.bake(alloc, &g, settings);
}

const Result = struct {
    hash: u64 = 0,
    min_gap: f32 = std.math.inf(f32),
    arrived: u32 = 0,
    wall_depth: f32 = 0,
    last_arrival_tick: u32 = 0,
    through_door_at_once: u32 = 0,
};

fn runDoor(workers: u32, door: f32, ticks: u32) !Result {
    return runDoorInstalled(workers, door, ticks, .nav_first);
}

const InstallOrder = enum { nav_first, steering_first };

fn runDoorInstalled(workers: u32, door: f32, ticks: u32, order: InstallOrder) !Result {
    const baked = try bakeDoor(door);
    defer alloc.free(baked.blob);
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = workers, .link = null });
    defer w.deinit();
    switch (order) {
        .nav_first => {
            nav3d.install(&w);
            steering.install(&w, .{ .seed = 3 });
        },
        .steering_first => {
            steering.install(&w, .{ .seed = 3 });
            nav3d.install(&w);
        },
    }
    try nav3d.setBlob(&w, baked.blob);

    var ents: [9]ecs.Entity = undefined;
    for (0..6) |i| {
        const f: f32 = @floatFromInt(i);
        var n: nav3d.NavAgent3D = .{ .speed = 3, .stopping_distance = 0.4 };
        n.setGoal(.{ .point = Vec3.v((f - 2.5) * 1.6, 0, 7.5) });
        ents[i] = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v((f - 2.5) * 1.3, 0, -8 - (f * 0.3)) }, n, steering.SteerAgent{ .radius = agent_radius, .max_speed = 3.2 } });
    }
    for (0..3) |i| {
        const f: f32 = @floatFromInt(i);
        var n: nav3d.NavAgent3D = .{ .speed = 3, .stopping_distance = 0.4 };
        n.setGoal(.{ .point = Vec3.v((f - 1) * 1.8, 0, -7.5) });
        ents[6 + i] = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v((f - 1) * 1.8, 0, 8) }, n, steering.SteerAgent{ .radius = agent_radius, .max_speed = 3.2 } });
    }

    var res: Result = .{};
    var h: det.StateHash = .{};
    for (0..ticks) |tick| {
        w.update(dt);
        var arrived: u32 = 0;
        var in_door: u32 = 0;
        for (ents, 0..) |a, i| {
            const pa = w.get(tr.Transform3D, a).?.pos;
            h.update(pa);
            const na = w.get(nav3d.NavAgent3D, a).?;
            arrived += @intFromBool(na.state == .arrived);
            if (@abs(pa.z) < 1.5) in_door += 1;
            if (@abs(pa.z) < 0.2 + agent_radius * 0.5) res.wall_depth = @max(res.wall_depth, @abs(pa.x) - (door * 0.5 - 0.0));
            for (ents[i + 1 ..]) |b| {
                const pb = w.get(tr.Transform3D, b).?.pos;
                const dx = pa.x - pb.x;
                const dz = pa.z - pb.z;
                res.min_gap = @min(res.min_gap, @sqrt(dx * dx + dz * dz) - 2 * agent_radius);
            }
        }
        res.through_door_at_once = @max(res.through_door_at_once, in_door);
        if (arrived > res.arrived) res.last_arrival_tick = @intCast(tick);
        res.arrived = arrived;
    }
    res.hash = h.final();
    return res;
}

test "steering: nine agents with nav paths cross a door in both directions, without overlap and without a jam" {
    const r = try runDoor(0, 2.2, 3000);
    log.debug("steering: door min_gap={d:.3} arrived={d}/9 last_arrival_tick={d} most_near_door={d} wall_depth={d:.3}\n", .{ r.min_gap, r.arrived, r.last_arrival_tick, r.through_door_at_once, r.wall_depth });
    try std.testing.expectEqual(@as(u32, 9), r.arrived);
    try std.testing.expect(r.min_gap >= -0.05);
    try std.testing.expect(r.last_arrival_tick < 2400);
}

test "steering: the door crossing gives the same state for 0 and 4 workers and for two runs" {
    const a = try runDoor(0, 2.2, 1500);
    const b = try runDoor(0, 2.2, 1500);
    const c = try runDoor(4, 2.2, 1500);
    log.debug("steering: door state hash 0x{x:0>16}\n", .{a.hash});
    try std.testing.expectEqual(a.hash, b.hash);
    try std.testing.expectEqual(a.hash, c.hash);
    try std.testing.expectEqual(@as(u64, 0x79d3a82939983a44), a.hash);
}

test "steering: installing steering before nav3d gives the door crossing the same state" {
    const a = try runDoorInstalled(0, 2.2, 1500, .steering_first);
    try std.testing.expectEqual(@as(u64, 0x79d3a82939983a44), a.hash);
}

test "steering: a 3D agent with a body gets x and z from steering and keeps its y velocity" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    steering.install(&w, .{});
    const e = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 2, 0) },
        p3.Body3D{ .kind = .character, .velocity = Vec3.v(0, -4.5, 0) },
        steering.SteerAgent{},
        steering.SteerGoal{ .kind = .seek, .point = .{ .x = 20, .y = -20 } },
    });
    for (0..10) |_| w.update(dt);
    const b = w.get(p3.Body3D, e).?;
    try std.testing.expect(b.velocity.x > 1 and b.velocity.z < -1);
    try std.testing.expectEqual(@as(f32, -4.5), b.velocity.y);
    try std.testing.expectEqual(Vec3.v(0, 2, 0), w.get(tr.Transform3D, e).?.pos);
}

test "steering: 3D agents on different floors do not avoid each other" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    steering.install(&w, .{});
    const a = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-10, 0, 0) }, steering.SteerAgent{}, steering.SteerGoal{ .kind = .seek, .point = .{ .x = 10, .y = 0 } } });
    const b = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(10, 5, 0) }, steering.SteerAgent{}, steering.SteerGoal{ .kind = .seek, .point = .{ .x = -10, .y = 0 } } });
    for (0..300) |_| w.update(dt);
    try std.testing.expectEqual(@as(f32, 0), w.get(tr.Transform3D, a).?.pos.z);
    try std.testing.expectEqual(@as(f32, 0), w.get(tr.Transform3D, b).?.pos.z);
    try std.testing.expectEqual(@as(f32, 0), w.get(tr.Transform3D, a).?.pos.y);
    try std.testing.expectEqual(@as(f32, 5), w.get(tr.Transform3D, b).?.pos.y);
}
