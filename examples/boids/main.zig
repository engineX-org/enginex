//! Boids on the ECS: tens of thousands of flocking agents, a spatial grid rebuilt every tick,
//! parallel steering on the worker pool.
//!
//!   zig build boids -- [--count=10000] [--workers=N] [--grid=serial|parallel] [--shot=/abs/file.png]
//!   zig build -Doptimize=ReleaseFast boids-bench       (headless runs of this game with `--bench`, then the table of `check_main.zig`)
//!
//! Keys: Up / + doubles the count, Down / - halves it (gamepad: d-pad up and down), Space pauses,
//! R resets, F3 shows the profiler, Esc quits.
const e = @import("enginex");
const Fill = @import("render.zig").Fill;
const sim_mod = @import("sim.zig");
const std = @import("std");

const ecs = e.ecs;
const gfx = e.gfx;
const prof = e.profiler;
const text = e.text;
const camera2d = e.camera2d;
const m = e.math;
const stm = e.sokol.time;
const Sim = sim_mod.Sim;

const Act = enum { more, fewer, pause, reset, quit };

const Game = struct {
    world: ecs.World,
    cam: ecs.Entity,
    map: e.input.ActionMap(Act),
    font: text.FontVar,
    shot_path: ?[:0]const u8,
    shot_frame: u32,
    frames: u32,
    fill: Fill,
    gpa: std.mem.Allocator,

    pub const Flags = struct {
        count: u32 = 10_000,
        grid: enum { serial, parallel } = .serial,
        seed: u32 = 1,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 240,
    };

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "Boids on the ECS";
        cfg.max_ticks_per_frame = 2;
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.gpa = o.gpa;
        g.map = .{};
        g.fill = .{};
        g.frames = 0;
        g.shot_path = o.flags.shot;
        g.shot_frame = o.flags.shot_frame;
        g.world = try ecs.World.init(.{ .gpa = o.gpa, .threads = o.ctx.flags.workers, .link = &o.ctx.run.link });
        sim_mod.install(&g.world, .{
            .alloc = o.gpa,
            .target = std.math.clamp(o.flags.count, sim_mod.min_boids, sim_mod.max_boids),
            .parallel_grid = o.flags.grid == .parallel,
            .rng = m.Rng.init(o.flags.seed),
            .seed = o.flags.seed,
        });
        camera2d.install(&g.world, .{});
        g.cam = g.world.spawn(.{ e.physics2d.Transform2D{}, camera2d.Camera2D{} });
        g.map.bind(.more, &.{ .{ .key = .UP }, .{ .key = .EQUAL }, .{ .key = .KP_ADD }, .{ .button = .dpad_up } });
        g.map.bind(.fewer, &.{ .{ .key = .DOWN }, .{ .key = .MINUS }, .{ .key = .KP_SUBTRACT }, .{ .button = .dpad_down } });
        g.map.bind(.pause, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        g.map.bind(.reset, &.{ .{ .key = .R }, .{ .button = .y } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        g.font = .{ .font = o.ctx.assets.fonts.load("fonts/Cormorant.ttf") };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.world.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        const s = g.sim();
        if (g.map.justPressed(.quit)) ctx.quit(0);
        if (g.map.justPressed(.more)) s.target = @min(sim_mod.max_boids, s.target * 2);
        if (g.map.justPressed(.fewer)) s.target = @max(sim_mod.min_boids, s.target / 2);
        if (g.map.justPressed(.pause)) s.paused = !s.paused;
        if (g.map.justPressed(.reset)) s.reset = true;

        s.dt = dt;
        g.world.update(dt);
        if (prof.enabled) {
            prof.counter("boids", s.alive);
            prof.counter("boids.workers", g.world.workerCount() + 1);
            if (g.frames % 30 == 0) prof.counter("boids.candidates_per_boid", @as(f64, @floatFromInt(s.grid.candidatePairs())) / @as(f64, @floatFromInt(@max(s.alive, 1))));
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        g.draw(ctx, alpha);
    }

    fn sim(g: *Game) *Sim {
        return g.world.resource(Sim).?;
    }

    fn fmtCount(buf: []u8, n: u32) []const u8 {
        var tmp: [16]u8 = undefined;
        const digits = std.mem.print(&tmp, "{d}", .{n}) catch return "?";
        var out: usize = 0;
        for (digits, 0..) |ch, i| {
            if (i > 0 and (digits.len - i) % 3 == 0) {
                buf[out] = ',';
                out += 1;
            }
            buf[out] = ch;
            out += 1;
        }
        return buf[0..out];
    }

    fn drawHud(g: *Game, gx: *gfx.Gfx, cv: *gfx.Canvas, s: *const Sim, stats: *const prof.Stats) void {
        var line1: [160]u8 = undefined;
        var line2: [200]u8 = undefined;
        var line3: [160]u8 = undefined;
        var nb: [16]u8 = undefined;
        const tick_s = stats.recentZone("tick");
        const grid_s = stats.recentZone("sys.grid");
        const steer_s = stats.recentZone("sys.steer");
        const int_s = stats.recentZone("sys.integrate");
        const rec_s = stats.recentZone("render.record");
        const frame_s = stats.recentFrame();
        const fps: f64 = if (frame_s.avg > 0) 1000.0 / frame_s.avg else 0;
        const l1 = std.mem.print(&line1, "{s} boids{s}", .{ Game.fmtCount(&nb, s.alive), if (s.paused) "   (paused)" else "" }) catch "";
        const l2 = std.mem.print(&line2, "tick {d:.2} ms   grid {d:.2}   steer {d:.2}   integrate {d:.2}   render {d:.2} ms   {d:.0} fps   {d} threads", .{
            tick_s.avg, grid_s.avg, steer_s.avg, int_s.avg, rec_s.avg, fps, g.world.workerCount() + 1,
        }) catch "";
        const l3 = std.mem.print(&line3, "Up/Down count   Space pause   R reset   F3 profiler", .{}) catch "";
        const big: text.Style = .{ .font = &g.font, .size = 30, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        const small: text.Style = .{ .font = &g.font, .size = 20, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        cv.rect(m.Rect.r(0, 0, gx.view_w, 92), m.Color.rgba(0, 0, 0, 0.35));
        _ = text.drawLine(cv, big, m.v2(18, 6), l1, null);
        _ = text.drawLine(cv, small, m.v2(18, 44), l2, null);
        _ = text.drawLine(cv, small, m.v2(18, 66), l3, null);
    }

    fn draw(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        const gx = ctx.gfx;
        const s = g.sim();
        g.frames += 1;
        if (s.w <= 0) return;

        const zoom = @min(gx.view_w / s.w, gx.view_h / s.h) * 0.96;
        const c2 = g.world.get(camera2d.Camera2D, g.cam).?;
        if (c2.zoom != zoom or s.world_changed) {
            c2.zoom = zoom;
            g.world.get(e.physics2d.Transform2D, g.cam).?.pos = m.v2(s.w * 0.5, s.h * 0.5);
            camera2d.snap(&g.world);
            s.world_changed = false;
        }

        const cv = gx.layer("world");
        cv.rect(m.Rect.r(0, 0, s.w, s.h), m.Color.hex("0b0f1a"));
        cv.rectOutline(m.Rect.r(0, 0, s.w, s.h), m.Color.hex("2a3552"), 2.0 / zoom);
        g.fill.draw(.{ .world = &g.world, .cv = cv, .alpha = alpha, .dt = s.dt, .px = 1.0 / zoom });
        g.drawHud(gx, gx.layer("hud"), s, ctx.run.profiler);

        if (g.shot_path) |p| {
            if (g.frames == g.shot_frame) gx.requestScreenshot(p);
            if (g.frames == g.shot_frame + 8) ctx.quit(0);
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "boids",
        .graph = "boids.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
