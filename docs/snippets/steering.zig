const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const steering = e.steering;
const Transform2D = e.transform.Transform2D;
const Transform3D = e.transform.Transform3D;
const Vec2 = e.math.Vec2;
const dt: f32 = 1.0 / 60.0;

// ANCHOR: goal
fn spawnWalker(world: *e.ecs.World, start: Vec2, goal: Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = start },
        steering.SteerAgent{ .radius = 12, .max_speed = 90, .max_acceleration = 400 },
        steering.SteerGoal{ .kind = .arrive, .point = goal, .slowing_radius = 80, .stopping_distance = 6 },
    });
}
// ANCHOR_END: goal

// ANCHOR: desired
fn spawnDrifter(world: *e.ecs.World) e.ecs.Entity {
    return world.spawn(.{
        Transform3D{ .pos = .{ .y = 1.5 } },
        steering.SteerAgent{ .radius = 0.4, .max_speed = 2, .desired = .{ .x = 0, .y = 5 } },
    });
}
// ANCHOR_END: desired

test "steering: two agents on one line pass each other without touching and both arrive, and a 3D agent moves on the ground plane" {
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    // ANCHOR: install
    steering.install(&world, .{ .seed = 1 });
    // ANCHOR_END: install
    const a = spawnWalker(&world, .{ .x = 0, .y = 100 }, .{ .x = 400, .y = 100 });
    const b = spawnWalker(&world, .{ .x = 400, .y = 100 }, .{ .x = 0, .y = 100 });
    const drifter = spawnDrifter(&world);

    var closest: f32 = std.math.inf(f32);
    for (0..600) |_| {
        world.update(dt);
        closest = @min(closest, world.get(Transform2D, a).?.pos.dist(world.get(Transform2D, b).?.pos));
    }
    try std.testing.expect(closest >= 24 - 0.05);
    try std.testing.expect(world.get(steering.SteerGoal, a).?.arrived());
    try std.testing.expect(world.get(steering.SteerGoal, b).?.arrived());

    const p = world.get(Transform3D, drifter).?.pos;
    try std.testing.expectEqual(@as(f32, 1.5), p.y);
    try std.testing.expectEqual(@as(f32, 0), p.x);
    try std.testing.expectApproxEqAbs(@as(f32, 20), p.z, 0.5);
}
