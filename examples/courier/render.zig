//! World drawing for a frame: background plates and fog, the lit world canvas, scene lights,
//! the foreground layer and post-process parameters (game.gd _update_parallax and the
//! various _draw callbacks).
const std = @import("std");
const e = @import("enginex");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const comps = @import("components.zig");
const scene_load = @import("scene_load.zig");
const ecs = e.ecs;
const Terrain = @import("terrain.zig").Terrain;
const order = @import("draw_order.zig");
const SceneId = e.scene.SceneId;
const Hero = @import("player.zig").Hero;
const Enemy = @import("enemy.zig").Enemy;
const Scarf = @import("scarf.zig").Scarf;
const Transform2D = comps.Transform2D;
const PrevTransform2D = comps.PrevTransform2D;
const T = level.T;

/// Where an entity is drawn this frame: between its places at the last two ticks.
fn placed(t: Global, prev: PrevTransform2D, alpha: f32) Vec2 {
    return Global.interpolate(prev, t, alpha).pos;
}
const INK = game_mod.INK;
const alloc = e.fileio.alloc;

const Global = comps.GlobalTransform2D;

// Draw lists, kept between frames. Each is filled from a query and drawn in key order (see
// draw_order.zig), so the picture does not depend on the archetype a component landed in.
const SpriteItem = struct { t: Global, sp: *const comps.Sprite, bob: f32 };
const PlankItem = struct { pos: Vec2, pl: comps.Plank };
const EnemyItem = struct { en: *const Enemy, t: Global, prev: PrevTransform2D };
const RockItem = struct { pos: Vec2, r: comps.Rock };
var terrain_list: order.Ordered(*const comps.TerrainArt) = .{};
var hazard_list: order.Ordered(Rect) = .{};
var plank_list: order.Ordered(PlankItem) = .{};
var breakable_list: order.Ordered(*const comps.Breakable) = .{};
var sprite_list: order.Ordered(SpriteItem) = .{};
var ring_list: order.Ordered(Vec2) = .{};
var bridge_ring_list: order.Ordered(Vec2) = .{};
var enemy_list: order.Ordered(EnemyItem) = .{};
var emitter_list: order.Ordered(*comps.Emitter) = .{};
var rock_list: order.Ordered(RockItem) = .{};
var occluder_list: order.Ordered(Rect) = .{};

/// A name that is not in render.zon is a bug in the game or the graph, so stop.
fn set(name: []const u8, value: anytype) void {
    gfx.setUniform(name, value) catch |err| std.debug.panic("render: cannot set uniform {s}: {s}", .{ name, @errorName(err) });
}

pub fn draw(g: *Game, alpha: f32) void {
    // The brain's view for this frame; this also sets the world view of gfx.
    const cam = e.camera.viewForRender(&g.world, alpha).eye();
    gfx.time = g.real_t;
    const vs = v2(gfx.view_w, gfx.view_h);
    const mine_k = m.clamp01((cam.y - level.MINE_TOP_Y * T) / (4.0 * T) + 0.5);

    // ---------------------------------------------------------------- background
    const bg = gfx.layer("bg");
    bg.rect(.{ .size = vs }, Color.hex("aeb8c8").lerp(Color.hex("1c2230"), mine_k));
    background(g, bg, cam, vs, mine_k);

    // ---------------------------------------------------------------- world
    var tint = Color.rgb(0.86, 0.88, 0.96).lerp(Color.rgb(0.44, 0.48, 0.6), mine_k);
    if (g.alarm) {
        const pulse = 0.5 + 0.5 * @sin(g.alarm_t * 5.0);
        tint = tint.lerp(Color.rgb(0.95, 0.45, 0.42), 0.25 + 0.2 * pulse);
    }
    set("composite.modulate", tint);
    // Keep the hero readable in the dark: cancel most of the world tint on them (brightness only).
    const lum = tint.r * 0.3 + tint.g * 0.59 + tint.b * 0.11;
    const lk = m.lerp(1.0 / lum, 1.0, 0.12);
    const lift = Color.rgb(lk, lk, lk);

    const cv = gfx.layer("world");
    cv.lit = true;
    const ppos = drawWorld(g, &g.world, &g.facts, cv, alpha, mine_k, lift, .{});
    const hero = g.heroOpt();

    // ---------------------------------------------------------------- foreground + post
    g.fg.draw(gfx.layer("fg"), cam, vs, Color.white.lerp(Color.rgb(0.7, 0.75, 0.85), mine_k));
    const low: f32 = if (hero != null and hero.?.h.hp == 1) 1.0 else 0.0;
    set("post.danger", low * (0.55 + 0.45 * @sin(g.alarm_t * 4.0)));
    const hero_screen = ppos.add(v2(0, -44)).sub(cam).add(vs.scale(0.5));
    set("post.hero_uv", v2(hero_screen.x / vs.x, hero_screen.y / vs.y));
    set("post.darkness", m.lerp(0.16, 0.5, mine_k));
    set("final.intensity", 0.75);
}

/// The world canvas of a frame: terrain, props, the hero, enemies, particles, then the lights and
/// shadow casters. Returns where the hero is drawn. With `ctx` it draws a world the editor shows as
/// context (`editor_context.zig`): the same code against another `Game`, un-ticked, shifted by minus
/// `ctx.shift`, with its lights dimmed and only for the Scene view.
const Ctx = struct { on: bool = false, shift: Vec2 = .{}, dim: f32 = 1 };

fn drawWorld(g: *Game, w: *ecs.World, facts: *const scene_load.Facts, cv: *gfx.Canvas, alpha: f32, mine_k: f32, lift: Color, ctx: Ctx) Vec2 {
    const hero = if (ctx.on) null else g.heroOpt();
    const ppos = if (hero) |hr| placed(hr.k.g.*, w.get(PrevTransform2D, g.hero_e).?.*, alpha) else Vec2{};

    // Light shafts over the outpost (additive, z -4).
    cv.z = -4;
    cv.blend = .add;
    const shafts = [_]Vec2{ v2(9, -6), v2(31, -6), v2(52, -6), v2(72, -6), v2(95, -8) };
    for (if (ctx.on) shafts[0..0] else shafts[0..], 0..) |s, i| {
        const fi: f32 = @floatFromInt(i);
        const top = s.scale(48.0);
        const a = 0.07 + 0.035 * @sin(g.real_t * 0.6 + fi * 1.9);
        const w0: f32 = 60.0 + 20.0 * @as(f32, @floatFromInt(i % 2));
        const w1: f32 = 220.0 + 40.0 * @as(f32, @floatFromInt(i % 3));
        const slant = v2(260, 0);
        const h: f32 = 760.0;
        const c0 = Color.rgba(1.0, 0.92, 0.78, a);
        const c1 = Color.rgba(1.0, 0.9, 0.75, 0.0);
        cv.quad(null, false, .{ top.add(v2(-w0, 0)), top.add(v2(w0, 0)), top.add(slant).add(v2(w1, h)), top.add(slant).add(v2(-w1, h)) }, .{ .{}, .{}, .{}, .{} }, .{ c0, c0, c1, c1 });
    }
    cv.blend = .alpha;

    cv.z = -3;
    Terrain.drawBackdrops(cv, facts.backdropRects());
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

    // Rope bridge (z -2): planks fall with the collapse, the side ropes drop and fade with them.
    cv.z = -2;
    plank_list.clear();
    var plit = w.query(.{ Global, comps.Plank, ?SceneId, ?comps.Spawned }).chunks();
    while (plit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(comps.Plank), 0..) |pt, pl, i| plank_list.add(order.keyAt(sids, sps, i), .{ .pos = pt.pos, .pl = pl });
    }
    {
        for (plank_list.sorted()) |item| {
            const pl = item.p.pl;
            var o = item.p.pos;
            var rot: f32 = 0;
            if (pl.falling and pl.delay <= 0) {
                const k = pl.t / 0.9;
                o = o.add(pl.drop.scale(k * k));
                rot = pl.rot * k;
            }
            const saved = cv.xf;
            cv.xf = saved.mul(gfx.Xform.make(o, rot, Vec2.one));
            const pts = [_]Vec2{ v2(0, 0), v2(pl.w, 0), v2(pl.w, 14), v2(0, 14) };
            cv.polygon(&pts, pl.color, null, 0);
            cv.polyline(&.{ pts[0], pts[1], pts[2], pts[3], pts[0] }, INK, 2.5);
            cv.xf = saved;
        }
    }
    {
        const r = facts.bridge;
        // After the collapse each end falls like a plank (ease-in over 0.9 s after its own delay);
        // the middle follows the average, and the rope fades out as it drops.
        var drop = [2]f32{ 0, 0 };
        var fade: f32 = 1;
        if (g.bridge_gone) {
            var kk: f32 = 0;
            for (0..2) |i| {
                const k = std.math.clamp((g.rope_t - g.rope_delay[i]) / 0.9, 0, 1);
                drop[i] = 420 * k * k;
                kk += k * 0.5;
            }
            fade = 1 - kk;
        }
        if (fade > 0.001) {
            const col = Color.hex("3b3128").withAlpha(fade);
            const mid_drop = (drop[0] + drop[1]) * 0.5;
            for ([2]f32{ 0, 1 }) |side| {
                cv.polyline(&.{ v2(r.pos.x, r.pos.y - 28 + drop[0]), v2((r.pos.x + r.end().x) * 0.5, r.pos.y - 6 + side * 3 + mid_drop), v2(r.end().x, r.pos.y - 28 + drop[1]) }, col, 3);
            }
        }
    }
    // Cracked wall.
    breakable_list.clear();
    var brit = w.query(.{ comps.Breakable, ?SceneId, ?comps.Spawned }).chunks();
    while (brit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.Breakable), 0..) |*b, i| breakable_list.add(order.keyAt(sids, sps, i), b);
    }
    for (breakable_list.sorted()) |item| {
        const b = item.p;
        if (b.hp <= 0) continue;
        const r = b.rect;
        cv.rect(r, Color.hex("2e333f"));
        cv.rect(r.grow(-10), Color.hex("262a34"));
        cv.rectOutline(r, INK, 3);
        var rng = m.Rng.init(5);
        const n: usize = @intCast(2 + b.dmg * 2);
        for (0..n) |_| {
            var a = v2(r.pos.x + rng.range(6, r.size.x - 6), r.pos.y + rng.range(10, r.size.y - 10));
            var pts: [5]Vec2 = undefined;
            pts[0] = a;
            for (1..5) |k| {
                a = a.add(v2(rng.range(-14, 14), rng.range(-22, 22)));
                a = a.clampTo(r.pos.add(v2(3, 3)), r.end().sub(v2(3, 3)));
                pts[k] = a;
            }
            cv.polyline(&pts, Color.hex("0d0d12"), 2.5);
            cv.polyline(&pts, Color.rgba(0.55, 0.6, 0.7, 0.35), 1.0);
        }
    }

    // Static sprites (props, lanterns, crystals, NPCs, vessel, relic).
    sprite_list.clear();
    var spit = w.query(.{ Global, comps.Sprite, ?comps.Bob, ?SceneId, ?comps.Spawned }).chunks();
    while (spit.next()) |ch| {
        const bobs = ch.slice(comps.Bob);
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(comps.Sprite), 0..) |st, *sp, i| {
            sprite_list.add(order.keyAt(sids, sps, i), .{ .t = st, .sp = sp, .bob = if (bobs.len > 0) bobs[i].offset() else 0 });
        }
    }
    for (sprite_list.sorted()) |item| {
        const sp = item.p.sp;
        cv.z = sp.z;
        const p = sp.topLeft(item.p.t.pos).add(v2(0, item.p.bob));
        cv.texRect(sp.tex, .{ .pos = p, .size = sp.tex.size().scale(sp.k) }, false, sp.modulate, sp.flip);
    }

    // Hidden hollow veil (z 3).
    if (g.veil_a > 0.001) {
        cv.z = 3;
        const r = facts.hollow;
        const pts = [_]Vec2{ r.pos, v2(r.end().x, r.pos.y), r.end(), v2(r.pos.x, r.end().y) };
        cv.polygon(&pts, Color.rgb(0.78, 0.82, 0.9).withAlpha(g.veil_a), gfx.texture("art/rock_mine.png"), 1.0 / 512.0);
        cv.rect(r, Color.rgba(0.035, 0.04, 0.055, 0.55 * g.veil_a));
    }

    // z 0: the hook rope (drawn by the root node, so first), rings, then bodies.
    cv.z = 0;
    if (hero) |hr| if (hr.h.anchor) |a| {
        const o = ppos.add(v2(-hr.h.facing * 6, -46));
        cv.line(o, a, INK, 9);
        cv.line(o, a, Color.hex("e2672b"), 5);
    };
    const ring_tex = gfx.texture("art/props/ring.png");
    ring_list.clear();
    var rit = w.query(.{ Global, comps.Ring, ?SceneId, ?comps.Spawned }).chunks();
    while (rit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), 0..) |rt, i| ring_list.add(order.keyAt(sids, sps, i), rt.pos);
    }
    for (ring_list.sorted()) |it| {
        const sz = ring_tex.size().scale(0.55);
        cv.texRect(ring_tex, .{ .pos = it.p.add(v2(0, -14)).sub(sz.scale(0.5)), .size = sz }, false, Color.white, false);
    }
    bridge_ring_list.clear();
    var brq = w.query(.{ Global, comps.BridgeRing, ?SceneId, ?comps.Spawned }).chunks();
    while (brq.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), 0..) |rt, i| bridge_ring_list.add(order.keyAt(sids, sps, i), rt.pos);
    }
    for (bridge_ring_list.sorted()) |it| cv.line(it.p.add(v2(0, -200)), it.p.add(v2(0, -26)), INK, 4);
    if (hero) |hr| hr.h.draw(w.get(Scarf, g.hero_e).?, cv, ppos, lift);
    enemy_list.clear();
    var eit = w.query(.{ Global, PrevTransform2D, Enemy, ?SceneId, ?comps.Spawned }).chunks();
    while (eit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(PrevTransform2D), ch.slice(Enemy), 0..) |et, ep, *en, i| {
            enemy_list.add(order.keyAt(sids, sps, i), .{ .en = en, .t = et, .prev = ep });
        }
    }
    for (enemy_list.sorted()) |it| {
        cv.z = 0;
        it.p.en.draw(g, cv, placed(it.p.t, it.p.prev, alpha));
    }
    cv.z = 0;

    // Particles and falling rocks.
    const mote_color = Color.rgba(0.95, 0.92, 0.85, 0.35).lerp(Color.rgba(0.6, 0.95, 1.0, 0.4), mine_k);
    var mit = w.query(.{ *comps.Emitter, comps.FollowCamera }).chunks();
    while (mit.next()) |ch| {
        for (ch.slice(comps.Emitter)) |*em| em.em.p.color = mote_color;
    }
    emitter_list.clear();
    var emit = w.query(.{ *comps.Emitter, ?SceneId, ?comps.Spawned }).chunks();
    while (emit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.Emitter), 0..) |*em, i| emitter_list.add(order.keyAt(sids, sps, i), em);
    }
    for (emitter_list.sorted()) |it| it.p.em.draw(cv);
    cv.z = 3;
    rock_list.clear();
    var rkit = w.query(.{ Global, comps.Rock, ?SceneId, ?comps.Spawned }).chunks();
    while (rkit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(comps.Rock), 0..) |rt, r, i| rock_list.add(order.keyAt(sids, sps, i), .{ .pos = rt.pos, .r = r });
    }
    {
        for (rock_list.sorted()) |item| {
            const rt = item.p;
            const r = rt.r;
            if (r.warn > 0) {
                // Trickling dust marks where a rock will fall.
                const a = 0.35 + 0.35 * @sin(r.warn * 40.0);
                for (0..4) |k| {
                    const kf: f32 = @floatFromInt(k);
                    cv.circle(rt.pos.add(v2(@sin(kf * 2.1 + r.warn * 9.0) * 6.0, 8.0 + kf * 14.0)), 2.5, Color.rgba(0.8, 0.8, 0.8, a));
                }
                continue;
            }
            var pts: [8]Vec2 = undefined;
            for (0..7) |k| {
                const kf: f32 = @floatFromInt(k);
                const ang = kf * m.TAU / 7.0;
                pts[k] = rt.pos.add(Vec2.fromAngle(ang).scale(r.r * (0.8 + 0.2 * @sin(kf * 3.7))));
            }
            pts[7] = pts[0];
            cv.polygon(pts[0..7], Color.hex("4a4f5c"), null, 0);
            cv.polyline(&pts, INK, 2.5);
        }
    }
    cv.z = 0;

    // ---------------------------------------------------------------- lights
    if (ctx.on) {
        var found: std.ArrayList(gfx.Light) = .empty;
        defer found.deinit(alloc);
        order.lights(w, alpha, &found);
        for (found.items) |l| gfx.lights.append(alloc, .{ .pos = l.pos.sub(ctx.shift), .color = l.color, .energy = l.energy * ctx.dim, .radius = l.radius, .shadow = l.shadow, .context = true }) catch {};
    } else order.lights(w, alpha, &gfx.lights);
    occluder_list.clear();
    var oit = w.query(.{ comps.Solid, ?SceneId, ?comps.Spawned }).chunks();
    while (oit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.Solid), 0..) |sd, i| {
            if (sd.occluder) occluder_list.add(order.keyAt(sids, sps, i), sd.rect.grow(-6.0));
        }
    }
    for (occluder_list.sorted()) |it| {
        if (ctx.on) {
            gfx.occluders_context.append(alloc, .{ .pos = it.p.pos.sub(ctx.shift), .size = it.p.size }) catch {};
        } else gfx.occluders.append(alloc, it.p) catch {};
    }
    return ppos;
}

/// The editor's context preview (see `editor/context.zig`): draws `world`, a scene that is only held
/// and never ticked, with its own `facts`, by the code the real world uses. The editor has set `cv` up
/// (commands for the Scene view only, behind the tab's, tinted, shifted by minus `style.shift`).
/// `g` gives the state the draw reads that is not the scene's (time, alarm); lights are dimmed.
pub fn drawContext(g: *Game, world: *ecs.World, facts: *const scene_load.Facts, cv: *gfx.Canvas, style: e.editor.DrawStyle) void {
    _ = drawWorld(g, world, facts, cv, 1, mineK(g), Color.white, .{ .on = true, .shift = style.shift, .dim = style.alpha });
    context_drawn = .{ .terrain = terrain_list.list.items.len, .sprites = sprite_list.list.items.len, .enemies = enemy_list.list.items.len, .lights = 0 };
    for (gfx.lights.items) |l| context_drawn.lights += @intFromBool(l.context);
}

/// How deep in the mine the view is (0 outpost, 1 mine), from the game's camera.
fn mineK(g: *Game) f32 {
    const cam = e.camera.current(&g.world).eye();
    return m.clamp01((cam.y - level.MINE_TOP_Y * T) / (4.0 * T) + 0.5);
}

/// What the last `drawContext` drew, for tests.
pub var context_drawn: struct { terrain: usize = 0, sprites: usize = 0, enemies: usize = 0, lights: usize = 0 } = .{};

const BgItem = union(enum) { plate: struct { l: *const comps.ParallaxLayer, y: f32, x: f32 }, fog: *const comps.FogLayer };
var bg_list: order.Ordered(struct { z: i32, item: BgItem }) = .{};

fn realmAlpha(r: comps.Realm, mine_k: f32) f32 {
    return switch (r) {
        .always => 1.0,
        .outpost => 1.0 - mine_k,
        .mine => mine_k,
    };
}

/// The background plates and fog bands of the scene, back to front: by `z`, then by place in the file.
fn background(g: *Game, bg: anytype, cam: Vec2, vs: Vec2, mine_k: f32) void {
    const w = &g.world;
    bg_list.clear();
    var pit = w.query(.{ Global, comps.ParallaxLayer, ?SceneId, ?comps.Spawned }).chunks();
    while (pit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(Global), ch.slice(comps.ParallaxLayer), 0..) |gt, *l, i| {
            bg_list.add(order.keyAt(sids, sps, i), .{ .z = l.z, .item = .{ .plate = .{ .l = l, .y = gt.pos.y, .x = gt.pos.x } } });
        }
    }
    var fit = w.query(.{ comps.FogLayer, ?SceneId, ?comps.Spawned }).chunks();
    while (fit.next()) |ch| {
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.FogLayer), 0..) |*f, i| bg_list.add(order.keyAt(sids, sps, i), .{ .z = f.z, .item = .{ .fog = f } });
    }
    _ = bg_list.sorted();
    const items = bg_list.list.items;
    std.mem.sort(@TypeOf(items[0]), items, {}, struct {
        fn less(_: void, a: @TypeOf(items[0]), b: @TypeOf(items[0])) bool {
            return a.p.z < b.p.z;
        }
    }.less);
    for (items) |it| switch (it.p.item) {
        .plate => |p| {
            const L = p.l;
            const a = realmAlpha(L.realm, mine_k);
            if (a <= 0.01) continue;
            const tex = gfx.texture(L.art);
            const k = L.height / tex.h;
            const wd = tex.w * k;
            const x = -m.fposmod((cam.x - p.x) * L.scroll.x, wd);
            var y = vs.y * 0.5 - L.height * L.frac + (p.y - cam.y) * L.scroll.y + 140.0 * (1.0 - L.scroll.y);
            if (L.height >= vs.y) y = @min(y, 0);
            for (0..L.tiles) |i| {
                const fi: f32 = @floatFromInt(i);
                bg.texRect(tex, .{ .pos = v2(x + fi * wd, y), .size = v2(wd, L.height) }, false, L.tint.withAlpha(a), false);
            }
        },
        .fog => |F| {
            const a = realmAlpha(F.realm, mine_k);
            bg.fog(.{ .color = F.color, .depth = F.depth, .speed = 0.01 + F.depth * 0.02, .alpha = a });
        },
    };
}
