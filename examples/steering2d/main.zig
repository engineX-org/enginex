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
const e = @import("enginex");
const std = @import("std");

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

pub const Game = struct {
    registry: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    from_scene: bool,
    threads_arg: ?u32,
    debug_arg: bool,
    scene_source: e.scene.Source,
    editor_files: *e.scene.Source,
    world: ecs.World,
    cam: ecs.Entity,
    map: e.input.ActionMap(Act),
    per_group: u32,
    ticks: u32,
    frames: u32,
    shot_path: ?[:0]const u8,
    shot_frame: u32,
    gpa: std.mem.Allocator,
    run: *e.app.Run,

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

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{
            .run = o.ctx.run,
            .registry = scene.Registry.init(scene.gameComponents(scene_types)),
            .prefabs = undefined,
            .loaded = undefined,
            .from_scene = false,
            .threads_arg = o.ctx.flags.workers,
            .debug_arg = o.flags.debug_draw,
            .scene_source = o.ctx.source,
            .editor_files = o.ctx.editor_files,
            .world = undefined,
            .cam = undefined,
            .map = .{},
            .per_group = std.math.clamp(o.flags.count, 4, 120) & ~@as(u32, 1),
            .ticks = 0,
            .frames = 0,
            .shot_path = o.flags.shot,
            .shot_frame = o.flags.shot_frame,
            .gpa = o.gpa,
        };
        if (o.ctx.mode == .editor) {
            const bytes = o.ctx.source.read(o.gpa, scene_path) orelse {
                e.log.err("steering2d: cannot read {s}\n", .{scene_path});
                std.process.exit(1);
            };
            defer o.gpa.free(bytes);
            try g.build(bytes);
        } else try g.build(null);
        g.map.bind(.debug, &.{.{ .key = .D }});
        g.map.bind(.restart, &.{.{ .key = .R }});
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.teardown();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.step(ctx, dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.renderWorld(gx);
    }

    pub fn configureEditor(o: *e.editor.Options, _: Flags) void {
        o.scene_path = scene_path;
        o.grid = 20;
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }

    pub fn editorScene(g: *Game) e.editor.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }

    pub fn editorFiles(g: *Game) *e.scene.Source {
        return g.editor_files;
    }

    pub fn editorReload(g: *Game, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        g.teardown();
        g.build(copy) catch @panic("the editor handed over a scene that does not load");
    }

    fn build(g: *Game, scene_bytes: ?[:0]const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = e.fileio.alloc, .threads = g.threads_arg, .link = &g.run.link });
        errdefer g.world.deinit();
        steering.install(&g.world, .{ .seed = 1, .debug_draw = g.debug_arg });
        camera2d.install(&g.world, .{});
        g.cam = g.world.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
        g.from_scene = scene_bytes != null;
        if (scene_bytes) |bytes| {
            g.prefabs = scene.Prefabs.init(.{ .gpa = e.fileio.alloc, .reg = &g.registry, .source = g.scene_source, .keep_unknown = true });
            errdefer g.prefabs.deinit();
            var diag: scene.Diag = .{};
            g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_path, bytes, .{ .diag = &diag }) catch |err| {
                e.log.err("steering2d: cannot load the scene:\n{s}\n", .{diag.message()});
                return err;
            };
        } else g.spawnAll();
    }

    fn teardown(g: *Game) void {
        if (g.from_scene) {
            g.loaded.deinit();
            g.prefabs.deinit();
        }
        g.world.deinit();
    }

    fn spawnAll(g: *Game) void {
        const rows: u32 = g.per_group / 2;
        var i: u32 = 0;
        while (i < g.per_group) : (i += 1) {
            const col: f32 = @floatFromInt(i / rows);
            const row: f32 = @floatFromInt(i % rows);
            const y = arena_h * 0.5 + (row - @as(f32, @floatFromInt(rows)) * 0.5) * (radius * 4.0);
            const x_left = 60 + col * radius * 4.0;
            const x_right = arena_w - 60 - col * radius * 4.0;
            const to_right = steering.SteerGoal{ .kind = .arrive, .point = .{ .x = x_right, .y = y }, .slowing_radius = 60, .stopping_distance = 6 };
            const to_left = steering.SteerGoal{ .kind = .arrive, .point = .{ .x = x_left, .y = y + 3 }, .slowing_radius = 60, .stopping_distance = 6 };
            const agent: steering.SteerAgent = .{ .radius = radius, .max_speed = 110, .max_acceleration = 500, .time_horizon = 2, .max_neighbors = 16 };
            _ = g.world.spawn(.{ Transform2D{ .pos = .{ .x = x_left, .y = y } }, agent, to_right, Look{ .group = 0 } });
            _ = g.world.spawn(.{ Transform2D{ .pos = .{ .x = x_right, .y = y + 3 } }, agent, to_left, Look{ .group = 1 } });
        }
        var w: u32 = 0;
        while (w < g.per_group / 4) : (w += 1) {
            const f: f32 = @floatFromInt(w);
            const at = Vec2{ .x = arena_w * 0.5 + (f - 5) * 30, .y = 80 + @as(f32, @floatFromInt((w * 37) % 11)) * 50 };
            _ = g.world.spawn(.{
                Transform2D{ .pos = at },
                steering.SteerAgent{ .radius = radius * 0.8, .max_speed = 80, .priority = 0.5 },
                steering.SteerGoal{ .kind = .wander, .wander_turn = 1.5 },
                Look{ .group = 2 },
            });
        }
        _ = g.world.spawn(.{
            Transform2D{ .pos = .{ .x = 30, .y = 30 } },
            steering.SteerAgent{ .radius = radius * 1.4, .max_speed = 130, .max_acceleration = 500, .priority = 4, .max_neighbors = 16 },
            steering.SteerGoal{ .kind = .arrive, .point = .{ .x = arena_w - 30, .y = arena_h - 30 }, .slowing_radius = 60, .stopping_distance = 6 },
            Look{ .group = 3 },
        });
    }

    fn clearAll(g: *Game) void {
        var it = g.world.query(.{steering.SteerAgent}).chunks();
        var doomed: std.ArrayList(ecs.Entity) = .empty;
        defer doomed.deinit(e.fileio.alloc);
        while (it.next()) |ch| doomed.appendSlice(e.fileio.alloc, ch.entities()) catch @panic("oom");
        for (doomed.items) |d| g.world.destroy(d);
    }

    pub fn step(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) g.run.requestQuit(0);
        if (g.map.justPressed(.debug)) {
            const s = g.world.resource(steering.Steering).?;
            s.debug_draw = !s.debug_draw;
        }
        if (g.map.justPressed(.restart)) {
            g.clearAll();
            g.spawnAll();
        }
        g.world.update(dt);
        g.ticks += 1;
    }

    fn renderWorld(g: *Game, gx: *gfx.Gfx) void {
        g.frames += 1;
        const zoom = @min(gx.view_w / arena_w, gx.view_h / arena_h) * 0.95;
        const c2 = g.world.get(camera2d.Camera2D, g.cam).?;
        if (c2.zoom != zoom) {
            c2.zoom = zoom;
            g.world.get(Transform2D, g.cam).?.pos = .{ .x = arena_w * 0.5, .y = arena_h * 0.5 };
            camera2d.snap(&g.world);
        }

        const cv = gx.layer("world");
        cv.rect(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("10172a"));
        cv.rectOutline(m.Rect.r(0, 0, arena_w, arena_h), m.Color.hex("2a3552"), 2.0 / zoom);
        var it = g.world.query(.{ Transform2D, steering.SteerAgent, Look }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(steering.SteerAgent), ch.slice(Look)) |t, a, l| {
                cv.circle(t.pos, a.radius, group_colors[@min(l.group, 3)]);
                const dir = a.rt.out;
                const len = dir.length();
                if (len > 1) cv.line(t.pos, t.pos.add(dir.scale(a.radius / len)), m.Color.hex("0b0f1a"), 2.0);
            }
        }
        if (g.shot_path) |p| {
            if (g.frames == g.shot_frame) gx.requestScreenshot(p);
            if (g.frames == g.shot_frame + 8) g.run.requestQuit(0);
        }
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
