//! tiles2d: a room drawn from one `TileMap2D` (`enginex.tilemap2d`). The tile set
//! `assets/tiles/tiles.tileset` says which tiles are walls, and the hero walks into them. The ledge is a
//! one-way tile: the hero crosses it going up the screen and stops on it coming down. The spikes are
//! trigger tiles, and the hero that touches one goes back to the start.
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
    /// Half the side of the box that `spikes` looks for trigger tiles in, the radius of the collider.
    reach: f32 = 11,
};

pub const Act = enum { left, right, up, down, quit };

pub const Game = struct {
    pub const components = .{ Hero, e.physics2d.Layers(Layer).Collider2D };

    map: e.input.ActionMap(Act) = .{},
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        e.physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = m.v2(0, 0) });
        ctx.world.addSystem(.update, spikes);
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
        if (g.map.justPressed(.quit)) ctx.quit(0);
        walk(ctx.world, m.v2(g.map.axis(.left, .right), g.map.axis(.up, .down)));
    }
};

/// Sets the hero's velocity from `dir` (each axis -1 to 1).
pub fn walk(w: *e.ecs.World, dir: m.Vec2) void {
    var it = w.query(.{ *e.physics2d.Body2D, Hero }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.physics2d.Body2D), ch.slice(Hero)) |*body, hero| {
            const len = dir.length();
            body.velocity = if (len > 0) dir.scale(hero.speed / @max(len, 1)) else .{};
        }
    }
}

/// Sends a hero back to its start when it goes into a trigger tile named "spikes". The trigger event names
/// the map and the hero, and `Map.flagged` gives the trigger tiles the hero touches.
fn spikes(w: *e.ecs.World, touches: e.ecs.EventReader(e.physics2d.Event)) void {
    var cells: std.ArrayList(tilemap2d.Cell) = .empty;
    defer cells.deinit(e.fileio.alloc);
    for (touches.read()) |ev| {
        if (ev.kind != .trigger_enter) continue;
        const hero = w.get(Hero, ev.b) orelse continue;
        const map = tilemap2d.Map.of(w, ev.a) orelse continue;
        map.flagged(.{ .gpa = e.fileio.alloc, .flag = .trigger, .center = w.get(Transform2D, ev.b).?.pos, .half = m.v2(hero.reach, hero.reach), .out = &cells });
        for (cells.items) |cell| {
            if (!std.mem.eql(u8, map.tile(cell).?.name, "spikes")) continue;
            e.physics2d.teleport(w, ev.b, hero.spawn);
            break;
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
