//! Tests of the 3D physics layer, through the public API only: components in, `world.update`,
//! components, events and queries out. Names start with "physics3d:" so `zig build test-physics3d`
//! can run just these.
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const math = @import("../math.zig");
const p3 = @import("physics3d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const stm = @import("sokol").time;
const terrain = @import("../render3d/terrain.zig");

const World = ecs.World;
const Entity = ecs.Entity;
const GameObject = ecs.GameObject;
const Vec3 = p3.Vec3;
const Quat = p3.Quat;
const alloc = std.testing.allocator;

const Transform3D = p3.Transform3D;
const PrevTransform3D = p3.PrevTransform3D;
const Body3D = p3.Body3D;
const CharacterState3D = p3.CharacterState3D;

const Layer = enum { world, player, crate, trigger, ghost };
const L = p3.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider3D;

const dt: f32 = 1.0 / 60.0;
const gravity: f32 = 9.81;

/// `std.testing.expect` that says which line failed.
fn ex(src: std.lang.SourceLocation, ok: bool) !void {
    if (!ok) {
        log.err("expectation failed at line {d}\n", .{src.line});
        return error.TestUnexpectedResult;
    }
}

fn matrix() L.Matrix {
    var mx = L.Matrix.none();
    mx.collide(.player, .world);
    mx.collide(.crate, .world);
    mx.collide(.crate, .crate);
    mx.collide(.player, .crate);
    mx.collide(.player, .trigger);
    mx.collide(.crate, .trigger);
    return mx;
}

fn newWorld(threads: u32) !World {
    var w = try World.init(.{ .gpa = alloc, .threads = threads, .link = null });
    p3.install(&w, .{ .layers = matrix() });
    return w;
}

fn tick(w: *World, n: usize) void {
    for (0..n) |_| w.update(dt);
}

fn pos(w: *World, e: Entity) Vec3 {
    return w.get(Transform3D, e).?.pos;
}

fn phys(w: *World) *p3.Physics3D {
    return w.resource(p3.Physics3D).?;
}

fn spawnStatic(o: struct { w: *World, x: f32, y: f32, z: f32, hx: f32, hy: f32, hz: f32, layer: Layer }) Entity {
    return o.w.spawn(.{
        Transform3D{ .pos = .{ .x = o.x, .y = o.y, .z = o.z } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = o.hx, .y = o.hy, .z = o.hz } }, .layer = o.layer },
    });
}

fn spawnBox(o: struct { w: *World, x: f32, y: f32, z: f32, half: f32, layer: Layer }) Entity {
    return o.w.spawn(.{
        Transform3D{ .pos = .{ .x = o.x, .y = o.y, .z = o.z } },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = o.half, .y = o.half, .z = o.half } }, .layer = o.layer },
    });
}

/// A flat floor with its top at y = 0.
fn spawnFloor(w: *World) Entity {
    return spawnStatic(.{ .w = w, .x = 0, .y = -0.5, .z = 0, .hx = 60, .hy = 0.5, .hz = 60, .layer = .world });
}

/// A slab whose top surface rises from (x0, 0) at `deg` degrees towards +x, `len` long.
fn spawnRamp(w: *World, x0: f32, deg: f32, len: f32) Entity {
    const th = std.math.degreesToRadians(deg);
    const half_t: f32 = 0.1;
    const cx = x0 + @cos(th) * len / 2 + @sin(th) * half_t;
    const cy = @sin(th) * len / 2 - @cos(th) * half_t;
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = cx, .y = cy }, .rot = Quat.axisAngle(.{ .z = 1 }, th) },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = len / 2, .y = half_t, .z = 3 } }, .layer = .world },
    });
}

/// A character 1.6 m tall and 0.6 m wide whose origin is the feet.
fn spawnHero(w: *World, x: f32, y: f32, z: f32) Entity {
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = x, .y = y, .z = z } },
        Body3D{ .kind = .character },
        CharacterState3D{},
        Collider{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } }, .offset = .{ .y = 0.8 }, .layer = .player },
    });
}

/// Gravity and a walking velocity, as game code would apply them before the tick.
fn drive(w: *World, e: Entity, vx: f32, vz: f32) void {
    const b = w.get(Body3D, e).?;
    b.velocity.x = vx;
    b.velocity.z = vz;
    b.velocity.y -= gravity * dt;
}

fn state(w: *World, e: Entity) CharacterState3D {
    return w.get(CharacterState3D, e).?.*;
}

fn walk(w: *World, e: Entity, vx: f32, vz: f32, ticks: usize) void {
    for (0..ticks) |_| {
        drive(w, e, vx, vz);
        w.update(dt);
    }
}

// ---------------------------------------------------------------------------------- bodies

test "physics3d: a dynamic box falls onto a static floor and rests on it" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const box = spawnBox(.{ .w = &w, .x = 0, .y = 3, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 240);
    const p = pos(&w, box);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p.y, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0), w.get(Body3D, box).?.velocity.y, 0.05);
    // Falls asleep and stays put.
    tick(&w, 120);
    try std.testing.expectEqual(@as(usize, 0), phys(&w).awakeBodyCount());
}

test "physics3d: a stack of boxes stays standing" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    var tops: [5]Entity = undefined;
    for (&tops, 0..) |*t, i| t.* = spawnBox(.{ .w = &w, .x = 0, .y = 0.5 + @as(f32, @floatFromInt(i)) * 1.02, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 300);
    for (tops, 0..) |t, i| {
        const p = pos(&w, t);
        try std.testing.expectApproxEqAbs(0.5 + @as(f32, @floatFromInt(i)), p.y, 0.1);
        try std.testing.expectApproxEqAbs(@as(f32, 0), p.x, 0.05);
    }
}

test "physics3d: layers decide which bodies touch" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    // `ghost` collides with nothing: it falls through the floor. `crate` stops on it.
    const ghost = spawnBox(.{ .w = &w, .x = -3, .y = 3, .z = 0, .half = 0.5, .layer = .ghost });
    const crate = spawnBox(.{ .w = &w, .x = 3, .y = 3, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 240);
    try ex(@src(), pos(&w, ghost).y < -5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), pos(&w, crate).y, 0.05);
}

test "physics3d: a kinematic body carries a crate and pushes it" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const plat = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 0.25, .z = 0 } },
        Body3D{ .kind = .kinematic, .velocity = .{ .x = 2 } },
        Collider{ .shape = .{ .box = .{ .x = 2, .y = 0.25, .z = 2 } }, .layer = .world },
    });
    const crate = spawnBox(.{ .w = &w, .x = 0, .y = 1.0, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 120);
    try std.testing.expectApproxEqAbs(@as(f32, 4), pos(&w, plat).x, 0.01);
    // Friction drags the crate along with the platform.
    try ex(@src(), pos(&w, crate).x > 1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), pos(&w, crate).y, 0.1);
}

test "physics3d: setting Body3D.velocity on a dynamic body launches it" {
    var w = try newWorld(0);
    defer w.deinit();
    const box = spawnBox(.{ .w = &w, .x = 0, .y = 10, .z = 0, .half = 0.5, .layer = .crate });
    w.get(Body3D, box).?.velocity = .{ .x = 6 };
    tick(&w, 60);
    try std.testing.expectApproxEqAbs(@as(f32, 6), pos(&w, box).x, 0.2);
    try ex(@src(), w.get(Body3D, box).?.velocity.y < -9);
}

test "physics3d: a body keeps its rotation and spins with angular velocity" {
    var w = try newWorld(0);
    defer w.deinit();
    p3.Physics3D.setGravity(phys(&w), .{});
    const e = w.spawn(.{
        Transform3D{ .pos = .{ .y = 5 } },
        Body3D{ .angular_velocity = .{ .y = 1.5 }, .angular_damping = 0 },
        Collider{ .shape = .{ .sphere = 0.5 }, .layer = .crate },
    });
    tick(&w, 60);
    const r = w.get(Transform3D, e).?.rot;
    // One radian per 0.667 s around y: the angle after 1 s is 1.5 rad.
    const angle = 2 * std.math.atan2(r.y, r.w);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), angle, 0.05);
}

test "physics3d: lock_rotation on every axis keeps a crate upright when it is hit off center" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const e = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 0.5 } },
        Body3D{ .lock_rotation = .all },
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    const b = w.get(Body3D, e).?;
    b.velocity = .{ .x = 8 };
    b.angular_velocity = .{ .z = 5 };
    tick(&w, 60);
    const r = w.get(Transform3D, e).?.rot;
    try std.testing.expectApproxEqAbs(@as(f32, 1), @abs(r.w), 0.001);
}

test "physics3d: removing the body component or the entity removes the Jolt body" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const a = spawnBox(.{ .w = &w, .x = 0, .y = 1, .z = 0, .half = 0.5, .layer = .crate });
    const b = spawnBox(.{ .w = &w, .x = 3, .y = 1, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 2);
    try std.testing.expectEqual(@as(usize, 3), phys(&w).bodyCount());
    w.destroy(a);
    var cmd = w.commands();
    cmd.remove(b, Body3D);
    tick(&w, 2);
    try std.testing.expectEqual(@as(usize, 1), phys(&w).bodyCount());
}

test "physics3d: teleport moves a body without sweeping and without interpolating" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const box = spawnBox(.{ .w = &w, .x = 0, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 5);
    p3.teleport(&w, box, .{ .x = 20, .y = 4, .z = -7 }, null);
    try ex(@src(), w.get(PrevTransform3D, box).?.pos.x == 20);
    w.update(dt);
    const p = pos(&w, box);
    try std.testing.expectApproxEqAbs(@as(f32, 20), p.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, -7), p.z, 0.01);
    try ex(@src(), p.y > 3.9);

    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 0, 0, 10);
    p3.teleport(&w, hero, .{ .x = -9, .y = 0, .z = 4 }, null);
    walk(&w, hero, 0, 0, 5);
    try std.testing.expectApproxEqAbs(@as(f32, -9), pos(&w, hero).x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 4), pos(&w, hero).z, 0.01);
    try ex(@src(), state(&w, hero).on_floor);
}

test "physics3d: interpolation poses lie between the last two ticks" {
    var w = try newWorld(0);
    defer w.deinit();
    const box = spawnBox(.{ .w = &w, .x = 0, .y = 20, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 30);
    const prev = w.get(PrevTransform3D, box).?.*;
    const cur = w.get(Transform3D, box).?.*;
    const mid = Transform3D.interpolate(prev, cur, 0.5);
    try ex(@src(), prev.valid);
    try ex(@src(), mid.pos.y < prev.pos.y and mid.pos.y > cur.pos.y);
}

// ---------------------------------------------------------------------------------- shapes

test "physics3d: sphere, capsule, cylinder, hull and triangle mesh shapes collide" {
    var w = try newWorld(0);
    defer w.deinit();
    // A mesh floor: two triangles, 40 m square, top at y = 0, counter-clockwise from above.
    const vs = [_]Vec3{ .{ .x = -20, .z = -20 }, .{ .x = 20, .z = -20 }, .{ .x = 20, .z = 20 }, .{ .x = -20, .z = 20 } };
    const is = [_]u32{ 0, 2, 1, 0, 3, 2 };
    const floor_mesh = p3.addMesh(&w, &vs, &is);
    _ = w.spawn(.{ Transform3D{}, Body3D{ .kind = .static }, Collider{ .shape = .{ .mesh = floor_mesh }, .layer = .world } });
    // A pyramid hull: apex on top.
    const pv = [_]Vec3{ .{ .x = -1, .z = -1 }, .{ .x = 1, .z = -1 }, .{ .x = 1, .z = 1 }, .{ .x = -1, .z = 1 }, .{ .y = 1.5 } };
    const hull_mesh = p3.addMesh(&w, &pv, &.{});

    const shapes = [_]p3.Shape{
        .{ .sphere = 0.4 },
        .{ .capsule = .{ .half_height = 0.3, .radius = 0.3 } },
        .{ .cylinder = .{ .half_height = 0.4, .radius = 0.5 } },
        .{ .convex_hull = hull_mesh },
    };
    var es: [shapes.len]Entity = undefined;
    for (shapes, 0..) |s, i| {
        es[i] = w.spawn(.{
            Transform3D{ .pos = .{ .x = @as(f32, @floatFromInt(i)) * 4 - 6, .y = 2 } },
            Body3D{},
            Collider{ .shape = s, .layer = .crate },
        });
    }
    tick(&w, 300);
    for (es) |e| {
        const p = pos(&w, e);
        try ex(@src(), p.y > -0.05 and p.y < 1.0);
        try ex(@src(), @abs(w.get(Body3D, e).?.velocity.y) < 0.1);
    }
    // A sphere rests on its radius.
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), pos(&w, es[0]).y, 0.05);
}

test "physics3d: a hull of collinear points is reported and skipped, not a crash" {
    var w = try newWorld(0);
    defer w.deinit();
    const flat = [_]Vec3{ .{ .x = 0 }, .{ .x = 1 }, .{ .x = 2 }, .{ .x = 3 } };
    const m = p3.addMesh(&w, &flat, &.{});
    const e = w.spawn(.{ Transform3D{}, Body3D{}, Collider{ .shape = .{ .convex_hull = m }, .layer = .crate } });
    tick(&w, 3);
    try ex(@src(), w.get(Body3D, e).?.rt.failed);
    try std.testing.expectEqual(@as(usize, 0), phys(&w).bodyCount());
}

// ---------------------------------------------------------------------------------- characters

test "physics3d: a character lands, stands on the floor and reports the ground" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = spawnFloor(&w);
    const hero = spawnHero(&w, 0, 1.5, 0);
    var landed_at: ?usize = null;
    for (0..120) |i| {
        drive(&w, hero, 0, 0);
        w.update(dt);
        if (landed_at == null and state(&w, hero).on_floor) landed_at = i;
    }
    try ex(@src(), landed_at != null);
    const s = state(&w, hero);
    try ex(@src(), s.on_floor and !s.on_wall and !s.on_ceiling);
    try std.testing.expectEqual(p3.GroundState.on_ground, s.ground);
    try ex(@src(), s.floor_entity.eql(floor));
    try std.testing.expectApproxEqAbs(@as(f32, 1), s.floor_normal.y, 0.01);
    try std.testing.expectEqual(@as(f32, 0), s.air_time);
    try std.testing.expectApproxEqAbs(@as(f32, 0), pos(&w, hero).y, 0.03);
    // Standing still, gravity does not pile up in the velocity.
    try ex(@src(), @abs(w.get(Body3D, hero).?.velocity.y) < 0.2);
}

test "physics3d: air_time counts the time since the ground was left (coyote time)" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 0, 0, 20);
    try ex(@src(), state(&w, hero).on_floor);
    // Jump.
    w.get(Body3D, hero).?.velocity.y = 6;
    var air: f32 = 0;
    for (0..30) |_| {
        drive(&w, hero, 0, 0);
        w.update(dt);
        air = state(&w, hero).air_time;
    }
    try ex(@src(), !state(&w, hero).on_floor);
    try ex(@src(), air > 0.3 and air < 0.6);
    try std.testing.expectEqual(p3.GroundState.in_air, state(&w, hero).ground);
    walk(&w, hero, 0, 0, 90);
    try ex(@src(), state(&w, hero).on_floor);
    try std.testing.expectEqual(@as(f32, 0), state(&w, hero).air_time);
}

test "physics3d: a character walks into a wall and slides along it" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = spawnStatic(.{ .w = &w, .x = 5, .y = 1.5, .z = 0, .hx = 0.5, .hy = 1.5, .hz = 10, .layer = .world }); // wall, face at x = 4.5
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 3, 1, 150);
    const s = state(&w, hero);
    try ex(@src(), s.on_wall);
    try ex(@src(), s.wall_normal.x < -0.9);
    try std.testing.expectApproxEqAbs(@as(f32, 4.5 - 0.3 - 0.02), pos(&w, hero).x, 0.05);
    // The z part of the walk continues along the wall.
    try ex(@src(), pos(&w, hero).z > 2);
    try ex(@src(), w.get(Body3D, hero).?.velocity.x > -0.01 and w.get(Body3D, hero).?.velocity.x < 0.01);
}

test "physics3d: a character walks up a gentle slope and stops at a steep one" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = spawnRamp(&w, 2, 30, 8); // gentle: climbs
    _ = spawnRamp(&w, 2 + 40, 65, 6); // too steep (max 50): blocks
    const gentle = spawnHero(&w, 0, 0, 0);
    walk(&w, gentle, 3, 0, 150);
    const s = state(&w, gentle);
    try ex(@src(), s.on_floor);
    try ex(@src(), pos(&w, gentle).y > 1.5);
    try ex(@src(), s.floor_normal.y < 0.95 and s.floor_normal.y > 0.8);

    const hero2 = spawnHero(&w, 40, 0, 0);
    walk(&w, hero2, 3, 0, 200);
    try ex(@src(), pos(&w, hero2).y < 0.5);
    try ex(@src(), pos(&w, hero2).x < 42.6);
}

test "physics3d: a character steps up stairs" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    // Six steps, 0.2 m high and 0.5 m deep, starting at x = 3.
    for (0..6) |i| {
        const f: f32 = @floatFromInt(i);
        const h = (f + 1) * 0.2;
        _ = spawnStatic(.{ .w = &w, .x = 3.25 + f * 0.5, .y = h / 2, .z = 0, .hx = 0.25, .hy = h / 2, .hz = 3, .layer = .world });
    }
    _ = spawnStatic(.{ .w = &w, .x = 8, .y = 0.6, .z = 0, .hx = 2, .hy = 0.6, .hz = 3, .layer = .world }); // the landing at the top, x 6 to 10
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 2.5, 0, 180);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), pos(&w, hero).y, 0.05);
    try ex(@src(), pos(&w, hero).x > 6.5);
    try ex(@src(), state(&w, hero).on_floor);
    // Stairs add no upward speed to the velocity the game sees.
    try ex(@src(), w.get(Body3D, hero).?.velocity.y < 1);
}

test "physics3d: a step that is too high blocks the character" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = spawnStatic(.{ .w = &w, .x = 5, .y = 0.6, .z = 0, .hx = 0.5, .hy = 0.6, .hz = 5, .layer = .world }); // a 1.2 m wall of a step
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 3, 0, 150);
    try ex(@src(), pos(&w, hero).x < 4.3);
    try ex(@src(), pos(&w, hero).y < 0.1);
    try ex(@src(), state(&w, hero).on_wall);
}

test "physics3d: a character bumps a ceiling" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 2.5, .z = 0, .hx = 5, .hy = 0.5, .hz = 5, .layer = .world }); // underside at y = 2
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 0, 0, 10);
    w.get(Body3D, hero).?.velocity.y = 8;
    var bumped = false;
    for (0..30) |_| {
        drive(&w, hero, 0, 0);
        w.update(dt);
        bumped = bumped or state(&w, hero).on_ceiling;
    }
    try ex(@src(), bumped);
    try ex(@src(), pos(&w, hero).y < 0.45);
}

test "physics3d: a character pushes a light crate and not past its strength" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const crate = w.spawn(.{
        Transform3D{ .pos = .{ .x = 2, .y = 0.5 } },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate, .friction = 0.05, .density = 50 },
    });
    const hero = spawnHero(&w, 0, 0, 0);
    walk(&w, hero, 2, 0, 120);
    try ex(@src(), pos(&w, crate).x > 2.5 and pos(&w, crate).x < pos(&w, hero).x + 1.2);
}

test "physics3d: a character rides a moving platform" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 0.25 } },
        Body3D{ .kind = .kinematic, .velocity = .{ .x = 1 } },
        Collider{ .shape = .{ .box = .{ .x = 3, .y = 0.25, .z = 3 } }, .layer = .world },
    });
    const hero = spawnHero(&w, 0, 0.5, 0);
    walk(&w, hero, 0, 0, 180);
    try ex(@src(), pos(&w, hero).x > 2.5);
    try ex(@src(), state(&w, hero).floor_velocity.x > 0.9);
}

// ---------------------------------------------------------------------------------- events

const Rec = struct {
    collision_enter: u32 = 0,
    collision_exit: u32 = 0,
    trigger_enter: u32 = 0,
    trigger_exit: u32 = 0,
    last_other: Entity = Entity.null_entity,

    pub fn onCollisionEnter(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.collision_enter += 1;
        self.last_other = other.entity();
    }
    pub fn onCollisionExit(self: *Rec, other: GameObject) void {
        self.collision_exit += 1;
        self.last_other = other.entity();
    }
    pub fn onTriggerEnter(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.trigger_enter += 1;
        self.last_other = other.entity();
    }
    pub fn onTriggerExit(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.trigger_exit += 1;
        self.last_other = other.entity();
    }
};

fn spawnZone(w: *World, x: f32, y: f32, hx: f32, hy: f32) Entity {
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = x, .y = y } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = hx, .y = hy, .z = 2 } }, .layer = .trigger, .is_trigger = true },
        Rec{},
    });
}

test "physics3d: a falling crate enters and leaves a trigger zone" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const zone = spawnZone(&w, 0, 2, 2, 0.5); // y from 1.5 to 2.5
    const crate = spawnBox(.{ .w = &w, .x = 0, .y = 5, .z = 0, .half = 0.25, .layer = .crate });
    tick(&w, 240);
    const r = w.get(Rec, zone).?;
    try std.testing.expectEqual(@as(u32, 1), r.trigger_enter);
    try std.testing.expectEqual(@as(u32, 1), r.trigger_exit);
    try ex(@src(), r.last_other.eql(crate));
    // The crate did not collide with the zone.
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), pos(&w, crate).y, 0.05);
}

test "physics3d: a character walking through a trigger raises enter and exit" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const zone = spawnZone(&w, 6, 1, 1, 1);
    const hero = spawnHero(&w, 0, 0, 0);
    var entered: ?usize = null;
    var exited: ?usize = null;
    for (0..240) |i| {
        drive(&w, hero, 3, 0);
        w.update(dt);
        const r = w.get(Rec, zone).?;
        if (entered == null and r.trigger_enter > 0) entered = i;
        if (exited == null and r.trigger_exit > 0) exited = i;
    }
    try ex(@src(), entered != null and exited != null);
    try ex(@src(), entered.? < exited.?);
    try ex(@src(), w.get(Rec, zone).?.last_other.eql(hero));
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, zone).?.trigger_enter);
}

test "physics3d: a sleeping crate inside a trigger stays inside" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const zone = spawnZone(&w, 0, 1, 3, 1);
    _ = spawnBox(.{ .w = &w, .x = 0, .y = 0.3, .z = 0, .half = 0.25, .layer = .crate });
    tick(&w, 400);
    try std.testing.expectEqual(@as(usize, 0), phys(&w).awakeBodyCount() -| 1);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, zone).?.trigger_enter);
    try std.testing.expectEqual(@as(u32, 0), w.get(Rec, zone).?.trigger_exit);
}

test "physics3d: a crate asleep on a floor that is built again gets no exit and no second enter" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = spawnFloor(&w);
    const crate = spawnBox(.{ .w = &w, .x = 0, .y = 0.3, .z = 0, .half = 0.25, .layer = .crate });
    w.add(crate, Rec{});
    tick(&w, 400);
    try std.testing.expectEqual(@as(usize, 0), phys(&w).awakeBodyCount());
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, crate).?.collision_enter);
    w.get(Body3D, floor).?.rebuild = true;
    tick(&w, 30);
    const r = w.get(Rec, crate).?;
    try std.testing.expectEqual(@as(u32, 1), r.collision_enter);
    try std.testing.expectEqual(@as(u32, 0), r.collision_exit);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), pos(&w, crate).y, 0.05);
}

test "physics3d: collision enter and exit come once per pair" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = w.spawn(.{
        Transform3D{ .pos = .{ .y = -0.5 } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 30, .y = 0.5, .z = 30 } }, .layer = .world },
        Rec{},
    });
    const crate = spawnBox(.{ .w = &w, .x = 0, .y = 2, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 120);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
    try ex(@src(), w.get(Rec, floor).?.last_other.eql(crate));
    p3.teleport(&w, crate, .{ .y = 10 }, null);
    tick(&w, 5);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
}

test "physics3d: a character raises collision events against static bodies" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = w.spawn(.{
        Transform3D{ .pos = .{ .y = -0.5 } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 30, .y = 0.5, .z = 30 } }, .layer = .world },
        Rec{},
    });
    const hero = spawnHero(&w, 0, 1, 0);
    walk(&w, hero, 0, 0, 60);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
    try ex(@src(), w.get(Rec, floor).?.last_other.eql(hero));
}

test "physics3d: a character on a floor gets no second enter when either is built again, and the floor gets its exit when the character is destroyed" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = w.spawn(.{
        Transform3D{ .pos = .{ .y = -0.5 } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 30, .y = 0.5, .z = 30 } }, .layer = .world },
        Rec{},
    });
    const hero = spawnHero(&w, 0, 1, 0);
    walk(&w, hero, 0, 0, 60);
    w.get(Body3D, floor).?.rebuild = true;
    walk(&w, hero, 0, 0, 20);
    w.get(Body3D, hero).?.rebuild = true;
    walk(&w, hero, 0, 0, 20);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
    try std.testing.expectEqual(@as(u32, 0), w.get(Rec, floor).?.collision_exit);
    w.destroy(hero);
    tick(&w, 1);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
    try ex(@src(), w.get(Rec, floor).?.last_other.eql(hero));
    tick(&w, 10);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
}

fn isPair(a: Entity, b: Entity, x: Entity, y: Entity) bool {
    return (a.eql(x) and b.eql(y)) or (a.eql(y) and b.eql(x));
}

test "physics3d: in a world with both physics, a 2D contact is only in the 2D queue and a 3D contact only in the 3D queue" {
    var w = try newWorld(0);
    defer w.deinit();
    const L2 = physics2d.Layers(Layer);
    var mx2 = L2.Matrix.none();
    mx2.collide(.crate, .world);
    physics2d.install(&w, .{ .layers = mx2, .gravity = math.v2(0, 900), .workers = 1 });
    const floor3 = spawnFloor(&w);
    const crate3 = spawnBox(.{ .w = &w, .x = 0, .y = 2, .z = 0, .half = 0.5, .layer = .crate });
    const floor2 = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = 0, .y = 100 } }, physics2d.Body2D{ .kind = .static }, L2.Collider2D{ .shape = .{ .box = .{ .x = 200, .y = 10 } }, .layer = .world } });
    const crate2 = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = 0, .y = 50 } }, physics2d.Body2D{}, L2.Collider2D{ .shape = .{ .circle = 8 }, .layer = .crate } });
    var cursor2: ecs.Events(physics2d.Event).Cursor = .{};
    var cursor3: ecs.Events(p3.Event).Cursor = .{};
    var enters2: u32 = 0;
    var enters3: u32 = 0;
    for (0..120) |_| {
        w.update(dt);
        for (w.resource(ecs.Events(physics2d.Event)).?.read(&cursor2)) |ev| {
            try ex(@src(), isPair(ev.a, ev.b, floor2, crate2));
            enters2 += @intFromBool(ev.kind == .collision_enter);
        }
        for (w.resource(ecs.Events(p3.Event)).?.read(&cursor3)) |ev| {
            try ex(@src(), isPair(ev.a, ev.b, floor3, crate3));
            enters3 += @intFromBool(ev.kind == .collision_enter);
        }
    }
    try std.testing.expectEqual(@as(u32, 1), enters2);
    try std.testing.expectEqual(@as(u32, 1), enters3);
}

// ---------------------------------------------------------------------------------- queries

test "physics3d: raycast hits the closest collider among the layers asked for" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = spawnFloor(&w);
    const crate = spawnBox(.{ .w = &w, .x = 0, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 2);
    const all = L.mask(&.{ .world, .crate });
    const hit = p3.raycast(&w, .{ .y = 5 }, .{ .y = -5 }, all, .{}).?;
    try ex(@src(), hit.entity.eql(crate));
    try std.testing.expectApproxEqAbs(@as(f32, 4) / 10.0, hit.fraction, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1), hit.point.y, 0.02);
    try std.testing.expectApproxEqAbs(@as(f32, 1), hit.normal.y, 0.01);

    // Without the crate's layer the ray goes on to the floor.
    const hit2 = p3.raycast(&w, .{ .y = 5 }, .{ .y = -5 }, L.mask(&.{.world}), .{}).?;
    try ex(@src(), hit2.entity.eql(floor));
    try std.testing.expectApproxEqAbs(@as(f32, 0), hit2.point.y, 0.02);
    // Ignoring the crate does the same; a ray that misses returns null.
    const hit3 = p3.raycast(&w, .{ .y = 5 }, .{ .y = -5 }, all, .{ .ignore = crate }).?;
    try ex(@src(), hit3.entity.eql(floor));
    try ex(@src(), p3.raycast(&w, .{ .x = 100, .y = 5 }, .{ .x = 100, .y = -5 }, all, .{}) == null);
    // A ray from the side reports the side normal.
    const side = p3.raycast(&w, .{ .x = -5, .y = 0.5 }, .{ .x = 5, .y = 0.5 }, all, .{}).?;
    try std.testing.expectApproxEqAbs(@as(f32, -1), side.normal.x, 0.01);
}

test "physics3d: raycasts see triggers only when asked" {
    var w = try newWorld(0);
    defer w.deinit();
    const zone = spawnZone(&w, 0, 1, 1, 1);
    tick(&w, 2);
    const m = L.mask(&.{ .trigger, .world });
    try ex(@src(), p3.raycast(&w, .{ .y = 5 }, .{ .y = -5 }, m, .{}) == null);
    const hit = p3.raycast(&w, .{ .y = 5 }, .{ .y = -5 }, m.withTriggers(), .{}).?;
    try ex(@src(), hit.entity.eql(zone));
}

test "physics3d: shapeCast sweeps a shape and reports the first hit" {
    var w = try newWorld(0);
    defer w.deinit();
    const floor = spawnFloor(&w);
    tick(&w, 1);
    const hit = p3.shapeCast(.{ .w = &w, .shape = .{ .sphere = 0.5 }, .pos = .{ .y = 5 }, .rot = .identity, .motion = .{ .y = -10 }, .mask = L.mask(&.{.world}) }).?;
    try ex(@src(), hit.entity.eql(floor));
    try std.testing.expectApproxEqAbs(@as(f32, 0.45), hit.fraction, 0.005);
    try std.testing.expectApproxEqAbs(@as(f32, 1), hit.normal.y, 0.01);
    // A box that is too wide for the gap misses nothing: sweeping sideways finds the wall.
    _ = spawnStatic(.{ .w = &w, .x = 6, .y = 2, .z = 0, .hx = 0.5, .hy = 2, .hz = 5, .layer = .world });
    tick(&w, 1);
    const side = p3.shapeCast(.{ .w = &w, .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .pos = .{ .x = 0, .y = 1 }, .rot = .identity, .motion = .{ .x = 10 }, .mask = L.mask(&.{.world}) }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), side.fraction, 0.01);
    try ex(@src(), p3.shapeCast(.{ .w = &w, .shape = .{ .sphere = 0.2 }, .pos = .{ .y = 5, .x = 20 }, .rot = .identity, .motion = .{ .y = -2 }, .mask = L.mask(&.{.world}) }) == null);
}

test "physics3d: overlap lists the entities inside a shape in a fixed order" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const a = spawnBox(.{ .w = &w, .x = 0, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    const b = spawnBox(.{ .w = &w, .x = 1.5, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    _ = spawnBox(.{ .w = &w, .x = 9, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    tick(&w, 2);
    var out: [8]Entity = undefined;
    const n = p3.overlap(.{ .w = &w, .shape = .{ .sphere = 2 }, .pos = .{ .x = 0.5, .y = 0.5 }, .rot = .identity, .mask = L.mask(&.{.crate}), .out = &out });
    try std.testing.expectEqual(@as(usize, 2), n);
    try ex(@src(), out[0].eql(a) and out[1].eql(b));
}

test "physics3d: cameraProbe stops a camera in front of a wall" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 2, .z = -3, .hx = 5, .hy = 2, .hz = 0.5, .layer = .world }); // wall, face at z = -2.5
    tick(&w, 1);
    // From the pivot at the origin, backwards (+z is behind the wall's far side; -z is the wall).
    const d = p3.cameraProbe(.{ .w = &w, .from = .{ .y = 2 }, .to = .{ .y = 2, .z = -6 }, .radius = 0.25, .mask = L.mask(&.{.world}) });
    try std.testing.expectApproxEqAbs(@as(f32, 2.25), d, 0.02);
    // Nothing in the way: the whole distance.
    const free = p3.cameraProbe(.{ .w = &w, .from = .{ .y = 2 }, .to = .{ .y = 2, .z = 6 }, .radius = 0.25, .mask = L.mask(&.{.world}) });
    try std.testing.expectApproxEqAbs(@as(f32, 6), free, 0.001);
}

// ---------------------------------------------------------------------------------- hierarchy

const camera3d = @import("../camera3d.zig");
const tr = @import("../transform.zig");

fn global(w: *World, e: Entity) tr.GlobalTransform3D {
    return w.get(tr.GlobalTransform3D, e).?.*;
}

test "physics3d: a static body under a moving kinematic parent moves with it" {
    var w = try newWorld(0);
    defer w.deinit();
    const platform = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 5, .z = 0 } },
        Body3D{ .kind = .kinematic, .velocity = .{ .x = 2 } },
        Collider{ .shape = .{ .box = .{ .x = 1, .y = 0.2, .z = 1 } }, .layer = .world },
    });
    const wall = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 1, .z = 0 } },
        tr.ChildOf{ .parent = platform },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 0.2, .y = 0.5, .z = 0.2 } }, .layer = .world },
    });
    tick(&w, 60);
    // The kinematic parent moved 2 m; so did the child's world place, and Jolt's body with it.
    try std.testing.expectApproxEqAbs(@as(f32, 2), global(&w, wall).pos.x, 0.05);
    var out: [4]Entity = undefined;
    const at_new = p3.overlap(.{ .w = &w, .shape = .{ .sphere = 0.1 }, .pos = global(&w, wall).pos, .rot = .identity, .mask = L.mask(&.{.world}), .out = &out });
    try ex(@src(), at_new == 1 and out[0].eql(wall));
    const at_old = p3.overlap(.{ .w = &w, .shape = .{ .sphere = 0.1 }, .pos = .{ .x = 0, .y = 6, .z = 0 }, .rot = .identity, .mask = L.mask(&.{.world}), .out = &out });
    try std.testing.expectEqual(@as(usize, 0), at_old);
    // The local transform is the game's: it never changed.
    try std.testing.expectApproxEqAbs(@as(f32, 0), pos(&w, wall).x, 1e-6);
}

test "physics3d: a dynamic body under a static parent simulates in world space and keeps a local transform" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const anchor = w.spawn(.{Transform3D{ .pos = .{ .x = 10, .y = 0, .z = 4 }, .rot = Quat.axisAngle(Vec3.up, 0.5) }});
    const box = w.spawn(.{
        Transform3D{ .pos = .{ .x = 0, .y = 3, .z = 0 } },
        tr.ChildOf{ .parent = anchor },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    tick(&w, 120);
    const g = global(&w, box);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), g.pos.y, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 10), g.pos.x, 0.02);
    try std.testing.expectApproxEqAbs(@as(f32, 4), g.pos.z, 0.02);
    // Local = world seen from the parent: the box rests 0.5 above the floor, straight under where it started.
    const local = pos(&w, box);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), local.y, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), local.x, 0.02);
    try ex(@src(), w.has(tr.ChildOf, box));
}

test "physics3d: a character under a parent moves in world space" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const anchor = w.spawn(.{Transform3D{ .pos = .{ .x = 5, .y = 0, .z = 0 } }});
    const hero = spawnHero(&w, 0, 0, 0);
    w.add(hero, tr.ChildOf{ .parent = anchor });
    walk(&w, hero, 0, 0, 10);
    walk(&w, hero, 2, 0, 60);
    try std.testing.expectApproxEqAbs(@as(f32, 7), global(&w, hero).pos.x, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 2), pos(&w, hero).x, 0.1);
    try ex(@src(), state(&w, hero).on_floor);
}

test "physics3d: a simulated body under another simulated body becomes a root" {
    var w = try newWorld(0);
    defer w.deinit();
    _ = spawnFloor(&w);
    const parent = spawnBox(.{ .w = &w, .x = 0, .y = 0.5, .z = 0, .half = 0.5, .layer = .crate });
    const kid = w.spawn(.{
        Transform3D{ .pos = .{ .x = 3, .y = 0, .z = 0 } },
        tr.ChildOf{ .parent = parent },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    tick(&w, 3);
    try ex(@src(), !w.has(tr.ChildOf, kid));
    try std.testing.expectApproxEqAbs(@as(f32, 3), pos(&w, kid).x, 0.01);
}

// ---------------------------------------------------------------------------------- camera

test "physics3d: an orbit camera pulls in behind a wall and eases back out when it clears" {
    var w = try newWorld(0);
    defer w.deinit();
    camera3d.install(&w);
    p3.installCameraCollision(&w);
    _ = spawnFloor(&w);
    const hero = w.spawn(.{Transform3D{}});
    const cam = w.spawn(.{
        Transform3D{},
        camera3d.Camera3D{},
        camera3d.CameraSwingArm3D{ .target = hero, .length = 6, .pitch = 0, .yaw = 0, .target_offset = .{ .y = 1.5 }, .position_lag = .none, .recover_speed = 6 },
    });
    // The camera sits behind the hero (+z for yaw 0). A wall 3 m behind it.
    const wall = spawnStatic(.{ .w = &w, .x = 0, .y = 2, .z = 3.5, .hx = 5, .hy = 2, .hz = 0.5, .layer = .world });
    w.update(dt);
    camera3d.snap(&w);
    const open = camera3d.current(&w).pos.sub(.{ .y = 1.5 }).length();
    // Wall face at z = 3, camera radius 0.25: the camera stops at 2.75 from the pivot.
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), open, 0.05);
    try ex(@src(), camera3d.current(&w).pos.z < 3);

    // Remove the wall: the distance grows back at recover_speed, not at once.
    w.destroy(wall);
    w.update(dt);
    const d1 = camera3d.current(&w).pos.sub(.{ .y = 1.5 }).length();
    try ex(@src(), d1 > open and d1 < open + 0.2);
    tick(&w, 120);
    try std.testing.expectApproxEqAbs(@as(f32, 6), camera3d.current(&w).pos.sub(.{ .y = 1.5 }).length(), 0.01);
    _ = cam;
}

test "physics3d: in the editor's edit mode the bodies of the scene are made and follow their transforms without a step, so an orbit camera's rigPose stops at a wall where the first tick of a game puts it, and a body under a simulated parent keeps its parent" {
    var w = try newWorld(0);
    defer w.deinit();
    camera3d.install(&w);
    p3.installCameraCollision(&w);
    _ = spawnFloor(&w);
    const hero = w.spawn(.{Transform3D{}});
    const cam = w.spawn(.{
        Transform3D{ .pos = .{ .x = 9, .y = 9, .z = 9 } },
        camera3d.Camera3D{},
        camera3d.CameraSwingArm3D{ .target = hero, .length = 6, .pitch = 0, .yaw = 0, .target_offset = .{ .y = 1.5 }, .position_lag = .none },
    });
    const wall = spawnStatic(.{ .w = &w, .x = 0, .y = 2, .z = 3.5, .hx = 5, .hy = 2, .hz = 0.5, .layer = .world });
    const parent = w.spawn(.{ Transform3D{ .pos = .{ .x = 20, .y = 5, .z = 0 } }, Body3D{}, Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate } });
    const kid = w.spawn(.{ Transform3D{ .pos = .{ .x = 3, .y = 0, .z = 0 } }, tr.ChildOf{ .parent = parent }, Body3D{}, Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate } });

    tr.propagateAll(&w);
    w.updateEdit(dt);
    const pivot = Vec3{ .y = 1.5 };
    const placed = camera3d.rigPose(&w, cam).?;
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), placed.pos.sub(pivot).length(), 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 9), w.get(Transform3D, cam).?.pos.x, 0);
    try std.testing.expectApproxEqAbs(placed.pos.z, camera3d.current(&w).pos.z, 1e-5);
    try ex(@src(), w.has(tr.ChildOf, kid));
    try std.testing.expectApproxEqAbs(@as(f32, 5), pos(&w, parent).y, 0);

    w.get(Transform3D, wall).?.pos.z = 2.5;
    tr.propagateAll(&w);
    w.updateEdit(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 1.75), camera3d.rigPose(&w, cam).?.pos.sub(pivot).length(), 0.05);

    const edited = camera3d.rigPose(&w, cam).?.pos;
    w.update(dt);
    try std.testing.expectApproxEqAbs(edited.z, w.get(Transform3D, cam).?.pos.z, 0.02);
    try std.testing.expectApproxEqAbs(edited.y, w.get(Transform3D, cam).?.pos.y, 0.02);
}

test "physics3d: in the editor's edit mode a kinematic body and a character body follow a move of their entity, so an orbit camera's rigPose stops at them where they stand now and not where they were made" {
    var w = try newWorld(0);
    defer w.deinit();
    camera3d.install(&w);
    p3.installCameraCollision(&w);
    const target = w.spawn(.{Transform3D{}});
    const cam = w.spawn(.{
        Transform3D{},
        camera3d.Camera3D{},
        camera3d.CameraSwingArm3D{ .target = target, .length = 6, .pitch = 0, .yaw = 0, .target_offset = .{ .y = 1.5 }, .position_lag = .none },
    });
    const door = w.spawn(.{
        Transform3D{ .pos = .{ .x = 30, .y = 2, .z = 0 } },
        Body3D{ .kind = .kinematic },
        Collider{ .shape = .{ .box = .{ .x = 5, .y = 2, .z = 0.5 } }, .layer = .world },
    });
    const guard = spawnHero(&w, -30, 0, 0);
    const pivot = Vec3{ .y = 1.5 };

    tr.propagateAll(&w);
    w.updateEdit(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 6), camera3d.rigPose(&w, cam).?.pos.sub(pivot).length(), 1e-3);

    w.get(Transform3D, door).?.pos = .{ .x = 0, .y = 2, .z = 3.5 };
    tr.propagateAll(&w);
    w.updateEdit(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), camera3d.rigPose(&w, cam).?.pos.sub(pivot).length(), 0.05);

    w.get(Transform3D, door).?.pos = .{ .x = 30, .y = 2, .z = 0 };
    tr.propagateAll(&w);
    w.updateEdit(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 6), camera3d.rigPose(&w, cam).?.pos.sub(pivot).length(), 1e-3);

    w.get(Transform3D, guard).?.pos = .{ .x = 0, .y = 0.5, .z = 4 };
    tr.propagateAll(&w);
    w.updateEdit(dt);
    try std.testing.expectApproxEqAbs(@as(f32, 3.45), camera3d.rigPose(&w, cam).?.pos.sub(pivot).length(), 0.05);
    try std.testing.expectEqual(Vec3{ .x = 0, .y = 0.5, .z = 4 }, pos(&w, guard));
    try std.testing.expectEqual(Vec3{ .x = 30, .y = 2, .z = 0 }, pos(&w, door));
}

// ---------------------------------------------------------------------------------- determinism

/// A box pile, a falling hero and a ramp; hashes every position every few ticks.
fn trace(threads: u32) !u64 {
    var w = try newWorld(threads);
    defer w.deinit();
    _ = spawnFloor(&w);
    _ = spawnRamp(&w, 8, 25, 6);
    var rng = std.Random.DefaultPrng.init(7);
    const r = rng.random();
    var boxes: [60]Entity = undefined;
    for (&boxes, 0..) |*b, i| {
        const f: f32 = @floatFromInt(i);
        b.* = spawnBox(.{ .w = &w, .x = @mod(f, 5) * 1.1 - 2, .y = 0.5 + @floor(f / 5) * 1.05, .z = @mod(f * 7, 3) * 0.2 + r.float(f32) * 0.05, .half = 0.5, .layer = .crate });
    }
    const hero = spawnHero(&w, -6, 2, 0);
    var h = std.hash.Wyhash.init(0);
    for (0..300) |i| {
        drive(&w, hero, 2.5, 0);
        w.update(dt);
        if (i % 10 == 0) {
            for (boxes) |b| h.update(std.mem.asBytes(&w.get(Transform3D, b).?.pos));
            h.update(std.mem.asBytes(&w.get(Transform3D, hero).?.pos));
        }
    }
    return h.final();
}

test "physics3d: the same inputs give the same results, on one thread and on several" {
    const a = try trace(0);
    const b = try trace(0);
    try std.testing.expectEqual(a, b);
    // Jolt is deterministic for any number of threads.
    const c = try trace(3);
    try std.testing.expectEqual(a, c);
}

// ---------------------------------------------------------------------------------- scene files

fn registry() scene.Registry {
    return scene.Registry.init(.{ Transform3D, Body3D, Collider, CharacterState3D });
}

test "physics3d: bodies, colliders and character settings load from scene files and save back" {
    const reg = registry();
    const text =
        \\.{ .version = 1, .entities = .{
        \\  .{ .id = 1, .components = .{
        \\    .Transform3D = .{ .pos = .{ .x = 1, .y = 2, .z = 3 } },
        \\    .Body3D = .{ .kind = .character, .velocity = .{ .x = 0, .y = -1, .z = 0 } },
        \\    .Collider3D = .{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } }, .offset = .{ .x = 0, .y = 0.8, .z = 0 }, .layer = .player },
        \\    .CharacterState3D = .{ .max_slope_deg = 40, .step_height = 0.3 },
        \\  } },
        \\  .{ .id = 2, .components = .{
        \\    .Body3D = .{ .kind = .static },
        \\    .Collider3D = .{ .shape = .{ .box = .{ .x = 5, .y = 0.5, .z = 5 } }, .layer = .world, .friction = 0.9 },
        \\  } },
        \\  .{ .id = 3, .components = .{
        \\    .Collider3D = .{ .shape = .{ .mesh = 4 }, .layer = .world, .is_trigger = true },
        \\  } },
        \\} }
    ;
    var w = try newWorld(0);
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "p3.zon", text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    const hero = loaded.find(1).?;
    const ground = loaded.find(2).?;
    const hb = w.get(Body3D, hero).?;
    try std.testing.expectEqual(p3.BodyKind.character, hb.kind);
    try std.testing.expectEqual(@as(f32, -1), hb.velocity.y);
    try ex(@src(), !hb.rebuild and !hb.rt.alive);
    try std.testing.expectEqual(@as(f32, 0.3), w.get(Collider, hero).?.shape.capsule.radius);
    try std.testing.expectEqual(@as(f32, 40), w.get(CharacterState3D, hero).?.max_slope_deg);
    try std.testing.expectEqual(@as(f32, 5), w.get(Collider, ground).?.shape.box.x);
    try std.testing.expectEqual(@as(u32, 4), w.get(Collider, loaded.find(3).?).?.shape.mesh);

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    const saved = out.written();
    try ex(@src(), std.mem.find(u8, saved, "max_slope_deg = 40") != null);
    try ex(@src(), std.mem.find(u8, saved, "on_floor") == null);
    try ex(@src(), std.mem.find(u8, saved, "rebuild") == null);
    // Loading the saved text and saving again gives the same bytes.
    var w2 = try newWorld(0);
    defer w2.deinit();
    var p2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer p2.deinit();
    const savedz = try scene.dupeZ(alloc, saved);
    defer alloc.free(savedz);
    var l2 = try scene.loadBytes(&w2, &p2, "p3b.zon", savedz, .{});
    defer l2.deinit();
    var out2: std.Io.Writer.Allocating = .init(alloc);
    defer out2.deinit();
    try scene.save(&w2, &p2, &out2.writer, .{});
    try std.testing.expectEqualStrings(saved, out2.written());
}

fn spawnSlope(o: struct { w: *World, at: Vec3, rot: Quat = .identity, scale: Vec3 = .one, slope: f32, friction: f32 }) Entity {
    const e = o.w.spawn(.{ Transform3D{ .pos = o.at, .rot = o.rot, .scale = o.scale }, terrain.Terrain3D{ .resolution = 33, .size = .{ .x = 32, .y = 32 }, .collision_layer = "world", .friction = o.friction } });
    const t = terrain.Terrain.of(o.w, e).?;
    for (0..t.data.samples) |j| for (0..t.data.samples) |i| {
        t.data.heights[j * t.data.samples + i] = 8 - o.slope * t.localPos(@intCast(i), @intCast(j)).x;
    };
    t.data.changed(.{});
    return e;
}

test "physics3d: a box dropped on a terrain rests on the surface heightAt gives, and slides down a steep slope without friction" {
    var w = try newWorld(0);
    defer w.deinit();
    const gentle = spawnSlope(.{ .w = &w, .at = .{}, .slope = 0.25, .friction = 0.8 });
    const steep = spawnSlope(.{ .w = &w, .at = .{ .z = 100 }, .slope = 0.8, .friction = 0 });
    const half: f32 = 0.5;
    const resting = spawnBox(.{ .w = &w, .x = 2, .y = 8.4, .z = 3, .half = half, .layer = .crate });
    const sliding = w.spawn(.{
        Transform3D{ .pos = .{ .x = -4, .y = 12, .z = 100 } },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = half, .y = half, .z = half } }, .layer = .crate, .friction = 0 },
    });
    tick(&w, 60);
    const s = pos(&w, sliding);
    const ts = terrain.Terrain.of(&w, steep).?;
    try ex(@src(), s.x > -3 and w.get(Body3D, sliding).?.velocity.x > 1);
    try ex(@src(), @abs(s.z - 100) < 0.5);
    const sn = ts.normalAt(s).?;
    const sfoot = s.sub(sn.scale(half));
    try ex(@src(), @abs(sfoot.y - ts.heightAt(sfoot).?) < 0.05);

    tick(&w, 240);
    const t = terrain.Terrain.of(&w, gentle).?;
    const p = pos(&w, resting);
    const n = t.normalAt(p).?;
    const foot = p.sub(n.scale(half));
    try ex(@src(), @abs(foot.y - t.heightAt(foot).?) < 0.03);
    try ex(@src(), @abs(w.get(Body3D, resting).?.velocity.x) < 0.05);
    try ex(@src(), @abs(p.x - 2) < 0.2);
}

test "physics3d: a box rests on a turned and scaled terrain where heightAt says the surface is, and slides down its slope" {
    var w = try newWorld(0);
    defer w.deinit();
    const rot = Quat.fromEuler(std.math.degreesToRadians(10), std.math.degreesToRadians(30), 0);
    const scale = Vec3{ .x = 1.5, .y = 1.2, .z = 1.25 };
    const turned = spawnSlope(.{ .w = &w, .at = .{ .x = 50 }, .rot = rot, .scale = scale, .slope = 0, .friction = 0.8 });
    const steep = spawnSlope(.{ .w = &w, .at = .{ .x = 50, .z = 100 }, .rot = rot, .scale = scale, .slope = 0.9, .friction = 0 });
    const half: f32 = 0.5;
    const t = terrain.Terrain.of(&w, turned).?;
    const ts = terrain.Terrain.of(&w, steep).?;
    const u = t.up();
    const drop = t.samplePos(18, 14).add(u.scale(half / 0.9 + 0.3));
    const resting = spawnBox(.{ .w = &w, .x = drop.x, .y = drop.y, .z = drop.z, .half = half, .layer = .crate });
    const start = ts.samplePos(12, 16);
    const slide_from = start.add(u.scale(half / 0.6 + 0.2));
    const sliding = w.spawn(.{
        Transform3D{ .pos = slide_from, .rot = rot },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = half, .y = half, .z = half } }, .layer = .crate, .friction = 0 },
    });
    tick(&w, 45);
    const s = pos(&w, sliding);
    const down = rot.rotate(.{ .x = 1 });
    try ex(@src(), s.sub(slide_from).dot(down) > 0.5);
    const sn = ts.normalAt(s).?;
    const sfoot = s.sub(sn.scale(half));
    try ex(@src(), @abs(sfoot.dot(u) - ts.heightAt(sfoot).?) < 0.05);

    tick(&w, 240);
    const p = pos(&w, resting);
    const n = t.normalAt(p).?;
    try ex(@src(), n.dot(u) > 0.999);
    const foot = p.sub(n.scale(half));
    try ex(@src(), @abs(foot.dot(u) - t.heightAt(foot).?) < 0.03);
    try ex(@src(), w.get(Body3D, resting).?.velocity.length() < 0.05);
    try ex(@src(), p.sub(drop).length() < 0.6);
}

test "physics3d: a terrain's collider follows a change of its heights at the next tick, and goes with its collision layer" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = spawnSlope(.{ .w = &w, .at = .{}, .slope = 0, .friction = 0.6 });
    tick(&w, 1);
    const down = Vec3{ .x = 1, .y = -100, .z = 1 };
    const top = Vec3{ .x = 1, .y = 50, .z = 1 };
    try ex(@src(), @abs(phys(&w).raycast(top, down, L.mask(&.{.world}), .{}).?.point.y - 8) < 1e-3);
    const t = terrain.Terrain.of(&w, e).?;
    for (t.data.heights) |*h| h.* = 3;
    t.data.changed(.{});
    tick(&w, 1);
    const hit = phys(&w).raycast(top, down, L.mask(&.{.world}), .{}).?;
    try ex(@src(), @abs(hit.point.y - 3) < 1e-3 and hit.entity.eql(e));
    w.get(terrain.Terrain3D, e).?.collision_layer = "";
    tick(&w, 1);
    try ex(@src(), phys(&w).raycast(top, down, L.mask(&.{.world}), .{}) == null);
}
