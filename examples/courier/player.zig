//! Courier Seven. Snappy hold-to-rise jump; instant run and turn; directional strikes with a
//! down-strike pogo; scarf hook swing. Port of player.gd. Inputs come through in_* fields so
//! the autopilot drives the same code a player does.
const std = @import("std");
const e = @import("enginex");
const m = e.math;
const gfx = e.gfx;
const controls = @import("controls.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const ecs = e.ecs;
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const Scarf = @import("scarf.zig").Scarf;
const assets = @import("assets.zig");
const comps = @import("components.zig");
const Kin = comps.Kin;
const Transform2D = comps.Transform2D;
const Body2D = comps.Body2D;
const CharacterState2D = comps.CharacterState2D;

pub const T: f32 = 48.0;
pub const RUN_SPEED: f32 = 7.6 * T;
pub const JUMP_SPEED: f32 = 14.5 * T;
pub const JUMP_HOLD_MAX: f32 = 0.21;
pub const JUMP_HOLD_MIN: f32 = 0.07;
pub const GRAVITY: f32 = 92.0 * T;
pub const MAX_FALL: f32 = 23.0 * T;
pub const COYOTE_TICKS: i64 = 5;
pub const BUFFER_TICKS: i64 = 6;
pub const NEVER: i64 = -1000000;

pub const ATTACK_TIME: f32 = 0.12;
pub const ATTACK_COOLDOWN: f32 = 0.25;
pub const RECOIL_SPEED: f32 = 260.0;
pub const POGO_SPEED: f32 = -12.5 * T;
pub const GRAPPLE_RANGE: f32 = 8.5 * T;
pub const ROPE_MIN: f32 = 2.4 * T;
pub const REEL_SPEED: f32 = 9.0 * T;
pub const CHEST = v2(0, -44);

pub const HEAL_TIME: f32 = 0.85;
pub const EMBER_PER_HIT: f32 = 0.17;
pub const HEAL_COST: f32 = 0.33;

pub const Anim = enum { idle, run, rise, apex, fall, land, slash, slash_up, slash_down, hurt, hang };
const AnimInfo = struct { fps: f32, loop: bool };
const ANIMS = std.EnumArray(Anim, AnimInfo).init(.{
    .idle = .{ .fps = 7, .loop = true },
    .run = .{ .fps = 17, .loop = true },
    .rise = .{ .fps = 12, .loop = false },
    .apex = .{ .fps = 10, .loop = false },
    .fall = .{ .fps = 10, .loop = true },
    .land = .{ .fps = 18, .loop = false },
    .slash = .{ .fps = 26, .loop = false },
    .slash_up = .{ .fps = 26, .loop = false },
    .slash_down = .{ .fps = 26, .loop = false },
    .hurt = .{ .fps = 12, .loop = false },
    .hang = .{ .fps = 6, .loop = true },
});

const Frame = struct { tex: *gfx.Texture, anchor: Vec2 };
var frames: std.EnumArray(Anim, std.ArrayList(Frame)) = .initFill(.empty);
var frames_loaded = false;

/// What a strike has already hit this swing (Godot's swing_hits dictionary).
pub const HitSet = struct {
    enemies: [32]u32 = undefined,
    n: usize = 0,
    breakables: u32 = 0,
    hazard: bool = false,

    pub fn has(h: *const HitSet, id: u32) bool {
        for (h.enemies[0..h.n]) |x| if (x == id) return true;
        return false;
    }
    pub fn add(h: *HitSet, id: u32) void {
        if (h.n < h.enemies.len) {
            h.enemies[h.n] = id;
            h.n += 1;
        }
    }
};

/// The hero's state. The body (position, velocity, floor flags) lives in `Transform2D`, `Body2D` and
/// `CharacterState2D` on the same entity; the physics layer moves it. Inputs come through the `in_*`
/// fields so the autopilot drives the same code a player does.
pub const Hero = struct {
    ember: f32 = 0,
    heal_t: f32 = 0,
    attack_buffer: f32 = 0,
    swing_flip: bool = false,
    in_heal: bool = false,

    max_hp: i32 = 5,
    hp: i32 = 5,
    facing: f32 = 1,
    tick: i64 = 0,
    last_ground_tick: i64 = NEVER,
    last_press_tick: i64 = NEVER,
    jump_hold: f32 = 0,
    jump_time: f32 = 0,
    cuttable: bool = false,
    frozen: bool = false,
    has_grapple: bool = false,
    attack_timer: f32 = 0,
    attack_cd: f32 = 0,
    attack_dir: Vec2 = Vec2.right,
    recoil_t: f32 = 0,
    hurt_timer: f32 = 0,
    invuln: f32 = 0,
    anchor: ?Vec2 = null,
    anchor_e: ecs.Entity = ecs.Entity.null_entity,
    rope_len: f32 = 0,
    swing_hits: HitSet = .{},
    dead: bool = false,
    released_ring: ecs.Entity = ecs.Entity.null_entity,
    released_t: f32 = 0,
    last_safe: Vec2 = .{},
    land_t: f32 = 0,
    was_on_floor: bool = true,
    fall_peak: f32 = 0,

    slash_t: f32 = SLASH_LIFE,
    slash_dir: Vec2 = Vec2.right,
    slash_face: f32 = 1,
    slash_flip: bool = false,
    shadow_h: ?f32 = null,

    anim: Anim = .idle,
    anim_t: f32 = 0,
    last_idx: i32 = -1,
    /// Sprite frame chosen this tick (offsets snap with the texture, not interpolated).
    frame_tex: ?*gfx.Texture = null,
    frame_off: Vec2 = .{},
    alpha: f32 = 1,

    in_axis: f32 = 0,
    in_up: bool = false,
    in_down: bool = false,
    in_jump_pressed: bool = false,
    in_jump_held: bool = false,
    in_jump_released: bool = false,
    in_attack: bool = false,
    in_grapple: bool = false,

    /// The slide of this tick has not run yet (pre part done, post part pending).
    moving: bool = false,
    /// The pre part took the rope branch (the post part finishes it).
    swinging: bool = false,
    /// A dead hero does not move: its velocity waits here while the physics layer sees zero.
    held_vel: ?Vec2 = null,

    /// Body of the hero entity: a character capsule 70 tall and 30 wide, origin at the feet.
    pub const body = Body2D{ .kind = .character };
    pub const state = CharacterState2D{ .floor_snap = 10, .on_floor = true };
    pub const shape = e.physics.Shape{ .capsule = .{ .a = v2(0, -55), .b = v2(0, -15), .radius = 15 } };

    pub fn create(at: Vec2) Hero {
        loadFrames();
        var p = Hero{ .last_safe = at };
        p.showFrame(null);
        return p;
    }

    fn loadFrames() void {
        if (frames_loaded) return;
        frames_loaded = true;
        const anchors = assets.loadJsonMap("art/hero/anim/anchors.json");
        for (std.enums.values(Anim)) |a| {
            var list: std.ArrayList(Frame) = .empty;
            var i: usize = 0;
            while (true) : (i += 1) {
                var buf: [128]u8 = undefined;
                const rel = std.fmt.bufPrint(&buf, "art/hero/anim/{s}_{d}.png", .{ @tagName(a), i }) catch unreachable;
                if (!e.fileio.assetExists(rel)) break;
                const tex = gfx.texture(rel);
                var kb: [64]u8 = undefined;
                const key = std.fmt.bufPrint(&kb, "{s}_{d}", .{ @tagName(a), i }) catch unreachable;
                const an = assets.anchor(anchors, key) orelse v2(tex.w * 0.5, tex.h);
                list.append(e.fileio.alloc, .{ .tex = tex, .anchor = an }) catch @panic("oom");
            }
            frames.set(a, list);
        }
    }

    pub fn readInput(p: *Hero, g: *Game) void {
        if (g.autopilot_on) return;
        p.in_axis = controls.map.axis(.move_left, .move_right);
        p.in_up = controls.map.pressed(.move_up);
        p.in_down = controls.map.pressed(.move_down);
        p.in_jump_pressed = controls.map.justPressed(.jump);
        p.in_jump_held = controls.map.pressed(.jump);
        p.in_jump_released = controls.map.justReleased(.jump);
        p.in_attack = controls.map.justPressed(.attack);
        p.in_grapple = controls.map.justPressed(.grapple);
        p.in_heal = controls.map.pressed(.heal);
    }

    /// First half of the hero's tick, in `.update`: input to velocity. The
    //physics layer then runs
    /// move_and_slide on the body, and `post` continues with what the move
    //found.
    pub fn pre(p: *Hero, k: Kin, g: *Game, delta: f32) void {
        p.readInput(g);
        p.tick += 1;
        if (p.dead) return;
        p.moving = true;
        if (p.frozen) {
            p.in_axis = 0;
            p.in_jump_pressed = false;
            p.in_attack = false;
            p.in_grapple = false;
            p.in_jump_held = false;
            p.in_up = false;
            p.in_down = false;
            p.anchor = null;
        }

        p.attack_cd = @max(p.attack_cd - delta, 0);
        p.invuln = @max(p.invuln - delta, 0);
        p.hurt_timer = @max(p.hurt_timer - delta, 0);
        p.recoil_t = @max(p.recoil_t - delta, 0);
        p.released_t = @max(p.released_t - delta, 0);
        p.land_t = @max(p.land_t - delta, 0);

        p.swinging = p.anchor != null;
        if (p.swinging) p.swingPre(k, delta) else p.runPre(k, g, delta);
    }

    /// Second half of the hero's tick, in `.post_update` after the physics
    //systems.
    pub fn post(p: *Hero, k: Kin, g: *Game, delta: f32) void {
        if (p.held_vel) |v| {
            k.b.velocity = v;
            p.held_vel = null;
        }
        if (!p.moving) return;
        p.moving = false;
        if (p.swinging) p.swingPost(k, g) else if (k.cs.on_ceiling and
            k.b.velocity.y < 0)
        {
            k.b.velocity.y = 0;
            p.jump_hold = 0;
        }

        if (p.in_attack) p.attack_buffer = 0.22;
        p.attack_buffer = @max(p.attack_buffer - delta, 0);
        if (p.attack_buffer > 0 and p.attack_cd <= 0 and p.hurt_timer <= 0 and
            p.heal_t <= 0)
        {
            p.attack_buffer = 0;
            p.startAttack(k, g);
        }
        p.updateHeal(k, g, delta);
        if (p.attack_timer > 0) {
            p.attack_timer -= delta;
            if (g.playerAttack(p, k)) p.onStrikeLanded(k);
        }

        if (p.in_grapple and p.has_grapple and p.anchor == null) {
            p.tryGrapple(k, g);
        } else if (p.in_grapple and p.anchor != null) {
            p.release();
        }

        if (!k.onFloor()) p.fall_peak = @max(p.fall_peak, k.vel().y);
        if (k.onFloor() and !p.was_on_floor) {
            if (p.fall_peak > 500.0) {
                p.land_t = 0.11;
                g.dust(k.pos(), 7);
                g.sfx("land", 0);
            }
            p.fall_peak = 0;
        }
        if (k.onFloor() and g.isSolidPoint(k.pos().add(v2(-20, 4))) and
            g.isSolidPoint(k.pos().add(v2(20, 4))))
        {
            p.last_safe = k.pos();
        }
        p.was_on_floor = k.onFloor();

        p.animate(k, g, delta);
        if (p.slash_t < SLASH_LIFE) p.slash_t += delta;
        p.shadow_h = g.heightAbove(k.pos());
        p.in_jump_pressed = false;
        p.in_jump_released = false;
        p.in_attack = false;
        p.in_grapple = false;
    }

    fn runPre(p: *Hero, k: Kin, g: *Game, delta: f32) void {
        const can_turn = p.hurt_timer <= 0 and p.attack_timer <= 0;
        if (p.heal_t > 0) p.in_axis = 0;
        if (can_turn and p.in_axis != 0) p.facing = if (p.in_axis > 0) 1 else -1;
        const on_floor = k.onFloor();
        if (on_floor and k.vel().y >= 0) p.last_ground_tick = p.tick;
        if (p.in_jump_pressed) p.last_press_tick = p.tick;

        if (p.tick - p.last_press_tick <= BUFFER_TICKS and p.tick -
            p.last_ground_tick <= COYOTE_TICKS) p.launch(k, g);
        const v = &k.b.velocity;
        if (p.jump_hold > 0) {
            p.jump_time += delta;
            if (k.cs.on_ceiling) {
                p.jump_hold = 0;
                v.y = 0;
            } else if (!p.in_jump_held and p.jump_time >= JUMP_HOLD_MIN) {
                // Letting go stops the rise on the spot.
                p.jump_hold = 0;
                v.y = 0;
            } else if (p.jump_time >= JUMP_HOLD_MAX) {
                p.jump_hold = 0;
            } else {
                v.y = -JUMP_SPEED;
            }
        }
        if (p.jump_hold <= 0) {
            if (p.cuttable and v.y < 0 and !p.in_jump_held) v.y = 0;
            v.y = @min(v.y + GRAVITY * delta, MAX_FALL);
        }
        if (v.y >= 0) p.cuttable = false;

        if (!(p.recoil_t > 0 or p.hurt_timer > 0)) v.x = p.in_axis * RUN_SPEED;
    }

    fn launch(p: *Hero, k: Kin, g: *Game) void {
        k.b.velocity.y = -JUMP_SPEED;
        p.jump_hold = 1;
        p.jump_time = 0;
        p.cuttable = true;
        p.last_press_tick = NEVER;
        p.last_ground_tick = NEVER;
        g.sfx("jump", 0);
        g.dust(k.pos(), 4);
    }

    fn startAttack(p: *Hero, k: Kin, g: *Game) void {
        p.attack_timer = ATTACK_TIME;
        p.attack_cd = ATTACK_COOLDOWN;
        p.swing_hits = .{};
        if (p.in_up) {
            p.attack_dir = Vec2.up;
        } else if (p.in_down and !k.onFloor()) {
            p.attack_dir = Vec2.down;
        } else {
            p.attack_dir = v2(p.facing, 0);
        }
        p.swing_flip = !p.swing_flip;
        p.slash_dir = p.attack_dir;
        p.slash_face = p.facing;
        p.slash_flip = p.swing_flip;
        p.slash_t = 0;
        p.anim_t = 0;
        g.sfx("slash", 0);
    }

    fn updateHeal(p: *Hero, k: Kin, g: *Game, delta: f32) void {
        const can = p.in_heal and k.onFloor() and p.ember >= HEAL_COST and p.hp < p.max_hp and
            p.hurt_timer <= 0 and p.attack_timer <= 0 and p.anchor == null and
            !p.frozen;
        if (can) {
            p.heal_t += delta;
            k.b.velocity.x = 0;
            g.healCharge(k.pos(), p.heal_t / HEAL_TIME);
            if (p.heal_t >= HEAL_TIME) {
                p.heal_t = 0;
                p.ember -= HEAL_COST;
                p.hp = @min(p.hp + 1, p.max_hp);
                g.healDone(k.pos());
            }
        } else if (p.heal_t > 0) {
            p.heal_t = 0;
            g.healCharge(k.pos(), 0);
        }
    }

    pub fn gainEmber(p: *Hero, g: *Game, k: f32) void {
        const before = p.ember;
        p.ember = @min(p.ember + EMBER_PER_HIT * k, 1.0);
        if (before < HEAL_COST and p.ember >= HEAL_COST) g.sfx("ember", 0);
    }

    fn onStrikeLanded(p: *Hero, k: Kin) void {
        if (p.attack_dir.eql(Vec2.down)) {
            // Pogo: bounce off whatever the blade struck; holding jump carries
            // the rise further.
            k.b.velocity.y = -JUMP_SPEED;
            p.jump_hold = 1;
            p.jump_time = JUMP_HOLD_MIN;
            p.cuttable = true;
        } else if (p.attack_dir.x != 0) {
            k.b.velocity.x = -p.attack_dir.x * RECOIL_SPEED;
            p.recoil_t = 0.09;
        }
    }

    fn tryGrapple(p: *Hero, k: Kin, g: *Game) void {
        var best: ?ecs.Entity = null;
        var best_pos: Vec2 = .{};
        var best_d: f32 = GRAPPLE_RANGE;
        const origin = k.pos().add(CHEST);
        var best_score: f32 = std.math.inf(f32);
        var it = g.world.query(.{ comps.GlobalTransform2D, comps.Ring }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(comps.GlobalTransform2D)) |re, rt| {
                const ring = rt.pos;
                if (p.released_t > 0 and p.released_ring.eql(re)) continue;
                const off = ring.sub(origin);
                const d = off.length();
                if (d > GRAPPLE_RANGE or off.y > T * 1.5) continue;
                const score = d - 0.6 * p.facing * off.x - 0.3 * @max(-off.y, 0);
                if (score < best_score) {
                    best = re;
                    best_pos = ring;
                    best_score = score;
                    best_d = d;
                }
            }
        }
        if (best) |be| {
            p.anchor = best_pos;
            p.anchor_e = be;
            p.rope_len = @max(best_d, ROPE_MIN);
            k.b.velocity.y = @min(k.b.velocity.y, 200.0);
            p.jump_hold = 0;
            g.sfx("grapple", 0);
        }
    }

    fn swingPre(p: *Hero, k: Kin, delta: f32) void {
        const a = p.anchor.?;
        const o = k.pos().add(CHEST);
        if (p.in_axis != 0) p.facing = if (p.in_axis > 0) 1 else -1;
        const v = &k.b.velocity;
        v.y += GRAVITY * 0.62 * delta;
        v.x += p.in_axis * 1500.0 * delta;
        p.rope_len = @max(ROPE_MIN, p.rope_len - REEL_SPEED * delta);
        var next = o.add(v.scale(delta));
        const off = next.sub(a);
        if (off.length() > p.rope_len) {
            next = a.add(off.normalized().scale(p.rope_len));
            v.* = next.sub(o).scale(1.0 / delta);
        }
        v.* = v.limitLength(1300.0);
    }

    fn swingPost(p: *Hero, k: Kin, g: *Game) void {
        if (p.in_jump_pressed) {
            p.release();
            const v = &k.b.velocity;
            v.y = @min(v.y * 0.5, 0) - JUMP_SPEED;
            v.x *= 1.15;
            p.jump_hold = 1;
            p.jump_time = 0;
            p.cuttable = true;
            p.last_ground_tick = NEVER;
            p.last_press_tick = NEVER;
            g.sfx("jump", 0);
        }
    }

    pub fn release(p: *Hero) void {
        p.released_ring = p.anchor_e;
        p.released_t = 0.35;
        p.anchor = null;
    }

    fn pickAnim(p: *const Hero, k: Kin) Anim {
        if (p.hurt_timer > 0) return .hurt;
        if (p.attack_timer > 0 or p.attack_cd > ATTACK_COOLDOWN - 0.15) {
            if (p.attack_dir.eql(Vec2.up)) return .slash_up;
            if (p.attack_dir.eql(Vec2.down)) return .slash_down;
            return .slash;
        }
        if (p.anchor != null) return .hang;
        if (!k.onFloor()) {
            if (k.vel().y < -200.0) return .rise;
            if (k.vel().y < 250.0) return .apex;
            return .fall;
        }
        if (p.land_t > 0 and @abs(k.vel().x) < 30.0) return .land;
        if (@abs(k.vel().x) > 30.0) return .run;
        return .idle;
    }

    fn animate(p: *Hero, k: Kin, g: *Game, delta: f32) void {
        const want = p.pickAnim(k);
        if (want != p.anim) {
            p.anim = want;
            p.anim_t = 0;
        } else {
            p.anim_t += delta;
        }
        p.showFrame(g);
        const flicker = p.invuln > 0 and @mod(@as(i32, @intFromFloat(p.invuln *
            20.0)), 2) == 0;
        p.alpha = if (flicker) 0.35 else 1.0;
    }

    fn showFrame(p: *Hero, g: ?*Game) void {
        const list = frames.get(p.anim).items;
        if (list.len == 0) return;
        const info = ANIMS.get(p.anim);
        var idx: i32 = @intFromFloat(p.anim_t * info.fps);
        const n: i32 = @intCast(list.len);
        idx = if (info.loop) @mod(idx, n) else @min(idx, n - 1);
        if (p.anim == .run and idx != p.last_idx and (idx == 1 or idx == 5)) {
            if (g) |gg| {
                gg.sfx("step", -2.0);
                if (idx == 1) gg.sfx("cloth", -8.0);
            }
        }
        p.last_idx = idx;
        const fr = list[@intCast(idx)];
        p.frame_tex = fr.tex;
        const k: f32 = 0.8;
        var an = fr.anchor;
        if (p.facing < 0) an.x = fr.tex.w - an.x;
        p.frame_off = an.scale(-k).add(v2(0, 3));
    }

    pub fn hurt(p: *Hero, k: Kin, g: *Game, amount: i32, from_x: f32) void {
        if (p.invuln > 0 or p.dead) return;
        p.hp -= amount;
        p.heal_t = 0;
        p.invuln = 1.3;
        p.hurt_timer = 0.22;
        p.anchor = null;
        p.jump_hold = 0;
        const dir: f32 = if (k.pos().x > from_x) 1 else -1;
        k.b.velocity = v2(dir * 380.0, -520.0);
        g.sfx("hurt", 0);
        g.shake(0.5);
        g.hitstop(0.12);
        g.flashScreen();
        if (p.hp <= 0) {
            p.dead = true;
            g.onPlayerDied();
        }
    }

    pub fn healFull(p: *Hero) void {
        p.hp = p.max_hp;
    }

    /// State reset of a respawn; `Game.respawnHero` moves the body.
    pub fn respawned(p: *Hero) void {
        p.dead = false;
        p.anchor = null;
        p.jump_hold = 0;
        p.invuln = 1.0;
        p.healFull();
    }

    pub fn attackRect(p: *const Hero, at: Vec2) Rect {
        if (p.attack_dir.eql(Vec2.up)) return .{ .pos = at.add(v2(-46, -150)), .size = v2(92, 96) };
        if (p.attack_dir.eql(Vec2.down)) return .{ .pos = at.add(v2(-42, -10)), .size = v2(84, 96) };
        const c = at.add(v2(p.facing * 48.0, -40.0));
        return .{ .pos = c.sub(v2(56, 42)), .size = v2(112, 84) };
    }

    pub fn hurtRect(at: Vec2) Rect {
        return .{ .pos = at.add(v2(-16, -72)), .size = v2(32, 72) };
    }

    pub fn draw(p: *const Hero, scarf: *const Scarf, cv: *gfx.Canvas, at: Vec2, lift: Color) void {
        const z = cv.z;
        const lit = cv.lit;
        defer {
            cv.z = z;
            cv.lit = lit;
        }
        // Contact shadow (z -1, behind the body).
        cv.z = z - 1;
        drawShadow(cv, at, 46.0, p.shadow_h);
        // Scarf and sprite keep their true colour: scene lights do not touch them.
        cv.lit = false;
        scarf.draw(cv, at, lift);
        cv.z = z;
        if (p.frame_tex) |tex| {
            const k: f32 = 0.8;
            const r = Rect{ .pos = at.add(p.frame_off), .size = tex.size().scale(k) };
            cv.texRect(tex, r, false, lift.withAlpha(p.alpha), p.facing < 0);
        }
        cv.lit = lit;
        cv.z = z + 2;
        drawSlash(p, cv, at);
    }
};

pub fn drawShadow(cv: *gfx.Canvas, at: Vec2, width: f32, height_above: ?f32) void {
    const h = height_above orelse return;
    const k = m.clamp01(1.0 - h / 300.0);
    const base = at.add(v2(0, h + 2.0));
    const saved = cv.xf;
    cv.xf = saved.mul(gfx.Xform.make(base, 0, v2(1, 0.22)));
    for (0..3) |i| {
        const f = 1.0 - @as(f32, @floatFromInt(i)) * 0.28;
        cv.circle(.{}, width * 0.5 * f * (0.6 + 0.4 * k), Color.rgba(0.02, 0.02, 0.04, 0.16 * k));
    }
    cv.xf = saved;
}

// ----------------------------------------------------------------------------- slash fx

pub const SLASH_LIFE: f32 = 0.14;

/// A pale crescent smear that sweeps through the strike, then fades (slash_fx.gd).
fn drawSlash(p: *const Hero, cv: *gfx.Canvas, at: Vec2) void {
    if (p.slash_t >= SLASH_LIFE) return;
    const k = p.slash_t / SLASH_LIFE;
    const dir = p.slash_dir;
    const face = p.slash_face;
    const base_ang = dir.angle();
    var reach: f32 = 82.0;
    var center = v2(-14.0 * face, -44);
    if (dir.y != 0) {
        reach = 64.0;
        center = v2(0, -42).add(dir.scale(18.0));
    }
    const spread: f32 = 2.3;
    const sweep = m.clamp01(k * 2.2);
    const sgn: f32 = if (dir.y == 0) face else 1.0;
    var a0: f32 = if (dir.y == 0) base_ang - spread * 0.5 * face else base_ang - spread * 0.5;
    var a1: f32 = a0 + spread * sweep * sgn;
    if (p.slash_flip) {
        const mid = (a0 + a0 + spread * sgn) * 0.5;
        a0 = mid * 2.0 - a0;
        a1 = mid * 2.0 - a1;
    }
    const fade = 1.0 - m.clamp01((k - 0.45) / 0.55);
    const n = 18;
    var outer: [n + 1]Vec2 = undefined;
    var inner: [n + 1]Vec2 = undefined;
    for (0..n + 1) |i| {
        const u = @as(f32, @floatFromInt(i)) / n;
        const ang = m.lerp(a0, a1, u);
        const thick = std.math.pow(f32, @sin(u * m.PI), 0.8) * 40.0 * (1.0 - k * 0.45);
        outer[i] = at.add(center).add(Vec2.fromAngle(ang).scale(reach + 6.0));
        inner[i] = at.add(center).add(Vec2.fromAngle(ang).scale(reach + 6.0 - thick));
    }
    if (@abs(a1 - a0) < 0.01) return;
    const fill = Color.rgba(1.0, 0.97, 0.92, 0.7 * fade);
    for (0..n) |i| {
        cv.quad(null, false, .{ outer[i], outer[i + 1], inner[i + 1], inner[i] }, .{ .{}, .{}, .{}, .{} }, .{ fill, fill, fill, fill });
    }
    cv.polyline(&outer, Color.rgba(1.6, 1.5, 1.35, 0.95 * fade), 3.0);
}

// ----------------------------------------------------------------------------- ECS glue

/// The hero entity's components, for code outside the hero systems (the story, enemies, probes).
pub const HeroRef = struct {
    h: *Hero,
    k: Kin,

    pub inline fn pos(r: HeroRef) Vec2 {
        return r.k.g.pos;
    }
    pub inline fn vel(r: HeroRef) Vec2 {
        return r.k.b.velocity;
    }
    pub inline fn onFloor(r: HeroRef) bool {
        return r.k.cs.on_floor;
    }
    pub inline fn hurtRect(r: HeroRef) Rect {
        return Hero.hurtRect(r.k.g.pos);
    }
    pub fn hurt(r: HeroRef, g: *Game, amount: i32, from_x: f32) void {
        r.h.hurt(r.k, g, amount, from_x);
    }
};

const GameRes = ecs.ResMut(game_mod.GameRef);

/// `.update`: input and gravity to velocity.
pub fn heroPre(q: ecs.Query(.{ *Hero, *Transform2D, *comps.GlobalTransform2D, *Body2D, *CharacterState2D }), gr: GameRes) void {
    const g = gr.get().g;
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Hero), ch.slice(Transform2D), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |*h, *t, *gt, *b, *cs| {
            h.pre(.{ .t = t, .g = gt, .b = b, .cs = cs }, g, dt);
        }
    }
}

/// `.update`, last: the physics layer would still move a dead hero with its knockback velocity, so
/// the velocity waits in `held_vel` and the body sees zero until `heroPost` hands it back.
pub fn holdDead(q: ecs.Query(.{ *Hero, *Body2D })) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Hero), ch.slice(Body2D)) |*h, *b| {
            if (h.dead) {
                h.held_vel = b.velocity;
                b.velocity = .{};
            }
        }
    }
}

/// `.post_update`, after the physics systems: what the move found (landing, last safe ground,
/// strikes, animation frame, shadow).
pub fn heroPost(q: ecs.Query(.{ *Hero, *Transform2D, *comps.GlobalTransform2D, *Body2D, *CharacterState2D }), gr: GameRes) void {
    const g = gr.get().g;
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Hero), ch.slice(Transform2D), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |*h, *t, *gt, *b, *cs| {
            h.post(.{ .t = t, .g = gt, .b = b, .cs = cs }, g, dt);
        }
    }
}

/// `.post_update`, after `heroPost`: the cloth follows where the hero ended up.
pub fn scarfStep(q: ecs.Query(.{ *Scarf, Hero, comps.GlobalTransform2D, Body2D })) void {
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Scarf), ch.slice(Hero), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D)) |*sc, h, t, b| {
            if (h.dead) continue;
            sc.step(dt, t.pos.add(v2(-h.facing * 7, -47)), b.velocity, h.facing, t.pos);
        }
    }
}
