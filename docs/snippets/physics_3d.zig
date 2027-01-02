const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const physics3d = e.physics3d;
const Transform3D = physics3d.Transform3D;
const Body3D = physics3d.Body3D;
const CharacterState3D = physics3d.CharacterState3D;
const dt: f32 = 1.0 / 60.0;

// ANCHOR: layers
const Layer = enum { world, player, crate, trigger, water };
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
        Body3D{},
        L.Collider3D{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    const hero = world.spawn(.{
        Transform3D{ .pos = .{ .y = 1 } },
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

// ANCHOR: forces
fn shove(world: *e.ecs.World, crate: e.ecs.Entity) void {
    const body = world.get(Body3D, crate).?;
    const top = world.get(Transform3D, crate).?.pos.add(.{ .y = 0.5 });
    body.addForceAt(.{ .force = .{ .x = 12000 }, .point = top });
    body.addTorque(.{ .y = 8000 });
}

fn kick(world: *e.ecs.World, crate: e.ecs.Entity) void {
    const corner = world.get(Transform3D, crate).?.pos.add(.{ .x = 0.5, .y = -0.5 });
    world.get(Body3D, crate).?.addImpulseAt(.{ .impulse = .{ .y = 3000 }, .point = corner });
}
// ANCHOR_END: forces

// ANCHOR: locks
fn spawnSled(world: *e.ecs.World) e.ecs.Entity {
    return world.spawn(.{
        Transform3D{ .pos = .{ .x = -8, .y = 0.5 } },
        Body3D{ .lock_rotation = .{ .x = true, .z = true } },
        L.Collider3D{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
}
// ANCHOR_END: locks

// ANCHOR: queries
fn groundBelow(world: *e.ecs.World, hero: e.ecs.Entity, from: physics3d.Vec3) ?physics3d.Hit {
    return physics3d.raycast(world, from, from.add(.{ .y = -20 }), L.mask(&.{.world}), .{ .ignore = hero });
}

fn cameraDistance(world: *e.ecs.World, hero: e.ecs.Entity, pivot: physics3d.Vec3, eye: physics3d.Vec3) f32 {
    return physics3d.cameraProbe(.{ .w = world, .from = pivot, .to = eye, .radius = 0.25, .mask = L.mask(&.{ .world, .crate }), .target = hero });
}
// ANCHOR_END: queries

// ANCHOR: camera
fn spawnLake(world: *e.ecs.World) e.ecs.Entity {
    return world.spawn(.{
        Transform3D{ .pos = .{ .y = -0.05 } },
        Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = .{ .x = 50, .y = 0.05, .z = 50 } }, .layer = .water },
    });
}

fn spawnOrbitCamera(world: *e.ecs.World, hero: e.ecs.Entity) e.ecs.Entity {
    physics3d.installCameraCollision(world);
    return world.spawn(.{
        Transform3D{},
        e.camera3d.Camera3D{},
        e.camera3d.CameraSwingArm3D{ .target = hero, .length = 6, .collision_layers = L.mask(&.{ .world, .water }).bits },
    });
}

fn dive(world: *e.ecs.World, camera: e.ecs.Entity) void {
    world.get(e.camera3d.CameraSwingArm3D, camera).?.collision_layers = L.mask(&.{.world}).bits;
}
// ANCHOR_END: camera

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
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), cameraDistance(&world, level.hero, .{ .x = -4, .y = 4 }, .{ .x = -4, .y = -2 }), 0.05);
}

test "3d physics: an orbit camera stays above a lake while its mask names water, and follows the hero under it after a dive" {
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var m = L.Matrix.none();
    m.collide(.player, .world);
    physics3d.install(&world, .{ .layers = m });
    _ = spawnLake(&world);
    const hero = world.spawn(.{Transform3D{ .pos = .{ .y = 1 } }});
    const camera = spawnOrbitCamera(&world, hero);
    const orbit = world.get(e.camera3d.CameraSwingArm3D, camera).?;
    orbit.pitch = std.math.degreesToRadians(@as(f32, -40));
    orbit.position_lag = .none;
    for (0..2) |_| world.update(dt);
    try std.testing.expect(e.camera3d.current(&world).pos.y > 0);
    dive(&world, camera);
    for (0..60) |_| world.update(dt);
    try std.testing.expect(e.camera3d.current(&world).pos.y < -1);
}

test "3d physics: a sled shoved at its top edge every tick slides and turns without tipping, and a kick lifts it" {
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    installPhysics(&world);
    _ = spawnLevel(&world);
    const sled = spawnSled(&world);
    for (0..30) |_| world.update(dt);
    for (0..60) |_| {
        shove(&world, sled);
        world.update(dt);
    }
    const t = world.get(Transform3D, sled).?;
    try std.testing.expect(t.pos.x > -7);
    try std.testing.expect(t.rot.rotate(.up).y > 0.999);
    try std.testing.expect(@abs(t.rot.y) > 0.1);
    kick(&world, sled);
    world.update(dt);
    try std.testing.expect(world.get(Body3D, sled).?.velocity.y > 2);
}
