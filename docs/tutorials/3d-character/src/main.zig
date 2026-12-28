//! chase: the game of the 3D character tutorial in the guide. A hero runs and jumps around blocks
//! under an orbit camera, and two wolves find their way to the hero over a navigation mesh, steering
//! around each other.
//!
//!   zig build run                             play
//!   zig build run -- --editor                 open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=600  run 600 ticks without a window
const e = @import("enginex");
const std = @import("std");

const m = e.math;
const det = m.det;
const physics3d = e.physics3d;
const text = e.text;
const Body3D = physics3d.Body3D;
const CharacterState3D = physics3d.CharacterState3D;
const Quat = e.math3d.Quat;
const ThirdPersonOrbit = e.camera3d.ThirdPersonOrbit;
const Transform3D = e.transform.Transform3D;
const Vec3 = e.math3d.Vec3;

// ANCHOR: layers
pub const Layer = enum { world, player, enemy };

pub fn installPhysics(world: *e.ecs.World) void {
    var layers = physics3d.Layers(Layer).Matrix.none();
    layers.collide(.player, .world);
    layers.collide(.enemy, .world);
    layers.collide(.enemy, .player);
    physics3d.install(world, .{ .layers = layers });
}
// ANCHOR_END: layers

// ANCHOR: player
pub const Player = struct {
    /// Metres per second.
    speed: f32 = 3.2,
    /// The upward speed of a jump, in metres per second.
    jump_speed: f32 = 5,
};

/// Where the player runs this tick, in world space: `x` and `z` from -1 to 1, and a jump.
pub const Move = struct { x: f32 = 0, z: f32 = 0, jump: bool = false };

/// Pulls every character down while it is in the air: the physics world gives characters no gravity.
pub fn fall(world: *e.ecs.World, dt: f32) void {
    var it = world.query(.{ *Body3D, CharacterState3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body3D), ch.slice(CharacterState3D)) |*body, state| {
            body.velocity.y = if (state.on_floor) 0 else body.velocity.y - 9.81 * dt;
        }
    }
}

/// Sets the velocity of the player from `move`. True when a jump starts.
pub fn run(world: *e.ecs.World, move: Move) bool {
    var jumped = false;
    var it = world.query(.{ *Body3D, CharacterState3D, Player }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body3D), ch.slice(CharacterState3D), ch.slice(Player)) |*body, state, p| {
            const k = p.speed / @max(@sqrt(move.x * move.x + move.z * move.z), 1);
            body.velocity.x = move.x * k;
            body.velocity.z = move.z * k;
            if (move.jump and state.on_floor) {
                body.velocity.y = p.jump_speed;
                jumped = true;
            }
        }
    }
    return jumped;
}

pub fn faceMovement(world: *e.ecs.World) void {
    var it = world.query(.{ *Transform3D, Body3D, CharacterState3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform3D), ch.slice(Body3D)) |*t, body| {
            const v = body.velocity;
            if (v.x * v.x + v.z * v.z < 0.01) continue;
            t.rot = Quat.axisAngle(Vec3.up, det.atan2(v.x, v.z));
        }
    }
}
// ANCHOR_END: player

// ANCHOR: animation
pub const Params = struct { speed: e.anim.graph.ParamHandle, jump: e.anim.graph.ParamHandle };

pub fn installAnimation(ctx: *e.app.Ctx) !void {
    e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    const graph = try ctx.world.resource(e.anim.Anim).?.loadGraph("anim/character.animgraph");
    ctx.world.insertResource(Params{ .speed = graph.param("speed").?, .jump = graph.param("jump").? });
}

pub fn animate(world: *e.ecs.World, jumped: bool) void {
    const p = world.resource(Params).?;
    var it = world.query(.{ *e.anim.AnimGraph, Body3D, Player }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.anim.AnimGraph), ch.slice(Body3D)) |*graph, body| {
            graph.setFloat(p.speed, flatSpeed(body.velocity));
            if (jumped) graph.trigger(p.jump);
        }
    }
}

fn flatSpeed(v: Vec3) f32 {
    return @sqrt(v.x * v.x + v.z * v.z);
}
// ANCHOR_END: animation

// ANCHOR: camera
/// Turns every orbit camera by `d`, the look input of a tick in radians.
pub fn look(world: *e.ecs.World, d: m.Vec2) void {
    var it = world.query(.{*ThirdPersonOrbit}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(ThirdPersonOrbit)) |*orbit| orbit.look(d);
    }
}

/// The controls in world space: `right` and `forward` from -1 to 1, turned by the yaw of the orbit
/// camera, so forward runs away from the camera.
pub fn fromCamera(world: *e.ecs.World, right: f32, forward: f32, jump: bool) Move {
    var yaw: f32 = 0;
    var it = world.query(.{ThirdPersonOrbit}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(ThirdPersonOrbit)) |orbit| yaw = orbit.yaw;
    }
    const s = det.sin(yaw);
    const c = det.cos(yaw);
    return .{ .x = right * c - forward * s, .z = -right * s - forward * c, .jump = jump };
}
// ANCHOR_END: camera

// ANCHOR: wolves
pub const WolfParams = struct { speed: e.anim.graph.ParamHandle };

pub fn installWolves(ctx: *e.app.Ctx) !void {
    e.nav3d.install(ctx.world);
    e.nav3d.bakeFrom(ctx.world, Layer);
    e.steering.install(ctx.world, .{ .seed = 1 });
    const graph = try ctx.world.resource(e.anim.Anim).?.loadGraph("anim/wolf.animgraph");
    ctx.world.insertResource(WolfParams{ .speed = graph.param("speed").? });
}

pub fn animateWolves(world: *e.ecs.World) void {
    const p = world.resource(WolfParams).?;
    var it = world.query(.{ *e.anim.AnimGraph, Body3D, e.nav3d.NavAgent3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.anim.AnimGraph), ch.slice(Body3D)) |*graph, body| graph.setFloat(p.speed, flatSpeed(body.velocity));
    }
}
// ANCHOR_END: wolves

const Act = enum { left, right, forward, back, jump, turn_left, turn_right, capture, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, physics3d.Layers(Layer).Collider3D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    captured: bool = false,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
        physics3d.installCameraCollision(ctx.world);
        try installAnimation(ctx);
        try installWolves(ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.loadUpTo("fonts/Cinzel.ttf", 126) }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.forward, &.{ .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.back, &.{ .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        g.map.bind(.turn_left, &.{ .{ .key = .LEFT }, .{ .key = .Q } });
        g.map.bind(.turn_right, &.{ .{ .key = .RIGHT }, .{ .key = .E } });
        g.map.bind(.capture, &.{.{ .key = .TAB }});
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        if (ctx.mode != .headless) return;
        ctx.world.update(0);
        e.camera3d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        if (g.map.justPressed(.capture)) {
            g.captured = !g.captured;
            ctx.run.lockMouse(g.captured);
        }
        var turn = ctx.input.look(dt);
        turn.x += g.map.axis(.turn_left, .turn_right) * 2.5 * dt;
        look(ctx.world, turn);
        const move = fromCamera(ctx.world, g.map.axis(.left, .right), g.map.axis(.back, .forward), g.map.justPressed(.jump));
        fall(ctx.world, dt);
        const jumped = run(ctx.world, move);
        faceMovement(ctx.world);
        animate(ctx.world, jumped);
        animateWolves(ctx.world);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "WASD run, Space jumps, Q and E or the mouse turn the camera (Tab captures it)", null);
    }
};
// ANCHOR_END: game

pub const options: e.app.Options = .{
    .name = "chase",
    .scene = "scenes/main.scene",
    .graph = "chase.zon",
    .files = @import("game_files").files,
    .audio = false,
    .high_dpi = false,
    .loading_frame = true,
    .editor = .{ .new_entity_components = &.{"Transform3D"}, .grid = 1 },
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

fn play(world: *e.ecs.World, ticks: usize, move: Move) void {
    const dt: f32 = @floatCast(e.app.tick_seconds);
    for (0..ticks) |_| {
        fall(world, dt);
        const jumped = run(world, move);
        faceMovement(world);
        animate(world, jumped);
        animateWolves(world);
        world.update(dt);
    }
}

fn flatDistance(a: Vec3, b: Vec3) f32 {
    const d = a.sub(b);
    return @sqrt(d.x * d.x + d.z * d.z);
}

test "the hero stands on the ground, runs, faces the way it runs and jumps" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    play(w, 30, .{});
    try std.testing.expect(w.get(CharacterState3D, hero).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 0), w.get(Transform3D, hero).?.pos.y, 0.05);

    const start = w.get(Transform3D, hero).?.pos;
    play(w, 60, .{ .x = 1 });
    const moved = w.get(Transform3D, hero).?;
    try std.testing.expectApproxEqAbs(@as(f32, 3.2), moved.pos.x - start.x, 0.15);
    const facing = moved.rot.rotate(.{ .z = 1 });
    try std.testing.expectApproxEqAbs(@as(f32, 1), facing.x, 0.01);

    play(w, 1, .{ .jump = true });
    play(w, 20, .{});
    try std.testing.expect(w.get(Transform3D, hero).?.pos.y > 0.8);
    play(w, 60, .{});
    try std.testing.expect(w.get(CharacterState3D, hero).?.on_floor);
}

test "forward runs away from the orbit camera, whichever way it looks" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const straight = fromCamera(w, 0, 1, false);
    try std.testing.expectApproxEqAbs(@as(f32, -1), straight.z, 1e-5);
    look(w, .{ .x = -std.math.pi / 2.0, .y = 0 });
    const turned = fromCamera(w, 0, 1, false);
    try std.testing.expectApproxEqAbs(@as(f32, -1), turned.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), turned.z, 1e-4);
}

// ANCHOR: wolves_test
test "the wolves go round the wall to the hero and keep apart from each other" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    const wolves = [_]e.ecs.Entity{ h.ctx.scenes.first().?.find(21).?, h.ctx.scenes.first().?.find(22).? };
    var closest: f32 = std.math.inf(f32);
    for (0..600) |_| {
        play(w, 1, .{});
        const a = w.get(Transform3D, wolves[0]).?.pos;
        const b = w.get(Transform3D, wolves[1]).?.pos;
        closest = @min(closest, flatDistance(a, b));
    }
    const at = w.get(Transform3D, hero).?.pos;
    for (wolves) |wolf| {
        try std.testing.expectEqual(e.nav3d.AgentState.arrived, w.get(e.nav3d.NavAgent3D, wolf).?.state);
        try std.testing.expect(flatDistance(w.get(Transform3D, wolf).?.pos, at) < 1.6);
    }
    try std.testing.expect(closest > 0.6);
}
// ANCHOR_END: wolves_test

test "the committed navigation mesh is a fresh bake of the scene" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    play(h.ctx.world, 1, .{});
    try std.testing.expect(e.nav3d.ready(h.ctx.world));
    try std.testing.expectEqual(e.nav3d.sourceHash(h.ctx.world).?, e.nav3d.loadedStamp(h.ctx.world).?);
}
