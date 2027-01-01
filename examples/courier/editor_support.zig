//! What Courier hands the scene editor (`zig build run -- --editor`): its world and scene, how to
//! rebuild itself from scene text, what an edit has to refresh, and the outlines of its objects.
//! `Game` exposes these as the `editor*` methods the engine's `Host.from` looks for.
const e = @import("enginex");
const std = @import("std");
const editor = e.editor;
const ecs = e.ecs;
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;
const Game = @import("game.zig").Game;
const level = @import("level.zig");
const scene_load = @import("scene_load.zig");

pub fn world(g: *Game) *ecs.World {
    return &g.world;
}

pub fn sceneRefs(g: *Game) editor.SceneRefs {
    return .{ .prefabs = &g.prefabs, .loaded = &g.scene_loaded.? };
}

/// Tears the game down and builds it again from `bytes`, as if the scene file said so. The game
/// restarts at its title screen; `play` skips that.
pub fn reload(g: *Game, bytes: []const u8) void {
    g.session.setOverride(bytes);
    g.destroy();
    g.session.ctx.run.time_scale = 1.0;
    g.load();
}

pub fn collisions(g: *Game, rows: []const e.project.Collision) void {
    const file: e.project.Project = .{ .collisions = rows };
    g.session.layers = file.collisionMatrix(comps.Layer) catch return;
}

pub fn files(g: *Game) *e.scene.Source {
    return &g.session.editor_files.first;
}

/// After an edit: what the game derives from the entity's components. Sprites refresh in place; a
/// change to anything the other objects depend on (rectangles, colliders, terrain art, zones, spawn points, enemies) asks for the scene to be built again once the edit ends.
pub fn finalize(g: *Game, ent: ecs.Entity) editor.Rebuild {
    const w = &g.world;
    inline for (.{ comps.Solid, comps.Hazard, comps.Terrain, comps.Breakable, comps.Zone, comps.Backdrop, comps.Hollow, comps.SpawnPoint, Enemy }) |T| {
        if (w.has(T, ent)) return .scene;
    }
    return .none;
}

/// The data files the Inspector can edit: terrain styles.
pub fn data(g: *Game) []const e.scene.DataSet {
    return &g.session.data_sets;
}

/// A style changed: the drawn colours and textures follow at once (the shapes read the style), and
/// the scene is built again when the edit ends because the outline, tufts and drips depend on it.
pub fn dataChanged(g: *Game, set: usize, path: []const u8) editor.Rebuild {
    _ = g;
    _ = set;
    _ = path;
    return .scene;
}

/// Play starts in the game, not on its title screen.
pub fn play(g: *Game) void {
    if (g.state == .title) g.startGame();
}

/// Outlines for the scene view on top of the sprites and colliders the engine outlines: solids, hazards
/// and the areas of zones, backdrops and the hidden hollow.
pub fn shapes(g: *Game, ent: ecs.Entity, out: *editor.ShapeList) void {
    shapesIn(g, &g.world, ent, out);
}

/// `shapes` for an entity of `w`, a world other than the game's (the context preview's).
pub fn shapesIn(_: *Game, w: *ecs.World, ent: ecs.Entity, out: *editor.ShapeList) void {
    if (w.get(comps.Solid, ent)) |s| {
        out.add(.{ .kind = .collider, .geom = .{ .rect = s.rect }, .z = -10 });
    }
    if (w.get(comps.Hazard, ent)) |h| {
        out.add(.{ .kind = .trigger, .geom = .{ .rect = h.rect }, .z = -5 });
    }
    inline for (.{ comps.Zone, comps.Backdrop, comps.Hollow }) |T| {
        if (w.get(T, ent)) |a| {
            out.add(.{ .kind = .trigger, .geom = .{ .rect = level.rpx(a.rect) }, .z = -20 });
        }
    }
}
