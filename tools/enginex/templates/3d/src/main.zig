//! {{name}}: a cube you move with the arrow keys or WASD, on a ground lit by a sun and a lamp.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const e = @import("enginex");
const std = @import("std");

const m = e.math;
const text = e.text;
const render3d = e.render3d;
const Transform3D = e.transform.Transform3D;

/// Components named in `components` can be written in scene files and edited.
pub const Mover = struct {
    /// Metres per second.
    speed: f32 = 5,
};

/// Where the player pushes: `x` to the right, `z` towards the camera, each from -1 to 1.
pub const Move = struct { x: f32 = 0, z: f32 = 0 };

const Act = enum { left, right, forward, back, quit };

/// The collision layers of a `Collider3D`. `src/project.zon` says which of them touch.
pub const Layer = enum { world, player, enemy, pickup };

pub const Game = struct {
    pub const components = .{ Mover, e.physics3d.Layers(Layer).Collider3D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        e.physics3d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer) });
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        e.behaviour.install(ctx.world, .{ .registry = ctx.registry });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.loadUpTo("fonts/Cinzel.ttf", 126) }, .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        if (ctx.mode != .headless) return;
        e.camera3d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        push(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .z = g.map.axis(.forward, .back) });
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the cube", null);
    }
};

pub fn push(world: *e.ecs.World, dt: f32, move: Move) void {
    var it = world.query(.{ *Transform3D, Mover }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform3D), ch.slice(Mover)) |*t, mv| {
            const len = @sqrt(move.x * move.x + move.z * move.z);
            if (len == 0) continue;
            const k = mv.speed * dt / @max(len, 1);
            t.pos.x += move.x * k;
            t.pos.z += move.z * k;
        }
    }
}

pub const options: e.app.Options = .{
    .name = "{{name}}",
    .graph = "{{graph}}",
    .files = @import("game_files").files,
    .audio = false,
    .high_dpi = false,
    .loading_frame = true,
    .editor = .{ .new_entity_components = &.{"Transform3D"}, .grid = 1 },
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

test {
    _ = @import("main_test.zig");
}
