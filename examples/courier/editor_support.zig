//! What Courier hands the scene editor (`zig build run -- --editor`): its world and scene, how to
//! rebuild itself from scene text, what an edit has to refresh, and the outlines of its objects.
//! `Game` exposes these as the `editor*` methods the engine's `Host.from` looks for.
const std = @import("std");
const e = @import("enginex");
const editor = e.editor;
const m = e.math;
const ecs = e.ecs;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const v2 = m.v2;
const Game = @import("game.zig").Game;
const scene_load = @import("scene_load.zig");
const comps = @import("components.zig");
const level = @import("level.zig");
const terrain = @import("terrain.zig");
const Enemy = @import("enemy.zig").Enemy;

pub fn world(g: *Game) *ecs.World {
    return &g.world;
}

pub fn sceneRefs(g: *Game) editor.SceneRefs {
    return .{ .prefabs = &g.prefabs, .loaded = &g.scene_loaded.? };
}

/// Tears the game down and builds it again from `bytes`, as if the scene file said so. The game
/// restarts at its title screen; `play` skips that.
pub fn reload(g: *Game, bytes: []const u8) void {
    scene_load.setOverride(bytes);
    g.destroy();
    e.app.time_scale = 1.0;
    g.create();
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

var data_sets: [1]e.scene.DataSet = undefined;
var data_ready = false;

/// The data files the Inspector can edit: terrain styles.
pub fn data(g: *Game) []const e.scene.DataSet {
    _ = g;
    if (!data_ready) {
        data_sets[0] = terrain.styles().dataSet("style", ".style");
        data_ready = true;
    }
    return &data_sets;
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

fn rectAround(at: Vec2, half: Vec2) Rect {
    return .{ .pos = at.sub(half), .size = half.scale(2) };
}

/// Outlines for the scene view: sprites, solids, hazards, colliders and the areas of zones, camera
/// regions and backdrops. Anything else shows as a point at its transform.
pub fn shapes(g: *Game, ent: ecs.Entity, out: *editor.ShapeList) void {
    shapesIn(g, &g.world, ent, out);
}

/// `shapes` for an entity of `w`, a world other than the game's (the context preview's).
pub fn shapesIn(g: *Game, w: *ecs.World, ent: ecs.Entity, out: *editor.ShapeList) void {
    _ = g;
    const at: Vec2 = if (e.transform.computeWorld2D(w, ent)) |t| t.pos else .{};
    var drawn = false;
    if (w.get(e.sprite2d.Sprite2D, ent)) |sp| {
        if (sp.texture.len > 0) {
            const quad = e.sprite2d.quadOf(sp.*, e.gfx.texture(sp.texture)).rect;
            const k = if (e.transform.computeWorld2D(w, ent)) |t| t.scale else Vec2.one;
            out.add(.{ .kind = .sprite, .geom = .{ .rect = .{ .pos = at.add(quad.pos.mul(k)), .size = quad.size.mul(k) } }, .z = sp.z });
            drawn = true;
        }
    }
    if (w.get(comps.Solid, ent)) |s| {
        out.add(.{ .kind = .collider, .geom = .{ .rect = s.rect }, .z = -10 });
        drawn = true;
    }
    if (w.get(comps.Hazard, ent)) |h| {
        out.add(.{ .kind = .trigger, .geom = .{ .rect = h.rect }, .z = -5 });
        drawn = true;
    }
    if (w.get(comps.Collider, ent)) |col| {
        if (!w.has(comps.Solid, ent) and !w.has(comps.Hazard, ent)) {
            const c = at.add(col.offset);
            const kind: editor.ShapeKind = if (col.is_trigger) .trigger else .collider;
            switch (col.shape) {
                .box => |half| out.add(.{ .kind = kind, .geom = .{ .rect = rectAround(c, half) } }),
                .circle => |r| out.add(.{ .kind = kind, .geom = .{ .circle = .{ .c = c, .r = r } } }),
                .capsule => |cp| out.add(.{ .kind = kind, .geom = .{ .capsule = .{ .a = c.add(cp.a), .b = c.add(cp.b), .r = cp.radius } } }),
            }
            drawn = true;
        }
    }
    inline for (.{ comps.Zone, comps.Backdrop, comps.Hollow }) |T| {
        if (w.get(T, ent)) |a| {
            out.add(.{ .kind = .trigger, .geom = .{ .rect = level.rpx(a.rect) }, .z = -20 });
            drawn = true;
        }
    }
    if (!drawn and w.has(comps.Transform2D, ent)) out.add(.{ .kind = .marker, .geom = .{ .point = at } });
}
