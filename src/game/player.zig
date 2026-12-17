//! Courier Seven. Snappy hold-to-rise jump; instant run and turn; directional strikes with a
//! down-strike pogo; scarf hook swing. Port of player.gd. Inputs come through in_* fields so
//! the autopilot drives the same code a player does.
const std = @import("std");
const e = @import("engine");
const m = e.math;
const gfx = e.gfx;
const controls = @import("controls.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const Game = @import("game.zig").Game;
const Scarf = @import("scarf.zig").Scarf;
const assets = @import("assets.zig");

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

pub const Player = struct {
    mv: e.physics2d.Mover,
    prev_pos: Vec2 = .{},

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
    anchor_idx: usize = 0,
    rope_len: f32 = 0,
    swing_hits: HitSet = .{},
    dead: bool = false,
    released_ring: ?usize = null,
    released_t: f32 = 0,
    last_safe: Vec2 = .{},
    land_t: f32 = 0,
    was_on_floor: bool = true,
    fall_peak: f32 = 0,

    scarf: Scarf = .{},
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

    pub fn create(at: Vec2) Player {
        loadFrames();
        var p = Player{ .mv = e.physics2d.Mover.capsule(15, -70, 0) };
        p.mv.floor_snap = 10;
        p.mv.pos = at;
        p.mv.on_floor = true;
        p.prev_pos = at;
        p.last_safe = at;
        p.scarf.reset(at.add(v2(-6, -50)));
        p.showFrame(null);
        return p;
    }

    pub fn pos(p: *const Player) Vec2 {
        return p.mv.pos;
    }
    pub fn vel(p: *const Player) Vec2 {
        return p.mv.velocity;
    }
    pub fn onFloor(p: *const Player) bool {
        return p.mv.on_floor;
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

    pub fn readInput(p: *Player, g: *Game) void {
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

    pub fn physicsTick(p: *Player, g: *Game, delta: f32) void {
        p.prev_pos = p.mv.pos;
        p.readInput(g);
        p.tick += 1;
        if (p.dead) return;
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

        if (p.anchor != null) p.swing(g, delta) else p.runAndJump(g, delta);

        if (p.in_attack) p.attack_buffer = 0.22;
        p.attack_buffer = @max(p.attack_buffer - delta, 0);
        if (p.attack_buffer > 0 and p.attack_cd <= 0 and p.hurt_timer <= 0 and p.heal_t <= 0) {
            p.attack_buffer = 0;
            p.startAttack(g);
        }
        p.updateHeal(g, delta);
        if (p.attack_timer > 0) {
            p.attack_timer -= delta;
            if (g.playerAttack(p)) p.onStrikeLanded();
        }

        if (p.in_grapple and p.has_grapple and p.anchor == null) {
            p.tryGrapple(g);
        } else if (p.in_grapple and p.anchor != null) {
            p.release();
        }

        if (!p.onFloor()) p.fall_peak = @max(p.fall_peak, p.vel().y);
        if (p.onFloor() and !p.was_on_floor) {
            if (p.fall_peak > 500.0) {
                p.land_t = 0.11;
                g.dust(p.pos(), 7);
                g.sfx("land", 0);
            }
            p.fall_peak = 0;
        }
        if (p.onFloor() and g.isSolidPoint(p.pos().add(v2(-20, 4))) and g.isSolidPoint(p.pos().add(v2(20, 4)))) {
            p.last_safe = p.pos();
        }
        p.was_on_floor = p.onFloor();

        p.animate(g, delta);
        p.scarf.step(delta, p.pos().add(v2(-p.facing * 7, -47)), p.vel(), p.facing, p.pos());
        if (p.slash_t < SLASH_LIFE) p.slash_t += delta;
        p.shadow_h = if (g.phys.raycast(p.pos().add(v2(0, -4)), p.pos().add(v2(0, 400)))) |hit| hit.y - p.pos().y else null;
        p.in_jump_pressed = false;
        p.in_jump_released = false;
        p.in_attack = false;
        p.in_grapple = false;
    }

    fn runAndJump(p: *Player, g: *Game, delta: f32) void {
        const can_turn = p.hurt_timer <= 0 and p.attack_timer <= 0;
        if (p.heal_t > 0) p.in_axis = 0;
        if (can_turn and p.in_axis != 0) p.facing = if (p.in_axis > 0) 1 else -1;
        const on_floor = p.onFloor();
        if (on_floor and p.vel().y >= 0) p.last_ground_tick = p.tick;
        if (p.in_jump_pressed) p.last_press_tick = p.tick;

        if (p.tick - p.last_press_tick <= BUFFER_TICKS and p.tick - p.last_ground_tick <= COYOTE_TICKS) p.launch(g);
        const v = &p.mv.velocity;
        if (p.jump_hold > 0) {
            p.jump_time += delta;
            if (p.mv.on_ceiling) {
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
        p.mv.moveAndSlide(&g.phys, delta);
        if (p.mv.on_ceiling and p.mv.velocity.y < 0) {
            p.mv.velocity.y = 0;
            p.jump_hold = 0;
        }
    }

    fn launch(p: *Player, g: *Game) void {
        p.mv.velocity.y = -JUMP_SPEED;
        p.jump_hold = 1;
        p.jump_time = 0;
        p.cuttable = true;
        p.last_press_tick = NEVER;
        p.last_ground_tick = NEVER;
        g.sfx("jump", 0);
        g.dust(p.pos(), 4);
    }

    fn startAttack(p: *Player, g: *Game) void {
        p.attack_timer = ATTACK_TIME;
        p.attack_cd = ATTACK_COOLDOWN;
        p.swing_hits = .{};
        if (p.in_up) {
            p.attack_dir = Vec2.up;
        } else if (p.in_down and !p.onFloor()) {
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

    fn updateHeal(p: *Player, g: *Game, delta: f32) void {
        const can = p.in_heal and p.onFloor() and p.ember >= HEAL_COST and p.hp < p.max_hp and
            p.hurt_timer <= 0 and p.attack_timer <= 0 and p.anchor == null and !p.frozen;
        if (can) {
            p.heal_t += delta;
            p.mv.velocity.x = 0;
            g.healCharge(p, p.heal_t / HEAL_TIME);
            if (p.heal_t >= HEAL_TIME) {
                p.heal_t = 0;
                p.ember -= HEAL_COST;
                p.hp = @min(p.hp + 1, p.max_hp);
                g.healDone(p);
            }
        } else if (p.heal_t > 0) {
            p.heal_t = 0;
            g.healCharge(p, 0);
        }
    }

    pub fn gainEmber(p: *Player, g: *Game, k: f32) void {
        const before = p.ember;
        p.ember = @min(p.ember + EMBER_PER_HIT * k, 1.0);
        if (before < HEAL_COST and p.ember >= HEAL_COST) g.sfx("ember", 0);
    }

    fn onStrikeLanded(p: *Player) void {
        if (p.attack_dir.eql(Vec2.down)) {
            // Pogo: bounce off whatever the blade struck; holding jump carries the rise further.
            p.mv.velocity.y = -JUMP_SPEED;
            p.jump_hold = 1;
            p.jump_time = JUMP_HOLD_MIN;
            p.cuttable = true;
        } else if (p.attack_dir.x != 0) {
            p.mv.velocity.x = -p.attack_dir.x * RECOIL_SPEED;
            p.recoil_t = 0.09;
        }
    }

    fn tryGrapple(p: *Player, g: *Game) void {
        var best: ?usize = null;
        var best_d: f32 = GRAPPLE_RANGE;
        const origin = p.pos().add(CHEST);
        var best_score: f32 = std.math.inf(f32);
        for (g.rings.items, 0..) |ring, i| {
            if (p.released_ring != null and p.released_ring.? == i and p.released_t > 0) continue;
            const off = ring.sub(origin);
            const d = off.length();
            if (d > GRAPPLE_RANGE or off.y > T * 1.5) continue;
            const score = d - 0.6 * p.facing * off.x - 0.3 * @max(-off.y, 0);
            if (score < best_score) {
                best = i;
                best_score = score;
                best_d = d;
            }
        }
        if (best) |bi| {
            p.anchor = g.rings.items[bi];
            p.anchor_idx = bi;
            p.rope_len = @max(best_d, ROPE_MIN);
            p.mv.velocity.y = @min(p.mv.velocity.y, 200.0);
            p.jump_hold = 0;
            g.sfx("grapple", 0);
        }
    }

    fn swing(p: *Player, g: *Game, delta: f32) void {
        const a = p.anchor.?;
        const o = p.pos().add(CHEST);
        if (p.in_axis != 0) p.facing = if (p.in_axis > 0) 1 else -1;
        const v = &p.mv.velocity;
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
        p.mv.moveAndSlide(&g.phys, delta);
        if (p.in_jump_pressed) {
            p.release();
            p.mv.velocity.y = @min(p.mv.velocity.y * 0.5, 0) - JUMP_SPEED;
            p.mv.velocity.x *= 1.15;
            p.jump_hold = 1;
            p.jump_time = 0;
            p.cuttable = true;
            p.last_ground_tick = NEVER;
            p.last_press_tick = NEVER;
            g.sfx("jump", 0);
        }
    }

    pub fn release(p: *Player) void {
        p.released_ring = p.anchor_idx;
        p.released_t = 0.35;
        p.anchor = null;
    }

    fn pickAnim(p: *const Player) Anim {
        if (p.hurt_timer > 0) return .hurt;
        if (p.attack_timer > 0 or p.attack_cd > ATTACK_COOLDOWN - 0.15) {
            if (p.attack_dir.eql(Vec2.up)) return .slash_up;
            if (p.attack_dir.eql(Vec2.down)) return .slash_down;
            return .slash;
        }
        if (p.anchor != null) return .hang;
        if (!p.onFloor()) {
            if (p.vel().y < -200.0) return .rise;
            if (p.vel().y < 250.0) return .apex;
            return .fall;
        }
        if (p.land_t > 0 and @abs(p.vel().x) < 30.0) return .land;
        if (@abs(p.vel().x) > 30.0) return .run;
        return .idle;
    }

    fn animate(p: *Player, g: *Game, delta: f32) void {
        const want = p.pickAnim();
        if (want != p.anim) {
            p.anim = want;
            p.anim_t = 0;
        } else {
            p.anim_t += delta;
        }
        p.showFrame(g);
        const flicker = p.invuln > 0 and @mod(@as(i32, @intFromFloat(p.invuln * 20.0)), 2) == 0;
        p.alpha = if (flicker) 0.35 else 1.0;
    }

    fn showFrame(p: *Player, g: ?*Game) void {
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

    pub fn hurt(p: *Player, g: *Game, amount: i32, from_x: f32) void {
        if (p.invuln > 0 or p.dead) return;
        p.hp -= amount;
        p.heal_t = 0;
        p.invuln = 1.3;
        p.hurt_timer = 0.22;
        p.anchor = null;
        p.jump_hold = 0;
        const dir: f32 = if (p.pos().x > from_x) 1 else -1;
        p.mv.velocity = v2(dir * 380.0, -520.0);
        g.sfx("hurt", 0);
        g.shake(0.5);
        g.hitstop(0.12);
        g.flashScreen();
        if (p.hp <= 0) {
            p.dead = true;
            g.onPlayerDied();
        }
    }

    pub fn healFull(p: *Player) void {
        p.hp = p.max_hp;
    }

    pub fn respawn(p: *Player, at: Vec2) void {
        p.mv.pos = at;
        p.prev_pos = at;
        p.mv.velocity = .{};
        p.dead = false;
        p.anchor = null;
        p.jump_hold = 0;
        p.invuln = 1.0;
        p.healFull();
        p.scarf.reset(at.add(v2(-6, -50)));
        p.last_safe = at;
    }

    pub fn attackRect(p: *const Player) Rect {
        const gp = p.pos();
        if (p.attack_dir.eql(Vec2.up)) return .{ .pos = gp.add(v2(-46, -150)), .size = v2(92, 96) };
        if (p.attack_dir.eql(Vec2.down)) return .{ .pos = gp.add(v2(-42, -10)), .size = v2(84, 96) };
        const c = gp.add(v2(p.facing * 48.0, -40.0));
        return .{ .pos = c.sub(v2(56, 42)), .size = v2(112, 84) };
    }

    pub fn hurtRect(p: *const Player) Rect {
        return .{ .pos = p.pos().add(v2(-16, -72)), .size = v2(32, 72) };
    }

    /// Interpolated body position for this render frame.
    pub fn renderPos(p: *const Player, alpha: f32) Vec2 {
        return p.prev_pos.lerp(p.pos(), alpha);
    }

    pub fn draw(p: *const Player, cv: *gfx.Canvas, at: Vec2, lift: Color) void {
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
        p.scarf.draw(cv, at, lift);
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
fn drawSlash(p: *const Player, cv: *gfx.Canvas, at: Vec2) void {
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
