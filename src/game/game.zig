//! Chapter I: builds the world from Level, runs the story, HUD state
//and effects.
//! Port of game/scripts/game.gd. Rendering lives in render.zig, HUD and menus
//in ui.zig.
//!
//! The world objects are ECS entities (components.zig) moved by systems
//(systems.zig, player.zig,
//! enemy.zig) and the engine's 2D physics. `Game` keeps what is not a world
//object: the story
//! flags, dialogue, HUD state, audio, settings, the tween list and the
//random stream. It is
//! shared with the systems through the `GameRef` resource rather than copied
//into the world,
//! because the story, the HUD and the autopilot read and write it from plain
//code between ticks.
const std = @import("std");
const e = @import("engine");
const m = e.math;
const gfx = e.gfx;
const audio = e.audio;
const fx = e.fx;
const app = e.app;
const ecs = e.ecs;
const physics = e.physics;
const camera = e.camera;
const controls = @import("controls.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const comps = @import("components.zig");
const systems = @import("systems.zig");
const player_mod = @import("player.zig");
const Hero = player_mod.Hero;
const HeroRef = player_mod.HeroRef;
const enemy_mod = @import("enemy.zig");
const Enemy = enemy_mod.Enemy;
const Terrain = @import("terrain.zig").Terrain;
const Scarf = @import("scarf.zig").Scarf;
const Foreground = @import("foreground.zig").Foreground;
const ui = @import("ui.zig");
const render_mod = @import("render.zig");
const alloc = e.fileio.alloc;
const prof = e.profiler;
const Transform2D = comps.Transform2D;
const PrevTransform2D = comps.PrevTransform2D;
const Body2D = comps.Body2D;
const CharacterState2D = comps.CharacterState2D;
const Collider = comps.Collider;

pub const T = level.T;
pub const INK = Color.hex("14131a");

pub const State = enum { title, play, dialog, end };

pub const Flags = struct {
    briefed: bool = false,
    shaft_hint: bool = false,
    mine: bool = false,
    drill: bool = false,
    reveal: bool = false,
    escape: bool = false,
    escape_cp: bool = false,
    finale: bool = false,
    heal_hint: bool = false,
};

pub const Line = struct { name: []const u8, text: []const u8 };
pub const Done = enum { none, briefed, reveal, relic, finale };

pub const Action = enum(u32) {
    area_outpost,
    mine_toast,
    collapse_bridge,
    end_ready,
    respawn,
    hitstop_end,
    music_stop_a,
    music_stop_b,
};

pub const Mode = enum { normal, autopilot, probe };

/// Fixed random seed for reproducible runs (--seed=N); time-based otherwise,
//like randomize().
pub var seed_override: ?u64 = null;

/// The resource that gives systems the game.
pub const GameRef = struct { g: *Game };

pub const Game = struct {
    rng: m.Rng,
    world: ecs.World,
    hero_e: ecs.Entity = ecs.Entity.null_entity,
    halo_e: ecs.Entity = ecs.Entity.null_entity,
    heal_e: ecs.Entity = ecs.Entity.null_entity,
    next_enemy_id: u32 = 1,
    ally_ids: [2]u32 = .{ 0, 0 },
    fg: Foreground = .{},
    tweens: fx.Tweens = .{},

    current_cp: level.CheckpointId = .yard,
    flicker_n: u32 = 0,
    flags: Flags = .{},
    state: State = .title,
    /// The story block of this tick runs only while the game was playing when
    //the tick began.
    in_play: bool = false,
    deaths: i32 = 0,
    play_time: f32 = 0,
    alarm: bool = false,
    alarm_t: f32 = 0,
    real_t: f32 = 0,

    // camera entities (see "camera & fx")
    cam_main: ecs.Entity = ecs.Entity.null_entity,
    cam_title: ecs.Entity = ecs.Entity.null_entity,
    cam_anchor: ecs.Entity = ecs.Entity.null_entity,
    mine_k: f32 = 0,

    // bridge, secrets, hazards
    bridge_gone: bool = false,
    /// Seconds since the collapse, and the start delay of each rope end (left, right).
    rope_t: f32 = 0,
    rope_delay: [2]f32 = .{ 0, 0 },
    veil_a: f32 = 1,
    rock_t: f32 = 0,

    // HUD state (drawn by ui.zig)
    ui: ui.Ui = undefined,
    objective: []const u8 = "",
    prompt: []const u8 = "",
    toast_text: []const u8 = "",
    toast_t: f32 = 0,
    area_title: []const u8 = "",
    area_sub: []const u8 = "",
    area_a: f32 = 0,
    hud_a: f32 = 0,
    fade_a: f32 = 0,
    end_visible: bool = false,
    end_a: f32 = 0,
    end_ready: bool = false,
    end_small: [160]u8 = undefined,
    end_small_len: usize = 0,
    flashes: std.ArrayList(*f32) = .empty,
    dlg_queue: []const Line = &.{},
    dlg_i: usize = 0,
    dlg_done: Done = .none,
    dlg_chars: f32 = 0,
    dlg_visible: i32 = -1, // RichTextLabel.visible_characters, -1 = all
    dlg_open: bool = false,
    paused: bool = false,

    // audio
    sounds: std.StringHashMapUnmanaged(std.ArrayList(*audio.Sound)) = .empty,
    sfx_cooldown: std.StringHashMapUnmanaged(f64) = .empty,
    music_db: [2]f32 = .{ -80, -80 },
    music_cur: usize = 0,
    music_now: []const u8 = "",
    amb_db: [2]f32 = .{ -80, -80 },
    amb_started: bool = false,

    // test drivers
    mode: Mode = .normal,
    autopilot_on: bool = false,
    reload_requested: bool = false,
    quit_requested: bool = false,

    pub fn create(g: *Game) void {
        controls.setup();
        g.* = .{ .rng = m.Rng.init(seed_override orelse e.fileio.timeSeed()), .world = ecs.World.init(alloc, .{ .threads = 0 }) catch @panic("ecs: cannot start the world") };
        // Characters are moved by the physics layer in `.post_update`. Box2D
        // has a few dozen bodies
        // here, so it steps on the calling thread.
        physics.install(&g.world, .{ .layers = comps.matrix(), .gravity = v2(0, 0), .workers = 1 });
        g.world.insertResource(GameRef{ .g = g });
        systems.install(&g.world);
        g.ui = ui.Ui.create(g);
        g.loadAudio();
        g.buildTerrain();
        g.buildProps();
        g.buildEntities();
        g.fg = Foreground.setup();
        g.objective = "";
        g.showTitle();
    }

    pub fn destroy(g: *Game) void {
        for (0..audio.MAX_STREAMS) |i| audio.streamStop(i);
        g.world.deinit();
    }

    // ------------------------------------------------------------------ world

    fn buildTerrain(g: *Game) void {
        const w = &g.world;
        const terrain = Terrain.setup();
        for (level.SOLIDS, terrain.shapes.items) |s, art| {
            const r = level.rpx(s.r);
            const one_way = s.region == .plank or s.region == .beam;
            _ = w.spawn(.{
                Transform2D{ .pos = r.center() },
                Body2D{ .kind = .static },
                Collider{ .shape = .{ .box = r.size.scale(0.5) }, .layer = if (one_way) .one_way else .world, .one_way = one_way },
                comps.Solid{ .rect = r, .occluder = !one_way },
                art,
            });
        }
        for (level.HAZARDS) |h| {
            const r = level.rpx(h);
            _ = w.spawn(.{
                Transform2D{ .pos = r.center() },
                Body2D{ .kind = .static },
                Collider{ .shape = .{ .box = r.size.scale(0.5) }, .layer = .hazard, .is_trigger = true },
                comps.Hazard{ .rect = r },
            });
        }
        g.buildBridge();
        g.buildBreakables();
    }

    fn buildBridge(g: *Game) void {
        const w = &g.world;
        const r = level.rpx(level.BRIDGE);
        _ = w.spawn(.{
            Transform2D{ .pos = r.center() },
            Body2D{ .kind = .static },
            Collider{ .shape = .{ .box = r.size.scale(0.5) }, .layer = .world },
            comps.Solid{ .rect = r },
            comps.Bridge{},
        });
        const n: usize = @intFromFloat(r.size.x / 22.0);
        const nf: f32 = @floatFromInt(n);
        for (0..n) |k| {
            const kf: f32 = @floatFromInt(k);
            _ = w.spawn(.{
                Transform2D{ .pos = v2(r.pos.x + kf * (r.size.x / nf), r.pos.y) },
                comps.Plank{
                    .w = r.size.x / nf - 3.0,
                    .color = if (k % 2 == 0) Color.hex("6b5a49") else Color.hex("5d4e40"),
                },
            });
        }
    }

    fn collapseBridge(g: *Game) void {
        const w = &g.world;
        var bridge: ecs.Entity = ecs.Entity.null_entity;
        var it = w.query(.{comps.Bridge}).chunks();
        while (it.next()) |ch| {
            for (ch.entities()) |be| bridge = be;
        }
        w.destroy(bridge);
        g.bridge_gone = true;
        g.rope_t = 0;
        // Fixed, not drawn from g.rng, so the collapse leaves the random sequence untouched.
        g.rope_delay = .{ 0.08, 0.27 };
        g.shake(0.8);
        g.sfx("collapse", 0);
        var pit = w.query(.{*comps.Plank}).chunks();
        while (pit.next()) |ch| {
            for (ch.slice(comps.Plank)) |*pl| {
                pl.falling = true;
                pl.delay = g.rng.range(0, 0.35);
                pl.drop = v2(g.rng.range(-30, 30), 420);
                pl.rot = g.rng.range(-2, 2);
            }
        }
        _ = w.spawn(.{ Transform2D{ .pos = level.px(level.BRIDGE_RING) }, comps.Ring{}, comps.BridgeRing{} });
    }

    pub fn isSolidPoint(g: *Game, p: Vec2) bool {
        var it = g.world.query(.{comps.Solid}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(comps.Solid)) |s| if (s.rect.hasPoint(p)) return true;
        }
        return false;
    }

    /// Distance from `at` down to the first floor within 400 px (for contact
    //shadows).
    pub fn heightAbove(g: *Game, at: Vec2) ?f32 {
        const p = g.world.resource(physics.Physics2D).?;
        const hit = p.raycast(at.add(v2(0, -4)), at.add(v2(0, 400)), comps.level_mask) orelse return null;
        return hit.point.y - at.y;
    }

    /// Godot _sprite(): bottom-centred placement with the 0.8 art scale.
    fn makeSprite(rel: []const u8, at: Vec2, scale_k: f32, z: i32) struct { t: Transform2D, s: comps.Sprite } {
        const tex = gfx.texture(rel);
        const k = 0.8 * scale_k;
        const sz = tex.size().scale(k);
        return .{ .t = .{ .pos = at.sub(v2(sz.x * 0.5, sz.y - 4)) }, .s = .{ .tex = tex, .scale = k, .z = z } };
    }

    fn spawnSprite(g: *Game, rel: []const u8, at: Vec2, scale_k: f32, z: i32) ecs.Entity {
        const sp = makeSprite(rel, at, scale_k, z);
        return g.world.spawn(.{ sp.t, sp.s });
    }

    pub fn spawnLight(g: *Game, at: Vec2, color: Color, energy: f32, size: f32) ecs.Entity {
        return g.world.spawn(.{ Transform2D{ .pos = at }, comps.Light{ .color = color, .energy = energy, .size = size } });
    }

    fn spawnFlicker(g: *Game, at: Vec2, color: Color, energy: f32, size: f32, shadow: f32) void {
        const idx: f32 = @floatFromInt(g.flicker_n);
        g.flicker_n += 1;
        _ = g.world.spawn(.{ Transform2D{ .pos = at }, comps.Light{ .color = color, .energy = energy, .size = size, .shadow = shadow }, comps.Flicker{ .index = idx } });
    }

    fn buildProps(g: *Game) void {
        const w = &g.world;
        for (level.CHECKPOINTS) |c| {
            const p = level.px(c.p);
            var cp = comps.Checkpoint{ .id = c.id, .active = c.id == .yard, .lantern = !c.hidden };
            if (!c.hidden) {
                _ = g.spawnSprite("art/props/lantern.png", p, 1.3, -2);
                cp.light = g.spawnLight(p.add(v2(18, -78)), Color.hex("ffb36b"), if (c.id == .yard) 1.1 else 0.5, 1.2);
            }
            _ = w.spawn(.{ Transform2D{ .pos = p }, cp });
        }
        for (level.RINGS) |r| _ = w.spawn(.{ Transform2D{ .pos = level.px(r) }, comps.Ring{} });
        // Mine crystals: light pools and decoration.
        for ([_]f32{ 83.0, 100.8, 102.6, 104.6, 117.0, 152.0 }) |x| {
            const y: f32 = if (x < 100 or x > 106) 34.0 else 38.0;
            _ = g.spawnSprite("art/props/crystal.png", level.px(v2(x, y)), if (y == 38.0) 0.9 else 1.1, -1);
            _ = g.spawnLight(level.px(v2(x, y - 0.6)), Color.hex("7fe7ff"), 0.6, 1.4);
        }
        // Shelter lanterns.
        for ([_]f32{ 134.0, 139.0, 146.0, 150.0 }) |x| _ =
            g.spawnLight(level.px(v2(x, 31.0)), Color.hex("ffb36b"), 0.75, 1.5);
        g.buildDressing();
        g.buildSecret();
    }

    fn buildDressing(g: *Game) void {
        for (level.PROPS) |d| {
            var buf: [96]u8 = undefined;
            const tex = gfx.texture(std.fmt.bufPrint(&buf, "art/props/{s}.png", .{d.art}) catch unreachable);
            const base = level.px(v2(d.x, d.y));
            const hang = std.mem.endsWith(u8, d.art, "banner") or
                std.mem.endsWith(u8, d.art, "curtain");
            _ = g.world.spawn(.{
                Transform2D{ .pos = base.sub(v2(tex.w * 0.5, if (hang) 0 else tex.h - 6.0)) },
                comps.Sprite{ .tex = tex, .scale = 1.0, .z = -2, .flip = d.flip },
            });
            if (std.mem.endsWith(u8, d.art, "lamp")) {
                const lx: f32 = if (!d.flip) 16.0 else -16.0;
                g.spawnFlicker(base.add(v2(lx, -118)), Color.hex("ffbf73"), 0.9, 1.7, 0.7);
            } else if (std.mem.endsWith(u8, d.art, "support")) {
                g.spawnFlicker(base.add(v2(0, -78)), Color.hex("ffb36b"), 0.7, 1.2, 0);
            } else if (std.mem.indexOf(u8, d.art, "crystal") != null) {
                _ = g.spawnLight(base.add(v2(0, -30)), Color.hex("7fe7ff"), 0.55, 1.3);
            }
        }
    }

    fn buildEntities(g: *Game) void {
        const w = &g.world;
        const start = level.px(level.START);
        var scarf = Scarf{};
        scarf.reset(start.add(v2(-6, -50)));
        g.hero_e = w.spawn(.{
            Transform2D{ .pos = start },
            PrevTransform2D{},
            Hero.body,
            Hero.state,
            Collider{ .shape = Hero.shape, .layer = .player },
            Hero.create(start),
            scarf,
            camera.Facing{},
        });
        // The hero's lights follow it as children. The eye glints; the halo
        // lets the hero be found in
        // the dark and lights the world, not the hero; the heal glow is off
        // until a heal charges.
        _ = g.heroLight(v2(6, -52), Color.hex("ff9a3c"), 0.35, 0.4, 0);
        g.halo_e = g.heroLight(v2(0, -44), Color.rgb(1.0, 0.9, 0.78), 0.2, 3.4, 0.85);
        g.heal_e = g.heroLight(v2(0, -40), Color.hex("ffa04a"), 0, 1.1, 0);

        const cam0 = g.buildCameras(start.add(v2(0, -120)));

        for (level.ENEMIES) |sp| {
            const ee = g.spawnEnemy(sp.kind, sp.p, sp.range, true);
            if (sp.kind == .rebel) {
                const en = w.get(Enemy, ee).?;
                en.barks_aggro = &.{ "Imperial dog!", "Not one step further!", "You won't take the mine!" };
                en.barks_down = &.{ "...our families...", "Please... the shelter...", "They're only children..." };
            }
        }
        for (level.TROOPERS, 0..) |sp, i| {
            const tr = g.spawnEnemy(.trooper, sp.p, sp.range, false);
            g.ally_ids[i] = w.get(Enemy, tr).?.id;
        }
        for (level.NPCS) |n| {
            const sp = makeSprite(n.art, level.px(n.p), n.scale, -1);
            _ = w.spawn(.{ sp.t, sp.s, comps.Npc{ .id = n.id } });
        }
        _ = w.spawn(.{
            comps.Emitter.create(.{
                .amount = 70,
                .lifetime = 9.0,
                .preprocess = 9.0,
                .shape = .{ .rect = v2(900, 520) },
                .direction = v2(1, -0.3),
                .spread = 60,
                .gravity = v2(0, -4),
                .vel_min = 4,
                .vel_max = 16,
                .scale_min = 1,
                .scale_max = 3,
                .color = Color.rgba(0.95, 0.92, 0.85, 0.35),
                .z = 5,
            }, cam0, g.rng.randi()),
            comps.FollowCamera{},
        });
    }

    /// A light that is a child of the hero: it follows the hero, interpolated
    //like it.
    fn heroLight(g: *Game, off: Vec2, color: Color, energy: f32, size: f32, shadow: f32) ecs.Entity {
        const at = g.heroPos().add(off);
        return g.world.spawn(.{
            Transform2D{ .pos = at },
            PrevTransform2D{},
            comps.ChildOf{ .parent = g.hero_e, .offset = off },
            comps.Light{ .color = color, .energy = energy, .size = size, .shadow = shadow },
        });
    }

    pub fn spawnEnemy(g: *Game, kind: level.EnemyKind, tile_pos: Vec2, range: f32, hostile: bool) ecs.Entity {
        const at = level.px(tile_pos);
        var en = Enemy.create(g.next_enemy_id, kind, at);
        g.next_enemy_id += 1;
        en.patrol_range = range * T;
        en.hostile = hostile;
        return g.world.spawn(.{
            Transform2D{ .pos = at },
            PrevTransform2D{},
            Body2D{ .kind = .character },
            CharacterState2D{},
            Collider{ .shape = Enemy.shape(kind), .layer = .enemy },
            en,
        });
    }

    pub fn enemyById(g: *Game, id: u32) ?*Enemy {
        var it = g.world.query(.{*Enemy}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Enemy)) |*en| if (en.id == id and !en.freed) return en;
        }
        return null;
    }

    // ------------------------------------------------------------------ the
    // hero

    // Structural changes that systems and the story may ask for at any time are recorded and applied
    // at the next sync point of the world (the end of a phase).
    pub fn destroyLater(g: *Game, ent: ecs.Entity) void {
        var c = g.world.commands();
        c.destroy(ent);
    }

    pub fn addLater(g: *Game, ent: ecs.Entity, comp: anytype) void {
        var c = g.world.commands();
        c.add(ent, comp);
    }

    pub fn spawnLater(g: *Game, bundle: anytype) void {
        var c = g.world.commands();
        c.spawn(bundle);
    }

    /// The hero's components, for plain code (story, camera, probes, enemies).
    pub fn hero(g: *Game) HeroRef {
        const w = &g.world;
        return .{
            .h = w.get(Hero, g.hero_e).?,
            .k = .{ .t = w.get(Transform2D, g.hero_e).?, .b = w.get(Body2D, g.hero_e).?, .cs = w.get(CharacterState2D, g.hero_e).? },
        };
    }

    pub fn heroPos(g: *Game) Vec2 {
        return g.world.get(Transform2D, g.hero_e).?.pos;
    }

    /// Moves the hero and the lights that follow it without sweeping or
    //interpolating.
    pub fn teleportHero(g: *Game, at: Vec2) void {
        physics.teleport(&g.world, g.hero_e, at);
        var it = g.world.query(.{ *Transform2D, *PrevTransform2D, comps.ChildOf }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(PrevTransform2D), ch.slice(comps.ChildOf)) |*t, *p, c| {
                if (!c.parent.eql(g.hero_e)) continue;
                t.pos = at.add(c.offset);
                p.pos = t.pos;
            }
        }
        g.hero().k.b.velocity = .{};
    }

    pub fn respawnHero(g: *Game, at: Vec2) void {
        const hr = g.hero();
        g.teleportHero(at);
        hr.h.respawned();
        hr.h.held_vel = null;
        hr.h.last_safe = at;
        g.world.get(Scarf, g.hero_e).?.reset(at.add(v2(-6, -50)));
    }

    // ------------------------------------------------------------------ HUD helpers

    pub fn setObjective(g: *Game, t: []const u8) void {
        g.objective = t;
    }

    pub fn toast(g: *Game, t: []const u8, time: f32) void {
        g.toast_text = t;
        g.toast_t = time;
    }

    pub fn areaTitle(g: *Game, title: []const u8, sub: []const u8) void {
        g.area_title = title;
        g.area_sub = sub;
        g.tweens.to(&g.area_a, 1.0, 1.0, 0);
        g.tweens.to(&g.area_a, 0.0, 1.4, 3.4);
    }

    fn hudVisible(g: *Game, on: bool) void {
        g.tweens.to(&g.hud_a, if (on) 1.0 else 0.0, if (on) 0.8 else 0.0, 0);
    }

    fn cb(g: *Game, a: Action) fx.Callback {
        return .{ .f = onAction, .ctx = g, .arg = @backingInt(a) };
    }

    fn onAction(ctx: *anyopaque, arg: u32) void {
        const g: *Game = @ptrCast(@alignCast(ctx));
        switch (@as(Action, @fromBackingInt(@intCast(arg)))) {
            .area_outpost => g.areaTitle("Veyra Outpost", "a mining colony of the Throne"),
            .mine_toast => g.toast("In the air, hold S and Strike to bounce off enemies and crystals.", 5.0),
            .collapse_bridge => g.collapseBridge(),
            .end_ready => g.end_ready = true,
            .respawn => {
                g.respawnHero(g.checkpointPos(g.current_cp).add(v2(40, -4)));
                g.snapCamera(-120);
            },
            .hitstop_end => app.time_scale = 1.0,
            .music_stop_a => audio.streamStop(0),
            .music_stop_b => audio.streamStop(1),
        }
    }

    pub fn showTitle(g: *Game) void {
        g.state = .title;
        g.musicPlay("title");
        g.fade_a = 0;
        g.ui.menu.showTitle(g);
        g.hudVisible(false);
        g.hero().h.frozen = true;
    }

    pub fn startGame(g: *Game) void {
        if (g.ui.menu.mode != .hidden) g.ui.menu.hide(g);
        g.world.get(camera.Camera2D, g.cam_title).?.enabled = false;
        g.snapCamera(-150);
        g.hudVisible(true);
        g.state = .play;
        g.tweens.to(&g.fade_a, 0, 1.2, 0);
        g.hero().h.frozen = false;
        g.setObjective("Report to Prefect Vael.");
        g.tweens.call(1.0, g.cb(.area_outpost));
        g.musicPlay("outpost");
    }

    // ------------------------------------------------------------------ dialogue

    pub fn say(g: *Game, lines: []const Line, done: Done) void {
        g.dlg_queue = lines;
        g.dlg_i = 0;
        g.dlg_done = done;
        g.state = .dialog;
        g.hero().h.frozen = true;
        g.nextLine();
    }

    fn nextLine(g: *Game) void {
        if (g.dlg_i >= g.dlg_queue.len) {
            g.dlg_open = false;
            g.state = .play;
            g.hero().h.frozen = false;
            const d = g.dlg_done;
            g.dlg_done = .none;
            g.dialogDone(d);
            return;
        }
        g.dlg_i += 1;
        g.dlg_visible = 0;
        g.dlg_chars = 0;
        g.dlg_open = true;
        g.sfx("blip", 0);
    }

    pub fn currentLine(g: *const Game) ?Line {
        if (!g.dlg_open or g.dlg_i == 0) return null;
        return g.dlg_queue[g.dlg_i - 1];
    }

    pub fn dialogAdvance(g: *Game) void {
        if (g.state != .dialog) return;
        const total: i32 = @intCast(e.text.richCharCount(g.currentLine().?.text));
        if (g.dlg_visible >= 0 and g.dlg_visible < total) {
            g.dlg_visible = -1;
        } else {
            g.nextLine();
        }
    }

    fn dialogDone(g: *Game, d: Done) void {
        switch (d) {
            .none => {},
            .briefed => {
                g.setObjective("Carry the sealed order down into the mine.");
                g.toast("Move  A/D     Jump  Space (hold to go higher)     Strike  J  (hold W or S to aim)", 7.0);
            },
            .reveal => {
                g.spawnRelic();
                g.setObjective("Take the rebel relic.");
            },
            .relic => g.startEscape(),
            .finale => g.endCard(),
        }
    }

    // ------------------------------------------------------------------ story

    fn zone(g: *Game, id: level.ZoneId) bool {
        return level.rpx(level.ZONES[@backingInt(id)]).hasPoint(g.heroPos().add(v2(0, -10)));
    }

    const BRIEFING = [_]Line{
        .{ .name = "Prefect Vael", .text = "Courier Seven. They took you young, and the Throne made you well." },
        .{ .name = "Prefect Vael", .text = "Rebel vermin have dug into the Veyra mine. They steal our crystal and stir up the workers." },
        .{ .name = "Prefect Vael", .text = "Carry this sealed order to the lower shelter. [i]Do not open it.[/i]" },
        .{ .name = "Prefect Vael", .text = "Cut down anyone who stands in your way. The Throne remembers the loyal." },
    };
    const REVEAL = [_]Line{
        .{ .name = "Old Ama", .text = "So. The Emperor sends a child to do it." },
        .{ .name = "Pip", .text = "Are you going to hurt us too?" },
        .{ .name = "", .text = "[i]The seal cracks in your hand. You have carried it all the way down. You read it.[/i]" },
        .{ .name = "", .text = "[i]\"By order of the Throne: once the courier is inside, collapse the lower shelter. No survivors. Courier included.\"[/i]" },
        .{ .name = "Old Ama", .text = "They took you as a child. They take ours too, for the crystal. That is how the Throne grows." },
        .{ .name = "Old Ama", .text = "The ones you cut down on the way were our sons. They only wanted us to live." },
        .{ .name = "Old Ama", .text = "Take this. Our people made it to climb out of the pit the Empire dug for us." },
    };
    const RELIC = [_]Line{
        .{ .name = "", .text = "[i]The clasp locks onto your scarf. It hums, warm as a heartbeat.[/i]" },
        .{ .name = "", .text = "SCARF HOOK. Press [b]K[/b] (or Shift / RB) near a ring to swing from it. Jump to let go." },
        .{ .name = "Trooper", .text = "Charges are set. Orders stand: no survivors." },
        .{ .name = "Trooper", .text = "Nothing personal, Courier. The seal said you too." },
    };
    const FINALE = [_]Line{
        .{ .name = "Kesh", .text = "You climbed out of their pit still wearing their colors." },
        .{ .name = "Kesh", .text = "Ama sent word. She says you could have finished the job, and you didn't." },
        .{ .name = "Kesh", .text = "Every soldier who saw you is buried in that mine. As far as the Throne knows, Courier Seven died loyal." },
        .{ .name = "Kesh", .text = "So here's a harder job. Go back. Kneel. Tell them you crawled out of the collapse." },
        .{ .name = "Kesh", .text = "Be our eyes inside the Emperor's house, Seven." },
        .{ .name = "", .text = "[i]Far below, the Empire's charges go off in an empty shelter.[/i]" },
    };
    const VESSEL = [_]Line{
        .{ .name = "", .text = "[i]An ember vessel, hidden by the miners. Warmth spreads through you.[/i]" },
        .{ .name = "", .text = "Your health grows by one mask. Strikes fill your ember; hold [b]F[/b] (or Q / B) while standing to heal." },
    };

    fn story(g: *Game) void {
        const f = &g.flags;
        if (!f.briefed and g.zone(.briefing)) {
            f.briefed = true;
            g.say(&BRIEFING, .briefed);
        }
        if (f.briefed and !f.shaft_hint and g.zone(.shaft_hint)) {
            f.shaft_hint = true;
            g.toast("The mine shaft. Drop down.", 3.5);
        }
        if (!f.mine and g.zone(.mine_enter)) {
            f.mine = true;
            g.setObjective("Find the drill crew.");
            g.areaTitle("The Veyra Mine", "where the crystal is cut");
            g.tweens.call(5.8, g.cb(.mine_toast));
        }
        if (!f.drill and g.zone(.drill_crew)) {
            f.drill = true;
            if (g.enemyById(g.ally_ids[0])) |a| a.bark("Courier. The shelter's past the rebel barricade.", 3.5);
            if (g.enemyById(g.ally_ids[1])) |a| a.bark("Hand them the seal. Then get clear.", 3.5);
            g.setObjective("Deliver the order to the shelter.");
        }
        if (!f.reveal and g.zone(.shelter)) {
            f.reveal = true;
            g.say(&REVEAL, .reveal);
        }
        if (f.escape and !f.escape_cp and g.heroPos().y < 10.5 * T and g.heroPos().x < 78.0 * T) {
            f.escape_cp = true;
            g.activateCheckpoint(.escape);
            g.setObjective("Hook the ring above the street and reach the high beam.");
        }
        if (f.escape and !f.finale and g.zone(.finale)) {
            f.finale = true;
            g.finale();
        }
    }

    fn spawnRelic(g: *Game) void {
        const sp = makeSprite("art/props/relic.png", level.px(level.RELIC_POS), 0.85, 1);
        _ = g.world.spawn(.{ sp.t, sp.s, comps.Pickup{ .kind = .relic }, comps.Bob{} });
        _ = g.spawnLight(level.px(level.RELIC_POS).add(v2(0, -30)), Color.hex("ff9a3c"), 1.2, 1.0);
    }

    pub fn takeRelic(g: *Game, ent: ecs.Entity) void {
        g.destroyLater(ent);
        g.hero().h.has_grapple = true;
        g.sfx("relic", 0);
        g.shake(0.3);
        g.say(&RELIC, .relic);
    }

    fn startEscape(g: *Game) void {
        g.flags.escape = true;
        g.alarm = true;
        g.musicPlay("alarm");
        for (g.ally_ids) |id| {
            if (g.enemyById(id)) |a| {
                a.hostile = true;
                a.barks_aggro = &.{ "No survivors.", "For the Throne!" };
            }
        }
        for (level.ESCAPE_TROOPERS) |sp| {
            const tr = g.spawnEnemy(.trooper, sp.p, sp.range, true);
            g.world.get(Enemy, tr).?.barks_aggro = &.{ "The courier's alive! Finish it!", "Orders, Courier. Hold still." };
        }
        g.setObjective("Escape. Swing over the pit, then climb the shaft.");
        g.areaTitle("Escape", "");
        g.tweens.call(1.2, g.cb(.collapse_bridge));
    }

    fn finale(g: *Game) void {
        g.alarm = false;
        g.musicPlay("calm");
        g.say(&FINALE, .finale);
    }

    fn endCard(g: *Game) void {
        g.state = .end;
        g.hudVisible(false);
        g.hero().h.frozen = true;
        g.tweens.to(&g.fade_a, 0.85, 1.5, 0);
        g.end_visible = true;
        const secs: i32 = @intFromFloat(g.play_time);
        const s = std.fmt.bufPrint(&g.end_small, "Courier Seven returns to the Empire ... as a rebel.\n\nTime  {d}:{d:0>2}     Falls  {d}", .{ @as(u32, @intCast(@divTrunc(secs, 60))), @as(u32, @intCast(@mod(secs, 60))), @as(u32, @intCast(g.deaths)) }) catch "";
        g.end_small_len = s.len;
        g.end_a = 0;
        g.tweens.to(&g.end_a, 1.0, 2.0, 0);
        g.tweens.call(2.0, g.cb(.end_ready));
    }

    // ------------------------------------------------------------------ loop

    /// One fixed tick. The plain code (menus, dialogue, story, camera target)
    //runs first, then the
    /// ECS world: `.update` systems (hazards, pickups, rocks, hero and enemy
    //input to velocity),
    /// the physics layer in `.post_update`, and the systems registered after it
    //(what the hero and
    /// the enemies do with the result of the move, scarf, planks, particles).
    //Tweens run last.
    pub fn physicsTick(g: *Game, delta: f32, real_dt: f32) void {
        controls.map.update();
        g.real_t += real_dt;
        if (g.reload_requested) return;
        g.ui.menu.tick(g);
        if (g.paused) {
            g.tweens.update(0, real_dt);
            return;
        }
        if (g.state == .play or g.state == .dialog) g.play_time += delta;
        g.alarm_t += delta;
        if (g.state == .dialog) {
            g.dlg_chars += delta * 55.0;
            if (g.dlg_visible >= 0) {
                g.dlg_visible = @intFromFloat(g.dlg_chars);
                if (g.dlg_visible >=
                    e.text.richCharCount(g.currentLine().?.text)) g.dlg_visible =
                    -1;
            }
            if (controls.map.justPressed(.confirm) or
                controls.map.justPressed(.interact)) g.dialogAdvance();
        } else if (g.state == .end and controls.map.justPressed(.confirm) and
            g.end_ready)
        {
            g.reload_requested = true;
            return;
        }
        g.in_play = g.state == .play;
        if (g.in_play) {
            const zs = prof.zone("game.story");
            defer zs.end();
            if (!g.flags.heal_hint and g.hero().h.ember >= player_mod.HEAL_COST) {
                g.flags.heal_hint = true;
                g.toast("Your ember glows. Hold  F  (Q · B) while standing to heal.", 5.0);
            }
            g.story();
        }
        g.updatePrompt();
        const zc = prof.zone("game.camera");
        g.driveCamera();
        zc.end();
        g.updateWorldState();
        if (g.toast_t > 0) g.toast_t -= delta;
        if (g.alarm and @mod(@as(i64, @intFromFloat(g.alarm_t * 10)), 37) == 0 and g.rng.randf() < 0.3) g.shake(0.15);
        g.spawnRocks(delta);
        const zw = prof.zone("game.world");
        g.world.update(delta);
        zw.end();

        const zt = prof.zone("game.tweens");
        g.tweens.update(delta, real_dt);
        zt.end();
        prof.counter("enemies", g.world.query(.{Enemy}).count());
        prof.counter("lights", g.world.query(.{comps.Light}).count());
        prof.counter("particles", g.liveParticles());
    }

    fn liveParticles(g: *Game) u32 {
        var n: u32 = 0;
        var it = g.world.query(.{comps.Emitter}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(comps.Emitter)) |em| n += em.em.live;
        }
        return n;
    }

    /// Per-tick parts of _update_parallax that affect gameplay state (lights,
    //audio, post).
    fn updateWorldState(g: *Game) void {
        const cam = camera.current(&g.world).eye();
        g.mine_k = m.clamp01((cam.y - level.MINE_TOP_Y * T) / (4.0 * T) + 0.5);
        g.world.get(comps.Light, g.halo_e).?.energy = m.lerp(0.14, 0.42, g.mine_k);
        g.updateAudio(g.mine_k);
    }

    /// While the alarm sounds, rocks start falling ahead of the hero in the
    //mine.
    fn spawnRocks(g: *Game, delta: f32) void {
        const hr = g.hero();
        const pp = hr.pos();
        const in_mine = pp.y > 25.0 * T and pp.x > 83.0 * T;
        if (g.alarm and in_mine and g.state == .play) {
            g.rock_t -= delta;
            if (g.rock_t <= 0) {
                g.rock_t = g.rng.range(0.9, 1.6);
                const x = pp.x + hr.h.facing * g.rng.range(60, 260) +
                    g.rng.range(-60, 60);
                const ceil_y: f32 = if (x > 109.0 * T) 27.0 * T else 24.0 * T;
                _ = g.world.spawn(.{ Transform2D{ .pos = v2(x, ceil_y) }, comps.Rock{ .r = g.rng.range(10, 17) } });
            }
        }
    }

    fn updatePrompt(g: *Game) void {
        var t: []const u8 = "";
        const hr = g.hero();
        if (g.state == .play and hr.h.has_grapple and hr.h.anchor == null) {
            const o = hr.pos().add(player_mod.CHEST);
            var it = g.world.query(.{ Transform2D, comps.Ring }).chunks();
            outer: while (it.next()) |ch| {
                for (ch.slice(Transform2D)) |rt| {
                    if (rt.pos.dist(o) < player_mod.GRAPPLE_RANGE and rt.pos.y <
                        o.y - 10.0)
                    {
                        t = "[K]  Scarf hook";
                        break :outer;
                    }
                }
            }
        }
        g.prompt = t;
    }

    pub fn checkpointPos(g: *Game, id: level.CheckpointId) Vec2 {
        var it = g.world.query(.{ Transform2D, comps.Checkpoint }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(comps.Checkpoint)) |t, c| if (c.id == id) return t.pos;
        }
        unreachable;
    }

    /// Lights the lantern of a checkpoint (or the hidden one) and makes it the
    //respawn point.
    pub fn activateCheckpoint(g: *Game, id: level.CheckpointId) void {
        var it = g.world.query(.{*comps.Checkpoint}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(comps.Checkpoint)) |*c| if (c.id == id) return g.lightCheckpoint(c);
        }
    }

    pub fn lightCheckpoint(g: *Game, c: *comps.Checkpoint) void {
        c.active = true;
        g.current_cp = c.id;
        g.hero().h.healFull();
        if (c.lantern) {
            g.addLater(c.light, comps.LightFade{ .to = 1.2, .dur = 0.5 });
            g.sfx("checkpoint", 0);
            g.toast("Lantern lit", 1.6);
        }
    }

    pub fn onPlayerDied(g: *Game) void {
        g.deaths += 1;
        g.sfx("death", 0);
        g.tweens.to(&g.fade_a, 1.0, 0.5, 0.6);
        g.tweens.call(1.1, g.cb(.respawn));
        g.tweens.to(&g.fade_a, 0.0, 0.6, 1.1);
    }

    /// The hero's strike: enemies, the cracked wall and, pointing down, the
    //crystal spikes.
    pub fn playerAttack(g: *Game, p: *Hero, k: comps.Kin) bool {
        const r = p.attackRect(k.pos());
        var landed = false;
        var eit = g.world.query(.{ *Enemy, *Transform2D, *Body2D, *CharacterState2D }).chunks();
        while (eit.next()) |ch| {
            for (ch.slice(Enemy), ch.slice(Transform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |*en, *t, *b, *cs| {
                if (!en.in_group or en.freed) continue;
                if (p.swing_hits.has(en.id) or !en.hostile) continue;
                if (r.intersects(en.hurtRect(t.pos))) {
                    p.swing_hits.add(en.id);
                    en.takeHit(.{ .t = t, .b = b, .cs = cs }, g, k.pos().x);
                    p.gainEmber(g, 1.0);
                    landed = true;
                }
            }
        }
        var bit_index: u5 = 0;
        var bit = g.world.query(.{*comps.Breakable}).chunks();
        while (bit.next()) |ch| {
            for (ch.entities(), ch.slice(comps.Breakable)) |be, *w| {
                const wi = bit_index;
                bit_index += 1;
                if (w.hp <= 0) continue;
                const mask = @as(u32, 1) << wi;
                if (p.swing_hits.breakables & mask == 0 and
                    r.intersects(w.rect))
                {
                    p.swing_hits.breakables |= mask;
                    g.hitBreakable(be, w);
                    landed = true;
                }
            }
        }
        // Down strikes also bounce off crystal spikes.
        if (p.attack_dir.eql(Vec2.down) and !p.swing_hits.hazard) {
            var hit = g.world.query(.{comps.Hazard}).chunks();
            while (hit.next()) |ch| {
                for (ch.slice(comps.Hazard)) |h| {
                    if (r.intersects(h.rect)) {
                        p.swing_hits.hazard = true;
                        g.sparks(v2(k.pos().x, h.rect.pos.y), 0);
                        g.sfx("hit", 0);
                        landed = true;
                        break;
                    }
                }
                if (p.swing_hits.hazard) break;
            }
        }
        return landed;
    }

    pub fn onEnemyDown(g: *Game, en: *Enemy, at_feet: Vec2) void {
        g.shake(0.3);
        const at = at_feet.add(v2(0, -enemy_mod.data(en.kind).size.y * 0.5));
        g.emit(.{
            .one_shot = true,
            .amount = 26,
            .lifetime = 0.7,
            .explosiveness = 0.95,
            .spread = 180,
            .vel_min = 120,
            .vel_max = 380,
            .gravity = v2(0, 300),
            .damping_min = 120,
            .damping_max = 220,
            .scale_min = 2,
            .scale_max = 5,
            .ramp = .{ .{ .at = 0, .c = Color.rgba(1.0, 0.7, 0.35, 1.0) }, .{ .at = 1, .c = Color.rgba(0.4, 0.4, 0.5, 0.0) }, .{ .at = 1, .c = Color.transparent } },
            .z = 4,
        }, at);
        g.hero().h.gainEmber(g, 1.5);
        g.sfx("kill", -4.0);
    }

    // ------------------------------------------------------------------ heal &
    // secrets

    pub fn healCharge(g: *Game, at_feet: Vec2, k: f32) void {
        g.world.get(comps.Light, g.heal_e).?.energy = k * 1.6;
        if (k > 0 and g.rng.randf() < 0.5) {
            g.emit(.{
                .one_shot = true,
                .amount = 3,
                .lifetime = 0.35,
                .shape = .{ .sphere = 46 },
                .radial_min = -400,
                .radial_max = -300,
                .gravity = .{},
                .scale_min = 2,
                .scale_max = 3.5,
                .color = Color.rgba(1.0, 0.65, 0.3, 0.9),
            }, at_feet.add(v2(0, -40)));
        }
    }

    pub fn healDone(g: *Game, at_feet: Vec2) void {
        g.sfx("heal", 0);
        g.shake(0.15);
        g.sparks(at_feet.add(v2(0, -40)), 0);
        g.world.get(comps.Light, g.heal_e).?.energy = 0;
    }

    fn buildBreakables(g: *Game) void {
        for (level.BREAKABLES) |b| {
            const r = level.rpx(b);
            _ = g.world.spawn(.{
                Transform2D{ .pos = r.center() },
                Body2D{ .kind = .static },
                Collider{ .shape = .{ .box = r.size.scale(0.5) }, .layer = .world },
                comps.Solid{ .rect = r },
                comps.Breakable{ .rect = r },
            });
        }
    }

    fn hitBreakable(g: *Game, be: ecs.Entity, w: *comps.Breakable) void {
        w.hp -= 1;
        w.dmg = 4 - w.hp;
        g.sfx("rock", 0);
        g.shake(0.25);
        g.dust(w.rect.center(), 10);
        if (w.hp <= 0) {
            g.destroyLater(be);
            g.sfx("collapse", 0);
            g.shake(0.5);
            for (0..4) |_| g.dust(w.rect.pos.add(v2(g.rng.randf() *
                w.rect.size.x, g.rng.randf() * w.rect.size.y)), 8);
            g.toast("A hidden hollow", 2.5);
            g.tweens.to(&g.veil_a, 0, 0.8, 0);
        }
    }

    pub fn breakablesLeft(g: *Game) usize {
        var n: usize = 0;
        var it = g.world.query(.{comps.Breakable}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(comps.Breakable)) |b| {
                if (b.hp > 0) n += 1;
            }
        }
        return n;
    }

    fn buildSecret(g: *Game) void {
        const p = level.px(level.VESSEL_POS);
        const sp = makeSprite("art/props/relic.png", p, 0.6, 1);
        var s = sp.s;
        s.modulate = Color.rgb(1.3, 1.1, 1.0);
        _ = g.world.spawn(.{ sp.t, s, comps.Pickup{ .kind = .vessel } });
        _ = g.spawnLight(p.add(v2(0, -26)), Color.hex("ffb36b"), 0.9, 0.9);
    }

    pub fn takeVessel(g: *Game, ent: ecs.Entity) void {
        g.destroyLater(ent);
        const h = g.hero().h;
        h.max_hp += 1;
        h.healFull();
        g.sfx("relic", 0);
        g.shake(0.3);
        g.say(&VESSEL, .none);
    }

    // ------------------------------------------------------------------ camera & fx

    /// Courier's world: x from -8 to 161 tiles, y from -14 to 44 tiles. The view never leaves it.
    const CAM_LIMITS = Rect.r(-8 * T, -14 * T, 169 * T, 58 * T);

    /// `level.CAM_AREAS` as camera regions. In the shaft the view is free vertically and looks half
    /// as far up or down as elsewhere.
    const CAM_REGIONS = blk: {
        var r: [level.CAM_AREAS.len]camera.Region = undefined;
        for (level.CAM_AREAS, 0..) |a, i| {
            r[i] = .{
                .rect = level.rpx(a.r),
                .free_y = a.name == .shaft,
                .offset_scale = if (a.name == .shaft) v2(1, 0.5) else Vec2.one,
            };
        }
        break :blk r;
    };

    /// The hero looks 150 px up, or 40 px down while falling faster than 600 px/s.
    const LOOK_UP: f32 = -150.0;
    const LOOK_DOWN_WHEN_FALLING: f32 = 40.0;

    /// Spawns the title camera, the gameplay camera and the anchor the title camera glides to.
    /// Returns where the title camera starts (the view centre, inside the world limits).
    fn buildCameras(g: *Game, at: Vec2) Vec2 {
        const w = &g.world;
        const half = v2(gfx.view_w * 0.5, gfx.view_h * 0.5);
        const cam0 = camera.Confiner.clampInto(CAM_LIMITS, at, half);
        const title_pos = v2(24.0 * T, 6.6 * T);
        g.cam_anchor = w.spawn(.{Transform2D{ .pos = title_pos }});
        g.cam_title = w.spawn(.{
            Transform2D{ .pos = cam0 },
            camera.Camera2D{ .priority = 10 },
            camera.Follow{ .target = g.cam_anchor, .damping = .{ .lerp_per_second = 6 } },
            camera.Confiner{ .limits = CAM_LIMITS },
        });
        g.cam_main = w.spawn(.{
            Transform2D{ .pos = cam0 },
            camera.Camera2D{},
            camera.Follow{ .target = g.hero_e, .offset = v2(0, LOOK_UP), .damping = .{ .lerp_per_second = 6 } },
            camera.LookAhead{ .distance = 90, .min_speed = 40, .rate = 2.5 },
            camera.Confiner{ .clamp = .target, .regions = &CAM_REGIONS, .limits = CAM_LIMITS, .probe_offset = v2(0, -20) },
            camera.Shake{},
        });
        camera.snapCamera(w, g.cam_main);
        return cam0;
    }

    /// Hard reset of the gameplay camera (start, respawn): it jumps to `look_up` px above the hero and
    /// the view cuts to it.
    fn snapCamera(g: *Game, look_up: f32) void {
        const follow = g.world.get(camera.Follow, g.cam_main).?;
        follow.offset.y = look_up;
        camera.snap(&g.world);
        follow.offset.y = LOOK_UP;
    }

    /// Before the world update: tells the cameras what only the game knows. The camera systems run
    /// in `.post_update` and use it the same tick.
    fn driveCamera(g: *Game) void {
        const w = &g.world;
        if (g.state == .title) {
            // The title camera glides to a point that slowly sweeps along the street.
            w.get(Transform2D, g.cam_anchor).?.pos = v2((24.0 + 20.0 * @sin(g.real_t * 0.035)) * T, 6.6 * T);
            return;
        }
        const p = g.hero();
        w.get(camera.Facing, g.hero_e).?.dir = p.h.facing;
        w.get(camera.Follow, g.cam_main).?.offset.y = if (p.vel().y > 600.0) LOOK_DOWN_WHEN_FALLING else LOOK_UP;
    }

    pub fn shake(g: *Game, amount: f32) void {
        camera.addTrauma(&g.world, amount);
    }

    pub fn hitstop(g: *Game, t: f32) void {
        app.time_scale = 0.05;
        g.tweens.callReal(t, g.cb(.hitstop_end));
    }

    pub fn flashScreen(g: *Game) void {
        const a = alloc.create(f32) catch return;
        a.* = 0.35;
        g.flashes.append(alloc, a) catch return;
        g.tweens.to(a, 0, 0.25, 0);
    }

    pub fn emit(g: *Game, params: fx.ParticleParams, at: Vec2) void {
        g.spawnLater(.{comps.Emitter.create(params, at, g.rng.randi())});
    }

    pub fn dust(g: *Game, at: Vec2, n: u32) void {
        g.emit(.{ .one_shot = true, .amount = n, .lifetime = 0.45, .explosiveness = 1, .direction = v2(0, -1), .spread = 80, .vel_min = 40, .vel_max = 110, .gravity = v2(0, 200), .scale_min = 3, .scale_max = 6, .color = Color.rgba(0.75, 0.75, 0.78, 0.6) }, at);
    }

    pub fn sparks(g: *Game, at: Vec2, dir: f32) void {
        g.emit(.{ .one_shot = true, .amount = 12, .lifetime = 0.3, .explosiveness = 1, .direction = v2(dir, -0.3), .spread = 35, .vel_min = 220, .vel_max = 480, .gravity = v2(0, 600), .scale_min = 2, .scale_max = 4, .color = Color.rgb(1.0, 0.85, 0.6), .z = 4 }, at);
    }

    // ------------------------------------------------------------------ audio

    fn loadAudio(g: *Game) void {
        audio.setBusDb(.music, -5.0);
        audio.setBusDb(.ambience, -9.0);
        audio.setBusDb(.sfx, -3.0);
        // Sound names are the file names minus the trailing _N variant index.
        const names = [_][]const u8{ "blip", "checkpoint", "clang", "cloth", "collapse", "death", "ember", "enemy_swing", "grapple", "heal", "hit", "hurt", "jump", "kill", "land", "relic", "rock", "slash", "step" };
        for (names) |n| {
            var list: std.ArrayList(*audio.Sound) = .empty;
            var i: usize = 0;
            while (i < 16) : (i += 1) {
                var buf: [96]u8 = undefined;
                const rel = std.fmt.bufPrint(&buf, "audio/sfx/{s}_{d}.wav", .{ n, i }) catch unreachable;
                if (e.audio.loadWav(rel)) |s| list.append(alloc, s) catch {} else if (i > 0) break;
            }
            if (list.items.len > 0) g.sounds.put(alloc, n, list) catch {};
        }
        g.ui.menu.applySettings(g);
    }

    pub fn sfx(g: *Game, n: []const u8, vol_db: f32) void {
        const list = g.sounds.get(n) orelse return;
        // The same sound twice within 40 ms reads as one louder sound, not two.
        const now: f64 = g.real_t;
        if (g.sfx_cooldown.get(n)) |t| if (now - t < 0.040) return;
        g.sfx_cooldown.put(alloc, n, now) catch {};
        const s = list.items[g.rng.below(list.items.len)];
        _ = audio.play(s, vol_db, g.rng.range(0.95, 1.05));
    }

    fn streamFor(which: []const u8) ?*audio.StreamData {
        const S = struct {
            var cache: std.StringHashMapUnmanaged(*audio.StreamData) = .empty;
        };
        if (S.cache.get(which)) |s| return s;
        var buf: [96]u8 = undefined;
        const rel = std.fmt.bufPrint(&buf, "audio/music/{s}.mp3", .{which}) catch return null;
        const s = audio.loadStream(rel) orelse return null;
        S.cache.put(alloc, alloc.dupe(u8, which) catch return null, s) catch {};
        return s;
    }

    pub fn musicPlay(g: *Game, which_in: []const u8) void {
        var which = which_in;
        if (std.mem.eql(u8, which, "calm")) which = "title";
        if (std.mem.eql(u8, which, "alarm")) which = "escape";
        if (std.mem.eql(u8, which, g.music_now)) return;
        const st = streamFor(which) orelse return;
        g.music_now = which;
        const old = g.music_cur;
        const new = 1 - old;
        g.music_cur = new;
        audio.streamStart(new, st, .music);
        g.music_db[new] = -40;
        g.tweens.cancelTarget(&g.music_db[new]);
        g.tweens.cancelTarget(&g.music_db[old]);
        g.tweens.to(&g.music_db[new], 0, 2.5, 0);
        g.tweens.to(&g.music_db[old], -80, 2.5, 0);
        g.tweens.call(2.5, g.cb(if (old == 0) .music_stop_a else .music_stop_b));
    }

    fn updateAudio(g: *Game, mine_k: f32) void {
        audio.streamSetDb(0, g.music_db[0]);
        audio.streamSetDb(1, g.music_db[1]);
        if (g.state == .title) return;
        if (!g.amb_started) {
            g.amb_started = true;
            if (streamFor("amb_outpost")) |s| audio.streamStart(2, s, .ambience);
            if (streamFor("amb_mine")) |s| audio.streamStart(3, s, .ambience);
        }
        audio.streamSetDb(2, m.linearToDb(@max(1.0 - mine_k, 0.001)));
        audio.streamSetDb(3, m.linearToDb(@max(mine_k, 0.001)));
        audio.reverb.wet = m.lerp(0.06, 0.24, mine_k);
        audio.reverb.room = m.lerp(0.4, 0.8, mine_k);
        if (!g.alarm and !g.flags.finale) g.musicPlay(if (mine_k > 0.6) "mine" else "outpost");
    }

    pub fn render(g: *Game, alpha: f32) void {
        render_mod.draw(g, alpha);
        ui.draw(g);
    }
};
