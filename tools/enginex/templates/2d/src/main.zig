//! {{name}}: a crate you move with the arrow keys or WASD, under a lamp. The crate and the lamp are
//! `Sprite2D` and `PointLight2D` entities of the scene; the engine draws them, lit.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const e = @import("enginex");
const std = @import("std");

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
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.up, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.down, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.transform.settle2D(ctx.world);
        e.camera2d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        push(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .y = g.map.axis(.up, .down) });
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the crate", null);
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
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.sprite2d.Sprite2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.lights2d.PointLight2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.camera2d.Camera2D}).count());
}

test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "scenes/main.scene") != null);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{e.sprite2d.Sprite2D}).count());
}
