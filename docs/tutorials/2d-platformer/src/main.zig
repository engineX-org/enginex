//! platformer: the game of the 2D platformer tutorial in the guide. A crate runs and jumps on rock
//! ledges in a dark cave, lit by a lantern, and touching the crystal at the far end lifts it away.
//!
//!   zig build run                             play
//!   zig build run -- --editor                 open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=600  run 600 ticks without a window
const e = @import("enginex");
const std = @import("std");

const m = e.math;
const physics2d = e.physics2d;
const text = e.text;
const Body2D = physics2d.Body2D;
const CharacterState2D = physics2d.CharacterState2D;
const Transform2D = e.transform.Transform2D;

// ANCHOR: layers
pub const Layer = enum { world, player, pickup };

pub fn installPhysics(world: *e.ecs.World) void {
    var layers = physics2d.Layers(Layer).Matrix.none();
    layers.collide(.player, .world);
    layers.collide(.player, .pickup);
    physics2d.install(world, .{ .layers = layers });
}
// ANCHOR_END: layers

// ANCHOR: player
pub const Player = struct {
    /// Pixels per second, sideways.
    speed: f32 = 380,
    /// The upward speed of a jump, in pixels per second.
    jump_speed: f32 = 980,
    /// Pixels per second squared. Character bodies get no gravity from the physics world.
    gravity: f32 = 2600,
};

/// What the player asks for this tick: `x` from -1 to 1, and a jump.
pub const Move = struct { x: f32 = 0, jump: bool = false };

pub fn run(world: *e.ecs.World, dt: f32, move: Move) void {
    var it = world.query(.{ *Body2D, CharacterState2D, Player }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body2D), ch.slice(CharacterState2D), ch.slice(Player)) |*body, state, p| {
            var v = body.velocity;
            v.x = move.x * p.speed;
            v.y = if (state.on_floor) p.gravity * dt else v.y + p.gravity * dt;
            if (state.on_ceiling) v.y = @max(v.y, 0);
            if (move.jump and state.on_floor) v.y = -p.jump_speed;
            body.velocity = v;
        }
    }
}
// ANCHOR_END: player

// ANCHOR: crystal
pub const Crystal = struct {
    taken: bool = false,

    pub const scene_skip = .{"taken"};

    pub fn onTriggerEnter(c: *Crystal, go: e.ecs.GameObject, other: e.ecs.GameObject) void {
        if (c.taken or !other.has(Player)) return;
        c.taken = true;
        Crystal.liftAway(go) catch |err| e.report.add(go.world(), "crystal: {t}", .{err});
    }

    fn liftAway(go: e.ecs.GameObject) !void {
        const world = go.world();
        const at = go.get(Transform2D).?.pos;
        var cmd = world.commands();
        var all = world.resource(e.anim.Anim).?.parallel(&cmd);
        try all.tween(.{ .target = go.entity(), .path = "Transform2D.pos", .to = .of(at.add(m.v2(0, -160))), .seconds = 1.2, .ease = .out_cubic });
        try all.tween(.{ .target = go.entity(), .path = "Transform2D.scale", .to = .of(m.v2(0, 0)), .seconds = 1.2, .ease = .in_back });
        try all.tween(.{ .target = go.entity(), .path = "PointLight2D.intensity", .to = .of(@as(f32, 0)), .seconds = 1.2 });
    }
};
// ANCHOR_END: crystal

// ANCHOR: scenes
pub const level_scene = "scenes/main.scene";
pub const end_scene = "scenes/end.scene";

/// True on the tick after the tweens that lift a crystal away have all ended. `cursor` is where the game is in
/// the animation events.
pub fn crystalLifted(world: *e.ecs.World, cursor: *e.ecs.Events(e.anim.Event).Cursor) bool {
    for (world.resource(e.ecs.Events(e.anim.Event)).?.read(cursor)) |ev| {
        if (ev.kind == .group_done and world.get(Crystal, ev.target) != null) return true;
    }
    return false;
}
// ANCHOR_END: scenes

const Act = enum { left, right, jump, again, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, physics2d.Layers(Layer).Collider2D, Crystal };

    map: e.input.ActionMap(Act) = .{},
    anim_events: e.ecs.Events(e.anim.Event).Cursor = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .key = .UP }, .{ .key = .W }, .{ .button = .a } });
        g.map.bind(.again, &.{ .{ .key = .ENTER }, .{ .button = .start } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.camera2d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        run(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .jump = g.map.justPressed(.jump) });
        const ended = ctx.scenes.find(end_scene) != null;
        const next: ?[]const u8 = if (crystalLifted(ctx.world, &g.anim_events)) end_scene else if (ended and g.map.justPressed(.again)) level_scene else null;
        const path = next orelse return;
        _ = ctx.scenes.change(path, .{}) catch |err| ctx.report("cannot change to {s}: {t}", .{ path, err });
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        var found = false;
        var it = ctx.world.query(.{Crystal}).chunks();
        while (it.next()) |ch| for (ch.slice(Crystal)) |c| {
            found = found or c.taken;
        };
        const ended = ctx.scenes.find(end_scene) != null;
        const line = if (ended) "The crystal is yours. Enter plays again" else if (found) "You found the crystal" else "Arrow keys or A and D run, Space jumps";
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), line, null);
    }
};
// ANCHOR_END: game

pub const options: e.app.Options = .{
    .name = "platformer",
    .graph = "platformer.zon",
    .files = @import("game_files").files,
    .audio = false,
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

fn play(world: *e.ecs.World, ticks: usize, move: Move) void {
    const dt: f32 = @floatCast(e.app.tick_seconds);
    for (0..ticks) |_| {
        run(world, dt, move);
        world.update(dt);
    }
}

test "the player lands on the floor, jumps and lands again" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const player = h.ctx.scenes.first().?.find(2).?;
    play(w, 60, .{});
    try std.testing.expect(w.get(CharacterState2D, player).?.on_floor);
    const ground = w.get(Transform2D, player).?.pos.y;
    try std.testing.expectApproxEqAbs(@as(f32, 228), ground, 2);

    play(w, 1, .{ .jump = true });
    play(w, 15, .{});
    try std.testing.expect(w.get(Transform2D, player).?.pos.y < ground - 100);
    play(w, 60, .{});
    try std.testing.expect(w.get(CharacterState2D, player).?.on_floor);
    try std.testing.expectApproxEqAbs(ground, w.get(Transform2D, player).?.pos.y, 2);
}

test "the camera follows the player to the right and stops within its dead zone" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const camera = h.ctx.scenes.first().?.find(1).?;
    const player = h.ctx.scenes.first().?.find(2).?;
    play(w, 30, .{});
    const start = w.get(Transform2D, camera).?.pos.x;
    play(w, 120, .{ .x = 1 });
    play(w, 90, .{});
    const now = w.get(Transform2D, camera).?.pos.x;
    try std.testing.expect(now > start + 300);
    try std.testing.expect(@abs(w.get(Transform2D, player).?.pos.x - now) <= 121);
}

// ANCHOR: crystal_test
test "touching the crystal takes it, and the tweens lift it, shrink it and put out its light" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    const crystal = h.ctx.scenes.first().?.find(40).?;
    physics2d.teleport(w, h.ctx.scenes.first().?.find(2).?, m.v2(1560, 228));
    play(w, 30, .{ .x = 1 });
    try std.testing.expect(w.get(Crystal, crystal).?.taken);
    play(w, 72, .{});
    const t = w.get(Transform2D, crystal).?;
    try std.testing.expectEqual(m.v2(1700, 100), t.pos);
    try std.testing.expectEqual(m.v2(0, 0), t.scale);
    try std.testing.expectEqual(@as(f32, 0), w.get(e.lights2d.PointLight2D, crystal).?.intensity);
}
// ANCHOR_END: crystal_test

// ANCHOR: end_test
test "once the crystal's tweens end the world holds only the end scene, and Enter brings back the level with its camera placed" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    physics2d.teleport(w, h.ctx.scenes.first().?.find(2).?, m.v2(1560, 228));
    play(w, 30, .{ .x = 1 });
    h.tick(90);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.scenes.count());
    try std.testing.expect(h.ctx.scenes.find(end_scene) != null);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{Player}).count());
    try std.testing.expectEqual(@as(usize, 0), w.query(.{Crystal}).count());
    try std.testing.expectEqual(h.ctx.scenes.first().?.entities.len, w.entityCount());

    try h.tap(.{ .target = .{ .action = .{ .map = .again } } });
    try std.testing.expect(h.ctx.scenes.find(level_scene) != null);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{Player}).count());
    try std.testing.expectApproxEqAbs(@as(f32, -240), e.camera2d.view(w, 0).center.x, 1);
}
// ANCHOR_END: end_test

test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "scenes/main.scene") != null);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{Player}).count());
}
