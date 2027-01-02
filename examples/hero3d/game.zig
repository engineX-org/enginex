// zlinter-disable example_embed_file - backlog 143: hero3d embeds the prefabs and scenes its checks load
// zlinter-disable example_scene_source - backlog 143: hero3d builds the scene sources its checks load from
//! The hero3d game: a Jolt character hero, a patrolling wolf, collectible crystals, props with colliders.
//! Everything here is plain ECS: components saved in `.scene` files, systems in `.update`, one `Controls`
//! resource that the window's input (or the autopilot) fills in before each tick. `Sim` owns a whole world, so
//! a test can run several side by side.
//!
//! One tick, in order: `.pre_update` transforms and models, `heroSystem`, `wolfSystem`, `crystalSystem` in
//! `.update`, then physics and cameras in `.post_update`.
const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const m = e.math;
const render3d = e.render3d;
const tr = e.transform;
const scene = e.scene;
const p3 = e.physics3d;
const c3 = e.camera3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

pub const Layer = enum { world, player, enemy, pickup };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const L = p3.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const Collider = L.Collider3D;
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const ModelCollider = render3d.collider.ModelCollider(Layer);

// ------------------------------------------------------------------------------ components

pub const HeroState = enum { idle, run, jump, fall, land, dash, attack1, attack2, hurt };

/// The hero. The first block is tuning (saved in scene files), the rest is state.
pub const Hero = struct {
    run_speed: f32 = 3.2,
    accel: f32 = 36,
    air_accel: f32 = 14,
    jump_speed: f32 = 6.4,
    gravity: f32 = 20,
    /// Seconds after leaving a ledge in which a jump still works.
    coyote: f32 = 0.12,
    /// Seconds a jump press waits for the ground.
    jump_buffer: f32 = 0.12,
    dash_speed: f32 = 9.5,
    dash_time: f32 = 0.2,
    dash_cooldown: f32 = 0.55,
    /// How far in front of the hero a sword swing reaches, in meters.
    reach: f32 = 1.5,
    max_hp: u8 = 5,

    crystals: u32 = 0,
    deaths: u32 = 0,
    hp: u8 = 5,
    state: HeroState = .idle,
    state_t: f32 = 0,
    heading: f32 = std.math.pi,
    jump_buf: f32 = 0,
    attack_buf: f32 = 0,
    dash_cd: f32 = 0,
    invuln: f32 = 0,
    air_dash_used: bool = false,
    jump_cut: bool = false,
    hit_pending: bool = false,
    dash_dir: Vec3 = .{},
    knock: Vec3 = .{},
    anim: HeroState = .land,
    spawn: Vec3 = .{},
    spawned: bool = false,

    pub const scene_skip = .{ "crystals", "deaths", "hp", "state", "state_t", "heading", "jump_buf", "attack_buf", "dash_cd", "invuln", "air_dash_used", "jump_cut", "hit_pending", "dash_dir", "knock", "anim", "spawn", "spawned" };
};

pub const WolfState = enum { emerge, patrol, chase, leap, bite, recover, stunned, down };

pub const Wolf = struct {
    /// Patrol points (world meters); the wolf walks them in a loop.
    route: [3]Vec3 = .{ .{}, .{}, .{} },
    walk_speed: f32 = 1.3,
    chase_speed: f32 = 3.5,
    /// The hero is noticed inside this distance, and lost outside `lose`.
    sight: f32 = 6.5,
    lose: f32 = 10,
    max_hp: u8 = 3,

    hp: u8 = 3,
    state: WolfState = .emerge,
    state_t: f32 = 0,
    leg: u8 = 0,
    heading: f32 = 0,
    cooldown: f32 = 1,
    dealt: bool = false,
    anim: WolfState = .down,
    home: Vec3 = .{},
    homed: bool = false,
    vel: Vec3 = .{},

    pub const scene_skip = .{ "hp", "state", "state_t", "leg", "heading", "cooldown", "dealt", "anim", "home", "homed", "vel" };
};

/// A floating pickup: bobs around `base_y` and turns. The hero collects it by touching its sensor.
pub const Crystal = struct {
    base_y: f32 = 0.8,
    phase: f32 = 0,
    spin: f32 = 0.5,
    pub const scene_skip = .{};
};

/// Grass tufts on the ground of the entity. `tuftSystem` makes them, also in the editor's edit mode, and makes them
/// again when a value here or the entity's transform changes. They are entities without a scene id, so no scene
/// file holds them.
pub const Meadow = struct {
    tufts: u32 = 300,
    seed: u32 = 1,
    /// Half the side of the square the tufts stand in, in the entity's space.
    half: f32 = 0.95,
    /// Height of a tuft in metres.
    height: f32 = 0.3,
};

pub const GeneratedTuft = struct {};

pub const Tufts = struct {
    meadows_hash: ?u64 = null,
};

/// What the player (or the autopilot) asks for this tick.
pub const Controls = struct {
    /// Movement in world space, length 0..1.
    move: Vec3 = .{},
    jump_pressed: bool = false,
    jump_held: bool = false,
    dash_pressed: bool = false,
    attack_pressed: bool = false,
};

/// Numbers for the HUD and the tests.
pub const Stats = struct {
    crystals_total: u32 = 0,
    collected: u32 = 0,
    ticks: u32 = 0,
};

pub const Tuning = struct {
    wolf_nav: bool = true,
};

pub const scene_types = .{ Collider, ModelCollider, Hero, Wolf, Crystal, Meadow };

// ------------------------------------------------------------------------------ helpers

fn flat(v: Vec3) Vec3 {
    return .{ .x = v.x, .z = v.z };
}

fn headingOf(d: Vec3) f32 {
    return m.det.atan2(d.x, d.z);
}

fn forwardOf(heading: f32) Vec3 {
    return .{ .x = m.det.sin(heading), .z = m.det.cos(heading) };
}

fn approach(cur: f32, target: f32, step: f32) f32 {
    if (cur < target) return @min(cur + step, target);
    return @max(cur - step, target);
}

fn accelerate(v: Vec3, want: Vec3, a: f32, dt: f32) Vec3 {
    const d = want.sub(flat(v));
    const l = d.length();
    if (l < 1e-5) return .{ .x = want.x, .y = v.y, .z = want.z };
    const step = @min(l, a * dt);
    const nv = flat(v).add(d.scale(step / l));
    return .{ .x = nv.x, .y = v.y, .z = nv.z };
}

fn heroOf(w: *ecs.World) ?struct { e: ecs.Entity, h: *Hero, t: *tr.Transform3D } {
    var it = w.query(.{ *Hero, *tr.Transform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Hero), ch.slice(tr.Transform3D)) |ent, *h, *t| return .{ .e = ent, .h = h, .t = t };
    }
    return null;
}

// ------------------------------------------------------------------------------ hero

fn enter(h: *Hero, st: HeroState) void {
    h.state = st;
    h.state_t = 0;
}

fn clipOf(st: HeroState) []const u8 {
    return switch (st) {
        .idle => "Idle-loop",
        .run => "Run-loop",
        .jump => "Jump",
        .fall => "Fall-loop",
        .land => "Land",
        .dash => "Dash",
        .attack1 => "Attack1",
        .attack2 => "Attack2",
        .hurt => "Hit",
    };
}

fn fadeOf(st: HeroState) f32 {
    return switch (st) {
        .idle, .run => 0.18,
        .attack1, .attack2, .dash => 0.06,
        .jump, .fall, .land, .hurt => 0.1,
    };
}

pub fn hurtHero(h: *Hero, from: Vec3, at: Vec3) void {
    if (h.invuln > 0 or h.hp == 0) return;
    h.hp -= 1;
    h.invuln = 1.2;
    const away = flat(at.sub(from)).normalized();
    h.knock = away.scale(4.5);
    enter(h, .hurt);
}

fn heroSystem(w: *ecs.World) void {
    const dt = w.time().dt;
    const ctl = w.resource(Controls).?.*;
    var it = w.query(.{ *Hero, *tr.Transform3D, *p3.Body3D, *p3.CharacterState3D, *render3d.Animator3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Hero), ch.slice(tr.Transform3D), ch.slice(p3.Body3D), ch.slice(p3.CharacterState3D), ch.slice(render3d.Animator3D)) |ent, *h, *t, *b, *cs, *an| {
            stepHero(.{ .w = w, .ent = ent, .h = h, .t = t, .b = b, .cs = cs, .an = an, .ctl = ctl, .dt = dt });
        }
    }
}

fn stepHero(o: struct { w: *ecs.World, ent: ecs.Entity, h: *Hero, t: *tr.Transform3D, b: *p3.Body3D, cs: *p3.CharacterState3D, an: *render3d.Animator3D, ctl: Controls, dt: f32 }) void {
    if (!o.h.spawned) {
        o.h.spawned = true;
        o.h.spawn = o.t.pos;
        o.h.hp = o.h.max_hp;
        o.h.heading = 2 * m.det.atan2(o.t.rot.y, o.t.rot.w);
    }
    o.h.hit_pending = false;
    o.h.state_t += o.dt;
    o.h.dash_cd = @max(0, o.h.dash_cd - o.dt);
    o.h.invuln = @max(0, o.h.invuln - o.dt);
    o.h.jump_buf = if (o.ctl.jump_pressed) o.h.jump_buffer else @max(0, o.h.jump_buf - o.dt);
    o.h.attack_buf = if (o.ctl.attack_pressed) 0.25 else @max(0, o.h.attack_buf - o.dt);
    const on_floor = o.cs.on_floor;
    const move = o.ctl.move;
    const moving = move.lengthSq() > 0.04;
    var v = o.b.velocity;
    const busy = o.h.state == .dash or o.h.state == .attack1 or o.h.state == .attack2 or o.h.state == .hurt;

    // Dash: a short burst along the stick (or the way the hero faces); one per jump in the air.
    if (o.ctl.dash_pressed and o.h.dash_cd == 0 and o.h.state != .hurt and (on_floor or !o.h.air_dash_used)) {
        o.h.dash_dir = if (moving) move.normalized() else forwardOf(o.h.heading);
        o.h.heading = headingOf(o.h.dash_dir);
        o.h.dash_cd = o.h.dash_cooldown;
        if (!on_floor) o.h.air_dash_used = true;
        enter(o.h, .dash);
        v.y = 0;
    } else if (o.h.attack_buf > 0 and o.h.state != .hurt and o.h.state != .dash) {
        // Attack: a swing, then a second one when pressed again during the first.
        if (o.h.state != .attack1 and o.h.state != .attack2) {
            enter(o.h, .attack1);
            o.h.attack_buf = 0;
        } else if (o.h.state == .attack1 and o.h.state_t > 0.2) {
            enter(o.h, .attack2);
            o.h.attack_buf = 0;
        }
    }

    // Jump: pressed a moment before landing, or a moment after leaving a ledge.
    if (o.h.jump_buf > 0 and !busy and v.y < 1.0 and (on_floor or o.cs.air_time < o.h.coyote)) {
        v.y = o.h.jump_speed;
        o.h.jump_buf = 0;
        o.h.jump_cut = false;
        enter(o.h, .jump);
    }
    if (o.h.state == .jump and !o.ctl.jump_held and !o.h.jump_cut and v.y > o.h.jump_speed * 0.4) {
        v.y *= 0.5;
        o.h.jump_cut = true;
    }

    // Horizontal motion by state.
    switch (o.h.state) {
        .dash => {
            v = .{ .x = o.h.dash_dir.x * o.h.dash_speed, .y = if (on_floor) v.y else 0, .z = o.h.dash_dir.z * o.h.dash_speed };
            if (o.h.state_t >= o.h.dash_time) enter(o.h, if (on_floor) .idle else .fall);
        },
        .attack1, .attack2 => {
            const lunge: f32 = if (o.h.state_t < 0.2) 1.6 else 0;
            v = accelerate(v, forwardOf(o.h.heading).scale(lunge), 40, o.dt);
            // The sword lands once per swing.
            const hit_at: f32 = if (o.h.state == .attack1) 0.16 else 0.2;
            if (o.h.state_t - o.dt < hit_at and o.h.state_t >= hit_at) o.h.hit_pending = true;
            const len: f32 = if (o.h.state == .attack1) 0.5 else 0.6;
            if (o.h.state_t >= len) enter(o.h, if (on_floor) .idle else .fall);
        },
        .hurt => {
            v = accelerate(v, o.h.knock, 30, o.dt);
            o.h.knock = o.h.knock.scale(@max(0, 1 - 5 * o.dt));
            if (o.h.state_t >= 0.4) enter(o.h, if (on_floor) .idle else .fall);
        },
        .idle, .run, .jump, .fall, .land => {
            const want = if (moving) move.scale(o.h.run_speed) else Vec3.zero;
            v = accelerate(v, want, if (on_floor) o.h.accel else o.h.air_accel, o.dt);
            if (moving) o.h.heading = m.lerpAngle(o.h.heading, headingOf(move), @min(1, o.dt * 14));
        },
    }
    v.y -= o.h.gravity * o.dt;
    o.b.velocity = v;
    o.t.rot = Quat.axisAngle(Vec3.up, o.h.heading);

    // Ground and air states.
    const speed = flat(v).length();
    switch (o.h.state) {
        .idle, .run => {
            if (!on_floor and o.cs.air_time > 0.1) enter(o.h, .fall) else if (speed > 0.4 and moving) {
                if (o.h.state != .run) enter(o.h, .run);
            } else if (o.h.state != .idle) enter(o.h, .idle);
        },
        .jump => {
            if (v.y < 0) enter(o.h, .fall);
        },
        .fall => {
            if (on_floor) enter(o.h, .land);
        },
        .land => {
            if (!on_floor) enter(o.h, .fall) else if (o.h.state_t > 0.2) enter(o.h, .idle);
        },
        .dash, .attack1, .attack2, .hurt => {},
    }
    if (on_floor) o.h.air_dash_used = false;
    // Fell out of the world: back to the start.
    if (o.t.pos.y < -15) respawnHero(o.w, o.ent, o.h);
    if (o.h.hp == 0) respawnHero(o.w, o.ent, o.h);

    if (o.h.anim != o.h.state) {
        o.h.anim = o.h.state;
        o.an.play(clipOf(o.h.state), fadeOf(o.h.state));
    }
}

fn respawnHero(w: *ecs.World, ent: ecs.Entity, h: *Hero) void {
    h.deaths += 1;
    h.hp = h.max_hp;
    h.invuln = 2;
    h.knock = .{};
    enter(h, .idle);
    if (w.get(p3.Body3D, ent)) |b| b.velocity = .{};
    p3.teleport(w, ent, h.spawn, null);
}

// ------------------------------------------------------------------------------ wolf

fn wolfClip(st: WolfState) []const u8 {
    return switch (st) {
        .emerge => "Emerge",
        .patrol => "Run-loop",
        .chase => "Run-loop",
        .leap => "Leap",
        .bite => "Bite",
        .recover, .stunned, .down => "Idle-loop",
    };
}

fn enterWolf(wf: *Wolf, st: WolfState) void {
    wf.state = st;
    wf.state_t = 0;
    wf.dealt = false;
}

fn chaseDir(use_nav: bool, na: *const e.nav3d.NavAgent3D, straight: Vec3) Vec3 {
    if (!use_nav) return straight;
    return switch (na.state) {
        .moving => flat(na.desired_velocity).normalized(),
        .idle => straight,
        .arrived, .blocked => Vec3.zero,
    };
}

fn wolfSystem(w: *ecs.World) void {
    const dt = w.time().dt;
    const hero = heroOf(w) orelse return;
    const hp = hero.t.pos;
    const hh = hero.h;
    // The hero's sword swing of this tick, in front of the hero.
    const swing = hh.hit_pending;
    const hfwd = forwardOf(hh.heading);
    const use_nav = w.resource(Tuning).?.wolf_nav and e.nav3d.ready(w);
    var it = w.query(.{ *Wolf, *tr.Transform3D, *p3.Body3D, *p3.CharacterState3D, *render3d.Animator3D, *render3d.Mesh3D, *e.nav3d.NavAgent3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Wolf), ch.slice(tr.Transform3D), ch.slice(p3.Body3D), ch.slice(p3.CharacterState3D), ch.slice(render3d.Animator3D), ch.slice(render3d.Mesh3D), ch.slice(e.nav3d.NavAgent3D)) |ent, *wf, *t, *b, *cs, *an, *mr, *na| {
            if (!wf.homed) {
                wf.homed = true;
                wf.home = t.pos;
                wf.hp = wf.max_hp;
                wf.heading = 2 * m.det.atan2(t.rot.y, t.rot.w);
            }
            if (wf.state != .chase and na.goal != .none) na.stop();
            wf.state_t += dt;
            wf.cooldown = @max(0, wf.cooldown - dt);
            const to_hero = flat(hp.sub(t.pos));
            const dist = to_hero.length();
            const dir = to_hero.normalized();

            // Hit by the hero's sword: in reach and in front of the hero.
            if (swing and wf.state != .down and wf.state != .emerge and wf.state != .stunned) {
                const rel = flat(t.pos.sub(hp));
                if (rel.length() < hh.reach + 0.3 and rel.normalized().dot(hfwd) > 0.2) {
                    wf.hp -|= 1;
                    wf.vel = rel.normalized().scale(5);
                    enterWolf(wf, .stunned);
                    if (wf.hp == 0) {
                        enterWolf(wf, .down);
                        mr.visible = false;
                        p3.teleport(w, ent, wf.home.add(.{ .y = -50 }), null);
                        continue;
                    }
                }
            }

            var want = Vec3.zero;
            var speed_cap: f32 = 0;
            switch (wf.state) {
                .down => {
                    b.velocity = .{};
                    if (wf.state_t > 6) {
                        wf.hp = wf.max_hp;
                        mr.visible = true;
                        p3.teleport(w, ent, wf.home, null);
                        enterWolf(wf, .emerge);
                    }
                    if (wf.anim != wf.state) wf.anim = wf.state;
                    continue;
                },
                .emerge => {
                    if (wf.state_t > 1.0) enterWolf(wf, .patrol);
                },
                .patrol => {
                    const target = wf.route[wf.leg];
                    const d = flat(target.sub(t.pos));
                    if (d.length() < 0.6) wf.leg = (wf.leg + 1) % 3;
                    want = d.normalized();
                    speed_cap = wf.walk_speed;
                    if (dist < wf.sight and hh.hp > 0) enterWolf(wf, .chase);
                },
                .chase => {
                    na.setGoal(.{ .entity = hero.e });
                    want = if (dist > 0.9) chaseDir(use_nav, na, dir) else Vec3.zero;
                    speed_cap = wf.chase_speed;
                    if (dist > wf.lose or hh.hp == 0) enterWolf(wf, .patrol);
                    if (wf.cooldown == 0) {
                        if (dist < 1.3) enterWolf(wf, .bite) else if (dist < 3.6 and dist > 1.8) {
                            enterWolf(wf, .leap);
                            wf.vel = dir.scale(6);
                            b.velocity.y = 4.2;
                        }
                    }
                },
                .leap => {
                    want = wf.vel.normalized();
                    speed_cap = 6;
                    if (!wf.dealt and dist < 0.9) {
                        wf.dealt = true;
                        hurtHero(hh, t.pos, hp);
                    }
                    if (wf.state_t > 0.35 and cs.on_floor or wf.state_t > 1.1) {
                        wf.cooldown = 2.0;
                        enterWolf(wf, .recover);
                    }
                },
                .bite => {
                    want = Vec3.zero;
                    if (wf.state_t > 0.2 and !wf.dealt) {
                        wf.dealt = true;
                        if (dist < 1.5) hurtHero(hh, t.pos, hp);
                    }
                    if (dir.lengthSq() > 0) wf.heading = m.lerpAngle(wf.heading, headingOf(dir), @min(1, dt * 8));
                    if (wf.state_t > 0.6) {
                        wf.cooldown = 1.5;
                        enterWolf(wf, .recover);
                    }
                },
                .recover => {
                    if (wf.state_t > 0.6) enterWolf(wf, if (dist < wf.lose) .chase else .patrol);
                },
                .stunned => {
                    want = Vec3.zero;
                    if (wf.state_t > 0.6) enterWolf(wf, .chase);
                },
            }

            // Steer: slide along walls, turn towards the way to go, accelerate.
            if (cs.on_wall and want.lengthSq() > 0) {
                const n = flat(cs.wall_normal).normalized();
                want = want.sub(n.scale(want.dot(n)));
                if (want.lengthSq() < 0.05) want = Vec3.up.cross(n);
                want = want.normalized();
            }
            var v = b.velocity;
            if (wf.state == .stunned) {
                v = accelerate(v, wf.vel, 30, dt);
                wf.vel = wf.vel.scale(@max(0, 1 - 6 * dt));
            } else if (wf.state == .leap) {
                v = accelerate(v, want.scale(speed_cap), 20, dt);
            } else {
                v = accelerate(v, want.scale(speed_cap), 18, dt);
                if (want.lengthSq() > 0.01 and wf.state != .bite) wf.heading = m.lerpAngle(wf.heading, headingOf(want), @min(1, dt * 9));
            }
            if (wf.state == .leap and wf.state_t < 0.05) v.y = @max(v.y, 4.2);
            v.y -= 20 * dt;
            b.velocity = v;
            t.rot = Quat.axisAngle(Vec3.up, wf.heading);
            if (t.pos.y < -15) p3.teleport(w, ent, wf.home, null);

            if (wf.anim != wf.state) {
                wf.anim = wf.state;
                an.play(wolfClip(wf.state), 0.15);
                an.speed = if (wf.state == .patrol) 0.5 else 1;
            }
        }
    }
}

// ------------------------------------------------------------------------------ crystals

fn crystalSystem(w: *ecs.World, collisions: ecs.EventReader(p3.Event)) void {
    const st = w.resource(Stats).?;
    st.ticks += 1;
    const time: f32 = @as(f32, @floatFromInt(st.ticks)) / 60.0;
    var it = w.query(.{ *Crystal, *tr.Transform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Crystal), ch.slice(tr.Transform3D)) |*c, *x| {
            x.pos.y = c.base_y + m.det.sin(time * 0.9 + c.phase) * 0.12;
            x.rot = Quat.axisAngle(Vec3.up, time * c.spin + c.phase);
        }
    }
    // Collect: a hero that entered a crystal's sensor (events of the last tick).
    var cmd = w.commands();
    for (collisions.read()) |ev| {
        if (ev.kind != .trigger_enter) continue;
        if (!w.has(Crystal, ev.a)) continue;
        const h = w.get(Hero, ev.b) orelse continue;
        h.crystals += 1;
        st.collected += 1;
        cmd.destroy(ev.a);
    }
}

// ------------------------------------------------------------------------------ the simulation

pub const Options = struct {
    /// The registry outlives every `Sim`: the editor keeps a pointer to it across scene rebuilds.
    registry: *scene.Registry,
    workers: ?u32 = null,
    /// The list of the run that draws the world, or null when nothing draws it (a test, a headless tool).
    link: ?*ecs.RunLink,
    /// The scene to load instead of the embedded one (text read by the caller).
    scene_text: ?[:0]const u8 = null,
    /// The editor builds the scene from any text, so a scene without the hero or the cameras loads.
    editor: bool = false,
    /// Files read ahead of the sim's own: the editor's, through the game's `editorFiles` slot.
    files: scene.Source = scene.Source.none,
    wolf_nav: bool = true,
    /// Which layers touch. Null: the rows of the `project.zon` built into the program, for a caller without `ctx.project`.
    layers: ?L.Matrix = null,
};

pub fn initRegistry() scene.Registry {
    return scene.Registry.init(scene.gameComponents(scene_types));
}

const embedded_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/hero.scene", .bytes = @embedFile("prefabs/hero.scene") },
    .{ .path = "prefabs/wolf.scene", .bytes = @embedFile("prefabs/wolf.scene") },
    .{ .path = "prefabs/crystal.scene", .bytes = @embedFile("prefabs/crystal.scene") },
    .{ .path = "prefabs/arch.scene", .bytes = @embedFile("prefabs/arch.scene") },
    .{ .path = "prefabs/shrine.scene", .bytes = @embedFile("prefabs/shrine.scene") },
    .{ .path = "prefabs/pillar.scene", .bytes = @embedFile("prefabs/pillar.scene") },
    .{ .path = "prefabs/tree.scene", .bytes = @embedFile("prefabs/tree.scene") },
    .{ .path = "prefabs/dummy.scene", .bytes = @embedFile("prefabs/dummy.scene") },
    .{ .path = "prefabs/boulder.scene", .bytes = @embedFile("prefabs/boulder.scene") },
    .{ .path = "prefabs/crystal_cluster.scene", .bytes = @embedFile("prefabs/crystal_cluster.scene") },
    .{ .path = "prefabs/ruin_wall.scene", .bytes = @embedFile("prefabs/ruin_wall.scene") },
};
const embedded: scene.EmbeddedSource = .{ .files = &embedded_files };
const anim_files = [_]scene.EmbeddedFile{
    .{ .path = "anim/pulse.timeline", .bytes = @embedFile("anim/pulse.timeline") },
    .{ .path = "anim/hero.animgraph", .bytes = @embedFile("anim/hero.animgraph") },
};
const anim_embedded: scene.EmbeddedSource = .{ .files = &anim_files };
pub const scene_text: [:0]const u8 = @embedFile("hero3d.scene");

pub const Sim = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    disk: scene.DiskSource,
    layered: scene.LayeredSource,
    edited: scene.LayeredSource,
    anim_layered: scene.LayeredSource,
    loaded: scene.LoadResult,
    hero: ecs.Entity,
    orbit_cam: ecs.Entity,
    fp_cam: ecs.Entity,

    /// Heap allocated: the world and the physics system point into themselves.
    pub fn create(gpa: std.mem.Allocator, opt: Options) !*Sim {
        const layers = opt.layers orelse blk: {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            var diag: scene.Diag = .{};
            const file = try e.project.Project.parse(.{ .gpa = gpa, .arena = arena.allocator(), .text = @embedFile("project.zon"), .diag = &diag });
            break :blk try file.collisionMatrix(Layer);
        };
        const s = try gpa.create(Sim);
        errdefer gpa.destroy(s);
        s.world = try ecs.World.init(.{ .gpa = gpa, .threads = opt.workers, .link = opt.link });
        s.disk = .{ .root = e.fileio.project_dir };
        s.layered = .{ .first = s.disk.source(), .second = embedded.source() };
        s.anim_layered = .{ .first = s.disk.source(), .second = anim_embedded.source() };
        s.edited = .{ .first = opt.files, .second = s.layered.source() };
        s.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = opt.registry, .source = s.edited.source() });

        const w = &s.world;
        p3.install(w, .{ .layers = layers, .camera_layers = L.mask(&.{.world}), .workers = if (opt.workers) |n| n else null });
        c3.install(w);
        p3.installCameraCollision(w);
        render3d.install(w);
        render3d.collider.install(w, Layer);
        e.anim.install(w, .{ .registry = opt.registry, .source = s.anim_layered.source() });
        w.insertResource(Controls{});
        w.insertResource(Stats{});
        w.insertResource(Tufts{});
        w.insertResource(Tuning{ .wolf_nav = opt.wolf_nav });
        e.nav3d.install(w);
        e.nav3d.bakeFrom(w, Layer);
        w.addSystem(.update, heroSystem);
        w.addSystem(.update, wolfSystem);
        w.addSystem(.update, crystalSystem);
        w.addSystemWith(.update, .{ .name = "hero3d.tufts", .edit = true }, tuftSystem);

        var diag: scene.Diag = .{};
        s.loaded = scene.loadBytes(w, &s.prefabs, "hero3d.scene", opt.scene_text orelse scene_text, .{ .diag = &diag }) catch {
            e.log.err("hero3d: cannot load the scene:\n{s}\n", .{diag.message()});
            return error.BadScene;
        };
        s.hero = byName(w, "hero") orelse if (opt.editor) ecs.Entity.null_entity else return error.NoHero;
        s.orbit_cam = byName(w, "orbit camera") orelse if (opt.editor) ecs.Entity.null_entity else return error.NoCamera;
        s.fp_cam = byName(w, "first person camera") orelse if (opt.editor) ecs.Entity.null_entity else return error.NoCamera;
        var n: u32 = 0;
        var cit = w.query(.{Crystal}).chunks();
        while (cit.next()) |ch| n += @intCast(ch.entities().len);
        w.resource(Stats).?.crystals_total = n;
        return s;
    }

    pub fn destroy(s: *Sim, gpa: std.mem.Allocator) void {
        s.loaded.deinit();
        s.prefabs.deinit();
        s.world.deinit();
        gpa.destroy(s);
    }

    /// The hero and both cameras exist, so the game can run.
    pub fn playable(s: *Sim) bool {
        return !s.hero.isNull() and !s.orbit_cam.isNull() and !s.fp_cam.isNull();
    }

    pub fn heroState(s: *Sim) *Hero {
        return s.world.get(Hero, s.hero).?;
    }

    pub fn heroPos(s: *Sim) Vec3 {
        return s.world.get(tr.Transform3D, s.hero).?.pos;
    }

    pub fn stats(s: *Sim) *Stats {
        return s.world.resource(Stats).?;
    }

    pub fn controls(s: *Sim) *Controls {
        return s.world.resource(Controls).?;
    }

    pub fn setFirstPerson(s: *Sim, o: struct { on: bool }) void {
        s.world.get(c3.Camera3D, s.fp_cam).?.enabled = o.on;
        if (s.world.get(render3d.Mesh3D, s.hero)) |mr| mr.visible = !o.on;
    }

    pub fn firstPerson(s: *Sim) bool {
        return s.world.get(c3.Camera3D, s.fp_cam).?.enabled;
    }

    /// The camera's yaw: the frame the player's movement follows.
    pub fn camYaw(s: *Sim) f32 {
        if (s.firstPerson()) return s.world.get(c3.FirstPerson, s.fp_cam).?.yaw;
        return s.world.get(c3.ThirdPersonOrbit, s.orbit_cam).?.yaw;
    }

    pub fn tick(s: *Sim, dt: f32) void {
        s.world.update(dt);
    }
};

fn tuftSystem(w: *ecs.World) void {
    var from = std.hash.Wyhash.init(1);
    var meadows = w.query(.{ Meadow, tr.Transform3D }).chunks();
    while (meadows.next()) |ch| {
        for (ch.slice(Meadow), ch.slice(tr.Transform3D)) |md, x| {
            from.update(std.mem.asBytes(&[_]u32{ md.tufts, md.seed, @bitCast(md.half), @bitCast(md.height) }));
            from.update(std.mem.asBytes(&[_]f32{ x.pos.x, x.pos.y, x.pos.z, x.rot.x, x.rot.y, x.rot.z, x.rot.w, x.scale.x, x.scale.y, x.scale.z }));
        }
    }
    const meadows_hash = from.final();
    const held = w.resource(Tufts).?;
    if (held.meadows_hash == meadows_hash) return;
    held.meadows_hash = meadows_hash;
    var cmd = w.commands();
    var old = w.query(.{GeneratedTuft}).chunks();
    while (old.next()) |ch| {
        for (ch.entities()) |ent| cmd.destroy(ent);
    }
    meadows = w.query(.{ Meadow, tr.Transform3D }).chunks();
    while (meadows.next()) |ch| {
        for (ch.slice(Meadow), ch.slice(tr.Transform3D)) |md, x| {
            for (0..md.tufts) |i| {
                const roll = std.hash.Wyhash.hash(md.seed, std.mem.asBytes(&@as(u64, i)));
                const across = @as(f32, @floatFromInt(roll & 0xffff)) / 65535.0 * 2 - 1;
                const along = @as(f32, @floatFromInt((roll >> 16) & 0xffff)) / 65535.0 * 2 - 1;
                const tall = md.height * (0.6 + 0.4 * @as(f32, @floatFromInt((roll >> 32) & 0xff)) / 255.0);
                const local = Vec3.v(across * md.half * x.scale.x, 0, along * md.half * x.scale.z);
                _ = cmd.spawn(.{
                    GeneratedTuft{},
                    scene.Name{ .str = "tuft" },
                    tr.Transform3D{ .pos = x.pos.add(x.rot.rotate(local)), .rot = x.rot, .scale = Vec3.v(0.03, tall, 0.03) },
                    render3d.Mesh3D{ .mesh = "builtin:cube", .tint = m.Color.rgb(0.25, 0.55, 0.2), .cast_shadows = false },
                });
            }
        }
    }
}

pub fn byName(w: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = w.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

/// World direction for stick input `(x, y)` (x right, y forward) seen from a camera with `yaw`.
pub fn moveFrom(yaw: f32, x: f32, fwd: f32) Vec3 {
    const f = Vec3.v(-m.det.sin(yaw), 0, -m.det.cos(yaw));
    const r = Vec3.v(m.det.cos(yaw), 0, -m.det.sin(yaw));
    var d = f.scale(fwd).add(r.scale(x));
    const l = d.length();
    if (l > 1) d = d.scale(1 / l);
    return d;
}

/// The canonical text of a scene or prefab file of this example: what the editor would save for it.
pub fn canonical(gpa: std.mem.Allocator, rel: []const u8, bytes: [:0]const u8) ![]u8 {
    var reg = scene.Registry.init(scene.gameComponents(scene_types));
    var disk: scene.DiskSource = .{ .root = e.fileio.project_dir };
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = disk.source() });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    if (scene.fileKind(gpa, bytes) == .prefab) {
        scene.savePrefab(&prefabs, rel, &out.writer, .{ .diag = &diag }) catch |err| {
            e.log.err("{s}\n", .{diag.message()});
            return err;
        };
    } else {
        var world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
        defer world.deinit();
        var loaded = scene.loadBytes(&world, &prefabs, rel, bytes, .{ .diag = &diag }) catch |err| {
            e.log.err("{s}\n", .{diag.message()});
            return err;
        };
        defer loaded.deinit();
        try scene.save(&world, &prefabs, &out.writer, .{ .diag = &diag });
    }
    return out.toOwnedSlice();
}

/// `--scene-fmt=<file>`: rewrites a scene or prefab of this example (paths under `examples/hero3d/`) in
/// canonical form. With `check_only` (`--scene-check=<file>`) it writes nothing and fails with `error.NotCanonical`
/// when it would.
pub fn format(gpa: std.mem.Allocator, path: []const u8, check_only: bool) !void {
    const rel = if (std.mem.find(u8, path, "examples/hero3d/")) |at| path[at + "examples/hero3d/".len ..] else path;
    var z_path_buf: [512]u8 = undefined;
    const zp = try std.mem.printSentinel(&z_path_buf, "{s}", .{path}, 0);
    const text0 = e.fileio.readFile(zp) orelse return error.FileNotFound;
    defer e.fileio.alloc.free(text0);
    const bytes = try scene.dupeZ(gpa, text0);
    defer gpa.free(bytes);
    const out = try canonical(gpa, rel, bytes);
    defer gpa.free(out);
    if (check_only) {
        if (!std.mem.eql(u8, out, text0)) return error.NotCanonical;
        return;
    }
    if (!e.fileio.writeFile(zp, out)) return error.WriteFailed;
}

pub fn check(gpa: std.mem.Allocator) u32 {
    var bad: u32 = 0;
    {
        const out = canonical(gpa, "hero3d.scene", scene_text) catch |err| {
            e.log.err("hero3d: hero3d.scene does not load: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer gpa.free(out);
        if (!std.mem.eql(u8, out, scene_text)) {
            e.log.err("hero3d: hero3d.scene is not canonical (run --scene-fmt)\n", .{});
            bad += 1;
        }
    }
    for (embedded_files) |f| {
        const out = canonical(gpa, f.path, f.bytes) catch |err| {
            e.log.err("hero3d: {s} does not load: {s}\n", .{ f.path, @errorName(err) });
            bad += 1;
            continue;
        };
        defer gpa.free(out);
        if (!std.mem.eql(u8, out, f.bytes)) {
            e.log.err("hero3d: {s} is not canonical (run --scene-fmt)\n", .{f.path});
            bad += 1;
        }
    }
    return bad;
}
