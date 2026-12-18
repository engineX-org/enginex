//! Rebel fighter, imperial trooper or cave mite. One state machine, data per kind (enemy.gd).
const std = @import("std");
const e = @import("enginex");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const ecs = e.ecs;
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const assets = @import("assets.zig");
const player_mod = @import("player.zig");
const comps = @import("components.zig");
const Kin = comps.Kin;
const Transform2D = comps.Transform2D;
const Body2D = comps.Body2D;
const CharacterState2D = comps.CharacterState2D;

pub const Kind = level.EnemyKind;

const KindData = struct {
    hp: i32,
    speed: f32,
    reach: f32,
    windup: f32,
    active: f32,
    recover: f32,
    size: Vec2,
    sight: f32,
    frames: []const []const u8,
    dir: []const u8,
    art_faces: f32 = -1,
};

pub fn data(k: Kind) KindData {
    return switch (k) {
        .rebel => .{ .hp = 4, .speed = 125, .reach = 78, .windup = 0.5, .active = 0.14, .recover = 0.6, .size = v2(40, 96), .sight = 360, .frames = &.{ "idle", "walk1", "walk2", "windup", "attack", "down" }, .dir = "rebel" },
        .trooper => .{ .hp = 4, .speed = 110, .reach = 118, .windup = 0.55, .active = 0.16, .recover = 0.55, .size = v2(46, 126), .sight = 420, .frames = &.{ "idle", "walk1", "walk2", "windup", "attack", "stagger" }, .dir = "trooper" },
        .mite => .{ .hp = 1, .speed = 70, .reach = 0, .windup = 0, .active = 0, .recover = 0, .size = v2(50, 36), .sight = 0, .frames = &.{ "mite1", "mite2" }, .dir = "props" },
    };
}

pub const State = enum { patrol, chase, windup, attack, recover, stagger, down };

const CycleFrame = struct { tex: *gfx.Texture, anchor: Vec2 };
const Art = struct {
    walk: std.ArrayList(CycleFrame) = .empty,
    attack: std.ArrayList(CycleFrame) = .empty,
    loaded: bool = false,
};
var art: std.EnumArray(Kind, Art) = .initFill(.{});

fn loadArt(k: Kind) *Art {
    const a = art.getPtr(k);
    if (a.loaded) return a;
    a.loaded = true;
    var dbuf: [64]u8 = undefined;
    const dir = std.fmt.bufPrint(&dbuf, "art/enemy/{s}/", .{@tagName(k)}) catch unreachable;
    var abuf: [96]u8 = undefined;
    const anchors = assets.loadJsonMap(std.fmt.bufPrint(&abuf, "{s}anchors.json", .{dir}) catch unreachable);
    inline for (.{ "walk", "attack" }) |name| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var buf: [128]u8 = undefined;
            const rel = std.fmt.bufPrint(&buf, "{s}{s}_{d}.png", .{ dir, name, i }) catch unreachable;
            if (!e.fileio.assetExists(rel)) break;
            const tex = gfx.texture(rel);
            var kb: [64]u8 = undefined;
            const key = std.fmt.bufPrint(&kb, "{s}_{d}", .{ name, i }) catch unreachable;
            const an = assets.anchor(anchors, key) orelse v2(tex.w * 0.5, tex.h);
            @field(a, name).append(e.fileio.alloc, .{ .tex = tex, .anchor = an }) catch @panic("oom");
        }
    }
    return a;
}

fn staticTex(k: Kind, name: []const u8) *gfx.Texture {
    var buf: [128]u8 = undefined;
    return gfx.texture(std.fmt.bufPrint(&buf, "art/{s}/{s}.png", .{ data(k).dir, name }) catch unreachable);
}

/// An enemy's state machine and look. The body lives in `Transform2D`, `Body2D` and `CharacterState2D`.
pub const Enemy = struct {
    id: u32,
    kind: Kind,
    hp: i32,
    hostile: bool = true,
    facing: f32 = -1,
    state: State = .patrol,
    state_t: f32 = 0,
    home_x: f32,
    patrol_range: f32 = 120,
    dealt: bool = false,
    anim_t: f32 = 0,
    flash: f32 = 0,
    bark_text: []const u8 = "",
    bark_t: f32 = 0,
    barks_aggro: []const []const u8 = &.{},
    barks_down: []const []const u8 = &.{},
    barked_aggro: bool = false,
    hit_streak: i32 = 0,
    last_hit_t: f32 = -10,
    armored_t: f32 = 0,
    squash: f32 = 0,
    in_group: bool = true, // Godot "enemies" group membership
    freed: bool = false,
    alpha: f32 = 1,
    shadow_h: ?f32 = null,
    // Frame chosen this tick.
    frame_tex: ?*gfx.Texture = null,
    frame_off: Vec2 = .{},
    flip: bool = false,
    self_mod: Color = .white,
    scale: Vec2 = v2(0.8, 0.8),

    /// Scene files give the kind, the patrol range, whether it is hostile and its barks; the rest is
    /// state that `scene_load.finalize` builds with `Enemy.create`.
    pub const scene_skip = .{ "id", "hp", "facing", "state", "state_t", "home_x", "dealt", "anim_t", "flash", "bark_text", "bark_t", "barked_aggro", "hit_streak", "last_hit_t", "armored_t", "squash", "in_group", "freed", "alpha", "shadow_h", "frame_tex", "frame_off", "flip", "self_mod", "scale" };
    pub const scene_derives = .{ comps.PrevTransform2D, comps.Body2D, comps.CharacterState2D, comps.Collider };
    pub const scene_hints = .{ .patrol_range = .{ .min = 0, .max = 1000, .step = 8 } };

    pub fn create(id: u32, k: Kind, at: Vec2) Enemy {
        const d = data(k);
        _ = loadArt(k);
        var en = Enemy{ .id = id, .kind = k, .hp = d.hp, .home_x = at.x };
        en.frame(d.frames[0]);
        return en;
    }

    /// The capsule collider of a kind, origin at the feet: a tall capsule, or a wide one for the mite.
    pub fn shape(k: Kind) e.physics.Shape {
        const d = data(k);
        if (d.size.x > d.size.y) {
            const r = d.size.y * 0.5;
            const hw = d.size.x * 0.5;
            return .{ .capsule = .{ .a = v2(-hw + r, -d.size.y + r), .b = v2(hw - r, -d.size.y + r), .radius = r } };
        }
        const r = d.size.x * 0.5;
        return .{ .capsule = .{ .a = v2(0, -d.size.y + r), .b = v2(0, -r), .radius = r } };
    }

    pub fn bark(en: *Enemy, s: []const u8, time: f32) void {
        en.bark_text = s;
        en.bark_t = time;
    }

    fn pickCycle(en: *const Enemy, n: []const u8) ?CycleFrame {
        const a = art.getPtr(en.kind);
        if (a.walk.items.len == 0) return null;
        const fps: f32 = switch (en.kind) {
            .rebel => 9,
            .trooper => 7,
            .mite => 10,
        };
        const d = data(en.kind);
        const eq = std.mem.eql;
        if (eq(u8, n, "walk1") or eq(u8, n, "walk2") or eq(u8, n, "mite1") or eq(u8, n, "mite2")) {
            const i: usize = @intCast(@mod(@as(i64, @intFromFloat(en.anim_t * fps)), @as(i64, @intCast(a.walk.items.len))));
            return a.walk.items[i];
        }
        if (eq(u8, n, "idle")) return if (a.attack.items.len > 0) a.attack.items[0] else a.walk.items[0];
        if (a.attack.items.len < 5) return null;
        if (eq(u8, n, "windup")) return if (en.state_t < d.windup * 0.3) a.attack.items[0] else a.attack.items[1];
        if (eq(u8, n, "attack")) {
            if (en.state == .recover) return a.attack.items[4];
            return if (en.state_t < 0.05) a.attack.items[2] else a.attack.items[3];
        }
        return null;
    }

    fn frame(en: *Enemy, n: []const u8) void {
        const d = data(en.kind);
        en.flip = en.facing != d.art_faces;
        if (en.pickCycle(n)) |cf| {
            en.frame_tex = cf.tex;
            var an = cf.anchor;
            if (en.flip) an.x = cf.tex.w - an.x;
            en.frame_off = an.mul(en.scale).neg().add(v2(0, 4));
            return;
        }
        const t = staticTex(en.kind, n);
        en.frame_tex = t;
        const sz = t.size().scale(0.8);
        en.frame_off = v2(-sz.x * 0.5, -sz.y + 4);
    }

    fn setState(en: *Enemy, s: State) void {
        en.state = s;
        en.state_t = 0;
    }

    /// `.update`: the state machine sets the velocity; the physics layer moves the body.
    pub fn think(en: *Enemy, k: Kin, g: *Game, delta: f32) void {
        const d = data(en.kind);
        en.state_t += delta;
        en.anim_t += delta;
        en.armored_t = @max(en.armored_t - delta, 0);
        en.flash = @max(en.flash - delta * 6.0, 0);
        en.squash = @max(en.squash - delta * 7.0, 0);
        if (en.bark_t > 0) en.bark_t -= delta;
        const v = &k.b.velocity;
        if (!k.cs.on_floor) v.y = @min(v.y + 2600.0 * delta, 900.0);
        const p = g.hero();
        const to_p = p.pos().x - k.pos().x;
        const dy = @abs(p.pos().y - k.pos().y);
        var fr: []const u8 = d.frames[0];

        switch (en.state) {
            .down => {
                v.x = m.moveToward(v.x, 0, 900.0 * delta);
                fr = switch (en.kind) {
                    .rebel => "down",
                    .trooper => "stagger",
                    .mite => "mite1",
                };
                if (en.state_t > 1.6) {
                    en.alpha = @max(0, 1.0 - (en.state_t - 1.6));
                    if (en.state_t > 2.6) en.freed = true;
                }
            },
            .stagger => {
                v.x = m.moveToward(v.x, 0, 1200.0 * delta);
                fr = switch (en.kind) {
                    .trooper => "stagger",
                    .rebel => "idle",
                    .mite => "mite1",
                };
                if (en.state_t > 0.3) en.setState(.chase);
            },
            .patrol, .chase => {
                if (en.kind == .mite) {
                    v.x = en.facing * d.speed;
                    if (k.cs.on_wall or !g.isSolidPoint(k.pos().add(v2(en.facing * 30, 6))) or @abs(k.pos().x - en.home_x) > en.patrol_range) {
                        en.facing = -en.facing;
                        k.nudgeX(en.facing * 4);
                    }
                    fr = if (@mod(@as(i64, @intFromFloat(en.anim_t * 6.0)), 2) == 0) "mite1" else "mite2";
                    if (en.hostile and p.hurtRect().intersects(en.hurtRect(k.pos()))) p.hurt(g, 1, k.pos().x);
                } else if (en.hostile and !p.h.dead and @abs(to_p) < d.sight and dy < 140.0) {
                    if (en.state == .patrol and !en.barked_aggro and en.barks_aggro.len > 0) {
                        en.bark(en.barks_aggro[g.rng.below(en.barks_aggro.len)], 2.4);
                        en.barked_aggro = true;
                    }
                    en.state = .chase;
                    en.facing = if (to_p > 0) 1 else -1;
                    if (@abs(to_p) < d.reach + 6.0) {
                        v.x = 0;
                        en.setState(.windup);
                    } else {
                        const ahead = k.pos().add(v2(en.facing * 34, 6));
                        v.x = if (g.isSolidPoint(ahead)) en.facing * d.speed else 0;
                    }
                    fr = if (@mod(@as(i64, @intFromFloat(en.anim_t * 6.0)), 2) == 0) "walk1" else "walk2";
                    if (v.x == 0) fr = "idle";
                } else {
                    en.state = .patrol;
                    if (en.hostile) {
                        v.x = en.facing * d.speed * 0.45;
                        if (@abs(k.pos().x - en.home_x) > en.patrol_range or k.cs.on_wall or !g.isSolidPoint(k.pos().add(v2(en.facing * 34, 6)))) {
                            en.facing = -en.facing;
                            v.x = en.facing * d.speed * 0.45;
                        }
                        fr = if (@mod(@as(i64, @intFromFloat(en.anim_t * 4.0)), 2) == 0) "walk1" else "walk2";
                    } else {
                        v.x = 0;
                        en.facing = if (to_p > 0) 1 else -1;
                    }
                }
            },
            .windup => {
                v.x = 0;
                fr = "windup";
                if (en.state_t >= d.windup) {
                    en.setState(.attack);
                    en.dealt = false;
                    v.x = en.facing * 260.0;
                    g.sfx("enemy_swing", 0);
                }
            },
            .attack => {
                v.x = m.moveToward(v.x, 0, 1400.0 * delta);
                fr = "attack";
                if (!en.dealt and p.hurtRect().intersects(en.attackRect(k.pos()))) {
                    p.hurt(g, 1, k.pos().x);
                    en.dealt = true;
                }
                if (en.state_t >= d.active + 0.12) en.setState(.recover);
            },
            .recover => {
                v.x = 0;
                fr = if (en.state_t < 0.2) "attack" else "idle";
                if (en.state_t >= d.recover) en.setState(.chase);
            },
        }

        en.frame(fr);
        var base = Color.white;
        if (en.state == .windup) {
            // Telegraph: a warm pulse that builds toward the strike.
            const wk = m.clamp01(en.state_t / @max(d.windup, 0.01));
            base = Color.white.lerp(Color.rgb(1.7, 1.05, 0.8), wk * (0.6 + 0.4 * @sin(en.state_t * 40.0)));
        }
        en.self_mod = base.lerp(Color.rgb(3, 3, 3), en.flash);
        en.scale = v2(0.8 * (1.0 + 0.14 * en.squash), 0.8 * (1.0 - 0.12 * en.squash));
    }

    /// `.post_update`, after the move: the contact shadow follows the new place.
    pub fn post(en: *Enemy, k: Kin, g: *Game) void {
        en.shadow_h = g.heightAbove(k.pos());
    }

    pub fn attackRect(en: *const Enemy, at: Vec2) Rect {
        const d = data(en.kind);
        const c = at.add(v2(en.facing * (d.reach * 0.6), -d.size.y * 0.5));
        return .{ .pos = c.sub(v2(d.reach * 0.6, 34)), .size = v2(d.reach * 1.2, 68) };
    }

    pub fn hurtRect(en: *const Enemy, at: Vec2) Rect {
        const s = data(en.kind).size;
        return .{ .pos = at.add(v2(-s.x * 0.5, -s.y)), .size = s };
    }

    pub fn takeHit(en: *Enemy, k: Kin, g: *Game, from_x: f32) void {
        if (en.state == .down) return;
        en.hp -= 1;
        en.flash = 1;
        en.squash = 1;
        if (en.anim_t - en.last_hit_t < 1.2) en.hit_streak += 1 else en.hit_streak = 1;
        en.last_hit_t = en.anim_t;
        const dir: f32 = if (k.pos().x > from_x) 1 else -1;
        k.b.velocity.x = dir * 340.0;
        g.sfx("hit", 0);
        if (en.kind == .trooper) g.sfx("clang", -3.0);
        g.hitstop(0.06);
        g.shake(0.2);
        g.sparks(k.pos().add(v2(0, -data(en.kind).size.y * 0.55)), dir);
        if (en.hp <= 0) {
            en.setState(.down);
            en.in_group = false;
            if (en.barks_down.len > 0) en.bark(en.barks_down[g.rng.below(en.barks_down.len)], 2.6);
            g.onEnemyDown(en, k.pos());
        } else if (en.armored_t > 0) {
            k.b.velocity.x = 0;
        } else if (en.kind == .rebel and en.hit_streak >= 2) {
            // Poise break: hop back out of range and counter with an armored swing.
            en.hit_streak = 0;
            k.b.velocity = v2(dir * 380.0, -520.0);
            en.armored_t = 0.9;
            en.setState(.windup);
            en.state_t = -0.25;
        } else if (en.kind == .trooper and (en.state == .windup or en.state == .attack or en.state == .recover)) {
            // Armored: troopers shrug off hits once they commit to a thrust.
            k.b.velocity.x = 0;
        } else if (en.state == .stagger and en.state_t < 0.1) {
            // keep staggering
        } else {
            en.setState(.stagger);
        }
    }

    pub fn isAlive(en: *const Enemy) bool {
        return en.state != .down;
    }

    pub fn draw(en: *const Enemy, g: *Game, cv: *gfx.Canvas, at: Vec2) void {
        const z = cv.z;
        cv.z = z - 1;
        player_mod.drawShadow(cv, at, data(en.kind).size.x * 1.4, en.shadow_h);
        cv.z = z;
        if (en.frame_tex) |tex| {
            const r = Rect{ .pos = at.add(en.frame_off), .size = tex.size().mul(en.scale) };
            cv.texRect(tex, r, false, en.self_mod.withAlpha(en.alpha), en.flip);
        }
        if (en.bark_t > 0) {
            const d = data(en.kind);
            const st = e.text.Style{ .font = &g.ui.font_text, .size = 15, .color = Color.hex("e8e3d6"), .outline_size = 6, .outline_color = Color.hex("101218") };
            _ = e.text.label(cv, st, at.add(v2(-160, -d.size.y - 40)), 320, .center, en.bark_text);
        }
    }
};

// ----------------------------------------------------------------------------- ECS glue

const GameRes = ecs.ResMut(game_mod.GameRef);

/// `.update`: every enemy's state machine, in spawn order.
pub fn enemyThink(q: ecs.Query(.{ *Enemy, *Transform2D, *comps.GlobalTransform2D, *Body2D, *CharacterState2D }), gr: GameRes) void {
    const g = gr.get().g;
    // Enemies watch the hero; a scene without one has nothing for them to do.
    if (!g.hasHero()) return;
    const dt = q.world.dt;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Enemy), ch.slice(Transform2D), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |*en, *t, *gt, *b, *cs| {
            en.think(.{ .t = t, .g = gt, .b = b, .cs = cs }, g, dt);
        }
    }
}

/// `.post_update`, after the physics systems: shadows, and removal of the enemies that faded out.
pub fn enemyPost(q: ecs.Query(.{ *Enemy, *Transform2D, *comps.GlobalTransform2D, *Body2D, *CharacterState2D }), gr: GameRes, cmd: *ecs.Commands) void {
    const g = gr.get().g;
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Enemy), ch.slice(Transform2D), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |ent, *en, *t, *gt, *b, *cs| {
            if (en.freed) {
                cmd.destroy(ent);
                continue;
            }
            en.post(.{ .t = t, .g = gt, .b = b, .cs = cs }, g);
        }
    }
}
