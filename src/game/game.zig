//! Chapter I: builds the world from Level, runs the story, camera, HUD state and effects.
//! Port of game/scripts/game.gd. Rendering lives in render.zig, HUD and menus in ui.zig.
const std = @import("std");
const e = @import("engine");
const m = e.math;
const gfx = e.gfx;
const audio = e.audio;
const fx = e.fx;
const app = e.app;
const controls = @import("controls.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const player_mod = @import("player.zig");
const Player = player_mod.Player;
const enemy_mod = @import("enemy.zig");
const Enemy = enemy_mod.Enemy;
const Terrain = @import("terrain.zig").Terrain;
const Foreground = @import("foreground.zig").Foreground;
const ui = @import("ui.zig");
const render_mod = @import("render.zig");
const alloc = e.fileio.alloc;
const prof = e.profiler;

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

pub const SceneLight = struct {
    pos: Vec2,
    color: Color,
    energy: f32,
    size: f32,
    shadow: f32 = 0,
    on_player: bool = false,
    alive: bool = true,
};

pub const SpriteInst = struct {
    tex: *gfx.Texture,
    pos: Vec2, // top-left, Godot Sprite2D with centered = false
    scale: f32,
    z: i32,
    flip: bool = false,
    modulate: Color = .white,
    alive: bool = true,
};

pub const Checkpoint = struct {
    pos: Vec2,
    sprite: ?usize = null,
    light: ?usize = null,
    active: bool = false,
};

pub const Plank = struct {
    pos: Vec2,
    w: f32,
    color: Color,
    delay: f32 = 0,
    t: f32 = 0,
    drop: Vec2 = .{},
    rot: f32 = 0,
    falling: bool = false,
};

pub const Rock = struct { p: Vec2, vy: f32 = 0, warn: f32 = 0.7, r: f32 };

pub const Breakable = struct { rect: Rect, hp: i32 = 4, body: e.physics2d.BodyId, alive: bool = true, dmg: i32 = 0 };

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

/// Fixed random seed for reproducible runs (--seed=N); time-based otherwise, like randomize().
pub var seed_override: ?u64 = null;

pub const Game = struct {
    rng: m.Rng,
    phys: e.physics2d.World,
    player: Player = undefined,
    enemies: std.ArrayList(*Enemy) = .empty,
    next_enemy_id: u32 = 1,
    ally_ids: [2]u32 = .{ 0, 0 },
    terrain: Terrain = .{},
    fg: Foreground = .{},
    tweens: fx.Tweens = .{},

    solids: std.ArrayList(Rect) = .empty,
    hazards: std.ArrayList(Rect) = .empty,
    occluders: std.ArrayList(Rect) = .empty,
    checkpoints: std.EnumArray(level.CheckpointId, Checkpoint) = .initFill(.{ .pos = .{} }),
    current_cp: level.CheckpointId = .yard,
    rings: std.ArrayList(Vec2) = .empty,
    bridge_ring: ?usize = null,
    lights: std.ArrayList(SceneLight) = .empty,
    sprites: std.ArrayList(SpriteInst) = .empty,
    npc_sprite: std.EnumArray(level.NpcId, usize) = .initFill(0),
    flicker: std.ArrayList(usize) = .empty,
    hero_light: usize = 0,
    heal_glow: ?usize = null,
    flags: Flags = .{},
    state: State = .title,
    deaths: i32 = 0,
    play_time: f32 = 0,
    relic: ?usize = null,
    relic_t: f32 = 0,
    vessel: ?usize = null,
    alarm: bool = false,
    alarm_t: f32 = 0,
    real_t: f32 = 0,

    // camera
    cam_target: Vec2 = .{},
    cam_smooth: Vec2 = .{},
    cam_prev: Vec2 = .{},
    cam_offset: Vec2 = .{},
    trauma: f32 = 0,
    look_ahead: f32 = 0,
    shake_seed: f32 = 0,
    shake_enabled: bool = true,
    mine_k: f32 = 0,

    // bridge, secrets, hazards
    bridge_body: ?e.physics2d.BodyId = null,
    bridge_rect: Rect = .{},
    planks: std.ArrayList(Plank) = .empty,
    bridge_gone: bool = false,
    breakables: std.ArrayList(Breakable) = .empty,
    veil_a: f32 = 1,
    rocks: std.ArrayList(Rock) = .empty,
    rock_t: f32 = 0,

    // particles
    motes: fx.Emitter = undefined,
    emitters: std.ArrayList(*fx.Emitter) = .empty,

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
        g.* = .{ .rng = m.Rng.init(seed_override orelse e.fileio.timeSeed()), .phys = e.physics2d.World.create() };
        g.lights.ensureTotalCapacity(alloc, 256) catch @panic("oom");
        g.sprites.ensureTotalCapacity(alloc, 256) catch @panic("oom");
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
        for (g.enemies.items) |en| alloc.destroy(en);
        g.enemies.deinit(alloc);
        for (g.emitters.items) |em| {
            em.deinit();
            alloc.destroy(em);
        }
        g.emitters.deinit(alloc);
        g.motes.deinit();
        for (0..audio.MAX_STREAMS) |i| audio.streamStop(i);
        g.phys.destroy();
    }

    // ------------------------------------------------------------------ world

    fn buildTerrain(g: *Game) void {
        for (level.SOLIDS) |s| {
            const r = level.rpx(s.r);
            g.solids.append(alloc, r) catch @panic("oom");
            const one_way = s.region == .plank or s.region == .beam;
            _ = g.phys.addBox(r, one_way);
            if (!one_way) g.occluders.append(alloc, r.grow(-6.0)) catch @panic("oom");
        }
        for (level.HAZARDS) |h| g.hazards.append(alloc, level.rpx(h)) catch @panic("oom");
        g.buildBridge();
        g.buildBreakables();
        g.terrain = Terrain.setup();
    }

    fn buildBridge(g: *Game) void {
        const r = level.rpx(level.BRIDGE);
        g.bridge_rect = r;
        g.solids.append(alloc, r) catch @panic("oom");
        g.bridge_body = g.phys.addBox(r, false);
        const n: usize = @intFromFloat(r.size.x / 22.0);
        const nf: f32 = @floatFromInt(n);
        for (0..n) |k| {
            const kf: f32 = @floatFromInt(k);
            g.planks.append(alloc, .{
                .pos = v2(r.pos.x + kf * (r.size.x / nf), r.pos.y),
                .w = r.size.x / nf - 3.0,
                .color = if (k % 2 == 0) Color.hex("6b5a49") else Color.hex("5d4e40"),
            }) catch @panic("oom");
        }
    }

    fn collapseBridge(g: *Game) void {
        g.removeSolid(g.bridge_rect);
        if (g.bridge_body) |b| g.phys.removeBody(b);
        g.bridge_body = null;
        g.bridge_gone = true;
        g.shake(0.8);
        g.sfx("collapse", 0);
        for (g.planks.items) |*pl| {
            pl.falling = true;
            pl.delay = g.rng.range(0, 0.35);
            pl.drop = v2(g.rng.range(-30, 30), 420);
            pl.rot = g.rng.range(-2, 2);
        }
        g.bridge_ring = g.rings.items.len;
        g.rings.append(alloc, level.px(level.BRIDGE_RING)) catch @panic("oom");
    }

    fn removeSolid(g: *Game, r: Rect) void {
        for (g.solids.items, 0..) |s, i| {
            if (s.eql(r)) {
                _ = g.solids.orderedRemove(i);
                return;
            }
        }
    }

    pub fn isSolidPoint(g: *const Game, p: Vec2) bool {
        for (g.solids.items) |r| if (r.hasPoint(p)) return true;
        return false;
    }

    /// Godot _sprite(): bottom-centred placement with the 0.8 art scale.
    fn sprite(g: *Game, rel: []const u8, at: Vec2, scale_k: f32, z: i32) usize {
        const tex = gfx.texture(rel);
        const k = 0.8 * scale_k;
        const sz = tex.size().scale(k);
        g.sprites.append(alloc, .{ .tex = tex, .pos = at.sub(v2(sz.x * 0.5, sz.y - 4)), .scale = k, .z = z }) catch @panic("oom");
        return g.sprites.items.len - 1;
    }

    pub fn light(g: *Game, at: Vec2, color: Color, energy: f32, size: f32) usize {
        g.lights.append(alloc, .{ .pos = at, .color = color, .energy = energy, .size = size }) catch @panic("oom");
        return g.lights.items.len - 1;
    }

    fn buildProps(g: *Game) void {
        for (level.CHECKPOINTS) |c| {
            const p = level.px(c.p);
            var cp = Checkpoint{ .pos = p, .active = c.id == .yard };
            if (!c.hidden) {
                cp.sprite = g.sprite("art/props/lantern.png", p, 1.3, -2);
                cp.light = g.light(p.add(v2(18, -78)), Color.hex("ffb36b"), 0.5, 1.2);
            }
            g.checkpoints.set(c.id, cp);
        }
        if (g.checkpoints.get(.yard).light) |li| g.lights.items[li].energy = 1.1;
        for (level.RINGS) |r| g.rings.append(alloc, level.px(r)) catch @panic("oom");
        // Mine crystals: light pools and decoration.
        for ([_]f32{ 83.0, 100.8, 102.6, 104.6, 117.0, 152.0 }) |x| {
            const y: f32 = if (x < 100 or x > 106) 34.0 else 38.0;
            _ = g.sprite("art/props/crystal.png", level.px(v2(x, y)), if (y == 38.0) 0.9 else 1.1, -1);
            _ = g.light(level.px(v2(x, y - 0.6)), Color.hex("7fe7ff"), 0.6, 1.4);
        }
        // Shelter lanterns.
        for ([_]f32{ 134.0, 139.0, 146.0, 150.0 }) |x| _ = g.light(level.px(v2(x, 31.0)), Color.hex("ffb36b"), 0.75, 1.5);
        g.buildDressing();
        g.buildSecret();
    }

    fn buildDressing(g: *Game) void {
        for (level.PROPS) |d| {
            var buf: [96]u8 = undefined;
            const tex = gfx.texture(std.fmt.bufPrint(&buf, "art/props/{s}.png", .{d.art}) catch unreachable);
            const base = level.px(v2(d.x, d.y));
            const hang = std.mem.endsWith(u8, d.art, "banner") or std.mem.endsWith(u8, d.art, "curtain");
            g.sprites.append(alloc, .{ .tex = tex, .pos = base.sub(v2(tex.w * 0.5, if (hang) 0 else tex.h - 6.0)), .scale = 1.0, .z = -2, .flip = d.flip }) catch @panic("oom");
            if (std.mem.endsWith(u8, d.art, "lamp")) {
                const lx: f32 = if (!d.flip) 16.0 else -16.0;
                const l = g.light(base.add(v2(lx, -118)), Color.hex("ffbf73"), 0.9, 1.7);
                g.lights.items[l].shadow = 0.7;
                g.flicker.append(alloc, l) catch @panic("oom");
            } else if (std.mem.endsWith(u8, d.art, "support")) {
                g.flicker.append(alloc, g.light(base.add(v2(0, -78)), Color.hex("ffb36b"), 0.7, 1.2)) catch @panic("oom");
            } else if (std.mem.indexOf(u8, d.art, "crystal") != null) {
                _ = g.light(base.add(v2(0, -30)), Color.hex("7fe7ff"), 0.55, 1.3);
            }
        }
    }

    fn buildEntities(g: *Game) void {
        g.player = Player.create(level.px(level.START));
        const eye = g.light(v2(6, -52), Color.hex("ff9a3c"), 0.35, 0.4);
        g.lights.items[eye].on_player = true;
        // A barely-there halo so the hero can be found in the dark; it lights the world, not the hero.
        g.hero_light = g.light(v2(0, -44), Color.rgb(1.0, 0.9, 0.78), 0.2, 3.4);
        g.lights.items[g.hero_light].on_player = true;
        g.lights.items[g.hero_light].shadow = 0.85;

        g.cam_target = g.player.pos().add(v2(0, -120));
        g.resetCamera();

        for (level.ENEMIES) |sp| {
            const en = g.spawnEnemy(sp.kind, sp.p, sp.range, true);
            if (sp.kind == .rebel) {
                en.barks_aggro = &.{ "Imperial dog!", "Not one step further!", "You won't take the mine!" };
                en.barks_down = &.{ "...our families...", "Please... the shelter...", "They're only children..." };
            }
        }
        for (level.TROOPERS, 0..) |sp, i| {
            const tr = g.spawnEnemy(.trooper, sp.p, sp.range, false);
            g.ally_ids[i] = tr.id;
        }
        for (level.NPCS) |n| {
            const si = g.sprite(n.art, level.px(n.p), n.scale, -1);
            g.npc_sprite.set(n.id, si);
        }
        g.motes = fx.Emitter.create(.{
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
        }, g.cam_smooth, g.rng.randi());
    }

    pub fn spawnEnemy(g: *Game, kind: level.EnemyKind, tile_pos: Vec2, range: f32, hostile: bool) *Enemy {
        const en = alloc.create(Enemy) catch @panic("oom");
        en.* = Enemy.create(g.next_enemy_id, kind, level.px(tile_pos));
        g.next_enemy_id += 1;
        en.patrol_range = range * T;
        en.hostile = hostile;
        g.enemies.append(alloc, en) catch @panic("oom");
        return en;
    }

    fn enemyById(g: *Game, id: u32) ?*Enemy {
        for (g.enemies.items) |en| if (en.id == id and !en.freed) return en;
        return null;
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
        return .{ .f = onAction, .ctx = g, .arg = @intFromEnum(a) };
    }

    fn onAction(ctx: *anyopaque, arg: u32) void {
        const g: *Game = @ptrCast(@alignCast(ctx));
        switch (@as(Action, @enumFromInt(arg))) {
            .area_outpost => g.areaTitle("Veyra Outpost", "a mining colony of the Throne"),
            .mine_toast => g.toast("In the air, hold S and Strike to bounce off enemies and crystals.", 5.0),
            .collapse_bridge => g.collapseBridge(),
            .end_ready => g.end_ready = true,
            .respawn => {
                g.player.respawn(g.checkpoints.get(g.current_cp).pos.add(v2(40, -4)));
                g.cam_target = g.player.pos().add(v2(0, -120));
                g.resetCamera();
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
        g.player.frozen = true;
    }

    pub fn startGame(g: *Game) void {
        if (g.ui.menu.mode != .hidden) g.ui.menu.hide(g);
        g.cam_target = g.player.pos().add(v2(0, -150));
        g.resetCamera();
        g.hudVisible(true);
        g.state = .play;
        g.tweens.to(&g.fade_a, 0, 1.2, 0);
        g.player.frozen = false;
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
        g.player.frozen = true;
        g.nextLine();
    }

    fn nextLine(g: *Game) void {
        if (g.dlg_i >= g.dlg_queue.len) {
            g.dlg_open = false;
            g.state = .play;
            g.player.frozen = false;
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

    fn zone(g: *const Game, id: level.ZoneId) bool {
        return level.rpx(level.ZONES[@intFromEnum(id)]).hasPoint(g.player.pos().add(v2(0, -10)));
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
        if (f.escape and !f.escape_cp and g.player.pos().y < 10.5 * T and g.player.pos().x < 78.0 * T) {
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
        g.relic = g.sprite("art/props/relic.png", level.px(level.RELIC_POS), 0.85, 1);
        g.relic_t = 0;
        _ = g.light(level.px(level.RELIC_POS).add(v2(0, -30)), Color.hex("ff9a3c"), 1.2, 1.0);
    }

    fn takeRelic(g: *Game) void {
        g.sprites.items[g.relic.?].alive = false;
        g.relic = null;
        g.player.has_grapple = true;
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
            tr.barks_aggro = &.{ "The courier's alive! Finish it!", "Orders, Courier. Hold still." };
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
        g.player.frozen = true;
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
                if (g.dlg_visible >= e.text.richCharCount(g.currentLine().?.text)) g.dlg_visible = -1;
            }
            if (controls.map.justPressed(.confirm) or controls.map.justPressed(.interact)) g.dialogAdvance();
        } else if (g.state == .end and controls.map.justPressed(.confirm) and g.end_ready) {
            g.reload_requested = true;
            return;
        }
        if (g.state == .play) {
            const zs = prof.zone("game.story");
            defer zs.end();
            if (!g.flags.heal_hint and g.player.ember >= player_mod.HEAL_COST) {
                g.flags.heal_hint = true;
                g.toast("Your ember glows. Hold  F  (Q · B) while standing to heal.", 5.0);
            }
            g.story();
            g.checkCheckpoints();
            g.checkHazards();
            if (g.relic) |ri| {
                const rp = g.sprites.items[ri].pos.add(v2(0, g.relicBob()));
                if (g.player.pos().dist(rp.add(v2(60, 60))) < 90.0) g.takeRelic();
            }
            if (g.vessel != null and g.player.pos().dist(level.px(level.VESSEL_POS)) < 60.0) g.takeVessel();
        }
        g.updatePrompt();
        const zc = prof.zone("game.camera");
        g.updateCamera(delta);
        zc.end();
        g.updateWorldState();
        if (g.toast_t > 0) g.toast_t -= delta;
        if (g.alarm and @mod(@as(i64, @intFromFloat(g.alarm_t * 10)), 37) == 0 and g.rng.randf() < 0.3) g.shake(0.15);
        g.updateRocks(delta);
        for (g.flicker.items, 0..) |li, i| {
            const fi: f32 = @floatFromInt(i);
            g.lights.items[li].energy = 0.8 + 0.12 * @sin(g.alarm_t * 7.0 + fi * 1.7) + 0.06 * @sin(g.alarm_t * 17.0 + fi);
        }

        // Children: the hero, then every enemy (scene-tree order).
        const zp = prof.zone("game.player");
        g.player.physicsTick(g, delta);
        zp.end();
        const ze = prof.zone("game.enemies");
        var i: usize = 0;
        while (i < g.enemies.items.len) : (i += 1) g.enemies.items[i].physicsTick(g, delta);
        i = 0;
        while (i < g.enemies.items.len) {
            if (g.enemies.items[i].freed) {
                alloc.destroy(g.enemies.items[i]);
                _ = g.enemies.orderedRemove(i);
            } else i += 1;
        }
        ze.end();

        // Camera2D (physics process) smooths after the bodies moved.
        const zc2 = prof.zone("game.camera");
        g.smoothCamera(delta);
        zc2.end();
        const zpa = prof.zone("game.particles");
        g.updateParticles(delta);
        g.updatePlanks(delta);
        zpa.end();
        if (g.relic != null) g.relic_t += delta;
        const zt = prof.zone("game.tweens");
        g.tweens.update(delta, real_dt);
        zt.end();
        prof.counter("enemies", g.enemies.items.len);
        prof.counter("lights", g.lights.items.len);
        prof.counter("particles", g.liveParticles());
    }

    fn relicBob(g: *const Game) f32 {
        const ph = @mod(g.relic_t, 1.8);
        const k = if (ph < 0.9) ph / 0.9 else 1.0 - (ph - 0.9) / 0.9;
        return -10.0 * (-(@cos(m.PI * k) - 1.0) * 0.5);
    }

    pub fn relicDrawPos(g: *const Game) ?Vec2 {
        const ri = g.relic orelse return null;
        return g.sprites.items[ri].pos.add(v2(0, g.relicBob()));
    }

    fn updatePlanks(g: *Game, delta: f32) void {
        if (!g.bridge_gone) return;
        for (g.planks.items) |*pl| {
            if (pl.delay > 0) {
                pl.delay -= delta;
                continue;
            }
            pl.t = @min(pl.t + delta, 0.9);
        }
    }

    fn liveParticles(g: *const Game) u32 {
        var n: u32 = g.motes.live;
        for (g.emitters.items) |em| n += em.live;
        return n;
    }

    fn updateParticles(g: *Game, delta: f32) void {
        g.motes.pos = g.cam_smooth.add(g.cam_offset);
        g.motes.update(delta);
        var i: usize = 0;
        while (i < g.emitters.items.len) {
            const em = g.emitters.items[i];
            em.update(delta);
            if (!em.alive()) {
                em.deinit();
                alloc.destroy(em);
                _ = g.emitters.orderedRemove(i);
            } else i += 1;
        }
    }

    /// Per-tick parts of _update_parallax that affect gameplay state (lights, audio, post).
    fn updateWorldState(g: *Game) void {
        const cam = g.cam_smooth.add(g.cam_offset);
        g.mine_k = m.clamp01((cam.y - level.MINE_TOP_Y * T) / (4.0 * T) + 0.5);
        g.lights.items[g.hero_light].energy = m.lerp(0.14, 0.42, g.mine_k);
        g.updateAudio(g.mine_k);
    }

    fn updateRocks(g: *Game, delta: f32) void {
        const pp = g.player.pos();
        const in_mine = pp.y > 25.0 * T and pp.x > 83.0 * T;
        if (g.alarm and in_mine and g.state == .play) {
            g.rock_t -= delta;
            if (g.rock_t <= 0) {
                g.rock_t = g.rng.range(0.9, 1.6);
                const x = pp.x + g.player.facing * g.rng.range(60, 260) + g.rng.range(-60, 60);
                const ceil_y: f32 = if (x > 109.0 * T) 27.0 * T else 24.0 * T;
                g.rocks.append(alloc, .{ .p = v2(x, ceil_y), .r = g.rng.range(10, 17) }) catch @panic("oom");
            }
        }
        var i: usize = 0;
        while (i < g.rocks.items.len) {
            const r = &g.rocks.items[i];
            if (r.warn > 0) {
                r.warn -= delta;
                i += 1;
                continue;
            }
            r.vy = @min(r.vy + 2200.0 * delta, 1100.0);
            r.p.y += r.vy * delta;
            const rr = Rect{ .pos = r.p.sub(v2(r.r, r.r)), .size = v2(r.r * 2, r.r * 2) };
            if (g.player.hurtRect().intersects(rr)) {
                const p = r.p;
                _ = g.rocks.orderedRemove(i);
                g.player.hurt(g, 1, p.x);
                g.dust(p, 6);
            } else if (g.isSolidPoint(r.p.add(v2(0, r.r))) or r.p.y > 45.0 * T) {
                const p = r.p.add(v2(0, r.r));
                _ = g.rocks.orderedRemove(i);
                g.dust(p, 8);
                g.sfx("rock", 0);
            } else i += 1;
        }
    }

    fn updatePrompt(g: *Game) void {
        var t: []const u8 = "";
        if (g.state == .play and g.player.has_grapple and g.player.anchor == null) {
            const o = g.player.pos().add(player_mod.CHEST);
            for (g.rings.items) |r| {
                if (r.dist(o) < player_mod.GRAPPLE_RANGE and r.y < o.y - 10.0) {
                    t = "[K]  Scarf hook";
                    break;
                }
            }
        }
        g.prompt = t;
    }

    fn checkCheckpoints(g: *Game) void {
        for (std.enums.values(level.CheckpointId)) |id| {
            const c = g.checkpoints.getPtr(id);
            if (c.sprite == null) continue;
            if (g.player.pos().dist(c.pos) < 70.0) {
                if (!c.active) {
                    g.activateCheckpoint(id);
                } else if (g.current_cp != id) {
                    g.current_cp = id;
                    g.player.healFull();
                }
            }
        }
    }

    fn activateCheckpoint(g: *Game, id: level.CheckpointId) void {
        const c = g.checkpoints.getPtr(id);
        c.active = true;
        g.current_cp = id;
        g.player.healFull();
        if (c.light) |li| {
            g.tweens.to(&g.lights.items[li].energy, 1.2, 0.5, 0);
            g.sfx("checkpoint", 0);
            g.toast("Lantern lit", 1.6);
        }
    }

    fn checkHazards(g: *Game) void {
        const hr = g.player.hurtRect();
        for (g.hazards.items) |h| {
            if (hr.intersects(h)) {
                g.player.hurt(g, 1, g.player.pos().x);
                if (!g.player.dead) {
                    g.player.mv.pos = g.player.last_safe.add(v2(0, -4));
                    g.player.mv.velocity = .{};
                }
                return;
            }
        }
        if (g.player.pos().y > 46 * T) {
            g.player.mv.pos = g.player.last_safe;
            g.player.mv.velocity = .{};
        }
    }

    pub fn onPlayerDied(g: *Game) void {
        g.deaths += 1;
        g.sfx("death", 0);
        g.tweens.to(&g.fade_a, 1.0, 0.5, 0.6);
        g.tweens.call(1.1, g.cb(.respawn));
        g.tweens.to(&g.fade_a, 0.0, 0.6, 1.1);
    }

    pub fn playerAttack(g: *Game, p: *Player) bool {
        const r = p.attackRect();
        var landed = false;
        for (g.enemies.items) |en| {
            if (!en.in_group or en.freed) continue;
            if (p.swing_hits.has(en.id) or !en.hostile) continue;
            if (r.intersects(en.hurtRect())) {
                p.swing_hits.add(en.id);
                en.takeHit(g, p.pos().x);
                p.gainEmber(g, 1.0);
                landed = true;
            }
        }
        for (g.breakables.items, 0..) |*w, wi| {
            if (!w.alive) continue;
            const bit = @as(u32, 1) << @intCast(wi);
            if (p.swing_hits.breakables & bit == 0 and r.intersects(w.rect)) {
                p.swing_hits.breakables |= bit;
                g.hitBreakable(w);
                landed = true;
            }
        }
        // Down strikes also bounce off crystal spikes.
        if (p.attack_dir.eql(Vec2.down) and !p.swing_hits.hazard) {
            for (g.hazards.items) |h| {
                if (r.intersects(h)) {
                    p.swing_hits.hazard = true;
                    g.sparks(v2(p.pos().x, h.pos.y), 0);
                    g.sfx("hit", 0);
                    landed = true;
                    break;
                }
            }
        }
        return landed;
    }

    pub fn onEnemyDown(g: *Game, en: *Enemy) void {
        g.shake(0.3);
        const at = en.pos().add(v2(0, -enemy_mod.data(en.kind).size.y * 0.5));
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
        g.player.gainEmber(g, 1.5);
        g.sfx("kill", -4.0);
    }

    // ------------------------------------------------------------------ heal & secrets

    pub fn healCharge(g: *Game, p: *Player, k: f32) void {
        if (g.heal_glow == null) {
            const l = g.light(v2(0, -40), Color.hex("ffa04a"), 0, 1.1);
            g.lights.items[l].on_player = true;
            g.heal_glow = l;
        }
        g.lights.items[g.heal_glow.?].energy = k * 1.6;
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
            }, p.pos().add(v2(0, -40)));
        }
    }

    pub fn healDone(g: *Game, p: *Player) void {
        g.sfx("heal", 0);
        g.shake(0.15);
        g.sparks(p.pos().add(v2(0, -40)), 0);
        if (g.heal_glow) |hg| g.lights.items[hg].energy = 0;
    }

    fn buildBreakables(g: *Game) void {
        for (level.BREAKABLES) |b| {
            const r = level.rpx(b);
            const body = g.phys.addBox(r, false);
            g.solids.append(alloc, r) catch @panic("oom");
            g.breakables.append(alloc, .{ .rect = r, .body = body }) catch @panic("oom");
        }
    }

    fn hitBreakable(g: *Game, w: *Breakable) void {
        w.hp -= 1;
        w.dmg = 4 - w.hp;
        g.sfx("rock", 0);
        g.shake(0.25);
        g.dust(w.rect.center(), 10);
        if (w.hp <= 0) {
            w.alive = false;
            g.removeSolid(w.rect);
            g.phys.removeBody(w.body);
            g.sfx("collapse", 0);
            g.shake(0.5);
            for (0..4) |_| g.dust(w.rect.pos.add(v2(g.rng.randf() * w.rect.size.x, g.rng.randf() * w.rect.size.y)), 8);
            g.toast("A hidden hollow", 2.5);
            g.tweens.to(&g.veil_a, 0, 0.8, 0);
        }
    }

    pub fn breakablesLeft(g: *const Game) usize {
        var n: usize = 0;
        for (g.breakables.items) |b| {
            if (b.alive) n += 1;
        }
        return n;
    }

    fn buildSecret(g: *Game) void {
        const p = level.px(level.VESSEL_POS);
        const vi = g.sprite("art/props/relic.png", p, 0.6, 1);
        g.sprites.items[vi].modulate = Color.rgb(1.3, 1.1, 1.0);
        g.vessel = vi;
        _ = g.light(p.add(v2(0, -26)), Color.hex("ffb36b"), 0.9, 0.9);
    }

    fn takeVessel(g: *Game) void {
        g.sprites.items[g.vessel.?].alive = false;
        g.vessel = null;
        g.player.max_hp += 1;
        g.player.healFull();
        g.sfx("relic", 0);
        g.shake(0.3);
        g.say(&VESSEL, .none);
    }

    // ------------------------------------------------------------------ camera & fx

    fn resetCamera(g: *Game) void {
        g.cam_smooth = g.clampCam(g.cam_target);
        g.cam_prev = g.cam_smooth;
    }

    fn clampCam(g: *const Game, p: Vec2) Vec2 {
        _ = g;
        const half = v2(gfx.view_w * 0.5, gfx.view_h * 0.5);
        const lo = v2(-8 * T + half.x, -14 * T + half.y);
        const hi = v2(161 * T - half.x, 44 * T - half.y);
        return v2(if (lo.x > hi.x) (lo.x + hi.x) * 0.5 else m.clamp(p.x, lo.x, hi.x), if (lo.y > hi.y) (lo.y + hi.y) * 0.5 else m.clamp(p.y, lo.y, hi.y));
    }

    fn updateCamera(g: *Game, delta: f32) void {
        if (g.state == .title) {
            g.cam_target = v2((24.0 + 20.0 * @sin(g.real_t * 0.035)) * T, 6.6 * T);
            return;
        }
        const p = &g.player;
        const target_ahead = if (@abs(p.vel().x) > 40.0) p.facing * 90.0 else g.look_ahead;
        g.look_ahead = m.lerp(g.look_ahead, target_ahead, 1.0 - @exp(-2.5 * delta));
        var lookup: f32 = -150.0;
        if (p.vel().y > 600.0) lookup = 40.0;
        var want = p.pos().add(v2(g.look_ahead, lookup));
        const feet = p.pos().add(v2(0, -20));
        for (level.CAM_AREAS) |area| {
            const r = level.rpx(area.r);
            if (r.hasPoint(feet)) {
                const half = v2(gfx.view_w * 0.5, gfx.view_h * 0.5);
                want.x = if (r.size.x <= half.x * 2.0) r.center().x else m.clamp(want.x, r.pos.x + half.x, r.end().x - half.x);
                want.y = if (r.size.y <= half.y * 2.0) r.center().y else m.clamp(want.y, r.pos.y + half.y, r.end().y - half.y);
                if (area.name == .shaft) want.y = p.pos().y + lookup * 0.5;
                break;
            }
        }
        g.cam_target = want;
        g.trauma = @max(g.trauma - delta * 1.6, 0);
        g.shake_seed += delta * 40.0;
        const s = g.trauma * g.trauma;
        g.cam_offset = v2(@sin(g.shake_seed * 1.3) * 18.0 * s, @cos(g.shake_seed * 1.7) * 14.0 * s);
    }

    fn smoothCamera(g: *Game, delta: f32) void {
        g.cam_prev = g.cam_smooth;
        const c = 6.0 * delta;
        g.cam_smooth = g.clampCam(g.cam_smooth.add(g.cam_target.sub(g.cam_smooth).scale(c)));
    }

    /// Screen centre this frame (interpolated, with shake), like get_screen_center_position().
    pub fn camCenter(g: *const Game, alpha: f32) Vec2 {
        return g.cam_prev.lerp(g.cam_smooth, alpha).add(g.cam_offset);
    }

    pub fn shake(g: *Game, amount: f32) void {
        if (!g.shake_enabled) return;
        g.trauma = @min(g.trauma + amount, 1.0);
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
        const em = alloc.create(fx.Emitter) catch return;
        em.* = fx.Emitter.create(params, at, g.rng.randi());
        g.emitters.append(alloc, em) catch return;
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
