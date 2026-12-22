//! Application loop: fixed 60 Hz physics ticks with render interpolation between ticks.
//! Engine.time_scale scales the tick delta but not the tick rate.
//!
//! Headless mode runs the same ticks with no window, audio or GPU, as fast as possible.
//! Offscreen mode runs lockstep frames on the GPU with no window and no display server.
const std = @import("std");
const sokol = @import("sokol");
const sapp = sokol.app;
const stm = sokol.time;
const clock = @import("clock.zig");
const gfx = @import("gfx.zig");
const audio = @import("audio.zig");
const input = @import("input.zig");
const fileio = @import("fileio.zig");
const prof = @import("profiler.zig");
const builtin = @import("builtin");
const startup = @import("startup.zig");
const debug = @import("debug.zig");
const paths = @import("platform/paths.zig");

pub const TICK: f64 = 1.0 / 60.0;

pub const Game = struct {
    ctx: *anyopaque,
    init: *const fn (ctx: *anyopaque) void,
    /// Fixed tick. `dt` is TICK * time_scale; `real_dt` is TICK.
    tick: *const fn (ctx: *anyopaque, dt: f32, real_dt: f32) void,
    /// Record a frame; `alpha` in [0,1) interpolates between the last two ticks.
    render: *const fn (ctx: *anyopaque, alpha: f32, frame_dt: f32) void,
    shutdown: *const fn (ctx: *anyopaque) void,
};

/// Run `warmup + frames` frames, write the profiler report to `out_path` and quit with code 0.
pub const Bench = struct {
    frames: u32,
    warmup: u32 = 60,
    out_path: []const u8,
};

pub const Config = struct {
    title: [:0]const u8 = "engineX",
    /// Names the per-user data folder (settings).
    app_name: []const u8 = "Game",
    width: i32 = 1600,
    height: i32 = 900,
    /// A window of `width` x `height` points on a high-DPI display is `dpi_scale` times larger in
    /// pixels. false asks for one pixel per point (a 3D app that sizes its own framebuffer).
    high_dpi: bool = true,
    headless: bool = false,
    /// Render on the GPU with no window and no display server: the engine makes the device itself
    /// (Metal on macOS, Vulkan on Linux), draws every frame into an image of `shot_size` (default
    /// `width` x `height`), and screenshots read that image. The run is lockstep, takes no input and
    /// plays no sound. Also on when the environment variable ENGINEX_OFFSCREEN is 1. A build or a game
    /// that cannot do it (OpenGL, Direct3D 11, an editor) prints why and opens a window instead.
    offscreen: bool = false,
    audio: bool = true,
    bench: ?Bench = null,
    /// Deterministic frames for screenshot runs: every rendered frame runs exactly one tick, the
    /// wall clock is ignored, the render alpha is 1 and the profiler clock advances by one tick
    /// per frame. Two runs with the same seed and inputs draw the same images.
    lockstep: bool = false,
    /// Whether the keyboard, mouse and gamepads reach `input`. null: yes, except in a lockstep run,
    /// whose frames must not depend on someone touching the mouse while it runs.
    live_input: ?bool = null,
    /// Draw every frame offscreen at this many pixels instead of into the window (`gfx.setFixedSize`),
    /// so screenshots do not depend on the display. For screenshot runs; the window shows that image scaled to fit.
    shot_size: ?[2]i32 = null,
    /// false asks the platform not to wait for vblank. Only honoured on Metal (displaySyncEnabled);
    /// sokol_app cannot pass swap interval 0 to GL, use vblank_mode=0 there.
    vsync: bool = true,
    /// macOS Metal only, with `vsync = false`: render frames continuously instead of once per display
    /// refresh (sokol_app's display link cannot run faster than the display). For benchmarks.
    unthrottled: bool = false,
    /// Print how long the app took from `run` to its first rendered frame (startup measurements).
    report_startup: bool = false,
    /// Present one empty frame (the render graph's clear colours) before the first tick, so a game
    /// that loads its assets in the first ticks shows a window with content instead of a grey one.
    loading_frame: bool = false,
    /// Most physics ticks run before a frame is drawn. When the game falls further behind, the
    /// rest of the backlog is dropped, so a sim that costs more than a frame slows down instead of
    /// spiralling. null keeps up with the wall clock (only frames over 0.25 s are clipped).
    max_ticks_per_frame: ?u32 = null,
    /// The render graph: the embedded text and, in Debug builds, a file to load and watch.
    render_graph: gfx.GraphSource,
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
    after_render: *const fn (ctx: *anyopaque) void,
    logger: sokol.app.Logger = .{},
};
pub var editor_hooks: ?EditorHooks = null;

var game: Game = undefined;
var cfg: Config = undefined;
var acc: f64 = 0;
var run_start: u64 = 0;
var last: u64 = 0;
pub var time_scale: f32 = 1.0;
pub var quit_requested = false;
pub var exit_code: u8 = 0;
pub var frame_count: u64 = 0;
pub var fullscreen = false;

var bench_n: u32 = 0;
var bench_written = false;
var mem_prev: fileio.MemStats = .{};

fn sampleMem() void {
    if (!prof.enabled) return;
    const m = fileio.mem_stats;
    prof.counter("mem.allocs", m.allocs - mem_prev.allocs);
    prof.counter("mem.bytes", m.bytes - mem_prev.bytes);
    prof.counter("mem.live_kb", m.live / 1024);
    mem_prev = m;
}

fn finishBench(truncated: bool) void {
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
    }, .backend = gfx.backendName(), .resolution = fb, .truncated = truncated }) catch {
        std.debug.print("bench: report does not fit the buffer\n", .{});
        return;
    };
    var path_buf: [1024]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buf, "{s}", .{b.out_path}, 0) catch return;
    fileio.makeParentDirs(path);
    if (fileio.writeFile(path, w.buffered())) {
        std.debug.print("bench: wrote {s} ({d} frames{s})\n", .{ b.out_path, prof.measuredFrames(), if (truncated) ", truncated" else "" });
    } else std.debug.print("bench: cannot write {s}\n", .{b.out_path});
}

/// Called after every frame. Returns true once the requested number of frames is measured.
fn benchFrameDone() bool {
    const b = cfg.bench orelse return false;
    bench_n += 1;
    if (bench_n == b.warmup) prof.resetStats();
    if (bench_n < b.warmup + b.frames) return false;
    finishBench(false);
    return true;
}

pub fn requestQuit(code: u8) void {
    exit_code = code;
    quit_requested = true;
    if (!cfg.headless and !cfg.offscreen) sapp.requestQuit();
}

pub fn setFullscreen(on: bool) void {
    if (cfg.headless or cfg.offscreen or on == sapp.isFullscreen()) return;
    sapp.toggleFullscreen();
}

extern "c" fn XResizeWindow(display: ?*const anyopaque, window: c_ulong, w: c_uint, h: c_uint) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn XFlush(display: ?*const anyopaque) c_int;

/// sokol_app on X11 multiplies the window size by Xft.dpi / 96 whatever `high_dpi` says, so a 1600 x 900
/// request on a 2x desktop is a 3200 x 1800 framebuffer (four times the pixels, and a benchmark at a
/// resolution nobody asked for). An app that asked for one pixel per point gets its size back here.
fn undoX11Scale() void {
    if (builtin.os.tag != .linux or cfg.offscreen or cfg.high_dpi or sapp.dpiScale() < 1.01) return;
    const display = sapp.x11GetDisplay() orelse return;
    const window: usize = @intFromPtr(sapp.x11GetWindow() orelse return);
    _ = XResizeWindow(display, window, @intCast(cfg.width), @intCast(cfg.height));
    _ = XFlush(display);
}

/// Lockstep runs the profiler on a manual clock so that frames are reproducible. That clock makes every
/// duration 0, so a benchmark (which times real work) never uses it.
fn fixedClock(c: Config) bool {
    return c.lockstep and c.bench == null;
}

test "a lockstep benchmark times real work" {
    const g: gfx.GraphSource = undefined;
    try std.testing.expect(fixedClock(.{ .lockstep = true, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .lockstep = true, .bench = .{ .frames = 1, .out_path = "x" }, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .render_graph = g }));
}

extern fn gpu_frame_driver_start(window: ?*const anyopaque) void;

fn initCb() callconv(.c) void {
    undoX11Scale();
    if (builtin.os.tag == .macos and !cfg.offscreen and cfg.unthrottled and !cfg.vsync) gpu_frame_driver_start(sapp.macosGetWindow());
    gfx.hot_reload = gfx.hot_reload and !cfg.lockstep;
    input.live = cfg.live_input orelse !cfg.lockstep;
    startup.begin("window to init_cb").endAt(run_start);
    const m_gfx = startup.begin("gfx.init");
    gfx.init(cfg.render_graph);
    if (cfg.shot_size) |sz| gfx.setFixedSize(sz[0], sz[1]);
    m_gfx.end();
    audio.init(cfg.audio and !cfg.offscreen);
    input.gamepad.init(!cfg.offscreen);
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
    if (frame_count == 0 and cfg.loading_frame and !cfg.lockstep and cfg.bench == null) {
        gfx.beginFrame();
        gfx.endFrame();
        frame_count += 1;
        last = stm.now();
        if (cfg.report_startup) std.debug.print("startup: loading frame presented {d:.1} ms after run()\n", .{stm.ms(stm.since(run_start))});
        zf.end();
        prof.frameEnd();
        return;
    }
    const ticking = if (editor_hooks) |h| h.ticking(h.ctx) else true;
    if (cfg.lockstep) {
        dt = TICK;
        acc = TICK;
        if (fixedClock(cfg)) prof.advanceClock(16_666_667);
    } else if (ticking) acc += dt else acc = 0;
    var ticks: u32 = 0;
    while (ticking and acc >= TICK) {
        if (cfg.max_ticks_per_frame) |limit| {
            if (ticks >= limit) {
                acc = @mod(acc, TICK);
                break;
            }
        }
        ticks += 1;
        acc -= TICK;
        const zt = prof.zone("tick");
        input.beginTick();
        debug.beginTick();
        game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
        debug.endTick();
        input.endTick();
        zt.end();
        if (quit_requested) break;
    }
    const zr = prof.zone("render.record");
    gfx.frame_dt = @floatCast(dt);
    gfx.beginFrame();
    if (editor_hooks) |h| h.frame(h.ctx, dt);
    // Lockstep draws the state of the tick that just ran, not a blend with the one before.
    game.render(game.ctx, if (cfg.lockstep or !ticking) 1.0 else @floatCast(acc / TICK), @floatCast(dt));
    if (editor_hooks) |h| h.after_render(h.ctx);
    zr.end();
    const zs = prof.zone("render.submit");
    gfx.endFrame();
    zs.end();
    if (frame_count == (if (cfg.loading_frame and !cfg.lockstep and cfg.bench == null) @as(u64, 1) else 0) and cfg.report_startup) {
        startup.begin("first frame").endAt(frame0_start);
        std.debug.print("startup: first presented frame {d:.1} ms after run()\n", .{stm.ms(stm.since(run_start))});
        startup.report();
    }
    frame_count += 1;
    zf.end();
    sampleMem();
    prof.frameEnd();
    if (benchFrameDone()) {
        quit_requested = true;
        if (!cfg.offscreen) sapp.requestQuit();
    }
}

fn eventCb(ev: [*c]const sapp.Event) callconv(.c) void {
    if (editor_hooks) |h| {
        if (h.event(h.ctx, ev)) return;
        input.onEvent(ev);
        return;
    }
    if (prof.enabled and ev.*.type == .KEY_DOWN and ev.*.key_code == .F3) {
        if (!ev.*.key_repeat) prof.toggleOverlay();
        return;
    }
    input.onEvent(ev);
}

fn cleanupCb() callconv(.c) void {
    finishBench(true);
    game.shutdown(game.ctx);
    if (editor_hooks) |h| h.shutdown(h.ctx);
    audio.shutdown();
    gfx.shutdownTimer();
    sokol.gfx.shutdown();
    // sokol_app does not return from `sapp.run` on macOS, so a failing exit code has to leave here.
    if (exit_code != 0) std.process.exit(exit_code);
}

extern fn objc_autoreleasePoolPush() ?*anyopaque;
extern fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

fn offscreenWanted(c: Config) bool {
    const penv: paths.ProcessEnv = .{};
    const env = penv.get("ENGINEX_OFFSCREEN");
    if (!c.offscreen and !(env != null and std.mem.eql(u8, env.?, "1"))) return false;
    if (c.headless) return false;
    const why: ?[]const u8 = if (!gfx.offscreenSupported())
        "this build's graphics backend needs a window (offscreen runs support Metal and Vulkan)"
    else if (editor_hooks != null)
        "the editor draws into a window"
    else
        null;
    if (why) |w| {
        std.debug.print("app: not rendering offscreen, {s}; opening a window\n", .{w});
        return false;
    }
    return true;
}

/// The frames of an offscreen run: the callbacks sokol_app would call, driven in a loop with no
/// window. Every frame runs in an autorelease pool on macOS, which sokol_app provides in a window.
fn runOffscreen() u8 {
    cfg.offscreen = true;
    cfg.lockstep = true;
    const size = cfg.shot_size orelse .{ cfg.width, cfg.height };
    cfg.shot_size = size;
    gfx.offscreen = true;
    const pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
    if (!gfx.createOffscreenDevice(size[0], size[1])) return 1;
    initCb();
    if (builtin.os.tag == .macos) objc_autoreleasePoolPop(pool);
    while (!quit_requested) {
        const frame_pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
        frameCb();
        if (builtin.os.tag == .macos) objc_autoreleasePoolPop(frame_pool);
    }
    cleanupCb();
    gfx.destroyOffscreenDevice();
    return exit_code;
}

pub fn run(g: Game, c: Config) u8 {
    game = g;
    cfg = c;
    clock.ensure();
    run_start = stm.now();
    fileio.setAppName(c.app_name);
    if (c.headless) {
        gfx.headless = true;
        gfx.setHeadlessSize(1280, 720);
        if (!gfx.initHeadless(c.render_graph)) return 1;
        audio.init(false);
        game.init(game.ctx);
        while (!quit_requested) {
            prof.frameBegin();
            const zf = prof.zone("frame");
            const zt = prof.zone("tick");
            input.beginTick();
            debug.beginTick();
            game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
            debug.endTick();
            input.endTick();
            zt.end();
            // Headless still records frames so render-side state machines advance.
            const zr = prof.zone("render.record");
            gfx.beginFrame();
            game.render(game.ctx, 0, @floatCast(TICK));
            zr.end();
            frame_count += 1;
            zf.end();
            sampleMem();
            prof.frameEnd();
            if (benchFrameDone()) break;
        }
        finishBench(true);
        game.shutdown(game.ctx);
        return exit_code;
    }
    if (offscreenWanted(c)) return runOffscreen();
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
    return exit_code;
}
