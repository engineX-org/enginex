//! World drawing for a frame: background plates and fog, the lit world canvas, scene lights,
//! the foreground layer and post-process parameters (game.gd _update_parallax and the
//! various _draw callbacks).
const std = @import("std");
const e = @import("engine");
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
const Terrain = @import("terrain.zig").Terrain;
const Hero = @import("player.zig").Hero;
const Enemy = @import("enemy.zig").Enemy;
const Scarf = @import("scarf.zig").Scarf;
const Transform2D = comps.Transform2D;
const PrevTransform2D = comps.PrevTransform2D;
const T = level.T;

/// Where an entity is drawn this frame: between its places at the last two ticks.
fn placed(t: Transform2D, prev: PrevTransform2D, alpha: f32) Vec2 {
    return Transform2D.interpolate(prev, t, alpha).pos;
}
const INK = game_mod.INK;
const alloc = e.fileio.alloc;

const Plate = struct { art: []const u8, fx: f32, fy: f32, anchor_y: f32, frac: f32, h: f32, mine: bool, tint: Color };
const FogBand = struct { mine: bool, color: Color, depth: f32 };
const Layer = union(enum) { plate: Plate, fog: FogBand };

/// Back to front. Each plate moves at its depth factor on both axes.
const LAYERS = [_]Layer{
    .{ .plate = .{ .art = "art/bg/outpost_far.png", .fx = 0.12, .fy = 0.12, .anchor_y = 9.0 * T, .frac = 0.72, .h = 860, .mine = false, .tint = Color.white } },
    .{ .fog = .{ .mine = false, .color = Color.rgba(0.78, 0.82, 0.9, 0.55), .depth = 0.15 } },
    .{ .plate = .{ .art = "art/bg/outpost_mid.png", .fx = 0.48, .fy = 0.48, .anchor_y = 10.0 * T, .frac = 0.86, .h = 600, .mine = false, .tint = Color.rgb(0.78, 0.82, 0.9) } },
    .{ .fog = .{ .mine = false, .color = Color.rgba(0.66, 0.71, 0.8, 0.42), .depth = 0.6 } },
    .{ .plate = .{ .art = "art/bg/mine_far.png", .fx = 0.12, .fy = 0.12, .anchor_y = 34.0 * T, .frac = 0.8, .h = 860, .mine = true, .tint = Color.rgb(0.72, 0.78, 0.9) } },
    .{ .fog = .{ .mine = true, .color = Color.rgba(0.25, 0.32, 0.42, 0.5), .depth = 0.15 } },
    .{ .plate = .{ .art = "art/bg/mine_mid.png", .fx = 0.48, .fy = 0.48, .anchor_y = 34.0 * T, .frac = 0.93, .h = 640, .mine = true, .tint = Color.rgb(0.6, 0.66, 0.78) } },
    .{ .fog = .{ .mine = true, .color = Color.rgba(0.16, 0.2, 0.27, 0.42), .depth = 0.6 } },
};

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
    for (LAYERS) |layer| {
        switch (layer) {
            .plate => |L| {
                const a = if (L.mine) mine_k else 1.0 - mine_k;
                if (a <= 0.01) continue;
                const tex = gfx.texture(L.art);
                const k = L.h / tex.h;
                const w = tex.w * k;
                const x = -m.fposmod(cam.x * L.fx, w);
                var y = vs.y * 0.5 - L.h * L.frac + (L.anchor_y - cam.y) * L.fy + 140.0 * (1.0 - L.fy);
                if (L.h >= vs.y) y = @min(y, 0);
                for (0..3) |i| {
                    const fi: f32 = @floatFromInt(i);
                    bg.texRect(tex, .{ .pos = v2(x + fi * w, y), .size = v2(w, L.h) }, false, L.tint.withAlpha(a), false);
                }
            },
            .fog => |F| {
                const a = if (F.mine) mine_k else 1.0 - mine_k;
                bg.fog(.{ .color = F.color, .depth = F.depth, .speed = 0.01 + F.depth * 0.02, .alpha = a });
            },
        }
    }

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
    const w = &g.world;
    const hero = g.hero();
    const ppos = placed(hero.k.t.*, w.get(PrevTransform2D, g.hero_e).?.*, alpha);

    // Light shafts over the outpost (additive, z -4).
    cv.z = -4;
    cv.blend = .add;
    const shafts = [_]Vec2{ v2(9, -6), v2(31, -6), v2(52, -6), v2(72, -6), v2(95, -8) };
    for (shafts, 0..) |s, i| {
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
    Terrain.drawBackdrops(cv, g.facts.backdropRects());
    var tit = w.query(.{comps.TerrainArt}).chunks();
    while (tit.next()) |ch| {
        for (ch.slice(comps.TerrainArt)) |*art| Terrain.drawShape(cv, art);
    }
    var hit = w.query(.{comps.Hazard}).chunks();
    while (hit.next()) |ch| {
        for (ch.slice(comps.Hazard)) |hz| Terrain.drawHazard(cv, hz.rect);
    }

    // Rope bridge (z -2): planks fall with the collapse, the side ropes drop and fade with them.
    cv.z = -2;
    var plit = w.query(.{ Transform2D, comps.Plank }).chunks();
    while (plit.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(comps.Plank)) |pt, pl| {
            var o = pt.pos;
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
        const r = g.facts.bridge;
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
    var brit = w.query(.{comps.Breakable}).chunks();
    while (brit.next()) |ch| for (ch.slice(comps.Breakable)) |b| {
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
    };

    // Static sprites (props, lanterns, crystals, NPCs, vessel, relic).
    var spit = w.query(.{ Transform2D, comps.Sprite, ?comps.Bob }).chunks();
    while (spit.next()) |ch| {
        const bobs = ch.slice(comps.Bob);
        for (ch.slice(Transform2D), ch.slice(comps.Sprite), 0..) |st, sp, i| {
            cv.z = sp.z;
            var p = sp.topLeft(st.pos);
            if (bobs.len > 0) p = p.add(v2(0, bobs[i].offset()));
            cv.texRect(sp.tex, .{ .pos = p, .size = sp.tex.size().scale(sp.k) }, false, sp.modulate, sp.flip);
        }
    }

    // Hidden hollow veil (z 3).
    if (g.veil_a > 0.001) {
        cv.z = 3;
        const r = g.facts.hollow;
        const pts = [_]Vec2{ r.pos, v2(r.end().x, r.pos.y), r.end(), v2(r.pos.x, r.end().y) };
        cv.polygon(&pts, Color.rgb(0.78, 0.82, 0.9).withAlpha(g.veil_a), gfx.texture("art/rock_mine.png"), 1.0 / 512.0);
        cv.rect(r, Color.rgba(0.035, 0.04, 0.055, 0.55 * g.veil_a));
    }

    // z 0: the hook rope (drawn by the root node, so first), rings, then bodies.
    cv.z = 0;
    if (hero.h.anchor) |a| {
        const o = ppos.add(v2(-hero.h.facing * 6, -46));
        cv.line(o, a, INK, 9);
        cv.line(o, a, Color.hex("e2672b"), 5);
    }
    const ring_tex = gfx.texture("art/props/ring.png");
    var rit = w.query(.{ Transform2D, comps.Ring }).chunks();
    while (rit.next()) |ch| {
        for (ch.slice(Transform2D)) |rt| {
            const r = rt.pos;
            const sz = ring_tex.size().scale(0.55);
            cv.texRect(ring_tex, .{ .pos = r.add(v2(0, -14)).sub(sz.scale(0.5)), .size = sz }, false, Color.white, false);
        }
    }
    var brq = w.query(.{ Transform2D, comps.BridgeRing }).chunks();
    while (brq.next()) |ch| {
        for (ch.slice(Transform2D)) |rt| cv.line(rt.pos.add(v2(0, -200)), rt.pos.add(v2(0, -26)), INK, 4);
    }
    hero.h.draw(w.get(Scarf, g.hero_e).?, cv, ppos, lift);
    var eit = w.query(.{ Transform2D, PrevTransform2D, Enemy }).chunks();
    while (eit.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(PrevTransform2D), ch.slice(Enemy)) |et, ep, *en| {
            cv.z = 0;
            en.draw(g, cv, placed(et, ep, alpha));
        }
    }
    cv.z = 0;

    // Particles and falling rocks.
    const mote_color = Color.rgba(0.95, 0.92, 0.85, 0.35).lerp(Color.rgba(0.6, 0.95, 1.0, 0.4), mine_k);
    var mit = w.query(.{ *comps.Emitter, comps.FollowCamera }).chunks();
    while (mit.next()) |ch| {
        for (ch.slice(comps.Emitter)) |*em| em.em.p.color = mote_color;
    }
    var emit = w.query(.{comps.Emitter}).chunks();
    while (emit.next()) |ch| {
        for (ch.slice(comps.Emitter)) |*em| em.em.draw(cv);
    }
    cv.z = 3;
    var rkit = w.query(.{ Transform2D, comps.Rock }).chunks();
    while (rkit.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(comps.Rock)) |rt, r| {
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
    var lit = w.query(.{ Transform2D, ?PrevTransform2D, comps.Light }).chunks();
    while (lit.next()) |ch| {
        const prevs = ch.slice(PrevTransform2D);
        for (ch.slice(Transform2D), ch.slice(comps.Light), 0..) |lt, l, i| {
            if (l.energy <= 0.001) continue;
            const p = if (prevs.len > 0) placed(lt, prevs[i], alpha) else lt.pos;
            gfx.lights.append(alloc, .{ .pos = p, .color = l.color, .energy = l.energy, .radius = 128.0 * l.size, .shadow = l.shadow }) catch {};
        }
    }
    var oit = w.query(.{comps.Solid}).chunks();
    while (oit.next()) |ch| {
        for (ch.slice(comps.Solid)) |sd| {
            if (sd.occluder) gfx.occluders.append(alloc, sd.rect.grow(-6.0)) catch {};
        }
    }

    // ---------------------------------------------------------------- foreground + post
    g.fg.draw(gfx.layer("fg"), cam, vs, Color.white.lerp(Color.rgb(0.7, 0.75, 0.85), mine_k));
    const low: f32 = if (hero.h.hp == 1) 1.0 else 0.0;
    set("post.danger", low * (0.55 + 0.45 * @sin(g.alarm_t * 4.0)));
    const hero_screen = ppos.add(v2(0, -44)).sub(cam).add(vs.scale(0.5));
    set("post.hero_uv", v2(hero_screen.x / vs.x, hero_screen.y / vs.y));
    set("post.darkness", m.lerp(0.16, 0.5, mine_k));
    set("final.intensity", 0.75);
}
