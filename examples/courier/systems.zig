//! The systems of Courier's world. `install` registers them in the order a tick needs.
//!
//! Every game system takes `ResMut(GameRef)`, so the scheduler runs them one after another in
//! registration order (a write to the same resource conflicts); the physics systems are exclusive
//! and registered by `physics2d.install` first, so what is registered after it in `.post_update`
//! runs after the bodies moved.
//!
//!   .pre_update    physics2d.savePrev           PrevTransform2D = where the entity was last tick
//!   .update        checkpoints, hazards, pickups, rocks, flicker, lightFade   (world logic)
//!                  heroPre, enemyThink        input and AI to velocity
//!                  holdDead                   a dead hero is not moved
//!   .post_update   physics (sync, move characters, step, write back, events, hierarchy)
//!                  heroPost, scarfStep, enemyPost   what the hero and enemies do with the move
//!                  planks, bob, camera (engine), followCamera; the engine runs particles and tweens
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const ecs = e.ecs;
const physics2d = e.physics2d;
const camera2d = e.camera2d;
const Vec2 = m.Vec2;
const v2 = m.v2;
const comps = @import("components.zig");
const level = @import("level.zig");
const render = @import("render.zig");
const scene_types = @import("scene_types.zig");
const Game = game_mod.Game;
const game_mod = @import("game.zig");
const GameRef = game_mod.GameRef;
const enemy_mod = @import("enemy.zig");
const player_mod = @import("player.zig");
const tile = level.tile;
const Transform2D = comps.Transform2D;

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const GameRes = ecs.ResMut(GameRef);

pub fn install(w: *ecs.World) void {
    w.addSystem(.update, checkpoints);
    w.addSystem(.update, hazards);
    w.addSystem(.update, pickups);
    w.addSystem(.update, rocks);
    w.addSystem(.update, flicker);
    w.addSystem(.update, lightFade);
    w.addSystem(.update, player_mod.heroPre);
    w.addSystem(.update, enemy_mod.enemyThink);
    w.addSystem(.update, player_mod.holdDead);

    w.addSystem(.post_update, player_mod.heroPost);
    w.addSystem(.post_update, player_mod.scarfStep);
    w.addSystem(.post_update, enemy_mod.enemyPost);
    w.addSystem(.post_update, planks);
    w.addSystem(.post_update, bob);
    camera2d.install(w, .{});
    w.addSystemIn(.post_update, .view, "courier.followCamera", followCamera);
    w.addSystemIn(.post_update, .view, "courier.visuals", visuals);
    e.sprite2d.install(w);
    e.particles2d.install(w);
    e.anim.install(w, .{ .registry = scene_types.registry(), .source = scene_types.source() });
}

/// Lanterns light up when the hero comes near; a lit lantern becomes the respawn point.
fn checkpoints(q: ecs.Query(.{ *comps.Checkpoint, comps.GlobalTransform2D }), gr: GameRes) void {
    const g = gr.get().g;
    if (!g.in_play or !g.hasHero()) return;
    const at = g.heroPos();
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(comps.Checkpoint), ch.slice(comps.GlobalTransform2D)) |*c, t| {
            if (!c.lantern) continue;
            if (at.dist(t.pos) < 70.0) {
                if (!c.active) {
                    g.lightCheckpoint(c);
                } else if (g.current_cp != c.id) {
                    g.current_cp = c.id;
                    g.hero().h.healFull();
                }
            }
        }
    }
}

/// Crystal spikes hurt and send the hero back to the last safe ground; so does falling out of the
/// world.
fn hazards(gr: GameRes) void {
    const g = gr.get().g;
    if (!g.in_play) return;
    const hr = g.heroOpt() orelse return;
    const box = hr.hurtRect();
    var hits: [1]ecs.Entity = undefined;
    if (physics2d.overlap(.{ .w = &g.world, .shape = .{ .box = box.size.scale(0.5) }, .pos = box.center(), .rot = 0, .mask = comps.hazard_mask, .out = &hits }) > 0) {
        hr.hurt(g, 1, hr.pos().x);
        if (!hr.h.dead) g.teleportHero(hr.h.last_safe.add(v2(0, -4)));
        return;
    }
    if (hr.pos().y > 46 * tile) g.teleportHero(hr.h.last_safe);
}

/// The relic and the ember vessel are taken by walking up to them.
fn pickups(q: ecs.Query(.{ comps.Pickup, comps.GlobalTransform2D, e.sprite2d.Sprite2D }), gr: GameRes) void {
    const g = gr.get().g;
    if (!g.in_play or !g.hasHero()) return;
    const at = g.heroPos();
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(comps.Pickup), ch.slice(comps.GlobalTransform2D), ch.slice(e.sprite2d.Sprite2D)) |pe, pk, t, sp| {
            switch (pk.kind) {
                .relic => {
                    const rp = t.pos.add(e.sprite2d.quadOf(sp, e.gfx.texture(sp.texture)).rect.pos.mul(t.scale));
                    if (at.dist(rp.add(v2(60, 60))) < 90.0) g.takeRelic(pe);
                },
                .vessel => if (at.dist(t.pos) < 60.0) g.takeVessel(pe),
            }
        }
    }
}

/// Falling rocks: dust trickles for 0.7 s, then the rock drops, hurting the hero or breaking on
/// the ground.
fn rocks(q: ecs.Query(.{ *comps.Rock, *Transform2D }), gr: GameRes, cmd: *ecs.Commands) void {
    const g = gr.get().g;
    const dt = q.world.dt;
    const hr = g.heroOpt();
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(comps.Rock), ch.slice(Transform2D)) |re, *r, *t| {
            if (r.warn > 0) {
                r.warn -= dt;
                continue;
            }
            r.vy = @min(r.vy + 2200.0 * dt, 1100.0);
            t.pos.y += r.vy * dt;
            const rr = m.Rect{ .pos = t.pos.sub(v2(r.r, r.r)), .size = v2(r.r * 2, r.r * 2) };
            if (hr != null and hr.?.hurtRect().intersects(rr)) {
                const p = t.pos;
                cmd.destroy(re);
                hr.?.hurt(g, 1, p.x);
                g.dust(p, 6);
            } else if (g.isSolidPoint(t.pos.add(v2(0, r.r))) or t.pos.y > 45.0 * tile) {
                const p = t.pos.add(v2(0, r.r));
                cmd.destroy(re);
                g.dust(p, 8);
                g.sfx("rock", 0);
            }
        }
    }
}

fn flicker(q: ecs.Query(.{ *e.lights2d.PointLight2D, comps.Flicker }), gr: GameRes) void {
    const g = gr.get().g;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.lights2d.PointLight2D), ch.slice(comps.Flicker)) |*l, f| {
            l.intensity = 0.8 + 0.12 * @sin(g.alarm_t * 7.0 + f.index * 1.7) + 0.06 * @sin(g.alarm_t * 17.0 + f.index);
        }
    }
}

/// A tween on a light's energy: starts from the value it has when the fade begins.
fn lightFade(q: ecs.Query(.{ *e.lights2d.PointLight2D, *comps.LightFade }), cmd: *ecs.Commands) void {
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(e.lights2d.PointLight2D), ch.slice(comps.LightFade)) |le, *l, *f| {
            if (dt <= 0) continue;
            if (f.from == null) f.from = l.intensity;
            f.t += dt;
            const k = if (f.dur <= 0) 1.0 else m.clamp01(f.t / f.dur);
            l.intensity = m.lerp(f.from.?, f.to, k);
            if (k >= 1.0) cmd.remove(le, comps.LightFade);
        }
    }
}

/// The rope bridge's planks drop away once it has collapsed.
fn planks(q: ecs.Query(.{*comps.Plank}), gr: GameRes) void {
    const g = gr.get().g;
    if (!g.bridge_gone) return;
    const dt = q.world.dt;
    g.rope_t += dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(comps.Plank)) |*pl| {
            if (pl.delay > 0) {
                pl.delay -= dt;
                continue;
            }
            pl.t = @min(pl.t + dt, 0.9);
        }
    }
}

fn bob(q: ecs.Query(.{ *comps.Bob, *e.sprite2d.Sprite2D, Transform2D })) void {
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(comps.Bob), ch.slice(e.sprite2d.Sprite2D), ch.slice(Transform2D)) |*b, *sp, t| {
            if (!b.based) {
                b.base = sp.pivot.y;
                b.based = true;
            }
            b.t += dt;
            sp.pivot.y = b.base - b.offset() / t.scale.y;
        }
    }
}

fn visuals(q: ecs.Query(.{ *e.sprite2d.Sprite2D, comps.Plate }), gr: GameRes) void {
    const g = gr.get().g;
    const cam = camera2d.current(&g.world).eye();
    const mine_k = m.clamp01((cam.y - level.mine_top_y * tile) / (4.0 * tile) + 0.5);
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.sprite2d.Sprite2D), ch.slice(comps.Plate)) |*sp, pl| {
            const a = render.realmAlpha(pl.realm, mine_k);
            sp.visible = a > 0.01;
            sp.modulate = pl.tint.withAlpha(a);
        }
    }
    const hr = g.heroOpt() orelse return;
    if (g.world.get(e.sprite2d.Sprite2D, hr.h.sprite_e)) |sp| sp.modulate = Game.liftOf(g.worldTint(mine_k)).withAlpha(hr.h.alpha);
}

/// The drifting motes cover whatever the camera looks at.
fn followCamera(q: ecs.Query(.{ *Transform2D, comps.FollowCamera }), brain: ecs.Res(camera2d.CameraBrain2D)) void {
    const eye = brain.get().outputs[0].cur.eye();
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D)) |*t| t.pos = eye;
    }
}
