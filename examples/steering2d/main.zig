//! steering2d: example for `enginex.steering`.
//!
//!   zig build steering2d -- [--count=32] [--workers=N] [--debug-draw] [--shot=/abs/file.png] [--shot-frame=300]
//!   zig build steering2d -- --editor                          (the scene in the editor: select an agent, press Play)
//!
//! The check, the bench and the editor shots are in `check_main.zig`:
//!   zig build steering2d-check -- --headless --check [--workers=N] [--expect-state=0x..]   (exits 1 on a failure)
//!   zig build -Doptimize=ReleaseFast steering-bench           (agents per ms at 1000 and 10000 agents)
//!   zig build steering2d-check -- --editor --editor-shots=<dir>
//!
//! Keys: D toggles the debug drawing (radius, neighbour range, preferred and safe velocity), R
//! restarts, Esc quits.
const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const gfx = e.gfx;
const m = e.math;
const steering = e.steering;
const camera2d = e.camera2d;
const Vec2 = m.Vec2;
const Transform2D = e.physics2d.Transform2D;

const Act = enum { debug, restart, quit };

const arena_w: f32 = 1200;
const arena_h: f32 = 700;
pub const radius: f32 = 9;

pub const Look = struct { group: u8 = 0 };

const group_colors = [4]m.Color{ m.Color.hex("5aa9ff"), m.Color.hex("ffa24a"), m.Color.hex("8be08b"), m.Color.hex("ff5a6a") };

const scene = e.scene;
const scene_path = "scenes/steering2d.scene";
const scene_types = .{Look};

var registry: scene.Registry = undefined;
var prefabs: scene.Prefabs = undefined;
var loaded: scene.LoadResult = undefined;
var from_scene = false;
var threads_arg: ?u32 = null;
var debug_arg = false;
var scene_source: e.scene.Source = undefined;

pub var world: ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
var per_group: u32 = 32;
pub var ticks: u32 = 0;
var frames: u32 = 0;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 120;

fn build(scene_bytes: ?[:0]const u8) !void {
    world = try ecs.World.init(e.fileio.alloc, .{ .threads = threads_arg });
    errdefer world.deinit();
    steering.install(&world, .{ .seed = 1, .debug_draw = debug_arg });
    camera2d.install(&world, .{});
    cam = world.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
    from_scene = scene_bytes != null;
    if (scene_bytes) |bytes| {
        prefabs = scene.Prefabs.init(e.fileio.alloc, &registry, scene_source);
        errdefer prefabs.deinit();
        var diag: scene.Diag = .{};
        loaded = scene.loadBytes(&world, &prefabs, scene_path, bytes, .{ .diag = &diag }) catch |err| {
            std.debug.print("steering2d: cannot load the scene:\n{s}\n", .{diag.message()});
            return err;
        };
    } else spawnAll();
}

fn teardown() void {
    if (from_scene) {
        loaded.deinit();
        prefabs.deinit();
    }
    world.deinit();
}

fn spawnAll() void {
    const rows: u32 = per_group / 2;
    var i: u32 = 0;
    while (i < per_group) : (i += 1) {
        const col: f32 = @floatFromInt(i / rows);
        const row: f32 = @floatFromInt(i % rows);
        const y = arena_h * 0.5 + (row - @as(f32, @floatFromInt(rows)) * 0.5) * (radius * 4.0);
        const x_left = 60 + col * radius * 4.0;
        const x_right = arena_w - 60 - col * radius * 4.0;
        const to_right = steering.SteerGoal{ .kind = .arrive, .point = .{ .x = x_right, .y = y }, .slowing_radius = 60, .stopping_distance = 6 };
        const to_left = steering.SteerGoal{ .kind = .arrive, .point = .{ .x = x_left, .y = y + 3 }, .slowing_radius = 60, .stopping_distance = 6 };
        const agent: steering.SteerAgent = .{ .radius = radius, .max_speed = 110, .max_acceleration = 500, .time_horizon = 2, .max_neighbors = 16 };
        _ = world.spawn(.{ Transform2D{ .pos = .{ .x = x_left, .y = y } }, agent, to_right, Look{ .group = 0 } });
        _ = world.spawn(.{ Transform2D{ .pos = .{ .x = x_right, .y = y + 3 } }, agent, to_left, Look{ .group = 1 } });
    }
    var w: u32 = 0;
    while (w < per_group / 4) : (w += 1) {
        const f: f32 = @floatFromInt(w);
        const at = Vec2{ .x = arena_w * 0.5 + (f - 5) * 30, .y = 80 + @as(f32, @floatFromInt((w * 37) % 11)) * 50 };
        _ = world.spawn(.{
            Transform2D{ .pos = at },
            steering.SteerAgent{ .radius = radius * 0.8, .max_speed = 80, .priority = 0.5 },
            steering.SteerGoal{ .kind = .wander, .wander_turn = 1.5 },
            Look{ .group = 2 },
        });
    }
    _ = world.spawn(.{
        Transform2D{ .pos = .{ .x = 30, .y = 30 } },
        steering.SteerAgent{ .radius = radius * 1.4, .max_speed = 130, .max_acceleration = 500, .priority = 4, .max_neighbors = 16 },
        steering.SteerGoal{ .kind = .arrive, .point = .{ .x = arena_w - 30, .y = arena_h - 30 }, .slowing_radius = 60, .stopping_distance = 6 },
        Look{ .group = 3 },
    });
}

fn clearAll() void {
    var it = world.query(.{steering.SteerAgent}).chunks();
    var doomed: std.ArrayList(ecs.Entity) = .empty;
    defer doomed.deinit(e.fileio.alloc);
    while (it.next()) |ch| doomed.appendSlice(e.fileio.alloc, ch.entities()) catch @panic("oom");
    for (doomed.items) |d| world.destroy(d);
}

/// One tick of the game; the check runs it too.
pub fn step(dt: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.debug)) {
        const s = world.resource(steering.Steering).?;
        s.debug_draw = !s.debug_draw;
    }
    if (map.justPressed(.restart)) {
        clearAll();
        spawnAll();
    }
    world.update(dt);
    ticks += 1;
}

fn renderWorld() void {
    frames += 1;
    const zoom = @min(gfx.view_w / arena_w, gfx.view_h / arena_h) * 0.95;
    const c2 = world.get(camera2d.Camera2D, cam).?;
    if (c2.zoom != zoom) {
        c2.zoom = zoom;
        world.get(Transform2D, cam).?.pos = .{ .x = arena_w * 0.5, .y = arena_h * 0.5 };
        camera2d.snap(&world);
    }

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("10172a"));
    cv.rectOutline(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("2a3552"), 2.0 / zoom);
    var it = world.query(.{ Transform2D, steering.SteerAgent, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(steering.SteerAgent), ch.slice(Look)) |t, a, l| {
            cv.circle(t.pos, a.radius, group_colors[@min(l.group, 3)]);
            const dir = a.rt.out;
            const len = dir.length();
            if (len > 1) cv.line(t.pos, t.pos.add(dir.scale(a.radius / len)), m.Color.hex("0b0f1a"), 2.0);
        }
    }
    if (shot_path) |p| {
        if (frames == shot_frame) gfx.requestScreenshot(p);
        if (frames == shot_frame + 8) e.app.requestQuit(0);
    }
}

pub const Game = struct {
    pub const Flags = struct {
        count: u32 = 32,
        debug_draw: bool = false,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 120,
    };

    pub const components = scene_types;

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "Steering in 2D";
    }

    pub fn init(_: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        per_group = std.math.clamp(flags.count, 4, 120) & ~@as(u32, 1);
        threads_arg = ctx.flags.workers;
        shot_path = flags.shot;
        shot_frame = flags.shot_frame;
        debug_arg = flags.debug_draw;
        registry = scene.Registry.init(scene.gameComponents(scene_types));
        scene_source = ctx.source;
        if (ctx.mode == .editor) {
            const bytes = ctx.source.read(ctx.gpa, scene_path) orelse {
                std.debug.print("steering2d: cannot read {s}\n", .{scene_path});
                std.process.exit(1);
            };
            defer ctx.gpa.free(bytes);
            try build(bytes);
        } else try build(null);
        map.bind(.debug, &.{.{ .key = .D }});
        map.bind(.restart, &.{.{ .key = .R }});
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn deinit(_: *Game) void {
        teardown();
    }

    pub fn tick(_: *Game, _: *e.app.Ctx, dt: f32) void {
        step(dt);
    }

    pub fn render(_: *Game, _: *e.app.Ctx, _: f32) void {
        renderWorld();
    }

    pub fn configureEditor(_: *Game, o: *e.editor.Options, _: Flags) void {
        o.scene_path = scene_path;
        o.grid = 20;
    }

    pub fn editorWorld(_: *Game) *ecs.World {
        return &world;
    }

    pub fn editorScene(_: *Game) e.editor.SceneRefs {
        return .{ .prefabs = &prefabs, .loaded = &loaded };
    }

    pub fn editorReload(_: *Game, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        teardown();
        build(copy) catch @panic("the editor handed over a scene that does not load");
    }
};

pub const options: e.app.Options = .{
    .name = "steering2d",
    .graph = "steering2d.zon",
    .files = @import("game_files").files,
    .assets = false,
    .audio = false,
    .width = 1600,
    .height = 900,
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, options);
}
