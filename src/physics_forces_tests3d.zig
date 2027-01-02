const app = @import("app.zig");
const ecs = @import("ecs/ecs.zig");
const log = @import("log.zig");
const physics2d = @import("physics2d/physics2d.zig");
const physics3d = @import("physics3d/physics3d.zig");
const std = @import("std");

const Vec3 = physics3d.Vec3;
const Quat = physics3d.Quat;
const Body3D = physics3d.Body3D;
const Transform3D = physics3d.Transform3D;
const Layer = enum { solid };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = physics3d.Layers(Layer).Collider3D;
const dt: f32 = @floatCast(app.tick_seconds);
const Push = struct {
    force: Vec3 = .{},

    pub fn update(self: *Push, go: ecs.GameObject) void {
        go.get(Body3D).?.addForce(self.force);
    }
};
const Floater = struct {
    stiffness: f32 = 10000,

    fn waterHeight(x: f32, z: f32) f32 {
        _ = x;
        _ = z;
        return 0;
    }

    pub fn update(self: *Floater, go: ecs.GameObject) void {
        const t = go.get(Transform3D).?.*;
        const b = go.get(Body3D).?;
        for ([_]Vec3{ .{ .x = -0.5, .y = -0.5, .z = -0.5 }, .{ .x = 0.5, .y = -0.5, .z = -0.5 }, .{ .x = -0.5, .y = -0.5, .z = 0.5 }, .{ .x = 0.5, .y = -0.5, .z = 0.5 } }) |corner| {
            const p = t.pos.add(t.rot.rotate(corner));
            const depth = std.math.clamp(waterHeight(p.x, p.z) - p.y, 0, 1);
            if (depth > 0) b.addForceAt(.{ .force = .{ .y = self.stiffness * depth }, .point = p });
        }
    }
};

const Game = struct {
    pub const components = .{ Collider, Push, Floater };

    pub fn install(ctx: *app.Ctx) void {
        var mx = physics2d.Layers(Layer).Matrix.none();
        mx.collide(.solid, .solid);
        physics3d.install(ctx.world, .{ .layers = mx, .gravity = Vec3{}, .workers = 1 });
    }
};

fn start() !app.Harness(Game) {
    return app.Harness(Game).init(std.testing.allocator, .{
        .name = "physics-forces-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{} }" },
        },
        .assets = false,
        .audio = false,
    });
}
fn spawnCube(w: *ecs.World, o: struct { pos: Vec3 = .{}, rot: Quat = .identity, body: Body3D = .{ .angular_damping = 0 }, density: f32 = 1000 }) ecs.Entity {
    return w.spawn(.{
        Transform3D{ .pos = o.pos, .rot = o.rot },
        o.body,
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .solid, .density = o.density },
    });
}

fn spawnFloor(w: *ecs.World) void {
    _ = w.spawn(.{
        Transform3D{ .pos = .{ .y = -0.5 } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 50, .y = 0.5, .z = 50 } }, .layer = .solid },
    });
}

fn body(w: *ecs.World, e: ecs.Entity) *Body3D {
    return w.get(Body3D, e).?;
}

fn approx(want: f32, got: f32, tol: f32) !void {
    std.testing.expectApproxEqAbs(want, got, tol) catch |err| {
        log.err("want {d}, got {d} (tolerance {d})\n", .{ want, got, tol });
        return err;
    };
}
fn upOf(w: *ecs.World, e: ecs.Entity) Vec3 {
    return w.get(Transform3D, e).?.rot.rotate(.up);
}

test "physics3d: an impulse gives a dynamic body the velocity of impulse over mass, on top of a velocity written in the same tick" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const cube = spawnCube(w, .{});
    h.tick(1);
    body(w, cube).velocity = .{ .z = 1 };
    body(w, cube).addImpulse(.{ .x = 2000 });
    h.tick(1);
    try approx(2, body(w, cube).velocity.x, 1e-4);
    try approx(1, body(w, cube).velocity.z, 1e-4);
    h.tick(3);
    try approx(2, body(w, cube).velocity.x, 1e-4);
}

test "physics3d: a force added once acts in one step only, however many ticks a frame runs, and one added while paused waits for the next step" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const once = spawnCube(w, .{});
    const held = spawnCube(w, .{ .pos = .{ .x = 5 } });
    w.add(held, Push{ .force = .{ .x = 600 } });
    h.tick(1);
    const held_v0 = body(w, held).velocity.x;
    body(w, once).addForce(.{ .x = 600 });
    h.tick(3);
    try approx(600.0 / 1000.0 * dt, body(w, once).velocity.x, 1e-5);
    try approx(held_v0 + 3 * 600.0 / 1000.0 * dt, body(w, held).velocity.x, 1e-5);

    h.ctx.run.time_scale = 0;
    body(w, once).addForce(.{ .x = 600 });
    h.tick(2);
    try approx(600.0 / 1000.0 * dt, body(w, once).velocity.x, 1e-5);
    h.ctx.run.time_scale = 1;
    h.tick(2);
    try approx(2 * 600.0 / 1000.0 * dt, body(w, once).velocity.x, 1e-5);
}

test "physics3d: a force at a point off the center of mass spins the body, and two opposite ones turn it without moving it" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const at = Vec3{ .x = 100, .y = 20, .z = -40 };
    const pushed = spawnCube(w, .{ .pos = at });
    const turned = spawnCube(w, .{ .pos = at.add(.{ .z = 10 }) });
    h.tick(1);
    const force: f32 = 60000;
    const inertia: f32 = 1000.0 / 6.0;
    body(w, pushed).addForceAt(.{ .force = .{ .x = force }, .point = at.add(.{ .y = 0.5 }) });
    const top = at.add(.{ .z = 10, .y = 0.5 });
    const bottom = at.add(.{ .z = 10, .y = -0.5 });
    body(w, turned).addForceAt(.{ .force = .{ .x = force }, .point = top });
    body(w, turned).addForceAt(.{ .force = .{ .x = -force }, .point = bottom });
    h.tick(1);
    const p = body(w, pushed);
    try approx(force / 1000.0 * dt, p.velocity.x, 1e-4);
    try approx(-0.5 * force / inertia * dt, p.angular_velocity.z, 0.02);
    try approx(0, p.angular_velocity.x, 1e-4);
    try approx(0, p.angular_velocity.y, 1e-4);
    const t = body(w, turned);
    try approx(0, t.velocity.length(), 1e-4);
    try approx(-force / inertia * dt, t.angular_velocity.z, 0.04);
}

test "physics3d: an impulse at a point off the center of mass gives the linear velocity of impulse over mass and the angular velocity of its moment over the inertia" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const at = Vec3{ .x = -30, .y = 8, .z = 55 };
    const cube = spawnCube(w, .{ .pos = at });
    h.tick(1);
    const inertia: f32 = 1000.0 / 6.0;
    body(w, cube).addImpulseAt(.{ .impulse = .{ .z = 1000 }, .point = at.add(.{ .x = 0.5 }) });
    h.tick(1);
    const b = body(w, cube);
    try approx(1, b.velocity.z, 1e-4);
    try approx(0, b.velocity.x, 1e-4);
    try approx(-0.5 * 1000 / inertia, b.angular_velocity.y, 0.01);
    try approx(0, b.angular_velocity.x, 1e-4);
    try approx(0, b.angular_velocity.z, 1e-4);
}

test "physics3d: a body with rotation locked on x and z slides without tipping when pushed high, and still turns about y" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    physics3d.Physics3D.setGravity(w.resource(physics3d.Physics3D).?, .{ .y = -9.81 });
    spawnFloor(w);
    const locked = spawnCube(w, .{ .pos = .{ .y = 0.5 }, .body = .{ .lock_rotation = .{ .x = true, .z = true } } });
    const free = spawnCube(w, .{ .pos = .{ .y = 0.5, .z = 5 } });
    h.tick(30);
    for (0..60) |_| {
        for ([_]ecs.Entity{ locked, free }) |e| {
            const top = w.get(Transform3D, e).?.pos.add(.{ .y = 0.5 });
            body(w, e).addForceAt(.{ .force = .{ .x = 12000 }, .point = top });
        }
        body(w, locked).addTorque(.{ .y = 8000 });
        h.tick(1);
    }
    const up = upOf(w, locked);
    try approx(1, up.y, 1e-3);
    try std.testing.expect(w.get(Transform3D, locked).?.pos.x > 1);
    try approx(0.5, w.get(Transform3D, locked).?.pos.y, 0.05);
    const yaw = w.get(Transform3D, locked).?.rot;
    try std.testing.expect(@abs(yaw.y) > 0.1);
    try std.testing.expect(upOf(w, free).y < 0.9);
}

test "physics3d: a body with translation locked on an axis does not move along it" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const e = spawnCube(w, .{ .body = .{ .lock_translation = .{ .x = true } } });
    h.tick(1);
    body(w, e).addImpulse(.{ .x = 2000, .y = 1000 });
    body(w, e).velocity = .{ .x = 3 };
    h.tick(30);
    try approx(0, w.get(Transform3D, e).?.pos.x, 1e-5);
    try approx(0.5, w.get(Transform3D, e).?.pos.y, 1e-3);
}

test "physics3d: a dynamic body that locks every axis is not built and says so, and is built once it frees one and rebuilds" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const e = spawnCube(w, .{ .body = .{ .lock_rotation = .all, .lock_translation = .all } });
    log.expectErr(.{ .contains = "locks every axis" });
    h.tick(1);
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(usize, 0), w.resource(physics3d.Physics3D).?.bodyCount());
    body(w, e).lock_translation.y = false;
    body(w, e).rebuild = true;
    body(w, e).velocity = .{ .x = 1, .y = 1 };
    h.tick(30);
    try std.testing.expectEqual(@as(usize, 1), w.resource(physics3d.Physics3D).?.bodyCount());
    try approx(0, w.get(Transform3D, e).?.pos.x, 1e-5);
    try approx(0.5, w.get(Transform3D, e).?.pos.y, 1e-3);
}

test "physics3d: a tilted box on flat water rights itself under buoyancy forces at its four bottom corners" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    physics3d.Physics3D.setGravity(w.resource(physics3d.Physics3D).?, .{ .y = -9.81 });
    const e = spawnCube(w, .{
        .pos = .{ .y = 0.5 },
        .rot = Quat.axisAngle(.{ .z = 1 }, 0.6).mul(Quat.axisAngle(.{ .x = 1 }, -0.3)),
        .body = .{ .linear_damping = 1, .angular_damping = 2 },
        .density = 500,
    });
    w.add(e, Floater{});
    try std.testing.expect(upOf(w, e).y < 0.85);
    h.tick(600);
    try std.testing.expect(upOf(w, e).y > 0.999);
    try approx(0.377, w.get(Transform3D, e).?.pos.y, 0.02);
    try approx(0, body(w, e).velocity.length(), 0.01);
}
