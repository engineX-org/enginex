//! {{name}}: a crate you move with the arrow keys or WASD, under a lamp. The crate and the lamp are
//! `Sprite2D` and `PointLight2D` entities of the scene; the engine draws them, lit.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const std = @import("std");
const e = @import("enginex");

const m = e.math;
const text = e.text;
const Transform2D = e.transform.Transform2D;

pub const Mover = struct {
    /// World units per second.
    speed: f32 = 260,
};

/// Where the player pushes, each axis from -1 to 1.
pub const Move = struct { x: f32 = 0, y: f32 = 0 };

const Act = enum { left, right, up, down, quit };

pub const Game = struct {
    pub const components = .{Mover};

    map: e.input.ActionMap(Act) = .{},
    font: ?text.FontVar = null,

    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install(ctx.world);
        ctx.world.addSystem(.pre_update, e.transform.savePrev);
        e.camera.install(ctx.world, .{});
        e.sprite2d.install(ctx.world);
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx) !void {
        g.* = .{};
        if (ctx.mode != .headless) {
            g.font = .{ .font = text.loadFont("fonts/Cinzel.ttf") };
            text.finish();
        }
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.up, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.down, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.transform.settle(ctx.world);
        e.camera.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update();
        if (g.map.justPressed(.quit)) ctx.quit(0);
        push(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .y = g.map.axis(.up, .down) });
    }

    pub fn render(g: *Game, _: *e.app.Ctx, _: f32) void {
        const font = if (g.font) |*f| f else return;
        const style: text.Style = .{ .font = font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(e.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the crate", null);
    }
};

pub fn push(world: *e.ecs.World, dt: f32, move: Move) void {
    var it = world.query(.{ *Transform2D, Mover }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Mover)) |*t, b| {
            const v = m.v2(move.x, move.y);
            const len = v.length();
            if (len == 0) continue;
            t.pos = t.pos.add(v.scale(b.speed * dt / @max(len, 1)));
        }
    }
}

pub const options: e.app.Options = .{
    .name = "{{name}}",
    .scene = "scenes/main.scene",
    .graph = "{{graph}}",
    .files = @import("game_files").files,
    .audio = false,
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

test "the crate moves at its speed and the lamp, sprite and camera load with the scene" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    var q = w.query(.{ Transform2D, Mover }).chunks();
    const ch = q.next().?;
    const start = ch.slice(Transform2D)[0].pos;
    for (0..60) |_| push(w, 1.0 / 60.0, .{ .x = 1 });
    const moved = ch.slice(Transform2D)[0].pos.sub(start);
    try std.testing.expectApproxEqAbs(ch.slice(Mover)[0].speed, moved.x, 1);
    try std.testing.expectEqual(@as(f32, 0), moved.y);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.sprite2d.Sprite}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.lights2d.PointLight2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.camera.Camera2D}).count());
}

test "a scene and the editor's Add component can use every engine component, with only Mover listed here" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    for ([_][]const u8{ "Mover", "Transform2D", "Camera2D", "Sprite2D", "PointLight2D", "Tween", "TimelinePlayer", "Body2D" }) |name| {
        try std.testing.expect(h.ctx.registry.find(name) != null);
    }
}

test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{e.sprite2d.Sprite}).count());
}
