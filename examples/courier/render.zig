//! World drawing for a frame: background plates and fog, the lit world canvas, scene lights,
//! the foreground layer and post-process parameters.
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const game_mod = @import("game.zig");
const level = @import("level.zig");
const Game = game_mod.Game;
const comps = @import("components.zig");
const scene_load = @import("scene_load.zig");
const ecs = e.ecs;
const Terrain = @import("terrain.zig").Terrain;
const SceneId = e.scene.SceneId;
const Enemy = @import("enemy.zig").Enemy;
const Hero = @import("player.zig").Hero;
const Scarf = @import("scarf.zig").Scarf;
const Transform2D = comps.Transform2D;
const GpuParticles2D = e.particles2d.GpuParticles2D;
const PrevTransform2D = comps.PrevTransform2D;
const tile = level.tile;

/// Where an entity is drawn this frame: between its places at the last two ticks.
fn placed(t: Global, prev: PrevTransform2D, alpha: f32) Vec2 {
    return Global.interpolate(prev, t, alpha).pos;
}
const ink = game_mod.ink;
const alloc = e.fileio.alloc;

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Global = comps.GlobalTransform2D;

const PlankItem = struct { pos: Vec2, pl: comps.Plank };
const EnemyItem = struct { en: *const Enemy, t: Global, prev: PrevTransform2D };
const RockItem = struct { pos: Vec2, r: comps.Rock };
pub const Scratch = struct {
    fog: e.sprite2d.DrawList(*const comps.FogLayer) = .{},
    terrain: e.sprite2d.DrawList(*const comps.TerrainArt) = .{},
    hazard: e.sprite2d.DrawList(Rect) = .{},
    plank: e.sprite2d.DrawList(PlankItem) = .{},
    breakable: e.sprite2d.DrawList(*const comps.Breakable) = .{},
    ring: e.sprite2d.DrawList(Vec2) = .{},
    bridge_ring: e.sprite2d.DrawList(Vec2) = .{},
    enemy: e.sprite2d.DrawList(EnemyItem) = .{},
    rock: e.sprite2d.DrawList(RockItem) = .{},
    context_sprites: usize = 0,
    context_drawn: struct { terrain: usize = 0, sprites: usize = 0, enemies: usize = 0, lights: usize = 0 } = .{},

    pub fn deinit(s: *Scratch) void {
        inline for (.{ &s.fog, &s.terrain, &s.hazard, &s.plank, &s.breakable, &s.ring, &s.bridge_ring, &s.enemy, &s.rock }) |l| l.deinit();
    }
};

fn keyOf(w: *ecs.World, ch: anytype, i: usize) u64 {
    const sids = ch.slice(SceneId);
    return e.sprite2d.orderKey(w, ch.entities()[i], if (sids.len > 0) sids[i].id else null);
}

pub const Uniforms = struct {
    modulate: gfx.Gfx.Uniform,
    danger: gfx.Gfx.Uniform,
    hero_uv: gfx.Gfx.Uniform,
    darkness: gfx.Gfx.Uniform,
    intensity: gfx.Gfx.Uniform,

    fn lookUp(gx: *gfx.Gfx) Uniforms {
        var u: Uniforms = undefined;
        inline for (.{ "modulate", "danger", "hero_uv", "darkness", "intensity" }, .{ "composite.modulate", "post.danger", "post.hero_uv", "post.darkness", "final.intensity" }) |field, name| {
            @field(u, field) = gx.uniform(name) catch |err| std.debug.panic("render: no uniform {s}: {s}", .{ name, @errorName(err) });
        }
        return u;
    }
};

fn set(gx: *gfx.Gfx, u: gfx.Gfx.Uniform, value: anytype) void {
    gx.setUniform(u, value) catch |err| std.debug.panic("render: cannot set a uniform: {s}", .{@errorName(err)});
}

pub fn draw(g: *Game, alpha: f32) void {
    const gx = g.session.ctx.gfx;
    const u = g.uniforms orelse Uniforms.lookUp(gx);
    g.uniforms = u;
    const cam = e.camera2d.viewAt(&g.world, 0, alpha).eye();
    gx.time = g.real_t;
    const vs = g.session.ctx.canvasSize();
    const mine_k = m.clamp01((cam.y - level.mine_top_y * tile) / (4.0 * tile) + 0.5);

    // ---------------------------------------------------------------- background
    const bg = gx.layer("bg");
    bg.rect(.{ .size = vs }, Color.hex("aeb8c8").lerp(Color.hex("1c2230"), mine_k));
    background(g, gx.layer("plates"), mine_k);

    // ---------------------------------------------------------------- world
    const tint = g.worldTint(mine_k);
    set(gx, u.modulate, tint);
    const lift = Game.liftOf(tint);

    const cv = gx.layer("world");
    cv.lit = true;
    const ppos = drawWorld(.{ .g = g, .w = &g.world, .facts = &g.facts, .cv = cv, .alpha = alpha, .mine_k = mine_k, .lift = lift, .ctx = .{} });
    const hero = g.heroOpt();

    // ---------------------------------------------------------------- foreground + post
    g.fg.draw(gx.layer("fg"), cam, vs, Color.white.lerp(Color.rgb(0.7, 0.75, 0.85), mine_k));
    const low: f32 = if (hero != null and hero.?.h.hp == 1) 1.0 else 0.0;
    set(gx, u.danger, low * (0.55 + 0.45 * @sin(g.alarm_t * 4.0)));
    const hero_screen = ppos.add(v2(0, -44)).sub(cam).add(vs.scale(0.5));
    set(gx, u.hero_uv, v2(hero_screen.x / vs.x, hero_screen.y / vs.y));
    set(gx, u.darkness, m.lerp(0.16, 0.5, mine_k));
    set(gx, u.intensity, 0.75);
}

/// The world canvas of a frame: terrain, props, the hero, enemies, particles, then the lights and
/// shadow casters. Returns where the hero is drawn. With `ctx` it draws a world the editor shows as
/// context (`editor_context.zig`): the same code against another `Game`, un-ticked, shifted by minus
/// `ctx.shift`, with its lights dimmed and only for the Scene view.
const Ctx = struct { on: bool = false, shift: Vec2 = .{}, dim: f32 = 1 };

fn drawWorld(args: struct { g: *Game, w: *ecs.World, facts: *const scene_load.Facts, cv: *gfx.Canvas, alpha: f32, mine_k: f32, lift: Color, ctx: Ctx }) Vec2 {
    const sc = &args.g.session.scratch;
    const assets = args.g.session.ctx.assets;
    const hero = if (args.ctx.on) null else args.g.heroOpt();
    const ppos = if (hero) |hr| placed(hr.k.g.*, args.w.get(PrevTransform2D, args.g.hero_e).?.*, args.alpha) else Vec2{};

    // Light shafts over the outpost (additive, z -4).
    args.cv.z = -4;
    args.cv.blend = .add;
    const shafts = [_]Vec2{ v2(9, -6), v2(31, -6), v2(52, -6), v2(72, -6), v2(95, -8) };
    for (if (args.ctx.on) shafts[0..0] else shafts[0..], 0..) |s, i| {
        const fi: f32 = @floatFromInt(i);
        const top = s.scale(48.0);
        const a = 0.07 + 0.035 * @sin(args.g.real_t * 0.6 + fi * 1.9);
        const w0: f32 = 60.0 + 20.0 * @as(f32, @floatFromInt(i % 2));
        const w1: f32 = 220.0 + 40.0 * @as(f32, @floatFromInt(i % 3));
        const slant = v2(260, 0);
        const h: f32 = 760.0;
        const c0 = Color.rgba(1.0, 0.92, 0.78, a);
        const c1 = Color.rgba(1.0, 0.9, 0.75, 0.0);
        args.cv.quad(.{ .tex = null, .repeat = false, .p = .{ top.add(v2(-w0, 0)), top.add(v2(w0, 0)), top.add(slant).add(v2(w1, h)), top.add(slant).add(v2(-w1, h)) }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ c0, c0, c1, c1 } });
    }
    args.cv.blend = .alpha;

    args.cv.z = -3;
    Terrain.drawBackdrops(args.cv, args.facts.backdropRects());
    sc.terrain.clear();
    var tit = args.w.query(.{ comps.TerrainArt, ?SceneId }).chunks();
    while (tit.next()) |ch| {
        for (ch.slice(comps.TerrainArt), 0..) |*art, i| sc.terrain.add(keyOf(args.w, ch, i), art);
    }
    for (sc.terrain.sorted()) |it| Terrain.drawShape(args.cv, assets, it.p);
    sc.hazard.clear();
    var hit = args.w.query(.{ comps.Hazard, ?SceneId }).chunks();
    while (hit.next()) |ch| {
        for (ch.slice(comps.Hazard), 0..) |hz, i| sc.hazard.add(keyOf(args.w, ch, i), hz.rect);
    }
    for (sc.hazard.sorted()) |it| Terrain.drawHazard(args.cv, it.p);

    // Rope bridge (z -2): planks fall with the collapse, the side ropes drop and fade with them.
    args.cv.z = -2;
    sc.plank.clear();
    var plit = args.w.query(.{ Global, comps.Plank, ?SceneId }).chunks();
    while (plit.next()) |ch| {
        for (ch.slice(Global), ch.slice(comps.Plank), 0..) |pt, pl, i| sc.plank.add(keyOf(args.w, ch, i), .{ .pos = pt.pos, .pl = pl });
    }
    {
        for (sc.plank.sorted()) |item| {
            const pl = item.p.pl;
            var o = item.p.pos;
            var rot: f32 = 0;
            if (pl.falling and pl.delay <= 0) {
                const k = pl.t / 0.9;
                o = o.add(pl.drop.scale(k * k));
                rot = pl.rot * k;
            }
            const saved = args.cv.xf;
            args.cv.xf = saved.mul(gfx.Xform.make(o, rot, Vec2.one));
            const pts = [_]Vec2{ v2(0, 0), v2(pl.w, 0), v2(pl.w, 14), v2(0, 14) };
            args.cv.polygon(&pts, pl.color, null, 0);
            args.cv.polyline(&.{ pts[0], pts[1], pts[2], pts[3], pts[0] }, ink, 2.5);
            args.cv.xf = saved;
        }
    }
    {
        const r = args.facts.bridge;
        // After the collapse each end falls like a plank (ease-in over 0.9 s after its own delay);
        // the middle follows the average, and the rope fades out as it drops.
        var drop = [2]f32{ 0, 0 };
        var fade: f32 = 1;
        if (args.g.bridge_gone) {
            var kk: f32 = 0;
            for (0..2) |i| {
                const k = std.math.clamp((args.g.rope_t - args.g.rope_delay[i]) / 0.9, 0, 1);
                drop[i] = 420 * k * k;
                kk += k * 0.5;
            }
            fade = 1 - kk;
        }
        if (fade > 0.001) {
            const col = Color.hex("3b3128").withAlpha(fade);
            const mid_drop = (drop[0] + drop[1]) * 0.5;
            for ([2]f32{ 0, 1 }) |side| {
                args.cv.polyline(&.{ v2(r.pos.x, r.pos.y - 28 + drop[0]), v2((r.pos.x + r.end().x) * 0.5, r.pos.y - 6 + side * 3 + mid_drop), v2(r.end().x, r.pos.y - 28 + drop[1]) }, col, 3);
            }
        }
    }
    // Cracked wall.
    sc.breakable.clear();
    var brit = args.w.query(.{ comps.Breakable, ?SceneId }).chunks();
    while (brit.next()) |ch| {
        for (ch.slice(comps.Breakable), 0..) |*b, i| sc.breakable.add(keyOf(args.w, ch, i), b);
    }
    for (sc.breakable.sorted()) |item| {
        const b = item.p;
        if (b.hp <= 0) continue;
        const r = b.rect;
        args.cv.rect(r, Color.hex("2e333f"));
        args.cv.rect(r.grow(-10), Color.hex("262a34"));
        args.cv.rectOutline(r, ink, 3);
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
            args.cv.polyline(&pts, Color.hex("0d0d12"), 2.5);
            args.cv.polyline(&pts, Color.rgba(0.55, 0.6, 0.7, 0.35), 1.0);
        }
    }

    if (args.ctx.on) {
        var spit = args.w.query(.{ Global, e.sprite2d.Sprite2D }).chunks();
        while (spit.next()) |ch| {
            for (ch.slice(Global), ch.slice(e.sprite2d.Sprite2D)) |st, sp| {
                e.sprite2d.drawIn(.{ .assets = assets, .cv = args.cv, .t = st.local(), .sp = sp });
                sc.context_sprites += 1;
            }
        }
    }

    // Hidden hollow veil (z 3).
    if (args.g.screen().veil_a > 0.001) {
        args.cv.z = 3;
        const r = args.facts.hollow;
        const pts = [_]Vec2{ r.pos, v2(r.end().x, r.pos.y), r.end(), v2(r.pos.x, r.end().y) };
        args.cv.polygon(&pts, Color.rgb(0.78, 0.82, 0.9).withAlpha(args.g.screen().veil_a), assets.texture("art/rock_mine.png"), 1.0 / 512.0);
        args.cv.rect(r, Color.rgba(0.035, 0.04, 0.055, 0.55 * args.g.screen().veil_a));
    }

    // z 0: the hook rope (drawn by the root node, so first), rings, then bodies.
    args.cv.z = 0;
    if (hero) |hr| if (hr.h.anchor) |a| {
        const o = ppos.add(v2(-hr.h.facing * 6, -46));
        args.cv.line(o, a, ink, 9);
        args.cv.line(o, a, Color.hex("e2672b"), 5);
    };
    const ring_tex = assets.texture("art/props/ring.png");
    sc.ring.clear();
    var rit = args.w.query(.{ Global, comps.Ring, ?SceneId }).chunks();
    while (rit.next()) |ch| {
        for (ch.slice(Global), 0..) |rt, i| sc.ring.add(keyOf(args.w, ch, i), rt.pos);
    }
    for (sc.ring.sorted()) |it| {
        const sz = ring_tex.size().scale(0.55);
        args.cv.texRect(.{ .tex = ring_tex, .r = .{ .pos = it.p.add(v2(0, -14)).sub(sz.scale(0.5)), .size = sz }, .tile = false, .col = Color.white, .flip_h = false });
    }
    sc.bridge_ring.clear();
    var brq = args.w.query(.{ Global, comps.BridgeRing, ?SceneId }).chunks();
    while (brq.next()) |ch| {
        for (ch.slice(Global), 0..) |rt, i| sc.bridge_ring.add(keyOf(args.w, ch, i), rt.pos);
    }
    for (sc.bridge_ring.sorted()) |it| args.cv.line(it.p.add(v2(0, -200)), it.p.add(v2(0, -26)), ink, 4);
    if (hero) |hr| hr.h.draw(.{ .assets = assets, .scarf = args.w.get(Scarf, args.g.hero_e).?, .cv = args.cv, .at = ppos, .lift = args.lift });
    sc.enemy.clear();
    var eit = args.w.query(.{ Global, PrevTransform2D, Enemy, ?SceneId }).chunks();
    while (eit.next()) |ch| {
        for (ch.slice(Global), ch.slice(PrevTransform2D), ch.slice(Enemy), 0..) |et, ep, *en, i| {
            sc.enemy.add(keyOf(args.w, ch, i), .{ .en = en, .t = et, .prev = ep });
        }
    }
    for (sc.enemy.sorted()) |it| {
        args.cv.z = 0;
        it.p.en.draw(args.g, args.cv, placed(it.p.t, it.p.prev, args.alpha));
    }
    args.cv.z = 0;

    // Particles and falling rocks.
    const mote_color = Color.rgba(0.95, 0.92, 0.85, 0.35).lerp(Color.rgba(0.6, 0.95, 1.0, 0.4), args.mine_k);
    var mit = args.w.query(.{ *GpuParticles2D, comps.FollowCamera }).chunks();
    while (mit.next()) |ch| {
        for (ch.slice(GpuParticles2D)) |*em| em.modulate = mote_color;
    }
    args.cv.z = 3;
    sc.rock.clear();
    var rkit = args.w.query(.{ Global, comps.Rock, ?SceneId }).chunks();
    while (rkit.next()) |ch| {
        for (ch.slice(Global), ch.slice(comps.Rock), 0..) |rt, r, i| sc.rock.add(keyOf(args.w, ch, i), .{ .pos = rt.pos, .r = r });
    }
    {
        for (sc.rock.sorted()) |item| {
            const rt = item.p;
            const r = rt.r;
            if (r.warn > 0) {
                // Trickling dust marks where a rock will fall.
                const a = 0.35 + 0.35 * @sin(r.warn * 40.0);
                for (0..4) |k| {
                    const kf: f32 = @floatFromInt(k);
                    args.cv.circle(rt.pos.add(v2(@sin(kf * 2.1 + r.warn * 9.0) * 6.0, 8.0 + kf * 14.0)), 2.5, Color.rgba(0.8, 0.8, 0.8, a));
                }
                continue;
            }
            var pts: [8]Vec2 = undefined;
            for (0..7) |k| {
                const kf: f32 = @floatFromInt(k);
                const ang = kf * m.tau / 7.0;
                pts[k] = rt.pos.add(Vec2.fromAngle(ang).scale(r.r * (0.8 + 0.2 * @sin(kf * 3.7))));
            }
            pts[7] = pts[0];
            args.cv.polygon(pts[0..7], Color.hex("4a4f5c"), null, 0);
            args.cv.polyline(&pts, ink, 2.5);
        }
    }
    args.cv.z = 0;

    if (args.ctx.on) e.lights2d.gatherWorld(.{ .gfx = args.g.session.ctx.gfx, .w = args.w, .alpha = args.alpha, .context = true, .shift = args.ctx.shift, .dim = args.ctx.dim });
    return ppos;
}

/// The editor's context preview (see `editor/context.zig`): draws `world`, a scene that is only held
/// and never ticked, with its own `facts`, by the code the real world uses. The editor has set `cv` up
/// (commands for the Scene view only, behind the tab's, tinted, shifted by minus `style.shift`).
/// `g` gives the state the draw reads that is not the scene's (time, alarm); lights are dimmed.
pub fn drawContext(g: *Game, world: *ecs.World, facts: *const scene_load.Facts, cv: *gfx.Canvas, style: e.editor.DrawStyle) void {
    const sc = &g.session.scratch;
    sc.context_sprites = 0;
    _ = drawWorld(.{ .g = g, .w = world, .facts = facts, .cv = cv, .alpha = 1, .mine_k = mineK(g), .lift = Color.white, .ctx = .{ .on = true, .shift = style.shift, .dim = style.alpha } });
    sc.context_drawn = .{ .terrain = sc.terrain.list.items.len, .sprites = sc.context_sprites, .enemies = sc.enemy.list.items.len, .lights = 0 };
    for (g.session.ctx.gfx.lights.items) |l| sc.context_drawn.lights += @intFromBool(l.context);
}

/// How deep in the mine the view is (0 outpost, 1 mine), from the game's camera.
fn mineK(g: *Game) f32 {
    const cam = e.camera2d.current(&g.world).eye();
    return m.clamp01((cam.y - level.mine_top_y * tile) / (4.0 * tile) + 0.5);
}

pub fn realmAlpha(r: comps.Realm, mine_k: f32) f32 {
    return switch (r) {
        .always => 1.0,
        .outpost => 1.0 - mine_k,
        .mine => mine_k,
    };
}

fn background(g: *Game, plates: *gfx.Canvas, mine_k: f32) void {
    const w = &g.world;
    const sc = &g.session.scratch;
    sc.fog.clear();
    var fit = w.query(.{ comps.FogLayer, ?SceneId }).chunks();
    while (fit.next()) |ch| {
        for (ch.slice(comps.FogLayer), 0..) |*f, i| sc.fog.add(keyOf(w, ch, i), f);
    }
    for (sc.fog.sorted()) |it| {
        const layer = it.p;
        plates.z = layer.z;
        plates.fog(.{ .color = layer.color, .depth = layer.depth, .speed = 0.01 + layer.depth * 0.02, .alpha = realmAlpha(layer.realm, mine_k) });
    }
    plates.z = 0;
}
