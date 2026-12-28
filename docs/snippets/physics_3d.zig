const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const physics3d = e.physics3d;
const Transform3D = physics3d.Transform3D;
const PrevTransform3D = physics3d.PrevTransform3D;
const Body3D = physics3d.Body3D;
const CharacterState3D = physics3d.CharacterState3D;
const dt: f32 = 1.0 / 60.0;

// ANCHOR: layers
const Layer = enum { world, player, crate, trigger };
const L = physics3d.Layers(Layer);

fn installPhysics(world: *e.ecs.World) void {
    var m = L.Matrix.none();
    m.collide(.player, .world);
    m.collide(.crate, .world);
    m.collide(.player, .crate);
    m.collide(.player, .trigger);
    physics3d.install(world, .{ .layers = m });
}
// ANCHOR_END: layers

// ANCHOR: script
const Zone = struct {
    entered: u32 = 0,

    pub fn onTriggerEnter(self: *Zone, go: e.ecs.GameObject, other: e.ecs.GameObject) void {
        _ = go;
        _ = other;
        self.entered += 1;
    }
};
// ANCHOR_END: script

const Level = struct { crate: e.ecs.Entity, hero: e.ecs.Entity, zone: e.ecs.Entity };

// ANCHOR: spawn
fn spawnLevel(world: *e.ecs.World) Level {
    _ = world.spawn(.{
        Transform3D{ .pos = .{ .y = -0.5 } },
        Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = .{ .x = 50, .y = 0.5, .z = 50 } }, .layer = .world },
    });
    const crate = world.spawn(.{
        Transform3D{ .pos = .{ .x = -4, .y = 3 } },
        PrevTransform3D{},
        Body3D{},
        L.Collider3D{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    const hero = world.spawn(.{
        Transform3D{ .pos = .{ .y = 1 } },
        PrevTransform3D{},
        Body3D{ .kind = .character },
        CharacterState3D{ .max_slope_deg = 45 },
        L.Collider3D{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } }, .offset = .{ .y = 0.8 }, .layer = .player },
    });
    const zone = world.spawn(.{
        Transform3D{ .pos = .{ .x = 4, .y = 1 } },
        Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = .{ .x = 1, .y = 1, .z = 1 } }, .layer = .trigger, .is_trigger = true },
        Zone{},
    });
    return .{ .crate = crate, .hero = hero, .zone = zone };
}
// ANCHOR_END: spawn

// ANCHOR: walk
fn walk(world: *e.ecs.World, hero: e.ecs.Entity, speed_x: f32) void {
    const body = world.get(Body3D, hero).?;
    const ground = world.get(CharacterState3D, hero).?;
    body.velocity.x = speed_x;
    if (ground.on_floor) body.velocity.y = 0 else body.velocity.y -= 9.81 * dt;
}
// ANCHOR_END: walk

// ANCHOR: queries
fn groundBelow(world: *e.ecs.World, hero: e.ecs.Entity, from: physics3d.Vec3) ?physics3d.Hit {
    return physics3d.raycast(world, from, from.add(.{ .y = -20 }), L.mask(&.{.world}), .{ .ignore = hero });
}

fn cameraDistance(world: *e.ecs.World, pivot: physics3d.Vec3, eye: physics3d.Vec3) f32 {
    return physics3d.cameraProbe(world, pivot, eye, 0.25);
}
// ANCHOR_END: queries

test "3d physics: a crate falls onto the floor, the character lands and walks into a trigger, and the queries see the level" {
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    installPhysics(&world);
    const level = spawnLevel(&world);

    for (0..180) |_| {
        walk(&world, level.hero, 0);
        world.update(dt);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), world.get(Transform3D, level.crate).?.pos.y, 0.05);
    try std.testing.expect(world.get(CharacterState3D, level.hero).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 0), world.get(Transform3D, level.hero).?.pos.y, 0.03);
    try std.testing.expectEqual(@as(u32, 0), physics3d.unbuiltShapes(&world));

    for (0..120) |_| {
        walk(&world, level.hero, 3);
        world.update(dt);
    }
    try std.testing.expectEqual(@as(u32, 1), world.get(Zone, level.zone).?.entered);

    const hit = groundBelow(&world, level.hero, .{ .x = 10, .y = 5 }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0), hit.point.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), cameraDistance(&world, .{ .x = -4, .y = 4 }, .{ .x = -4, .y = -2 }), 0.05);
}
