const app = @import("app.zig");
const ecs = @import("ecs/ecs.zig");
const log = @import("log.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const std = @import("std");

const Vec2 = math.Vec2;
const Body2D = physics2d.Body2D;
const Transform2D = physics2d.Transform2D;
const Layer = enum { solid };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = physics2d.Layers(Layer).Collider2D;
const dt: f32 = @floatCast(app.tick_seconds);
const Push = struct {
    force: Vec2 = .{},

    pub fn update(self: *Push, go: ecs.GameObject) void {
        go.get(Body2D).?.addForce(self.force);
    }
};

const Game = struct {
    pub const components = .{ Collider, Push };

    pub fn install(ctx: *app.Ctx) void {
        var mx = physics2d.Layers(Layer).Matrix.none();
        mx.collide(.solid, .solid);
        physics2d.install(ctx.world, .{ .layers = mx, .gravity = math.v2(0, 0) });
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
const mass: f32 = 1024;
const inertia: f32 = mass * (32 * 32 + 32 * 32) / 12.0;

fn spawnBox(w: *ecs.World, o: struct { pos: Vec2 = .{}, body: Body2D = .{} }) ecs.Entity {
    return w.spawn(.{
        Transform2D{ .pos = o.pos },
        o.body,
        Collider{ .shape = .{ .box = .{ .x = 16, .y = 16 } }, .layer = .solid },
    });
}

fn body(w: *ecs.World, e: ecs.Entity) *Body2D {
    return w.get(Body2D, e).?;
}

fn approx(want: f32, got: f32, tol: f32) !void {
    std.testing.expectApproxEqAbs(want, got, tol) catch |err| {
        log.err("want {d}, got {d} (tolerance {d})\n", .{ want, got, tol });
        return err;
    };
}

test "physics2d: an impulse gives a dynamic body the velocity of impulse over mass, on top of a velocity written in the same tick" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const box = spawnBox(w, .{});
    h.tick(1);
    body(w, box).velocity = .{ .y = 5 };
    body(w, box).addImpulse(.{ .x = 2 * mass });
    h.tick(1);
    try approx(2, body(w, box).velocity.x, 1e-4);
    try approx(5, body(w, box).velocity.y, 1e-4);
}

test "physics2d: a force added once acts in one step only, a force a script adds every tick acts in each, and one added while paused waits" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const once = spawnBox(w, .{});
    const held = spawnBox(w, .{ .pos = .{ .x = 200 } });
    w.add(held, Push{ .force = .{ .x = 60 * mass } });
    h.tick(1);
    const held_v0 = body(w, held).velocity.x;
    body(w, once).addForce(.{ .x = 60 * mass });
    h.tick(3);
    try approx(60 * dt, body(w, once).velocity.x, 1e-4);
    try approx(held_v0 + 3 * 60 * dt, body(w, held).velocity.x, 1e-4);

    h.ctx.run.time_scale = 0;
    body(w, once).addForce(.{ .x = 60 * mass });
    h.tick(2);
    try approx(60 * dt, body(w, once).velocity.x, 1e-4);
    h.ctx.run.time_scale = 1;
    h.tick(2);
    try approx(2 * 60 * dt, body(w, once).velocity.x, 1e-4);
}

test "physics2d: a force at a point off the center of mass spins the body, and two opposite ones turn it without moving it" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const at = Vec2{ .x = 3000, .y = -1200 };
    const pushed = spawnBox(w, .{ .pos = at });
    const turned = spawnBox(w, .{ .pos = at.add(.{ .y = 200 }) });
    const spun = spawnBox(w, .{ .pos = at.add(.{ .y = 400 }) });
    h.tick(1);
    const force: f32 = 60 * mass;
    body(w, pushed).addForceAt(.{ .force = .{ .x = force }, .point = at.add(.{ .y = -16 }) });
    body(w, turned).addForceAt(.{ .force = .{ .x = force }, .point = at.add(.{ .y = 200 - 16 }) });
    body(w, turned).addForceAt(.{ .force = .{ .x = -force }, .point = at.add(.{ .y = 200 + 16 }) });
    body(w, spun).addTorque(16 * force);
    h.tick(1);
    try approx(60 * dt, body(w, pushed).velocity.x, 1e-4);
    try approx(16 * force / inertia * dt, body(w, pushed).angular_velocity, 1e-4);
    try approx(0, body(w, turned).velocity.length(), 1e-4);
    try approx(32 * force / inertia * dt, body(w, turned).angular_velocity, 1e-4);
    try approx(16 * force / inertia * dt, body(w, spun).angular_velocity, 1e-4);
}

test "physics2d: an impulse at a point off the center of mass gives the linear velocity of impulse over mass and the angular velocity of its moment over the inertia" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const at = Vec2{ .x = -900, .y = 700 };
    const box = spawnBox(w, .{ .pos = at });
    h.tick(1);
    const impulse: f32 = 2 * mass;
    body(w, box).addImpulseAt(.{ .impulse = .{ .x = impulse }, .point = at.add(.{ .y = -16 }) });
    h.tick(1);
    try approx(2, body(w, box).velocity.x, 1e-4);
    try approx(0, body(w, box).velocity.y, 1e-4);
    try approx(16 * impulse / inertia, body(w, box).angular_velocity, 1e-4);
}

test "physics2d: a body with rotation locked does not turn when pushed off center, and one with translation locked on x does not move along x" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    const upright = spawnBox(w, .{ .body = .{ .lock_rotation = .{ .z = true }, .can_sleep = false } });
    const rail = spawnBox(w, .{ .pos = .{ .x = 200 }, .body = .{ .lock_translation = .{ .x = true }, .can_sleep = false } });
    h.tick(1);
    body(w, upright).addImpulseAt(.{ .impulse = .{ .x = 2 * mass }, .point = .{ .y = -16 } });
    body(w, rail).addImpulse(.{ .x = 2 * mass, .y = mass });
    h.tick(30);
    try approx(0, w.get(Transform2D, upright).?.rot, 1e-6);
    try approx(0, body(w, upright).angular_velocity, 1e-6);
    try approx(2, body(w, upright).velocity.x, 1e-4);
    try approx(200, w.get(Transform2D, rail).?.pos.x, 1e-4);
    try approx(0, body(w, rail).velocity.x, 1e-6);
    try approx(1, body(w, rail).velocity.y, 1e-4);
    try std.testing.expect(w.get(Transform2D, rail).?.pos.y > 0.4);
}
