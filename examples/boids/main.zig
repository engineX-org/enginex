//! Boids on the ECS: tens of thousands of flocking agents, a spatial grid rebuilt every tick,
//! parallel steering on the worker pool.
//!
//!   zig build boids -- [--count=10000] [--workers=N] [--grid=serial|parallel] [--shot=/abs/file.png]
//!   zig build -Doptimize=ReleaseFast boids-bench
//!
//! Keys: Up / + doubles the count, Down / - halves it (gamepad: d-pad up and down), Space pauses,
//! R resets, F3 shows the profiler, Esc quits.
const std = @import("std");
const e = @import("enginex");
const sim_mod = @import("sim.zig");
const render = @import("render.zig");
const table = @import("table.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const prof = e.profiler;
const text = e.text;
const camera = e.camera;
const m = e.math;
const stm = e.sokol.time;
const Sim = sim_mod.Sim;

const Act = enum { more, fewer, pause, reset, quit };

var world: ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
var font: text.FontVar = undefined;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 240;
var frames: u32 = 0;

fn simOf() *Sim {
    return world.resource(Sim).?;
}

fn init(_: *anyopaque) void {
    map.bind(.more, &.{ .{ .key = .UP }, .{ .key = .EQUAL }, .{ .key = .KP_ADD }, .{ .button = .dpad_up } });
    map.bind(.fewer, &.{ .{ .key = .DOWN }, .{ .key = .MINUS }, .{ .key = .KP_SUBTRACT }, .{ .button = .dpad_down } });
    map.bind(.pause, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.bind(.reset, &.{ .{ .key = .R }, .{ .button = .y } });
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    font = .{ .font = text.loadFont("fonts/Cormorant.ttf") };
    text.finish();
}

fn shutdown(_: *anyopaque) void {}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    map.update();
    const s = simOf();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.more)) s.target = @min(sim_mod.max_boids, s.target * 2);
    if (map.justPressed(.fewer)) s.target = @max(sim_mod.min_boids, s.target / 2);
    if (map.justPressed(.pause)) s.paused = !s.paused;
    if (map.justPressed(.reset)) s.reset = true;


    s.dt = dt;
    world.update(dt);
    if (prof.enabled) {
        prof.counter("boids", s.alive);
        prof.counter("boids.workers", world.workerCount() + 1);
        if (frames % 30 == 0) prof.counter("boids.candidates_per_boid", @as(f64, @floatFromInt(s.grid.candidatePairs())) / @as(f64, @floatFromInt(@max(s.alive, 1))));
    }
}

fn fmtCount(buf: []u8, n: u32) []const u8 {
    var tmp: [16]u8 = undefined;
    const digits = std.fmt.bufPrint(&tmp, "{d}", .{n}) catch return "?";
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

fn drawHud(cv: *gfx.Canvas, s: *const Sim) void {
    var line1: [160]u8 = undefined;
    var line2: [200]u8 = undefined;
    var line3: [160]u8 = undefined;
    var nb: [16]u8 = undefined;
    const tick_s = prof.recentZone("tick");
    const grid_s = prof.recentZone("sys.grid");
    const steer_s = prof.recentZone("sys.steer");
    const int_s = prof.recentZone("sys.integrate");
    const rec_s = prof.recentZone("render.record");
    const frame_s = prof.recentFrame();
    const fps: f64 = if (frame_s.avg > 0) 1000.0 / frame_s.avg else 0;
    const l1 = std.fmt.bufPrint(&line1, "{s} boids{s}", .{ fmtCount(&nb, s.alive), if (s.paused) "   (paused)" else "" }) catch "";
    const l2 = std.fmt.bufPrint(&line2, "tick {d:.2} ms   grid {d:.2}   steer {d:.2}   integrate {d:.2}   render {d:.2} ms   {d:.0} fps   {d} threads", .{
        tick_s.avg, grid_s.avg, steer_s.avg, int_s.avg, rec_s.avg, fps, world.workerCount() + 1,
    }) catch "";
    const l3 = std.fmt.bufPrint(&line3, "Up/Down count   Space pause   R reset   F3 profiler", .{}) catch "";
    const big: text.Style = .{ .font = &font, .size = 30, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    const small: text.Style = .{ .font = &font, .size = 20, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    cv.rect(m.Rect.r(0, 0, gfx.view_w, 92), m.Color.rgba(0, 0, 0, 0.35));
    _ = text.drawLine(cv, big, m.v2(18, 6), l1, null);
    _ = text.drawLine(cv, small, m.v2(18, 44), l2, null);
    _ = text.drawLine(cv, small, m.v2(18, 66), l3, null);
}

fn render_(_: *anyopaque, alpha: f32, _: f32) void {
    const s = simOf();
    frames += 1;
    if (s.w <= 0) return;

    // The camera is fixed: it shows the whole world, re-fitted when the world or the window changes.
    const zoom = @min(gfx.view_w / s.w, gfx.view_h / s.h) * 0.96;
    const c2 = world.get(camera.Camera2D, cam).?;
    if (c2.zoom != zoom or s.world_changed) {
        c2.zoom = zoom;
        world.get(e.physics.Transform2D, cam).?.pos = m.v2(s.w * 0.5, s.h * 0.5);
        camera.snap(&world);
        s.world_changed = false;
    }
    _ = camera.viewForRender(&world, alpha);

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, s.w, s.h), m.Color.hex("0b0f1a"));
    cv.rectOutline(m.Rect.r(0, 0, s.w, s.h), m.Color.hex("2a3552"), 2.0 / zoom);
    render.drawBoids(&world, cv, alpha, s.dt, 1.0 / zoom);
    drawHud(gfx.layer("hud"), s);

    if (shot_path) |p| {
        if (frames == shot_frame) gfx.requestScreenshot(p);
        if (frames == shot_frame + 8) e.app.requestQuit(0);
    }
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn argInt(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch default;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    if (hasFlag(args, "table")) return table.print(args[1..]);

    if (argValue(args, "assets")) |a| e.fileio.setAssetRoot(a) else if (!e.fileio.findAssetRoot(&.{ "examples/boids/assets", "assets", "../../examples/boids/assets" }, "fonts/Cormorant.ttf")) {
        std.debug.print("boids: cannot find the assets (run from the repository root or pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    const headless = hasFlag(args, "headless");
    const count = std.math.clamp(argInt(args, "count", 10_000), sim_mod.min_boids, sim_mod.max_boids);
    const threads: ?u32 = if (argValue(args, "workers")) |w| (std.fmt.parseInt(u32, w, 10) catch null) else null;
    const seed = argInt(args, "seed", 1);
    shot_path = argValue(args, "shot");
    shot_frame = argInt(args, "shot-frame", 240);

    world = try ecs.World.init(e.fileio.alloc, .{ .threads = threads });
    defer world.deinit();
    const parallel_grid = if (argValue(args, "grid")) |g| std.mem.startsWith(u8, g, "par") else false;
    sim_mod.install(&world, .{
        .alloc = e.fileio.alloc,
        .target = count,
        .parallel_grid = parallel_grid,
        .rng = m.Rng.init(seed),
        .seed = seed,
    });
    camera.install(&world, .{});
    cam = world.spawn(.{ e.physics.Transform2D{}, camera.Camera2D{} });

    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| bench = .{ .frames = argInt(args, "frames", 300), .warmup = argInt(args, "warmup", 60), .out_path = out };

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render_, .shutdown = shutdown }, .{
        .title = "Boids on the ECS",
        .app_name = "BoidsDemo",
        .audio = false,
        .headless = headless,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep"),
        .vsync = !hasFlag(args, "no-vsync"),
        .report_startup = hasFlag(args, "report-startup"),
        // Two ticks keep full speed on a 30 Hz display; past that the sim slows instead of
        // falling further behind when a tick costs more than a frame (500k+ boids).
        .max_ticks_per_frame = 2,
        .render_graph = .{
            .name = "boids.zon",
            .embedded = @embedFile("boids.zon"),
            .path = if (argValue(args, "graph")) |g| g else "examples/boids/boids.zon",
        },
    });
    std.process.exit(code);
}
