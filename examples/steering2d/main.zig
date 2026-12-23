//! steering2d: example for `enginex.steering`.
//!
//!   zig build steering2d -- [--count=32] [--workers=N] [--debug-draw] [--shot=/abs/file.png] [--shot-frame=300]
//!   zig build steering2d -- --headless --check [--workers=N] [--expect-state=0x..]   (exits 1 on a failure)
//!
//!   zig build -Doptimize=ReleaseFast steering-bench                (agents per ms at 1000 and 10000 agents)
//!
//!   zig build steering2d -- --editor [--editor-shots=<dir>]   (the scene in the editor: select an agent, press Play)
//!
//! Keys: D toggles the debug drawing (radius, neighbour range, preferred and safe velocity), R
//! restarts, Esc quits.
const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const gfx = e.gfx;
const m = e.math;
const steering = e.steering;
const camera = e.camera;
const Vec2 = m.Vec2;
const Transform2D = e.physics.Transform2D;

const Act = enum { debug, restart, quit };

const arena_w: f32 = 1200;
const arena_h: f32 = 700;
const radius: f32 = 9;

pub const Look = struct { group: u8 = 0 };

const group_colors = [4]m.Color{ m.Color.hex("5aa9ff"), m.Color.hex("ffa24a"), m.Color.hex("8be08b"), m.Color.hex("ff5a6a") };

const scene = e.scene;
const scene_path = "scenes/steering2d.scene";
const scene_types = .{ Transform2D, Look } ++ steering.components;

var registry: scene.Registry = undefined;
var prefabs: scene.Prefabs = undefined;
var loaded: scene.LoadResult = undefined;
var from_scene = false;
var threads_arg: ?u32 = null;
var debug_arg = false;
var scene_source: e.scene.Source = undefined;

var world: ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
var per_group: u32 = 32;
var checking = false;
var ticks: u32 = 0;
var frames: u32 = 0;
var min_gap: f32 = std.math.inf(f32);
var hash: m.det.StateHash = .{};
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 120;
var expect_state: ?u64 = null;

fn build(scene_bytes: ?[:0]const u8) !void {
    world = try ecs.World.init(e.fileio.alloc, .{ .threads = threads_arg });
    errdefer world.deinit();
    steering.install(&world, .{ .seed = 1, .debug_draw = debug_arg });
    camera.install(&world, .{});
    cam = world.spawn(.{ Transform2D{}, camera.Camera2D{} });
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

const EditorScript = struct {
    dir: []const u8 = "",

    fn hook(self: *EditorScript) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *EditorScript = @ptrCast(@alignCast(ctx.?));
        var buf: [600]u8 = undefined;
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.focusWindow("Scene");
                s.select(5);
            },
            40 => s.report("play", s.doc().play()),
            80 => s.screenshot(std.fmt.bufPrint(&buf, "{s}/editor_steering_selected_start.png", .{self.dir}) catch return),
            385 => s.screenshot(std.fmt.bufPrint(&buf, "{s}/editor_steering_selected_crossing.png", .{self.dir}) catch return),
            395 => e.app.requestQuit(0),
            else => {},
        }
    }
};

var editor_script: EditorScript = .{};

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
        const agent: steering.Agent = .{ .radius = radius, .max_speed = 110, .max_acceleration = 500, .time_horizon = 2, .max_neighbors = 16 };
        _ = world.spawn(.{ Transform2D{ .pos = .{ .x = x_left, .y = y } }, agent, to_right, Look{ .group = 0 } });
        _ = world.spawn(.{ Transform2D{ .pos = .{ .x = x_right, .y = y + 3 } }, agent, to_left, Look{ .group = 1 } });
    }
    var w: u32 = 0;
    while (w < per_group / 4) : (w += 1) {
        const f: f32 = @floatFromInt(w);
        const at = Vec2{ .x = arena_w * 0.5 + (f - 5) * 30, .y = 80 + @as(f32, @floatFromInt((w * 37) % 11)) * 50 };
        _ = world.spawn(.{
            Transform2D{ .pos = at },
            steering.Agent{ .radius = radius * 0.8, .max_speed = 80, .priority = 0.5 },
            steering.SteerGoal{ .kind = .wander, .wander_turn = 1.5 },
            Look{ .group = 2 },
        });
    }
    _ = world.spawn(.{
        Transform2D{ .pos = .{ .x = 30, .y = 30 } },
        steering.Agent{ .radius = radius * 1.4, .max_speed = 130, .max_acceleration = 500, .priority = 4, .max_neighbors = 16 },
        steering.SteerGoal{ .kind = .arrive, .point = .{ .x = arena_w - 30, .y = arena_h - 30 }, .slowing_radius = 60, .stopping_distance = 6 },
        Look{ .group = 3 },
    });
}

fn clearAll() void {
    var it = world.query(.{steering.Agent}).chunks();
    var doomed: std.ArrayList(ecs.Entity) = .empty;
    defer doomed.deinit(e.fileio.alloc);
    while (it.next()) |ch| doomed.appendSlice(e.fileio.alloc, ch.entities()) catch @panic("oom");
    for (doomed.items) |d| world.destroy(d);
}

fn trackGaps() void {
    const Rec = struct { p: Vec2, r: f32 };
    var recs: [512]Rec = undefined;
    var n: usize = 0;
    var it = world.query(.{ Transform2D, steering.Agent }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(steering.Agent)) |t, a| {
            if (n < recs.len) {
                recs[n] = .{ .p = t.pos, .r = a.radius };
                n += 1;
            }
            hash.update(t.pos);
        }
    }
    for (recs[0..n], 0..) |a, i| {
        for (recs[i + 1 .. n]) |b| min_gap = @min(min_gap, a.p.dist(b.p) - a.r - b.r);
    }
}

fn finishCheck() void {
    var arrived: u32 = 0;
    var want: u32 = 0;
    var by_group: [4]u32 = .{ 0, 0, 0, 0 };
    var it = world.query(.{ steering.SteerGoal, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(steering.SteerGoal), ch.slice(Look)) |g, l| {
            if (l.group == 2) continue;
            want += 1;
            arrived += @intFromBool(g.arrived());
            by_group[l.group] += @intFromBool(g.arrived());
        }
    }
    std.debug.print("steering2d: arrived per group {any}\n", .{by_group});
    const state = hash.final();
    const ok = arrived == want and min_gap >= -1.5 and (expect_state == null or expect_state.? == state);
    std.debug.print("steering2d: ticks={d} agents_arrived={d}/{d} min_gap={d:.3} state=0x{x:0>16} {s}\n", .{ ticks, arrived, want, min_gap, state, if (ok) "ok" else "FAILED" });
    e.app.requestQuit(if (ok) 0 else 1);
}

fn tickWorld(dt: f32) void {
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
    if (checking) {
        trackGaps();
        if (ticks == 1500) finishCheck();
    }
}

fn renderWorld(alpha: f32) void {
    frames += 1;
    const zoom = @min(gfx.view_w / arena_w, gfx.view_h / arena_h) * 0.95;
    const c2 = world.get(camera.Camera2D, cam).?;
    if (c2.zoom != zoom) {
        c2.zoom = zoom;
        world.get(Transform2D, cam).?.pos = .{ .x = arena_w * 0.5, .y = arena_h * 0.5 };
        camera.snap(&world);
    }
    _ = camera.viewForRender(&world, alpha);

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("10172a"));
    cv.rectOutline(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("2a3552"), 2.0 / zoom);
    var it = world.query(.{ Transform2D, steering.Agent, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(steering.Agent), ch.slice(Look)) |t, a, l| {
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

fn bench(count: u32, threads: ?u32, range: f32) !void {
    var w = try ecs.World.init(e.fileio.alloc, .{ .threads = threads });
    defer w.deinit();
    steering.install(&w, .{ .seed = 1 });
    const side: u32 = @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(count)))));
    const spacing: f32 = 40;
    const extent = @as(f32, @floatFromInt(side)) * spacing;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const x = @as(f32, @floatFromInt(i % side)) * spacing;
        const y = @as(f32, @floatFromInt(i / side)) * spacing;
        _ = w.spawn(.{
            Transform2D{ .pos = .{ .x = x, .y = y } },
            steering.Agent{ .radius = radius, .max_speed = 110, .max_acceleration = 500, .max_neighbors = 16, .neighbor_distance = range },
            steering.SteerGoal{ .kind = .arrive, .point = .{ .x = extent - x, .y = extent - y } },
        });
    }
    e.sokol.time.setup();
    const warm = 20;
    const measured = 100;
    var times: [measured]f64 = undefined;
    var k: u32 = 0;
    while (k < warm) : (k += 1) w.update(1.0 / 60.0);
    k = 0;
    while (k < measured) : (k += 1) {
        const t0 = e.sokol.time.now();
        w.update(1.0 / 60.0);
        times[k] = e.sokol.time.ms(e.sokol.time.diff(e.sokol.time.now(), t0));
    }
    std.mem.sort(f64, &times, {}, std.sort.asc(f64));
    const ms = times[measured / 2];
    const s = w.resource(steering.Steering).?;
    std.debug.print("steering-bench: agents={d} workers={d} range={d} median_ms_per_tick={d:.3} agents_per_ms={d:.0} neighbors_per_agent={d:.1}\n", .{
        count, w.workerCount(), range, ms, @as(f64, @floatFromInt(count)) / ms, @as(f64, @floatFromInt(s.neighbors)) / @as(f64, @floatFromInt(count)),
    });
}

const Game = struct {
    pub const Flags = struct {
        count: u32 = 32,
        workers: ?u32 = null,
        debug_draw: bool = false,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 120,
        check: bool = false,
        expect_state: ?[:0]const u8 = null,
        editor_shots: ?[:0]const u8 = null,
        bench_agents: ?u32 = null,
        range: f32 = 100,
    };

    pub fn tool(_: *e.app.Ctx, flags: Flags) ?u8 {
        const n = flags.bench_agents orelse return null;
        bench(n, flags.workers, flags.range) catch |err| {
            std.debug.print("steering2d: bench failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "Steering in 2D";
        cfg.lockstep = cfg.lockstep or flags.check;
    }

    pub fn init(_: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        checking = flags.check;
        per_group = std.math.clamp(flags.count, 4, 120) & ~@as(u32, 1);
        threads_arg = flags.workers;
        shot_path = flags.shot;
        shot_frame = flags.shot_frame;
        debug_arg = flags.debug_draw;
        if (flags.expect_state) |v| {
            expect_state = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch {
                std.debug.print("steering2d: --expect-state needs a hex number\n", .{});
                std.process.exit(2);
            };
        }
        registry = scene.Registry.init(scene_types);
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
        tickWorld(dt);
    }

    pub fn render(_: *Game, _: *e.app.Ctx, alpha: f32) void {
        renderWorld(alpha);
    }

    pub fn configureEditor(_: *Game, o: *e.editor.Options, flags: Flags) void {
        o.scene_path = scene_path;
        o.grid = 20;
        if (flags.editor_shots) |dir| {
            editor_script = .{ .dir = dir };
            o.script = editor_script.hook();
        }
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

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "steering2d",
        .graph = "steering2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
