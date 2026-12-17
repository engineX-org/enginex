//! Application loop: fixed 60 Hz physics ticks with render interpolation, like Godot with
//! physics_ticks_per_second = 60 and physics interpolation on. Engine.time_scale scales the
//! tick delta but not the tick rate, as in Godot.
//!
//! Headless mode runs the same ticks with no window, audio or GPU, as fast as possible.
const std = @import("std");
const sokol = @import("sokol");
const sapp = sokol.app;
const stm = sokol.time;
const gfx = @import("gfx.zig");
const audio = @import("audio.zig");
const input = @import("input.zig");
const fileio = @import("fileio.zig");
const prof = @import("profiler.zig");
const builtin = @import("builtin");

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
    title: [:0]const u8 = "Courier",
    /// Names the per-user data folder (settings). Courier keeps "CourierZig" so old settings are found.
    app_name: []const u8 = "Game",
    width: i32 = 1600,
    height: i32 = 900,
    /// A window of `width` x `height` points on a high-DPI display is `dpi_scale` times larger in
    /// pixels. false asks for one pixel per point (a 3D app that sizes its own framebuffer).
    high_dpi: bool = true,
    headless: bool = false,
    audio: bool = true,
    bench: ?Bench = null,
    /// Deterministic frames for screenshot runs: every rendered frame runs exactly one tick, the
    /// wall clock is ignored, the render alpha is 1 and the profiler clock advances by one tick
    /// per frame. Two runs with the same seed and inputs draw the same images.
    lockstep: bool = false,
    /// false asks the platform not to wait for vblank. Only honoured on Metal (displaySyncEnabled);
    /// sokol_app cannot pass swap interval 0 to GL, use vblank_mode=0 there.
    vsync: bool = true,
    /// Print how long the app took from `run` to its first rendered frame (startup measurements).
    report_startup: bool = false,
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
    if (!cfg.headless) sapp.requestQuit();
}

pub fn setFullscreen(on: bool) void {
    if (cfg.headless or on == sapp.isFullscreen()) return;
    sapp.toggleFullscreen();
}

fn initCb() callconv(.c) void {
    stm.setup();
    gfx.hot_reload = gfx.hot_reload and !cfg.lockstep;
    gfx.init(cfg.render_graph);
    audio.init(cfg.audio);
    input.gamepad.init(true);
    game.init(game.ctx);
    if (editor_hooks) |h| h.init(h.ctx);
    last = stm.now();
    if (cfg.lockstep) prof.useFixedClock(1_000_000_000);
}

fn frameCb() callconv(.c) void {
    if (frame_count == 0 and cfg.report_startup) {
        std.debug.print("startup: first_frame ms_since_run={d:.1}\n", .{stm.ms(stm.since(run_start))});
    }
    gfx.gpuTimerBegin();
    prof.frameBegin();
    const zf = prof.zone("frame");
    const now = stm.now();
    var dt = stm.sec(stm.diff(now, last));
    last = now;
    if (dt > 0.25) dt = 0.25;
    const ticking = if (editor_hooks) |h| h.ticking(h.ctx) else true;
    if (cfg.lockstep) {
        dt = TICK;
        acc = TICK;
        prof.advanceClock(16_666_667);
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
        game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
        input.endTick();
        zt.end();
        if (quit_requested) break;
    }
    const zr = prof.zone("render.record");
    gfx.beginFrame();
    if (editor_hooks) |h| h.frame(h.ctx, dt);
    // Lockstep draws the state of the tick that just ran, not a blend with the one before.
    game.render(game.ctx, if (cfg.lockstep or !ticking) 1.0 else @floatCast(acc / TICK), @floatCast(dt));
    zr.end();
    const zs = prof.zone("render.submit");
    gfx.endFrame();
    zs.end();
    frame_count += 1;
    zf.end();
    sampleMem();
    prof.frameEnd();
    if (benchFrameDone()) sapp.requestQuit();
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
    sokol.gfx.shutdown();
}

pub fn run(g: Game, c: Config) u8 {
    game = g;
    cfg = c;
    stm.setup();
    run_start = stm.now();
    fileio.setAppName(c.app_name);
    if (c.headless) {
        stm.setup();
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
            game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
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
    sapp.run(.{
        .init_cb = initCb,
        .frame_cb = frameCb,
        .event_cb = eventCb,
        .cleanup_cb = cleanupCb,
        .width = c.width,
        .height = c.height,
        .high_dpi = c.high_dpi,
        .metal = .{ .disable_display_sync = !c.vsync },
        .window_title = c.title,
        .logger = if (editor_hooks) |h| h.logger else .{ .func = sokol.log.func },
    });
    return exit_code;
}
