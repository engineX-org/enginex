//! tiles2d: a room drawn from one `TileMap2D` (`enginex.tilemap2d`). The tile set
//! `assets/tiles/tiles.tileset` says which tiles are walls, and the hero walks into them; spikes send
//! the hero back to the start.
//!
//!   zig build tiles2d                          play
//!   zig build tiles2d -- --editor              the scene in the editor (Debug builds)
//!
//! The rendered check is in `check_main.zig` (`zig build test-tiles2d`), the tests of the game in
//! `main_test.zig`.
//!
//! Keys: the arrow keys or WASD walk, Esc quits.
const e = @import("enginex");
const std = @import("std");

const m = e.math;
const tilemap2d = e.tilemap2d;
const Transform2D = e.transform.Transform2D;

pub const Layer = enum { world, player };

pub const Hero = struct {
    /// World units per second.
    speed: f32 = 160,
    spawn: m.Vec2 = .{},
};

pub const Act = enum { left, right, up, down, quit };

pub const Game = struct {
    pub const components = .{ Hero, e.physics2d.Layers(Layer).Collider2D };

    map: e.input.ActionMap(Act) = .{},
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        e.physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = m.v2(0, 0) });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.camera2d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        walk(ctx.world, m.v2(g.map.axis(.left, .right), g.map.axis(.up, .down)));
    }
};

/// Sets the hero's velocity from `dir` (each axis -1 to 1), and sends the hero back to the start when it
/// stands on a tile named "spikes".
pub fn walk(w: *e.ecs.World, dir: m.Vec2) void {
    const grid = levelMap(w);
    var it = w.query(.{ Transform2D, *e.physics2d.Body2D, Hero }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Transform2D), ch.slice(e.physics2d.Body2D), ch.slice(Hero)) |ent, t, *body, hero| {
            const len = dir.length();
            body.velocity = if (len > 0) dir.scale(hero.speed / @max(len, 1)) else .{};
            const map = grid orelse continue;
            const under = map.tile(map.cellAt(t.pos) orelse continue) orelse continue;
            if (std.mem.eql(u8, under.name, "spikes")) e.physics2d.teleport(w, ent, hero.spawn);
        }
    }
}

pub fn levelMap(w: *e.ecs.World) ?tilemap2d.Map {
    var it = w.query(.{tilemap2d.TileMap2D}).chunks();
    const ch = it.next() orelse return null;
    return tilemap2d.Map.of(w, ch.entities()[0]);
}

pub const options: e.app.Options = .{
    .name = "tiles2d",
    .graph = "tiles2d.zon",
    .files = @import("game_files").files,
    .audio = false,
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, options);
}

test {
    _ = @import("main_test.zig");
}
