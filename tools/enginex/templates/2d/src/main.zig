//! {{name}}: a crate you move with the arrow keys or WASD. {{scene_doc}}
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

/// The collision layers of a `Collider2D`. `src/project.zon` says which of them touch.
pub const Layer = enum { world, player, enemy, pickup };

pub const Game = struct {
    pub const components = .{ Mover, e.physics2d.Layers(Layer).Collider2D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        e.physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = m.v2(0, 0) });
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        e.behaviour.install(ctx.world, .{ .registry = ctx.registry });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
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
    .graph = "{{graph}}",
    .files = @import("game_files").files,
    .audio = false,
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

test {
    _ = @import("main_test.zig");
}
