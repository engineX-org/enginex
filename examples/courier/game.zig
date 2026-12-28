//! Chapter I: builds the world from Level, runs the story, HUD state and effects.
//! Rendering lives in render.zig, HUD and menus in ui.zig.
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
const e = @import("enginex");
//code between ticks.
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const audio = e.audio;
const anim = e.anim;
const GpuParticles2D = e.particles2d.GpuParticles2D;
const app = e.app;
const ecs = e.ecs;
const physics2d = e.physics2d;
const camera2d = e.camera2d;
const controls = @import("controls.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const comps = @import("components.zig");
const level = @import("level.zig");
const player_mod = @import("player.zig");
const systems = @import("systems.zig");
const Hero = player_mod.Hero;
const HeroRef = player_mod.HeroRef;
const enemy_mod = @import("enemy.zig");
const Enemy = enemy_mod.Enemy;
const editor_context = @import("editor_context.zig");
const editor_support = @import("editor_support.zig");
const Foreground = @import("foreground.zig").Foreground;
const Scarf = @import("scarf.zig").Scarf;
const scene_load = @import("scene_load.zig");
const scene_types = @import("scene_types.zig");
const Session = @import("session.zig").Session;
const scene = e.scene;
const render_mod = @import("render.zig");
const ui = @import("ui.zig");
const alloc = e.fileio.alloc;
const prof = e.profiler;
const Transform2D = comps.Transform2D;
const PrevTransform2D = comps.PrevTransform2D;
const Body2D = comps.Body2D;
const CharacterState2D = comps.CharacterState2D;
const Collider = comps.Collider;

pub const tile = level.tile;
pub const ink = Color.hex("14131a");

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

/// The resource that gives systems the game.
pub const GameRef = struct { g: *Game };

pub const Game = struct {
    session: *Session,
    controls: controls.Map,
    scenes: scene_types.Scenes = undefined,
    rng: m.Rng,
    world: ecs.World,
    hero_e: ecs.Entity = ecs.Entity.null_entity,
    halo_e: ecs.Entity = ecs.Entity.null_entity,
    heal_e: ecs.Entity = ecs.Entity.null_entity,
    next_enemy_id: u32 = 1,
    ally_ids: [2]u32 = .{ 0, 0 },
    ally_n: usize = 0,
    /// The scene file: its prefabs, the loaded entities, and what the game keeps from it.
    prefabs: scene.Prefabs = undefined,
    // zlinter-disable-next-line example_scene_source - backlog 153: Courier builds its own scene sources until it is ported
    edited: scene.LayeredSource = undefined,
    scene_loaded: ?scene.LoadResult = null,
    facts: scene_load.Facts = .{},
    fg: Foreground = .{},
    fx_e: ecs.Entity = ecs.Entity.null_entity,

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
    rock_t: f32 = 0,

    // HUD state (drawn by ui.zig)
    ui: ui.Ui = undefined,
    objective: []const u8 = "",
    prompt: []const u8 = "",
    toast_text: []const u8 = "",
    toast_t: f32 = 0,
    area_title: []const u8 = "",
    area_sub: []const u8 = "",
    end_visible: bool = false,
    end_ready: bool = false,
    end_small: [160]u8 = undefined,
    end_small_len: usize = 0,
    dlg_queue: []const Line = &.{},
    dlg_i: usize = 0,
    dlg_done: Done = .none,
    dlg_chars: f32 = 0,
    dlg_visible: i32 = -1, // visible characters of the dialogue line, -1 = all
    dlg_open: bool = false,
    paused: bool = false,

    // audio
    sounds: std.StringHashMapUnmanaged(std.ArrayList(*audio.Sound)) = .empty,
    sfx_cooldown: std.StringHashMapUnmanaged(f64) = .empty,
    music_streams: std.StringHashMapUnmanaged(*audio.StreamData) = .empty,
    music_cur: usize = 0,
    music_now: []const u8 = "",
    music: [2]audio.Handle = .{ .none, .none },
    amb_e: [2]ecs.Entity = .{ ecs.Entity.null_entity, ecs.Entity.null_entity },
    amb_started: bool = false,

    // test drivers
    mode: Mode = .normal,
    autopilot_on: bool = false,
    reload_requested: bool = false,
    quit_requested: bool = false,

    // What the scene editor needs from the game (see editor_support.zig). `Host.from` looks for these.
    pub const editorWorld = editor_support.world;
    pub const editorScene = editor_support.sceneRefs;
    pub const editorReload = editor_support.reload;
    pub const editorFiles = editor_support.files;
    pub const editorFinalize = editor_support.finalize;
    pub const editorPlay = editor_support.play;
    pub const editorShapes = editor_support.shapes;
    pub const editorData = editor_support.data;
    pub const editorDataChanged = editor_support.dataChanged;
    pub const editorShapesIn = editor_support.shapesIn;
    pub const editorContextPrepare = editor_context.prepare;
    pub const editorContextDraw = editor_context.draw;
    pub const editorContextFree = editor_context.free;

    pub fn load(g: *Game) void {
        const session = g.session;
        g.* = .{ .session = session, .controls = controls.init(), .rng = m.Rng.init(session.seed orelse e.fileio.timeSeed()), .world = ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &session.ctx.run.link }) catch @panic("ecs: cannot start the world") };
        // Characters are moved by the physics layer in `.post_update`. Box2D
        // has a few dozen bodies
        // here, so it steps on the calling thread.
        physics2d.install(&g.world, .{ .layers = comps.matrix(), .gravity = v2(0, 0), .workers = 1 });
        g.world.insertResource(GameRef{ .g = g });
        systems.install(&g.world);
        g.scenes = scene_types.Scenes.init();
        e.anim.install(&g.world, .{ .registry = &g.scenes.registry, .source = g.scenes.source() });
        g.ui = ui.Ui.init(g);
        g.session.ctx.audio.install(&g.world);
        g.loadAudio();
        scene_load.load(g);
        g.buildEntities();
        g.objective = "";
        g.showTitle();
    }

    pub fn destroy(g: *Game) void {
        for (g.music) |h| g.session.ctx.audio.stop(h);
        var streams = g.music_streams.iterator();
        while (streams.next()) |entry| {
            alloc.free(entry.key_ptr.*);
            entry.value_ptr.*.destroy();
        }
        g.music_streams.deinit(alloc);
        g.world.deinit();
        scene_load.unload(g);
    }

    // ------------------------------------------------------------------ world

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
        _ = g.spawn(.{ Transform2D{ .pos = g.facts.bridge_ring }, comps.Ring{}, comps.BridgeRing{} });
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
        const hit = physics2d.raycast(&g.world, at.add(v2(0, -4)), at.add(v2(0, 400)), comps.level_mask, .{}) orelse return null;
        return hit.point.y - at.y;
    }

    /// Finds what the scene built: the hero and its lights, the camera rig. The game does not make
    /// them, it only looks them up (by component or by name).
    fn buildEntities(g: *Game) void {
        g.halo_e = g.findOpt("halo") orelse ecs.Entity.null_entity;
        g.heal_e = g.findOpt("heal glow") orelse ecs.Entity.null_entity;
        const cam0 = g.findCameras();

        g.fx_e = g.spawn(.{comps.ScreenFx{}});
        _ = g.spawn(.{
            Transform2D{ .pos = cam0 },
            GpuParticles2D{
                .amount = 70,
                .lifetime = 9.0,
                .preprocess = 9.0,
                .seed = g.rng.randi(),
                .size = v2(1, 1),
                .square = true,
                .modulate = Color.rgba(0.95, 0.92, 0.85, 0.35),
                .z = 5,
                .process = .{
                    .emission_shape = .box,
                    .emission_extents = vec3(900, 520),
                    .direction = vec3(1, -0.3),
                    .spread_deg = 60,
                    .gravity = vec3(0, -4),
                    .initial_velocity_min = 4,
                    .initial_velocity_max = 16,
                    .scale_min = 1,
                    .scale_max = 3,
                },
            },
            comps.FollowCamera{},
        });
    }

    pub fn vec3(x: f32, y: f32) e.math3d.Vec3 {
        return .{ .x = x, .y = y, .z = 0 };
    }

    pub fn screen(g: *Game) *comps.ScreenFx {
        return g.world.get(comps.ScreenFx, g.fx_e).?;
    }

    fn tween(g: *Game, path: []const u8, to: f32, seconds: f32, delay: f32) void {
        var cmd = g.world.commands();
        g.an().tween(.{ .cmd = &cmd, .target = g.fx_e, .path = path, .to = .of(to), .seconds = seconds, .delay = delay }) catch |err| std.debug.panic("courier: tween {s}: {s}", .{ path, @errorName(err) });
    }

    fn later(g: *Game, o: struct { seconds: f32, a: Action, unscaled: bool = false }) void {
        var cmd = g.world.commands();
        _ = g.an().after(&cmd, o.seconds, .{ .tag = @backingInt(o.a), .unscaled = o.unscaled });
    }

    fn an(g: *Game) *anim.Anim {
        return g.world.resource(anim.Anim).?;
    }

    fn handleAnimEvents(g: *Game) void {
        for (g.world.resource(anim.AnimEvents).?.all()) |ev| {
            if (ev.kind == .call_done) g.onAction(@fromBackingInt(@intCast(ev.tag)));
        }
    }

    /// The canvas tint of the world at camera depth `mine_k`: the outpost's cool light, the mine's dark, the alarm's red pulse.
    pub fn worldTint(g: *const Game, mine_k: f32) Color {
        var tint = Color.rgb(0.86, 0.88, 0.96).lerp(Color.rgb(0.44, 0.48, 0.6), mine_k);
        if (g.alarm) {
            const pulse = 0.5 + 0.5 * @sin(g.alarm_t * 5.0);
            tint = tint.lerp(Color.rgb(0.95, 0.45, 0.42), 0.25 + 0.2 * pulse);
        }
        return tint;
    }

    /// What keeps the hero readable in the dark: most of the world tint cancelled on them (brightness only).
    pub fn liftOf(tint: Color) Color {
        const lum = tint.r * 0.3 + tint.g * 0.59 + tint.b * 0.11;
        const lk = m.lerp(1.0 / lum, 1.0, 0.12);
        return Color.rgb(lk, lk, lk);
    }

    /// An entity that shows a character: a `Sprite2D` and a `SpriteAnimator2D` on `sheet`, a child of `parent`, with the
    /// sprite's pivot from the sheet. `speed` 1 lets the animator play the clip; 0 leaves the time to the game, which
    /// sets it every tick.
    pub fn spawnVisual(g: *Game, o: struct { parent: ecs.Entity, sheet: []const u8, clip: []const u8, offset: Vec2, lit: bool, speed: f32 }) ecs.Entity {
        return g.spawn(.{
            Transform2D{ .pos = o.offset, .scale = v2(0.8, 0.8) },
            comps.ChildOf{ .parent = o.parent },
            comps.PrevTransform2D{},
            e.sprite2d.Sprite2D{ .filter = .linear, .lit = o.lit },
            e.anim.SpriteAnimator2D{ .sheet = o.sheet, .clip = o.clip, .speed = o.speed },
        });
    }

    /// The entity the scene called `name`, or null: a scene opened alone in the editor may lack the
    /// hero's lights and the camera rig.
    pub fn findOpt(g: *Game, name: []const u8) ?ecs.Entity {
        var it = g.world.query(.{scene.Name}).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(scene.Name)) |ent, n| {
                if (std.mem.eql(u8, n.str, name)) return ent;
            }
        }
        return null;
    }

    /// An enemy made during play (the escape troopers); the ones of the level come from the scene.
    pub fn spawnEnemy(g: *Game, o: struct { kind: level.EnemyKind, at: Vec2, patrol_range: f32, hostile: bool }) ecs.Entity {
        const path = switch (o.kind) {
            .rebel => "prefabs/rebel.scene",
            .trooper => "prefabs/trooper.scene",
            .mite => "prefabs/mite.scene",
        };
        const ent = scene_load.spawnPrefab(g, path, o.at);
        const en = g.world.get(Enemy, ent).?;
        en.patrol_range = o.patrol_range;
        en.hostile = o.hostile;
        scene_load.finalizeEnemy(g, ent, en);
        return ent;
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
        inline for (@typeInfo(@TypeOf(bundle)).@"struct".field_types, 0..) |FT, i| {
            if (FT == Transform2D) return c.spawn(bundle ++ .{comps.GlobalTransform2D.of(bundle[i])});
        }
        c.spawn(bundle);
    }

    /// Spawns an entity; one with a `Transform2D` has its `GlobalTransform2D` from the moment it exists.
    pub fn spawn(g: *Game, bundle: anytype) ecs.Entity {
        inline for (@typeInfo(@TypeOf(bundle)).@"struct".field_types, 0..) |FT, i| {
            if (FT == Transform2D) return g.world.spawn(bundle ++ .{comps.GlobalTransform2D.of(bundle[i])});
        }
        return g.world.spawn(bundle);
    }

    /// Whether the scene has a hero. A scene opened on its own in the editor (a mine, an outpost)
    /// may have none; the hero's work and the camera rig's are skipped then.
    pub fn hasHero(g: *const Game) bool {
        return !g.hero_e.isNull();
    }

    pub fn heroOpt(g: *Game) ?HeroRef {
        return if (g.hasHero()) g.hero() else null;
    }

    /// Freezes or frees the hero's controls (dialogue, title, end card). Nothing without a hero.
    fn freezeHero(g: *Game, o: struct { frozen: bool }) void {
        if (g.heroOpt()) |hr| hr.h.frozen = o.frozen;
    }

    /// The hero's components, for plain code (story, camera, probes, enemies).
    pub fn hero(g: *Game) HeroRef {
        const w = &g.world;
        return .{
            .h = w.get(Hero, g.hero_e).?,
            .k = .{ .t = w.get(Transform2D, g.hero_e).?, .g = w.get(comps.GlobalTransform2D, g.hero_e).?, .b = w.get(Body2D, g.hero_e).?, .cs = w.get(CharacterState2D, g.hero_e).? },
        };
    }

    pub fn heroPos(g: *Game) Vec2 {
        if (!g.hasHero()) return .{};
        return g.world.get(comps.GlobalTransform2D, g.hero_e).?.pos;
    }

    /// Moves the hero and the lights that follow it without sweeping or
    //interpolating.
    pub fn teleportHero(g: *Game, at: Vec2) void {
        physics2d.teleport(&g.world, g.hero_e, at);
        e.transform.settle2D(&g.world);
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
        g.tween("ScreenFx.area_a", 1.0, 1.0, 0);
        g.tween("ScreenFx.area_a", 0.0, 1.4, 3.4);
    }

    fn hudVisible(g: *Game, o: struct { on: bool }) void {
        g.tween("ScreenFx.hud_a", if (o.on) 1.0 else 0.0, if (o.on) 0.8 else 0.0, 0);
    }

    fn onAction(g: *Game, action: Action) void {
        switch (action) {
            .area_outpost => g.areaTitle("Veyra Outpost", "a mining colony of the Throne"),
            .mine_toast => g.toast("In the air, hold S and Strike to bounce off enemies and crystals.", 5.0),
            .collapse_bridge => g.collapseBridge(),
            .end_ready => g.end_ready = true,
            .respawn => {
                g.respawnHero(g.checkpointPos(g.current_cp).add(v2(40, -4)));
                g.snapCamera(-120);
            },
            .hitstop_end => g.session.ctx.run.time_scale = 1.0,
            .music_stop_a => g.session.ctx.audio.stop(g.music[0]),
            .music_stop_b => g.session.ctx.audio.stop(g.music[1]),
        }
    }

    pub fn showTitle(g: *Game) void {
        g.state = .title;
        g.musicPlay("title");
        g.screen().fade_a = 0;
        g.ui.menu.showTitle(g);
        g.hudVisible(.{ .on = false });
        g.freezeHero(.{ .frozen = true });
    }

    pub fn startGame(g: *Game) void {
        if (g.ui.menu.mode != .hidden) g.ui.menu.hide(g);
        if (!g.cam_title.isNull()) g.world.get(camera2d.Camera2D, g.cam_title).?.enabled = false;
        g.snapCamera(-150);
        g.hudVisible(.{ .on = true });
        g.state = .play;
        g.tween("ScreenFx.fade_a", 0, 1.2, 0);
        g.freezeHero(.{ .frozen = false });
        g.setObjective("Report to Prefect Vael.");
        g.later(.{ .seconds = 1.0, .a = .area_outpost });
        g.musicPlay("outpost");
    }

    // ------------------------------------------------------------------ dialogue

    pub fn say(g: *Game, lines: []const Line, done: Done) void {
        g.dlg_queue = lines;
        g.dlg_i = 0;
        g.dlg_done = done;
        g.state = .dialog;
        g.freezeHero(.{ .frozen = true });
        g.nextLine();
    }

    fn nextLine(g: *Game) void {
        if (g.dlg_i >= g.dlg_queue.len) {
            g.dlg_open = false;
            g.state = .play;
            g.freezeHero(.{ .frozen = false });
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
        return g.facts.zones[@backingInt(id)].hasPoint(g.heroPos().add(v2(0, -10)));
    }

    const briefing_lines = [_]Line{
        .{ .name = "Prefect Vael", .text = "Courier Seven. They took you young, and the Throne made you well." },
        .{ .name = "Prefect Vael", .text = "Rebel vermin have dug into the Veyra mine. They steal our crystal and stir up the workers." },
        .{ .name = "Prefect Vael", .text = "Carry this sealed order to the lower shelter. [i]Do not open it.[/i]" },
        .{ .name = "Prefect Vael", .text = "Cut down anyone who stands in your way. The Throne remembers the loyal." },
    };
    const reveal_lines = [_]Line{
        .{ .name = "Old Ama", .text = "So. The Emperor sends a child to do it." },
        .{ .name = "Pip", .text = "Are you going to hurt us too?" },
        .{ .name = "", .text = "[i]The seal cracks in your hand. You have carried it all the way down. You read it.[/i]" },
        .{ .name = "", .text = "[i]\"By order of the Throne: once the courier is inside, collapse the lower shelter. No survivors. Courier included.\"[/i]" },
        .{ .name = "Old Ama", .text = "They took you as a child. They take ours too, for the crystal. That is how the Throne grows." },
        .{ .name = "Old Ama", .text = "The ones you cut down on the way were our sons. They only wanted us to live." },
        .{ .name = "Old Ama", .text = "Take this. Our people made it to climb out of the pit the Empire dug for us." },
    };
    const relic_lines = [_]Line{
        .{ .name = "", .text = "[i]The clasp locks onto your scarf. It hums, warm as a heartbeat.[/i]" },
        .{ .name = "", .text = "SCARF HOOK. Press [b]K[/b] (or Shift / RB) near a ring to swing from it. Jump to let go." },
        .{ .name = "Trooper", .text = "Charges are set. Orders stand: no survivors." },
        .{ .name = "Trooper", .text = "Nothing personal, Courier. The seal said you too." },
    };
    const finale_lines = [_]Line{
        .{ .name = "Kesh", .text = "You climbed out of their pit still wearing their colors." },
        .{ .name = "Kesh", .text = "Ama sent word. She says you could have finished the job, and you didn't." },
        .{ .name = "Kesh", .text = "Every soldier who saw you is buried in that mine. As far as the Throne knows, Courier Seven died loyal." },
        .{ .name = "Kesh", .text = "So here's a harder job. Go back. Kneel. Tell them you crawled out of the collapse." },
        .{ .name = "Kesh", .text = "Be our eyes inside the Emperor's house, Seven." },
        .{ .name = "", .text = "[i]Far below, the Empire's charges go off in an empty shelter.[/i]" },
    };
    const vessel_lines = [_]Line{
        .{ .name = "", .text = "[i]An ember vessel, hidden by the miners. Warmth spreads through you.[/i]" },
        .{ .name = "", .text = "Your health grows by one mask. Strikes fill your ember; hold [b]F[/b] (or Q / B) while standing to heal." },
    };

    fn story(g: *Game) void {
        const f = &g.flags;
        if (!f.briefed and g.zone(.briefing)) {
            f.briefed = true;
            g.say(&briefing_lines, .briefed);
        }
        if (f.briefed and !f.shaft_hint and g.zone(.shaft_hint)) {
            f.shaft_hint = true;
            g.toast("The mine shaft. Drop down.", 3.5);
        }
        if (!f.mine and g.zone(.mine_enter)) {
            f.mine = true;
            g.setObjective("Find the drill crew.");
            g.areaTitle("The Veyra Mine", "where the crystal is cut");
            g.later(.{ .seconds = 5.8, .a = .mine_toast });
        }
        if (!f.drill and g.zone(.drill_crew)) {
            f.drill = true;
            if (g.enemyById(g.ally_ids[0])) |a| a.bark("Courier. The shelter's past the rebel barricade.", 3.5);
            if (g.enemyById(g.ally_ids[1])) |a| a.bark("Hand them the seal. Then get clear.", 3.5);
            g.setObjective("Deliver the order to the shelter.");
        }
        if (!f.reveal and g.zone(.shelter)) {
            f.reveal = true;
            g.say(&reveal_lines, .reveal);
        }
        if (f.escape and !f.escape_cp and g.heroPos().y < 10.5 * tile and g.heroPos().x < 78.0 * tile) {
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
        const at = g.facts.relic;
        _ = scene_load.spawnPrefab(g, "prefabs/relic.scene", at);
        _ = scene_load.spawnPrefab(g, "prefabs/relic_light.scene", at.add(v2(0, -30)));
    }

    pub fn takeRelic(g: *Game, ent: ecs.Entity) void {
        g.destroyLater(ent);
        if (g.heroOpt()) |hr| hr.h.has_grapple = true;
        g.sfx("relic", 0);
        g.shake(0.3);
        g.say(&relic_lines, .relic);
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
        for (g.facts.escape[0..g.facts.escape_n]) |sp| {
            const tr = g.spawnEnemy(.{ .kind = .trooper, .at = sp.at, .patrol_range = sp.patrol, .hostile = true });
            g.world.get(Enemy, tr).?.barks_aggro = &.{ "The courier's alive! Finish it!", "Orders, Courier. Hold still." };
        }
        g.setObjective("Escape. Swing over the pit, then climb the shaft.");
        g.areaTitle("Escape", "");
        g.later(.{ .seconds = 1.2, .a = .collapse_bridge });
    }

    fn finale(g: *Game) void {
        g.alarm = false;
        g.musicPlay("calm");
        g.say(&finale_lines, .finale);
    }

    fn endCard(g: *Game) void {
        g.state = .end;
        g.hudVisible(.{ .on = false });
        g.freezeHero(.{ .frozen = true });
        g.tween("ScreenFx.fade_a", 0.85, 1.5, 0);
        g.end_visible = true;
        const secs: i32 = @intFromFloat(g.play_time);
        const s = std.mem.print(&g.end_small, "Courier Seven returns to the Empire ... as a rebel.\n\nTime  {d}:{d:0>2}     Falls  {d}", .{ @as(u32, @intCast(@divTrunc(secs, 60))), @as(u32, @intCast(@mod(secs, 60))), @as(u32, @intCast(g.deaths)) }) catch "";
        g.end_small_len = s.len;
        g.screen().end_a = 0;
        g.tween("ScreenFx.end_a", 1.0, 2.0, 0);
        g.later(.{ .seconds = 2.0, .a = .end_ready });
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
    pub fn physicsTick(g: *Game, delta: f32) void {
        const tick: f32 = @floatCast(app.tick_seconds);
        g.controls.update(g.session.ctx.input);
        g.real_t += tick;
        if (g.reload_requested) return;
        g.ui.menu.tick(g);
        if (g.paused) return;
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
            if (g.controls.justPressed(.confirm) or
                g.controls.justPressed(.interact)) g.dialogAdvance();
        } else if (g.state == .end and g.controls.justPressed(.confirm) and
            g.end_ready)
        {
            g.reload_requested = true;
            return;
        }
        g.in_play = g.state == .play;
        if (g.in_play) {
            const zs = prof.zone("game.story");
            defer zs.end();
            if (!g.flags.heal_hint and g.hasHero() and g.hero().h.ember >= player_mod.heal_cost) {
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
        g.world.updateScaled(delta, tick);
        zw.end();
        g.handleAnimEvents();
        prof.counter("enemies", g.world.query(.{Enemy}).count());
        prof.counter("lights", g.world.query(.{e.lights2d.PointLight2D}).count());
        prof.counter("emitters", g.world.query(.{GpuParticles2D}).count());
    }

    /// Per-tick parts of _update_parallax that affect gameplay state (lights,
    //audio, post).
    fn updateWorldState(g: *Game) void {
        const cam = camera2d.current(&g.world).eye();
        g.mine_k = m.clamp01((cam.y - level.mine_top_y * tile) / (4.0 * tile) + 0.5);
        if (!g.halo_e.isNull()) g.world.get(e.lights2d.PointLight2D, g.halo_e).?.intensity = m.lerp(0.14, 0.42, g.mine_k);
        g.updateAudio(g.mine_k);
    }

    /// While the alarm sounds, rocks start falling ahead of the hero in the
    //mine.
    fn spawnRocks(g: *Game, delta: f32) void {
        const hr = g.heroOpt() orelse return;
        const pp = hr.pos();
        const in_mine = pp.y > 25.0 * tile and pp.x > 83.0 * tile;
        if (g.alarm and in_mine and g.state == .play) {
            g.rock_t -= delta;
            if (g.rock_t <= 0) {
                g.rock_t = g.rng.range(0.9, 1.6);
                const x = pp.x + hr.h.facing * g.rng.range(60, 260) +
                    g.rng.range(-60, 60);
                const ceil_y: f32 = if (x > 109.0 * tile) 27.0 * tile else 24.0 * tile;
                _ = g.spawn(.{ Transform2D{ .pos = v2(x, ceil_y) }, comps.Rock{ .r = g.rng.range(10, 17) } });
            }
        }
    }

    fn updatePrompt(g: *Game) void {
        var t: []const u8 = "";
        const hr = g.heroOpt() orelse {
            g.prompt = t;
            return;
        };
        if (g.state == .play and hr.h.has_grapple and hr.h.anchor == null) {
            const o = hr.pos().add(player_mod.chest);
            var it = g.world.query(.{ comps.GlobalTransform2D, comps.Ring }).chunks();
            outer: while (it.next()) |ch| {
                for (ch.slice(comps.GlobalTransform2D)) |rt| {
                    if (rt.pos.dist(o) < player_mod.grapple_range and rt.pos.y <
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
        var it = g.world.query(.{ comps.GlobalTransform2D, comps.Checkpoint }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(comps.GlobalTransform2D), ch.slice(comps.Checkpoint)) |t, c| if (c.id == id) return t.pos;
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
        if (g.heroOpt()) |hr| hr.h.healFull();
        if (c.lantern) {
            g.addLater(c.light, comps.LightFade{ .to = 1.2, .dur = 0.5 });
            g.sfx("checkpoint", 0);
            g.toast("Lantern lit", 1.6);
        }
    }

    pub fn onPlayerDied(g: *Game) void {
        g.deaths += 1;
        g.sfx("death", 0);
        g.tween("ScreenFx.fade_a", 1.0, 0.5, 0.6);
        g.later(.{ .seconds = 1.1, .a = .respawn });
        g.tween("ScreenFx.fade_a", 0.0, 0.6, 1.1);
    }

    /// The hero's strike: enemies, the cracked wall and, pointing down, the
    //crystal spikes.
    pub fn playerAttack(g: *Game, p: *Hero, k: comps.Kin) bool {
        const r = p.attackRect(k.pos());
        var landed = false;
        var eit = g.world.query(.{ *Enemy, *Transform2D, *comps.GlobalTransform2D, *Body2D, *CharacterState2D }).chunks();
        while (eit.next()) |ch| {
            for (ch.slice(Enemy), ch.slice(Transform2D), ch.slice(comps.GlobalTransform2D), ch.slice(Body2D), ch.slice(CharacterState2D)) |*en, *t, *gt, *b, *cs| {
                if (!en.in_group or en.freed) continue;
                if (p.swing_hits.has(en.id) or !en.hostile) continue;
                if (r.intersects(en.hurtRect(gt.pos))) {
                    p.swing_hits.add(en.id);
                    en.takeHit(.{ .t = t, .g = gt, .b = b, .cs = cs }, g, k.pos().x);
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
        const hot = Color.rgba(1.0, 0.7, 0.35, 1.0);
        const cold = Color.rgba(0.4, 0.4, 0.5, 0.0);
        g.emit(.{
            .one_shot = true,
            .amount = 26,
            .lifetime = 0.7,
            .explosiveness = 0.95,
            .size = v2(1, 1),
            .square = true,
            .z = 4,
            .process = .{
                .spread_deg = 180,
                .initial_velocity_min = 120,
                .initial_velocity_max = 380,
                .gravity = vec3(0, 300),
                .damping_min = 120,
                .damping_max = 220,
                .scale_min = 2,
                .scale_max = 5,
                .color_ramp = .{ hot, hot.lerp(cold, 1.0 / 3.0), hot.lerp(cold, 2.0 / 3.0), cold },
            },
        }, at);
        if (g.heroOpt()) |hr| hr.h.gainEmber(g, 1.5);
        g.sfx("kill", -4.0);
    }

    // ------------------------------------------------------------------ heal &
    // secrets

    pub fn healCharge(g: *Game, at_feet: Vec2, k: f32) void {
        if (!g.heal_e.isNull()) g.world.get(e.lights2d.PointLight2D, g.heal_e).?.intensity = k * 1.6;
        if (k > 0 and g.rng.randf() < 0.5) {
            g.emit(.{
                .one_shot = true,
                .amount = 3,
                .lifetime = 0.35,
                .size = v2(1, 1),
                .square = true,
                .modulate = Color.rgba(1.0, 0.65, 0.3, 0.9),
                .process = .{
                    .emission_shape = .sphere,
                    .emission_extents = vec3(46, 0),
                    .spread_deg = 180,
                    .radial_accel_min = -400,
                    .radial_accel_max = -300,
                    .gravity = vec3(0, 0),
                    .scale_min = 2,
                    .scale_max = 3.5,
                },
            }, at_feet.add(v2(0, -40)));
        }
    }

    pub fn healDone(g: *Game, at_feet: Vec2) void {
        g.sfx("heal", 0);
        g.shake(0.15);
        g.sparks(at_feet.add(v2(0, -40)), 0);
        if (!g.heal_e.isNull()) g.world.get(e.lights2d.PointLight2D, g.heal_e).?.intensity = 0;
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
            g.tween("ScreenFx.veil_a", 0, 0.8, 0);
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

    pub fn takeVessel(g: *Game, ent: ecs.Entity) void {
        g.destroyLater(ent);
        if (g.heroOpt()) |hr| {
            hr.h.max_hp += 1;
            hr.h.healFull();
        }
        g.sfx("relic", 0);
        g.shake(0.3);
        g.say(&vessel_lines, .none);
    }

    // ------------------------------------------------------------------ camera & fx

    /// The hero looks 150 px up, or 40 px down while falling faster than 600 px/s.
    const default_look_up: f32 = -150.0;
    const look_down_when_falling: f32 = 40.0;

    /// Looks up the camera rig the scene holds: the anchor the title camera glides to, the title
    /// camera and the gameplay camera. Returns where they start (the view centre the file gives
    /// them, inside the world limits). Nothing is moved here, so the editor's world is the file.
    fn findCameras(g: *Game) Vec2 {
        g.cam_anchor = g.findOpt("title anchor") orelse ecs.Entity.null_entity;
        g.cam_title = g.findOpt("title camera") orelse ecs.Entity.null_entity;
        g.cam_main = g.findOpt("main camera") orelse ecs.Entity.null_entity;
        if (g.cam_main.isNull()) return .{};
        return g.world.get(Transform2D, g.cam_main).?.pos;
    }

    /// Hard reset of the gameplay camera (start, respawn): it jumps to `look_up` px above the hero and
    /// the view cuts to it.
    fn snapCamera(g: *Game, look_up: f32) void {
        if (g.cam_main.isNull()) return;
        const follow = g.world.get(camera2d.CameraFollow2D, g.cam_main).?;
        follow.offset.y = look_up;
        camera2d.snap(&g.world);
        follow.offset.y = default_look_up;
    }

    /// Before the world update: tells the cameras what only the game knows. The camera systems run
    /// in `.post_update` and use it the same tick.
    fn driveCamera(g: *Game) void {
        const w = &g.world;
        if (g.state == .title) {
            // The title camera glides to a point that slowly sweeps along the street.
            if (!g.cam_anchor.isNull()) w.get(Transform2D, g.cam_anchor).?.pos = v2((24.0 + 20.0 * m.det.sin(g.real_t * 0.035)) * tile, 6.6 * tile);
            return;
        }
        if (!g.hasHero() or g.cam_main.isNull()) return;
        const p = g.hero();
        w.get(camera2d.Facing, g.hero_e).?.dir = p.h.facing;
        w.get(camera2d.CameraFollow2D, g.cam_main).?.offset.y = if (p.vel().y > 600.0) look_down_when_falling else default_look_up;
    }

    pub fn shake(g: *Game, amount: f32) void {
        camera2d.addTrauma(&g.world, amount);
    }

    pub fn hitstop(g: *Game, t: f32) void {
        g.session.ctx.run.time_scale = 0.05;
        g.later(.{ .seconds = t, .a = .hitstop_end, .unscaled = true });
    }

    pub fn flashScreen(g: *Game) void {
        g.screen().flash_a = 0.35;
        g.tween("ScreenFx.flash_a", 0, 0.25, 0);
    }

    /// Spawns a burst. The emitter takes its seed from the game's random stream and goes when its last particle is gone.
    pub fn emit(g: *Game, p: GpuParticles2D, at: Vec2) void {
        var b = p;
        b.seed = g.rng.randi();
        b.despawn_when_done = true;
        g.spawnLater(.{ Transform2D{ .pos = at }, b });
    }

    pub fn dust(g: *Game, at: Vec2, n: u32) void {
        g.emit(.{ .one_shot = true, .amount = n, .lifetime = 0.45, .explosiveness = 1, .size = v2(1, 1), .square = true, .modulate = Color.rgba(0.75, 0.75, 0.78, 0.6), .process = .{ .direction = vec3(0, -1), .spread_deg = 80, .initial_velocity_min = 40, .initial_velocity_max = 110, .gravity = vec3(0, 200), .scale_min = 3, .scale_max = 6 } }, at);
    }

    pub fn sparks(g: *Game, at: Vec2, dir: f32) void {
        g.emit(.{ .one_shot = true, .amount = 12, .lifetime = 0.3, .explosiveness = 1, .size = v2(1, 1), .square = true, .modulate = Color.rgb(1.0, 0.85, 0.6), .z = 4, .process = .{ .direction = vec3(dir, -0.3), .spread_deg = 35, .initial_velocity_min = 220, .initial_velocity_max = 480, .gravity = vec3(0, 600), .scale_min = 2, .scale_max = 4 } }, at);
    }

    // ------------------------------------------------------------------ audio

    fn loadAudio(g: *Game) void {
        g.session.ctx.audio.setBusDb(.music, -5.0);
        g.session.ctx.audio.setBusDb(.ambience, -9.0);
        g.session.ctx.audio.setBusDb(.sfx, -3.0);
        g.session.ctx.audio.setBusEffects(.sfx, &.{ .{ .reverb = .{} }, .{ .compressor = .{} } });
        // Sound names are the file names minus the trailing _N variant index.
        const names = [_][]const u8{ "blip", "checkpoint", "clang", "cloth", "collapse", "death", "ember", "enemy_swing", "grapple", "heal", "hit", "hurt", "jump", "kill", "land", "relic", "rock", "slash", "step" };
        for (names) |n| {
            var list: std.ArrayList(*audio.Sound) = .empty;
            var i: usize = 0;
            while (i < 16) : (i += 1) {
                var buf: [96]u8 = undefined;
                const rel = std.mem.print(&buf, "audio/sfx/{s}_{d}.wav", .{ n, i }) catch @panic("print buffer too small");
                if (e.audio.Sound.load(&g.session.ctx.assets.files, rel)) |s| list.append(alloc, s) catch @panic("oom") else if (i > 0) break;
            }
            if (list.items.len > 0) g.sounds.put(alloc, n, list) catch @panic("oom");
        }
        g.ui.menu.applySettings(g);
    }

    pub fn sfx(g: *Game, n: []const u8, vol_db: f32) void {
        const list = g.sounds.get(n) orelse return;
        // The same sound twice within 40 ms reads as one louder sound, not two.
        const now: f64 = g.real_t;
        if (g.sfx_cooldown.get(n)) |t| if (now - t < 0.040) return;
        g.sfx_cooldown.put(alloc, n, now) catch @panic("oom");
        const s = list.items[g.rng.below(list.items.len)];
        _ = g.session.ctx.audio.play(s, .{ .volume_db = vol_db, .pitch = g.rng.range(0.95, 1.05) });
    }

    fn streamFor(g: *Game, which: []const u8) ?*audio.StreamData {
        if (g.music_streams.get(which)) |s| return s;
        var buf: [96]u8 = undefined;
        const rel = std.mem.print(&buf, "audio/music/{s}.mp3", .{which}) catch return null;
        const s = audio.StreamData.load(&g.session.ctx.assets.files, rel) orelse return null;
        const name = alloc.dupe(u8, which) catch {
            s.destroy();
            return null;
        };
        g.music_streams.put(alloc, name, s) catch @panic("oom");
        return s;
    }

    pub fn musicPlay(g: *Game, which_in: []const u8) void {
        var which = which_in;
        if (std.mem.eql(u8, which, "calm")) which = "title";
        if (std.mem.eql(u8, which, "alarm")) which = "escape";
        if (std.mem.eql(u8, which, g.music_now)) return;
        const st = g.streamFor(which) orelse return;
        g.music_now = which;
        const old = g.music_cur;
        const new = 1 - old;
        g.music_cur = new;
        g.screen().music_db[new] = -40;
        g.music[new] = g.session.ctx.audio.stream(st, .{ .bus = .music, .volume_db = -40 }) orelse .none;
        const names = [2][]const u8{ "ScreenFx.music_db.0", "ScreenFx.music_db.1" };
        g.tween(names[new], 0, 2.5, 0);
        g.tween(names[old], -80, 2.5, 0);
        g.later(.{ .seconds = 2.5, .a = if (old == 0) .music_stop_a else .music_stop_b });
    }

    fn updateAudio(g: *Game, mine_k: f32) void {
        g.session.ctx.audio.setVolumeDb(g.music[0], g.screen().music_db[0]);
        g.session.ctx.audio.setVolumeDb(g.music[1], g.screen().music_db[1]);
        if (g.state == .title) return;
        if (!g.amb_started) {
            g.amb_started = true;
            g.amb_e = .{ g.findOpt("outpost") orelse ecs.Entity.null_entity, g.findOpt("mine") orelse ecs.Entity.null_entity };
            for (g.amb_e) |ent| if (g.world.get(audio.AudioSource, ent)) |src| {
                src.playing = true;
            };
        }
        const level_db = [2]f32{ m.linearToDb(@max(1.0 - mine_k, 0.001)), m.linearToDb(@max(mine_k, 0.001)) };
        for (g.amb_e, level_db) |ent, db| if (g.world.get(audio.AudioSource, ent)) |src| {
            src.volume_db = db;
        };
        g.session.ctx.audio.setBusEffects(.sfx, &.{ .{ .reverb = .{ .wet = m.lerp(0.06, 0.24, mine_k), .room = m.lerp(0.4, 0.8, mine_k) } }, .{ .compressor = .{} } });
        if (!g.alarm and !g.flags.finale) g.musicPlay(if (mine_k > 0.6) "mine" else "outpost");
    }

    pub fn render(g: *Game, alpha: f32) void {
        render_mod.draw(g, alpha);
        ui.draw(g);
    }
};
