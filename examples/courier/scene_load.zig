//! Builds Courier's world from `scenes/chapter1.scene`.
//!
//! `scene.load` spawns the entities of the file in file order, with the components the file names and
//! the ones those derive (see `scene_derives` in components.zig). `finalize` then fills in what depends
//! on the game: pixel rectangles from tiles, colliders, textures, terrain shapes, enemy state, and the
//! few facts the game keeps for itself (zones, camera regions, spawn points).
//!
//! Spawn order is the order of the file, which is the order the old `level.zig` tables were walked in,
//! so enemy ids and the sequence of random numbers are unchanged. Draw order at equal z follows the
//! scene ids, which ascend in file order (`sprite2d.orderKey`).
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const ecs = e.ecs;
const scene = e.scene;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const comps = @import("components.zig");
const level = @import("level.zig");
const terrain_mod = @import("terrain.zig");
const types = @import("scene_types.zig");
const Terrain = terrain_mod.Terrain;
const enemy_mod = @import("enemy.zig");
const Foreground = @import("foreground.zig").Foreground;
const Game = @import("game.zig").Game;
const Enemy = enemy_mod.Enemy;
const Hero = @import("player.zig").Hero;
const Scarf = @import("scarf.zig").Scarf;
const CharacterState2D = comps.CharacterState2D;
const Transform2D = comps.Transform2D;
const alloc = e.fileio.alloc;
const tile = level.tile;

/// Where the game keeps the facts it reads out of the scene.
pub const Facts = struct {
    zones: [8]Rect = @splat(.{}),
    backdrops: [8]Rect = undefined,
    backdrop_n: usize = 0,
    hollow: Rect = .{},
    bridge: Rect = .{},
    start: Vec2 = .{},
    relic: Vec2 = .{},
    bridge_ring: Vec2 = .{},
    escape: [8]Escape = undefined,
    escape_n: usize = 0,

    pub const Escape = struct { at: Vec2, patrol: f32 };

    pub fn backdropRects(f: *const Facts) []const Rect {
        return f.backdrops[0..f.backdrop_n];
    }
};

/// Scene text to load instead of the file (the editor's current scene). Null: read the file.
var override: ?[:0]u8 = null;

/// Makes `load` read `bytes` instead of `scenes/chapter1.scene`, until the process ends. The editor sets it.
pub fn setOverride(bytes: []const u8) void {
    const copy = scene.dupeZ(alloc, bytes) catch @panic("oom");
    if (override) |old| alloc.free(old);
    override = copy;
}

/// Loads the scene and builds the world. Stops with the message (file, line, column) when the file is
/// wrong: there is no game without it.
pub fn load(g: *Game) void {
    g.prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    terrain_mod.useSource(types.source());
    var diag: scene.Diag = .{};
    const loaded = if (override) |bytes|
        scene.loadBytes(&g.world, &g.prefabs, types.scene_path, bytes, .{ .diag = &diag })
    else
        scene.load(&g.world, &g.prefabs, types.scene_path, .{ .diag = &diag });
    g.scene_loaded = loaded catch |err|
        std.debug.panic("cannot load {s}: {s}\n{s}", .{ types.scene_path, @errorName(err), diag.message() });
    finalize(g, &g.scene_loaded.?);
    spawnPlanks(g);
}

pub fn unload(g: *Game) void {
    if (g.scene_loaded) |*l| l.deinit();
    g.scene_loaded = null;
    g.prefabs.deinit();
}

/// Terrain specs, in file order, and the entity each belongs to.
fn finalize(g: *Game, res: *scene.LoadResult) void {
    const w = &g.world;
    const f = &g.facts;
    var specs: std.ArrayList(@import("terrain.zig").Spec) = .empty;
    defer specs.deinit(alloc);
    var terrain_ents: std.ArrayList(ecs.Entity) = .empty;
    defer terrain_ents.deinit(alloc);

    for (res.entities) |ent| {
        if (w.get(comps.Solid, ent)) |s| {
            const r = level.rpx(s.tiles);
            s.rect = r;
            placeWorld(w, ent, r.center());
            w.get(comps.Body2D, ent).?.kind = .static;
            const c = w.get(comps.Collider, ent).?;
            c.shape = .{ .box = r.size.scale(0.5) };
            c.layer = if (s.one_way) .one_way else .world;
            c.one_way = s.one_way;
            if (w.get(comps.Terrain, ent)) |t| {
                specs.append(alloc, .{ .r = s.tiles, .style = terrain_mod.style(t.style) }) catch @panic("oom");
                terrain_ents.append(alloc, ent) catch @panic("oom");
            }
            if (w.get(comps.Breakable, ent)) |b| b.rect = r;
            if (w.has(comps.Bridge, ent)) f.bridge = r;
            if (s.occluder) castShadow(res.allocator(), w, ent, r);
        }
        if (w.get(comps.Hazard, ent)) |h| {
            const r = level.rpx(h.tiles);
            h.rect = r;
            placeWorld(w, ent, r.center());
            w.get(comps.Body2D, ent).?.kind = .static;
            const c = w.get(comps.Collider, ent).?;
            c.shape = .{ .box = r.size.scale(0.5) };
            c.layer = .hazard;
            c.is_trigger = true;
        }
        if (w.get(Enemy, ent)) |en| finalizeEnemy(g, ent, en);
        if (w.has(comps.Player, ent)) finalizePlayer(g, ent);
        if (w.get(comps.Zone, ent)) |z| f.zones[@backingInt(z.id)] = level.rpx(z.rect);
        if (w.get(comps.Backdrop, ent)) |b| {
            f.backdrops[f.backdrop_n] = level.rpx(b.rect);
            f.backdrop_n += 1;
        }
        if (w.get(comps.Hollow, ent)) |h| f.hollow = level.rpx(h.rect);
        if (w.get(comps.SpawnPoint, ent)) |sp| {
            const at = worldPos(w, ent);
            switch (sp.kind) {
                .relic => f.relic = at,
                .bridge_ring => f.bridge_ring = at,
                .escape_trooper => {
                    f.escape[f.escape_n] = .{ .at = at, .patrol = sp.range * tile };
                    f.escape_n += 1;
                },
            }
        }
    }

    const terrain = Terrain.setup(specs.items);
    for (terrain_ents.items, terrain.shapes.items) |ent, shape| w.get(comps.TerrainArt, ent).?.* = shape;
    g.fg = Foreground.setup(specs.items);
}

/// Builds a scene that is only held for the editor's context preview (`editor_context.zig`), in `w`
/// (loaded as `res`), as the game builds its own: solids' and hazards' rectangles, sprites, enemies in
/// their spawn pose, terrain shapes, backdrops, the hollow and the bridge's planks. What the game
/// itself keeps (zones, spawn points, the hero) is not touched; the facts that drawing reads go to `f`.
pub fn finalizeContext(g: *Game, w: *ecs.World, arena: std.mem.Allocator, res: *const scene.LoadResult, f: *Facts) void {
    var specs: std.ArrayList(@import("terrain.zig").Spec) = .empty;
    defer specs.deinit(alloc);
    var terrain_ents: std.ArrayList(ecs.Entity) = .empty;
    defer terrain_ents.deinit(alloc);
    for (res.entities) |ent| {
        if (w.get(comps.Solid, ent)) |s| {
            const r = level.rpx(s.tiles);
            s.rect = r;
            if (w.get(comps.Terrain, ent)) |t| {
                specs.append(alloc, .{ .r = s.tiles, .style = terrain_mod.style(t.style) }) catch @panic("oom");
                terrain_ents.append(alloc, ent) catch @panic("oom");
            }
            if (w.get(comps.Breakable, ent)) |b| b.rect = r;
            if (w.has(comps.Bridge, ent)) f.bridge = r;
            if (s.occluder) {
                placeWorld(w, ent, r.center());
                castShadow(arena, w, ent, r);
            }
        }
        if (w.get(comps.Hazard, ent)) |h| h.rect = level.rpx(h.tiles);
        if (w.get(Enemy, ent)) |en| makeEnemy(g, w, ent, en, 0);
        if (w.get(comps.Backdrop, ent)) |b| {
            if (f.backdrop_n < f.backdrops.len) {
                f.backdrops[f.backdrop_n] = level.rpx(b.rect);
                f.backdrop_n += 1;
            }
        }
        if (w.get(comps.Hollow, ent)) |h| f.hollow = level.rpx(h.rect);
    }
    var terrain = Terrain.setup(specs.items);
    defer terrain.shapes.deinit(alloc);
    for (terrain_ents.items, terrain.shapes.items) |ent, shape| w.get(comps.TerrainArt, ent).?.* = shape;
    // The rope bridge's planks, as `spawnPlanks` makes them.
    const r = f.bridge;
    const n: usize = @intFromFloat(r.size.x / 22.0);
    const nf: f32 = @floatFromInt(n);
    for (0..n) |k| {
        const kf: f32 = @floatFromInt(k);
        const t = Transform2D{ .pos = v2(r.pos.x + kf * (r.size.x / nf), r.pos.y) };
        _ = w.spawn(.{ t, comps.GlobalTransform2D.of(t), comps.Plank{
            .w = r.size.x / nf - 3.0,
            .color = if (k % 2 == 0) Color.hex("6b5a49") else Color.hex("5d4e40"),
        } });
    }
}

/// The world position of an entity from the local transforms up its chain (the globals are not
/// computed until the first tick).
fn worldPos(w: *ecs.World, ent: ecs.Entity) Vec2 {
    return (e.transform.computeWorld2D(w, ent) orelse return .{}).pos;
}

/// Puts the entity at world position `at`: its local transform becomes whatever that is under its
/// parent (the same numbers for a parent at the origin).
fn castShadow(arena: std.mem.Allocator, w: *ecs.World, ent: ecs.Entity, r: Rect) void {
    const h = r.size.scale(0.5).sub(v2(6, 6));
    const poly = arena.dupe(Vec2, &.{ v2(-h.x, -h.y), v2(h.x, -h.y), v2(h.x, h.y), v2(-h.x, h.y) }) catch @panic("oom");
    w.get(e.lights2d.LightOccluder2D, ent).?.polygon = poly;
}

fn placeWorld(w: *ecs.World, ent: ecs.Entity, at: Vec2) void {
    const t = w.get(Transform2D, ent).?;
    t.pos = at;
    const co = w.get(comps.ChildOf, ent) orelse return;
    const pw = e.transform.computeWorld2D(w, co.parent) orelse return;
    t.pos = e.transform.GlobalTransform2D.of(.{ .pos = at, .rot = t.rot, .scale = t.scale }).relativeTo(pw).pos;
}

/// The hero: the scene gave it a body, a collider and three lights; the state, the scarf and the
/// character flags are the game's.
fn finalizePlayer(g: *Game, ent: ecs.Entity) void {
    const w = &g.world;
    const at = worldPos(w, ent);
    g.hero_e = ent;
    g.facts.start = at;
    w.get(Hero, ent).?.* = Hero.create(at);
    w.get(Hero, ent).?.sprite_e = g.spawnVisual(.{ .parent = ent, .sheet = "anim/hero.anim2d", .clip = "idle", .offset = v2(0, 3), .lit = false, .speed = 1 });
    w.get(CharacterState2D, ent).?.* = Hero.state;
    w.get(Scarf, ent).?.reset(at.add(v2(-6, -50)));
}

pub fn finalizeEnemy(g: *Game, ent: ecs.Entity, en: *Enemy) void {
    const w = &g.world;
    const authored = en.*;
    makeEnemy(g, w, ent, en, g.next_enemy_id);
    g.next_enemy_id += 1;
    if (!authored.hostile and g.ally_n < g.ally_ids.len) {
        g.ally_ids[g.ally_n] = en.id;
        g.ally_n += 1;
    }
}

/// The authored enemy of the scene becomes the game's: its state, first animation frame and body.
fn makeEnemy(g: *Game, w: *ecs.World, ent: ecs.Entity, en: *Enemy, id: u32) void {
    const authored = en.*;
    const at = worldPos(w, ent);
    var made = Enemy.create(id, authored.kind, at);
    made.patrol_range = authored.patrol_range;
    made.hostile = authored.hostile;
    made.barks_aggro = authored.barks_aggro;
    made.barks_down = authored.barks_down;
    en.* = made;
    w.get(comps.Body2D, ent).?.kind = .character;
    const c = w.get(comps.Collider, ent).?;
    c.shape = Enemy.shape(authored.kind);
    c.layer = .enemy;
    const first = enemy_mod.data(authored.kind).frames[0];
    if (w == &g.world) {
        en.visual = g.spawnVisual(.{ .parent = ent, .sheet = enemy_mod.sheetOf(authored.kind), .clip = "idle", .offset = v2(0, 4), .lit = true, .speed = 0 });
        en.frame(g, first);
    } else {
        var sp = e.sprite2d.Sprite2D{ .filter = .linear };
        const probe = e.anim.SpriteAnimator2D{ .sheet = enemy_mod.sheetOf(authored.kind), .clip = if (authored.kind == .mite) "walk" else "idle", .flip_x = en.facing != enemy_mod.data(authored.kind).art_faces };
        _ = e.anim.sprite_anim.pose(g.world.resource(e.anim.Anim).?, &probe, &sp);
        const t = Transform2D{ .pos = at.add(v2(0, 4)), .scale = v2(0.8, 0.8) };
        _ = w.spawn(.{ t, comps.GlobalTransform2D.of(t), sp });
    }
}

/// The rope bridge's planks: one per 22 px, alternating colours. They follow the bridge's rectangle.
fn spawnPlanks(g: *Game) void {
    const r = g.facts.bridge;
    const n: usize = @intFromFloat(r.size.x / 22.0);
    const nf: f32 = @floatFromInt(n);
    for (0..n) |k| {
        const kf: f32 = @floatFromInt(k);
        _ = g.spawn(.{
            Transform2D{ .pos = v2(r.pos.x + kf * (r.size.x / nf), r.pos.y) },
            comps.Plank{
                .w = r.size.x / nf - 3.0,
                .color = if (k % 2 == 0) Color.hex("6b5a49") else Color.hex("5d4e40"),
            },
        });
    }
}

/// Makes the entity of a prefab during play (the relic, its light, the escape troopers) and finalizes
/// it. It gets a scene id and a prefab link like the entities of the file. The id is a fresh one, which
/// means a `save` during play would write the entity; the editor does not play. Draw order follows
/// the id (`sprite2d.orderKey`), not the archetype.
pub fn spawnPrefab(g: *Game, path: []const u8, at: Vec2) ecs.Entity {
    var diag: scene.Diag = .{};
    const res = &g.scene_loaded.?;
    const id = res.next_id;
    res.next_id += 1;
    const ent = scene.instantiate(&g.world, &g.prefabs, path, .{ .id = id, .diag = &diag }) catch |err|
        std.debug.panic("cannot instantiate {s}: {s}\n{s}", .{ path, @errorName(err), diag.message() });
    if (g.world.get(Transform2D, ent)) |t| t.pos = at;
    return ent;
}

/// Rewrites a scene, prefab or style file in canonical form (`courier --scene-fmt=<file>`); with `check`
/// (`--scene-check=<file>`) it writes nothing and fails with `error.NotCanonical` when it would. A style is
/// read and written as a style; a `.scene` file is a scene when its entities have `.id` and a prefab
/// otherwise (a scene is loaded into a throwaway world and saved again, a prefab is read and written
/// as a prefab). Files are read from `examples/courier/`.
pub fn format(path: []const u8, check: bool) !void {
    const rel = if (std.mem.find(u8, path, "examples/courier/")) |at| path[at + "examples/courier/".len ..] else if (std.mem.findLast(u8, path, "prefabs/")) |at| path[at..] else path;
    if (std.mem.endsWith(u8, path, ".style")) return formatStyle(path, rel, check);
    const text0 = e.fileio.readFile(try alloc.printSentinel("{s}", .{path}, 0)) orelse return error.FileNotFound;
    defer alloc.free(text0);
    const bytes0 = try scene.dupeZ(alloc, text0);
    defer alloc.free(bytes0);
    if (scene.fileKind(alloc, bytes0) == .prefab) return formatPrefab(path, rel, check);
    var world = try ecs.World.init(alloc, .{ .threads = 0 });
    defer world.deinit();
    var disk: scene.DiskSource = .{ .root = e.fileio.project_dir };
    var prefabs = scene.Prefabs.init(alloc, types.registry(), disk.source());
    defer prefabs.deinit();
    const text = e.fileio.readFile(try alloc.printSentinel("{s}", .{path}, 0)) orelse return error.FileNotFound;
    const bytes = try scene.dupeZ(alloc, text);
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&world, &prefabs, path, bytes, .{ .diag = &diag }) catch |err| {
        e.log.err("{s}\n", .{diag.message()});
        return err;
    };
    defer loaded.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&world, &prefabs, &out.writer, .{ .diag = &diag });
    try emit(path, out.written(), check);
}

fn emit(path: []const u8, text: []const u8, check: bool) !void {
    const z = try alloc.printSentinel("{s}", .{path}, 0);
    defer alloc.free(z);
    if (check) {
        const was = e.fileio.readFile(z) orelse return error.FileNotFound;
        defer alloc.free(was);
        if (!std.mem.eql(u8, was, text)) return error.NotCanonical;
    } else if (!e.fileio.writeFile(z, text)) return error.WriteFailed;
}

fn formatStyle(path: []const u8, rel: []const u8, check: bool) !void {
    var disk: scene.DiskSource = .{ .root = e.fileio.project_dir };
    var store = scene.Store(terrain_mod.Style).init(alloc, disk.source());
    defer store.deinit();
    var diag: scene.Diag = .{};
    const v = store.get(rel, &diag) catch |err| {
        e.log.err("{s}\n", .{diag.message()});
        return err;
    };
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.Store(terrain_mod.Style).writeText(&out.writer, v);
    try emit(path, out.written(), check);
}

fn formatPrefab(path: []const u8, rel: []const u8, check: bool) !void {
    var disk: scene.DiskSource = .{ .root = e.fileio.project_dir };
    var prefabs = scene.Prefabs.init(alloc, types.registry(), disk.source());
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    scene.savePrefab(&prefabs, rel, &out.writer, .{ .diag = &diag }) catch |err| {
        e.log.err("{s}\n", .{diag.message()});
        return err;
    };
    try emit(path, out.written(), check);
}
