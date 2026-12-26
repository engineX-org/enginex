const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sapp = sokol.app;
const stm = sokol.time;
const app = @import("app.zig");
const audio = @import("audio.zig");
const builtin = @import("builtin");
const clock = @import("clock.zig");
const debug = @import("debug.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const input = @import("input.zig");
const math = @import("math.zig");
const prof = @import("profiler.zig");
const startup = @import("startup.zig");

pub const Game = struct {
    ctx: *anyopaque,
    input: *input.State,
    audio: *audio.Mixer,
    init: *const fn (ctx: *anyopaque) void,
    /// Fixed tick. `dt` is app.tick_seconds * app.time_scale; `real_dt` is app.tick_seconds.
    tick: *const fn (ctx: *anyopaque, dt: f32, real_dt: f32) void,
    /// Record a frame; `alpha` in [0,1) interpolates between the last two ticks. The render hooks of the worlds
    /// (`ecs.World.addRenderHook`) have run just before, with the same `alpha`, so the built-in components are drawn.
    render: *const fn (ctx: *anyopaque, alpha: f32, frame_dt: f32) void,
    shutdown: *const fn (ctx: *anyopaque) void,

    pub fn run(g: Game, c: app.Config) u8 {
        game = g;
        cfg = c;
        clock.ensure();
        run_start = stm.now();
        fileio.setAppName(c.app_name);
        if (c.headless) {
            gfx.headless = true;
            gfx.setHeadlessSize(1280, 720);
            if (!gfx.initHeadless(c.render_graph)) return 1;
            game.audio.open(.{ .on = false });
            game.init(game.ctx);
            while (!app.quit_requested) {
                prof.frameBegin();
                const zf = prof.zone("frame");
                const zt = prof.zone("tick");
                game.input.beginTick();
                debug.beginTick();
                game.tick(game.ctx, @floatCast(app.tick_seconds * app.time_scale), @floatCast(app.tick_seconds));
                game.audio.advance(@floatCast(app.tick_seconds));
                debug.endTick();
                game.input.endTick();
                zt.end();
                const zr = prof.zone("render.record");
                gfx.beginFrame();
                ecs.runRenderHooks(0);
                game.render(game.ctx, 0, @floatCast(app.tick_seconds));
                zr.end();
                app.frame_count += 1;
                zf.end();
                sampleMem();
                prof.frameEnd();
                if (benchFrameDone()) break;
            }
            finishBench(.{ .truncated = true });
            game.shutdown(game.ctx);
            return app.exit_code;
        }
        if (offscreenWanted(c)) return runOffscreen();
        cfg.offscreen = false;
        // sokol_app cannot ask GLX for swap interval 0; Mesa honours this variable when the context is made.
        if (builtin.os.tag == .linux and !c.vsync) _ = setenv("vblank_mode", "0", 1);
        sapp.run(.{
            .init_cb = initCb,
            .frame_cb = frameCb,
            .event_cb = eventCb,
            .cleanup_cb = cleanupCb,
            .width = c.width,
            .height = c.height,
            .high_dpi = c.high_dpi,
            .metal = .{ .disable_display_sync = !c.vsync },
            // Vulkan has no swap interval; this picks the immediate present mode instead of FIFO.
            .disable_vsync = !c.vsync,
            .window_title = c.title,
            .logger = if (editor_hooks) |h| h.logger else .{ .func = sokol.log.func },
        });
        return app.exit_code;
    }
};

/// An editor that hosts the frame (see `editor/`). The app loop asks it before each tick and frame,
/// and hands it the window events.
pub const EditorHooks = struct {
    ctx: *anyopaque,
    /// After the game's `init`.
    init: *const fn (ctx: *anyopaque) void,
    shutdown: *const fn (ctx: *anyopaque) void,
    /// True when the editor used the event (the game does not see it).
    event: *const fn (ctx: *anyopaque, ev: *const sapp.Event) bool,
    /// Whether the game runs its ticks this frame. When it does not, the frame draws the state of the last tick.
    ticking: *const fn (ctx: *anyopaque) bool,
    /// Once per frame after `gfx.beginFrame` and before the game records its frame: builds the interface.
    frame: *const fn (ctx: *anyopaque, dt: f64) void,
    /// Once per frame after the game recorded its frame and before it is drawn: the editor adds what only
    /// its views show (the context preview).
    afterRender: *const fn (ctx: *anyopaque) void,
    /// A script or a check drives the session and ends it, so it can run with no window (`app.Config.offscreen`).
    scripted: bool = false,
    logger: sokol.app.Logger = .{},
};
pub var editor_hooks: ?EditorHooks = null;

var game: Game = undefined;
var cfg: app.Config = undefined;
var acc: f64 = 0;
var run_start: u64 = 0;
var last: u64 = 0;

var bench_n: u32 = 0;
var bench_written = false;
var mem_prev: fileio.MemStats = .{};

fn sampleMem() void {
    if (!prof.enabled) return;
    const m = fileio.memStats();
    prof.counter("mem.allocs", m.allocs - mem_prev.allocs);
    prof.counter("mem.bytes", m.bytes - mem_prev.bytes);
    prof.counter("mem.live_kb", m.live / 1024);
    mem_prev = m;
}

fn finishBench(o: struct { truncated: bool }) void {
    const b = cfg.bench orelse return;
    if (bench_written) return;
    bench_written = true;
    const buf = fileio.alloc.alloc(u8, 512 * 1024) catch return;
    defer fileio.alloc.free(buf);
    var w = std.Io.Writer.fixed(buf);
    const fb = gfx.fbSize();
    prof.writeReport(&w, .{ .build = switch (builtin.mode) {
        .Debug => "Debug",
        .ReleaseSafe => "ReleaseSafe",
        .ReleaseFast => "ReleaseFast",
        .ReleaseSmall => "ReleaseSmall",
    }, .backend = gfx.backendName(), .resolution = fb, .truncated = o.truncated }) catch {
        log.err("bench: report does not fit the buffer\n", .{});
        return;
    };
    var path_buf: [1024]u8 = undefined;
    const path = std.mem.printSentinel(&path_buf, "{s}", .{b.out_path}, 0) catch return;
    fileio.makeParentDirs(path);
    if (fileio.writeFile(path, w.buffered())) {
        log.info("bench: wrote {s} ({d} frames{s})\n", .{ b.out_path, prof.measuredFrames(), if (o.truncated) ", truncated" else "" });
    } else log.err("bench: cannot write {s}\n", .{b.out_path});
}

fn benchFrameDone() bool {
    const b = cfg.bench orelse return false;
    bench_n += 1;
    if (bench_n == b.warmup) prof.resetStats();
    if (bench_n < b.warmup + b.frames) return false;
    finishBench(.{ .truncated = false });
    return true;
}
extern "c" fn XResizeWindow(display: ?*const anyopaque, window: c_ulong, w: c_uint, h: c_uint) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn XFlush(display: ?*const anyopaque) c_int;

// sokol_app on X11 multiplies the window size by Xft.dpi / 96 whatever `high_dpi` says, so a 1600 x 900
// request on a 2x desktop is a 3200 x 1800 framebuffer (four times the pixels, and a benchmark at a
// resolution nobody asked for).
fn undoX11Scale() void {
    if (builtin.os.tag != .linux or cfg.offscreen or cfg.high_dpi or sapp.dpiScale() < 1.01) return;
    const display = sapp.x11GetDisplay() orelse return;
    const window: usize = @intFromPtr(sapp.x11GetWindow() orelse return);
    _ = XResizeWindow(display, window, @intCast(cfg.width), @intCast(cfg.height));
    _ = XFlush(display);
}

fn fixedClock(c: app.Config) bool {
    return c.lockstep and c.bench == null;
}

test "a lockstep benchmark times real work" {
    const g: gfx.GraphSource = .{ .name = "test" };
    try std.testing.expect(fixedClock(.{ .lockstep = true, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .lockstep = true, .bench = .{ .frames = 1, .out_path = "x" }, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .render_graph = g }));
}

extern fn gpu_frame_driver_start(window: ?*const anyopaque) void;

fn initCb() callconv(.c) void {
    undoX11Scale();
    if (builtin.os.tag == .macos and !cfg.offscreen and cfg.unthrottled and !cfg.vsync) gpu_frame_driver_start(sapp.macosGetWindow());
    gfx.hot_reload = gfx.hot_reload and !cfg.lockstep;
    game.input.live = !cfg.lockstep;
    startup.begin("window to init_cb").endAt(run_start);
    const m_gfx = startup.begin("gfx.init");
    gfx.init(cfg.render_graph);
    if (cfg.shot_size) |sz| gfx.setFixedSize(sz);
    m_gfx.end();
    game.audio.open(.{ .on = cfg.audio and !cfg.offscreen });
    game.input.pads.enabled = !cfg.offscreen;
    const m_game = startup.begin("game.init");
    game.init(game.ctx);
    m_game.end();
    if (editor_hooks) |h| h.init(h.ctx);
    last = stm.now();
    if (fixedClock(cfg)) prof.useFixedClock(1_000_000_000);
}

fn frameCb() callconv(.c) void {
    const frame0_start = stm.now();
    gfx.gpuTimerBegin();
    prof.frameBegin();
    const zf = prof.zone("frame");
    const now = stm.now();
    var dt = stm.sec(stm.diff(now, last));
    last = now;
    if (dt > 0.25) dt = 0.25;
    if (app.frame_count == 0 and cfg.loading_frame and !cfg.lockstep and cfg.bench == null) {
        gfx.beginFrame();
        gfx.endFrame();
        app.frame_count += 1;
        last = stm.now();
        if (cfg.report_startup) log.info("startup: loading frame presented {d:.1} ms after run()\n", .{stm.ms(stm.since(run_start))});
        zf.end();
        prof.frameEnd();
        return;
    }
    const ticking = if (editor_hooks) |h| h.ticking(h.ctx) else true;
    if (cfg.lockstep) {
        dt = app.tick_seconds;
        acc = app.tick_seconds;
        if (fixedClock(cfg)) prof.advanceClock(16_666_667);
    } else if (ticking) acc += dt else acc = 0;
    var ticks: u32 = 0;
    while (ticking and acc >= app.tick_seconds) {
        if (cfg.max_ticks_per_frame) |limit| {
            if (ticks >= limit) {
                acc = @mod(acc, app.tick_seconds);
                break;
            }
        }
        ticks += 1;
        acc -= app.tick_seconds;
        const zt = prof.zone("tick");
        game.input.beginTick();
        debug.beginTick();
        game.tick(game.ctx, @floatCast(app.tick_seconds * app.time_scale), @floatCast(app.tick_seconds));
        game.audio.advance(@floatCast(app.tick_seconds));
        debug.endTick();
        game.input.endTick();
        zt.end();
        if (app.quit_requested) break;
    }
    const zr = prof.zone("render.record");
    gfx.frame_dt = @floatCast(dt);
    gfx.beginFrame();
    if (editor_hooks) |h| h.frame(h.ctx, dt);
    const alpha: f32 = if (cfg.lockstep or !ticking) 1.0 else @floatCast(acc / app.tick_seconds);
    ecs.runRenderHooks(alpha);
    game.render(game.ctx, alpha, @floatCast(dt));
    if (editor_hooks) |h| h.afterRender(h.ctx);
    zr.end();
    const zs = prof.zone("render.submit");
    gfx.endFrame();
    zs.end();
    const first_frame = if (cfg.loading_frame and !cfg.lockstep and cfg.bench == null) @as(u64, 1) else 0;
    if (app.frame_count == first_frame and cfg.report_startup) {
        startup.begin("first frame").endAt(frame0_start);
        log.info("startup: first presented frame {d:.1} ms after run()\n", .{stm.ms(stm.since(run_start))});
        startup.report();
    }
    app.frame_count += 1;
    zf.end();
    sampleMem();
    prof.frameEnd();
    if (benchFrameDone()) {
        app.quit_requested = true;
        if (!cfg.offscreen) sapp.requestQuit();
    }
}

fn eventCb(ev: [*c]const sapp.Event) callconv(.c) void {
    if (editor_hooks) |h| {
        if (h.event(h.ctx, ev)) return;
        game.input.onEvent(ev);
        return;
    }
    if (prof.enabled and ev.*.type == .KEY_DOWN and ev.*.key_code == .F3) {
        if (!ev.*.key_repeat) prof.toggleOverlay();
        return;
    }
    game.input.onEvent(ev);
}

fn cleanupCb() callconv(.c) void {
    finishBench(.{ .truncated = true });
    game.shutdown(game.ctx);
    if (editor_hooks) |h| h.shutdown(h.ctx);
    game.audio.close();
    gfx.shutdownTimer();
    sokol.gfx.shutdown();
    // sokol_app does not return from `sapp.run` on macOS, so a failing exit code has to leave here.
    if (app.exit_code != 0) std.process.exit(app.exit_code);
}

extern fn objc_autoreleasePoolPush() ?*anyopaque;
extern fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

pub fn offscreenBlocker(o: struct { backend_can: bool, editor_without_script: bool }) ?[]const u8 {
    if (!o.backend_can) return "this build's graphics backend needs a window (offscreen runs support Metal and Vulkan)";
    if (o.editor_without_script) return "no script drives this editor session, so nothing would end it";
    return null;
}

test "an editor session runs offscreen only when a script drives it" {
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .editor_without_script = false }) == null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .editor_without_script = true }) != null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = false, .editor_without_script = false }) != null);
}

fn offscreenWanted(c: app.Config) bool {
    if (!c.offscreen or c.headless) return false;
    const editor_without_script = if (editor_hooks) |h| !h.scripted else false;
    if (offscreenBlocker(.{ .backend_can = gfx.offscreenSupported(), .editor_without_script = editor_without_script })) |w| {
        log.warn("app: not rendering offscreen, {s}; opening a window\n", .{w});
        return false;
    }
    return true;
}

// Every frame runs in an autorelease pool on macOS, which sokol_app provides in a window.
fn runOffscreen() u8 {
    cfg.offscreen = true;
    cfg.lockstep = true;
    const size = cfg.shot_size orelse math.Size{ .w = cfg.width, .h = cfg.height };
    cfg.shot_size = size;
    gfx.offscreen = true;
    gfx.offscreen_scale = @as(f32, @floatFromInt(size.w)) / @as(f32, @floatFromInt(cfg.width));
    const pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
    if (!gfx.createOffscreenDevice(size.w, size.h)) return 1;
    initCb();
    if (builtin.os.tag == .macos) objc_autoreleasePoolPop(pool);
    while (!app.quit_requested) {
        const frame_pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
        frameCb();
        if (builtin.os.tag == .macos) objc_autoreleasePoolPop(frame_pool);
    }
    cleanupCb();
    gfx.destroyOffscreenDevice();
    return app.exit_code;
}
