//! The editor's context preview on Courier (`editor/context.zig`): the scene that instances the file
//! open in a tab, drawn greyed out behind it. It lives in a world of its own, apart from the game's,
//! so no panel lists, picks or saves it, and the game's facts, hero and enemies never see it. Only
//! what gives the surroundings their look is built and drawn: terrain, hazards, backdrops and sprites.
const std = @import("std");
const e = @import("engine");
const gfx = e.gfx;
const m = e.math;
const ecs = e.ecs;
const scene = e.scene;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const comps = @import("components.zig");
const types = @import("scene_types.zig");
const scene_load = @import("scene_load.zig");
const Terrain = @import("terrain.zig").Terrain;
const order = @import("draw_order.zig");
const Game = @import("game.zig").Game;
const alloc = e.fileio.alloc;

const SceneId = scene.SceneId;
const Global = comps.GlobalTransform2D;

/// Drawn this far behind the tab's own scene (z), so it never covers it.
const z_back: i32 = -1000;
/// How the context looks: dimmed, a little blue, see-through.
const grey = Color.rgba(0.62, 0.64, 0.7, 0.5);

const Context = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    backdrops: std.ArrayList(Rect) = .empty,
    /// Where the edited file sits in the context: the context is drawn shifted by minus this.
    offset: Vec2 = .{},
};

var current: ?*Context = null;

/// `editorContext`: shows the scene of `req` (its text), or none.
pub fn set(g: *Game, req: ?e.editor.ContextRequest) void {
    clear();
    const r = req orelse return;
    const c = alloc.create(Context) catch return;
    c.* = .{
        .world = ecs.World.init(alloc, .{ .threads = 0 }) catch {
            alloc.destroy(c);
            return;
        },
        .prefabs = scene.Prefabs.init(alloc, types.registry(), g.prefabs.source),
        .loaded = undefined,
    };
    const z = scene.loader_dupeZ(alloc, r.bytes) catch return destroy(c, false);
    defer alloc.free(z);
    var diag: scene.Diag = .{};
    c.loaded = scene.loadBytes(&c.world, &c.prefabs, r.path, z, .{ .diag = &diag }) catch {
        std.debug.print("editor: the context scene {s} does not load: {s}\n", .{ r.path, diag.message() });
        return destroy(c, false);
    };
    c.offset = e.editor.context.leaveOut(&c.world, &c.prefabs, r.hide);
    scene_load.finalizeContext(&c.world, &c.loaded, &c.backdrops);
    e.transform.settle(&c.world);
    current = c;
}

fn clear() void {
    if (current) |c| destroy(c, true);
    current = null;
}

fn destroy(c: *Context, loaded: bool) void {
    if (loaded) c.loaded.deinit();
    c.backdrops.deinit(alloc);
    c.world.deinit();
    c.prefabs.deinit();
    alloc.destroy(c);
}

const SpriteItem = struct { t: Global, sp: *const comps.Sprite };
var terrain_list: order.Ordered(*const comps.TerrainArt) = .{};
var hazard_list: order.Ordered(Rect) = .{};
var sprite_list: order.Ordered(SpriteItem) = .{};

/// Draws the context into the world layer, behind everything else. Called every frame by `Game.render`.
pub fn draw() void {
    const c = current orelse return;
    const cv = gfx.layer("world");
    const saved = .{ cv.xf, cv.z, cv.modulate };
    defer {
        cv.xf = saved[0];
        cv.z = saved[1];
        cv.modulate = saved[2];
    }
    cv.xf = gfx.Xform.make(c.offset.scale(-1), 0, Vec2.one);
    cv.modulate = grey;
    const w = &c.world;

    cv.z = -3 + z_back;
    Terrain.drawBackdrops(cv, c.backdrops.items);
    terrain_list.clear();
    var tit = w.query(.{ comps.TerrainArt, ?SceneId, ?comps.Spawned }).chunks();
    while (tit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.TerrainArt), 0..) |*art, i| terrain_list.add(order.keyAt(sids, sps, i), art);
    }
    for (terrain_list.sorted()) |it| Terrain.drawShape(cv, it.p);
    hazard_list.clear();
    var hit = w.query(.{ comps.Hazard, ?SceneId, ?comps.Spawned }).chunks();
    while (hit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.Hazard), 0..) |hz, i| hazard_list.add(order.keyAt(sids, sps, i), hz.rect);
    }
    for (hazard_list.sorted()) |it| Terrain.drawHazard(cv, it.p);

    sprite_list.clear();
    var spit = w.query(.{ Global, comps.Sprite, ?SceneId, ?comps.Spawned }).chunks();
    while (spit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(comps.Sprite), 0..) |st, *sp, i| sprite_list.add(order.keyAt(sids, sps, i), .{ .t = st, .sp = sp });
    }
    for (sprite_list.sorted()) |item| {
        const sp = item.p.sp;
        cv.z = sp.z + z_back;
        const p = sp.topLeft(item.p.t.pos);
        cv.texRect(sp.tex, .{ .pos = p, .size = sp.tex.size().scale(sp.k) }, false, sp.modulate, sp.flip);
    }
}
