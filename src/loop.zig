const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sapp = sokol.app;
const stm = sokol.time;
const app = @import("app.zig");
const audio = @import("audio.zig");
const build_options = @import("build_options");
const builtin = @import("builtin");
const clock = @import("clock.zig");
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
    run: *app.Run,
    init: *const fn (ctx: *anyopaque) void,
    /// Fixed tick. `dt` is app.tick_seconds * run.time_scale; `real_dt` is app.tick_seconds.
    tick: *const fn (ctx: *anyopaque, dt: f32, real_dt: f32) void,
    /// Record a frame; `alpha` in [0,1) interpolates between the last two ticks. The render hooks of the worlds
    /// (`ecs.World.addRenderHook`) have run just before, with the same `alpha`, so the built-in components are drawn.
    render: *const fn (ctx: *anyopaque, alpha: f32, frame_dt: f32) void,
    shutdown: *const fn (ctx: *anyopaque) void,

    pub fn runTick(g: Game) void {
        g.input.beginTick();
        g.run.debug.beginTick();
        g.tick(g.ctx, @floatCast(app.tick_seconds * g.run.time_scale), @floatCast(app.tick_seconds));
        g.audio.advance(@floatCast(app.tick_seconds));
        g.run.debug.endTick();
        g.input.endTick();
    }

    /// Runs the app loop until the run quits and returns its exit code. `editor` hosts the frame.
    pub fn start(g: Game, o: struct { cfg: app.Config, editor: ?EditorHooks = null }) u8 {
        clock.ensure();
        defer prof.useRealClock();
        var lp: Loop = .{ .game = g, .cfg = o.cfg, .editor = o.editor, .run_start = stm.now() };
        const run = g.run;
        const c = o.cfg;
        const gx = run.gfx;
        run.app_name = c.app_name;
        if (c.headless) {
            gx.headless = true;
            if (!gx.setupHeadless(c.render_graph)) return 1;
            g.audio.open(.{ .on = false });
            g.init(g.ctx);
            while (!run.quit_requested) {
                run.profiler.frameBegin();
                const zf = prof.zone("frame");
                const zt = prof.zone("tick");
                g.runTick();
                zt.end();
                const zr = prof.zone("render.record");
                run.debug.frameDone();
                gx.beginFrame();
                run.link.run(0);
                g.render(g.ctx, 0, @floatCast(app.tick_seconds));
                zr.end();
                run.frame_count += 1;
                zf.end();
                lp.sampleMem();
                run.profiler.frameEnd();
                if (lp.benchFrameDone()) break;
            }
            lp.finishBench(.{ .truncated = true });
            g.shutdown(g.ctx);
            return run.exit_code;
        }
        if (lp.offscreenWanted()) return lp.runOffscreen();
        lp.cfg.offscreen = false;
        // Mesa reads this when the context is made, for drivers without the swap-control extension sokol_app uses.
        if (builtin.os.tag == .linux and !c.vsync) _ = setenv("vblank_mode", "0", 1);
        if (builtin.os.tag == .linux and c.lockstep) _ = setenv("AMD_DEBUG", "nooptvariant", 0);
        sapp.run(.{
            .init_userdata_cb = Loop.initCb,
            .frame_userdata_cb = Loop.frameCb,
            .event_userdata_cb = Loop.eventCb,
            .cleanup_userdata_cb = Loop.cleanupCb,
            .user_data = &lp,
            .width = c.width,
            .height = c.height,
            .high_dpi = c.high_dpi,
            .metal = .{ .disable_display_sync = !c.vsync },
            // Vulkan has no swap interval; this picks the immediate present mode instead of FIFO.
            .disable_vsync = !c.vsync,
            .window_title = c.title,
            .enable_clipboard = o.editor != null and o.editor.?.clipboard_bytes > 0,
            .clipboard_size = if (o.editor) |h| h.clipboard_bytes else 0,
            .logger = if (o.editor) |h| h.logger else .{ .func = sokol.log.func },
        });
        return run.exit_code;
    }
};

pub const Pace = struct {
    running: bool = true,
    /// Multiplies the time that passes while `running`: 0.5 runs the game at half speed.
    scale: f64 = 1,
    /// While not `running`: run exactly one tick.
    step: bool = false,
};

/// An editor that hosts the frame (see `editor/`). The app loop asks it before each tick and frame,
/// and hands it the window events.
pub const EditorHooks = struct {
    ctx: *anyopaque,
    /// After the game's `init`.
    init: *const fn (ctx: *anyopaque) void,
    shutdown: *const fn (ctx: *anyopaque) void,
    /// The last call of the run, after the game, the sound and the graphics shut down.
    exit: *const fn (ctx: *anyopaque) void,
    /// True when the editor used the event (the game does not see it).
    event: *const fn (ctx: *anyopaque, ev: *const sapp.Event) bool,
    /// How the game runs this frame (`Pace`). When it does not run, the frame draws the state of the last tick.
    pace: *const fn (ctx: *anyopaque) Pace,
    /// Once per frame after `Gfx.beginFrame` and before the game records its frame: builds the interface.
    frame: *const fn (ctx: *anyopaque, dt: f64) void,
    /// Once per frame after the game recorded its frame and before it is drawn: the editor adds what only
    /// its views show (the context preview).
    afterRender: *const fn (ctx: *anyopaque) void,
    /// A script or a check drives the session and ends it, so it can run with no window (`app.Config.offscreen`).
    /// A session without one runs with no window only when `app.Config.ends_itself` is set.
    scripted: bool = false,
    logger: sokol.app.Logger = .{},
    /// Size of sokol_app's clipboard buffer in bytes, terminating zero included: the longest text the
    /// editor reads from or writes to the system clipboard. 0 turns the clipboard off.
    clipboard_bytes: i32 = 0,
};

extern "c" fn XResizeWindow(display: ?*const anyopaque, window: c_ulong, w: c_uint, h: c_uint) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn XFlush(display: ?*const anyopaque) c_int;
extern fn gpu_frame_driver_start(window: ?*const anyopaque) void;
extern fn objc_autoreleasePoolPush() ?*anyopaque;
extern fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

fn fixedClock(c: app.Config) bool {
    return c.lockstep and c.bench == null;
}

test "a lockstep benchmark times real work" {
    const g: gfx.GraphSource = .{ .name = "test" };
    try std.testing.expect(fixedClock(.{ .lockstep = true, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .lockstep = true, .bench = .{ .frames = 1, .out_path = "x" }, .render_graph = g }));
    try std.testing.expect(!fixedClock(.{ .render_graph = g }));
}

const Loop = struct {
    game: Game,
    cfg: app.Config,
    editor: ?EditorHooks,
    run_start: u64,
    acc: f64 = 0,
    last: u64 = 0,
    bench_n: u32 = 0,
    bench_written: bool = false,
    mem_prev: fileio.MemStats = .{},

    fn sampleMem(lp: *Loop) void {
        if (!prof.enabled) return;
        const m = fileio.memStats();
        prof.counter("mem.allocs", m.allocs - lp.mem_prev.allocs);
        prof.counter("mem.bytes", m.bytes - lp.mem_prev.bytes);
        prof.counter("mem.live_kb", m.live / 1024);
        lp.mem_prev = m;
    }

    fn finishBench(lp: *Loop, o: struct { truncated: bool }) void {
        const b = lp.cfg.bench orelse return;
        if (lp.bench_written) return;
        lp.bench_written = true;
        const buf = fileio.alloc.alloc(u8, 512 * 1024) catch return;
        defer fileio.alloc.free(buf);
        var w = std.Io.Writer.fixed(buf);
        const gx = lp.game.run.gfx;
        const fb = gx.fbSize();
        lp.game.run.profiler.writeReport(&w, .{ .build = switch (builtin.mode) {
            .Debug => "Debug",
            .ReleaseSafe => "ReleaseSafe",
            .ReleaseFast => "ReleaseFast",
            .ReleaseSmall => "ReleaseSmall",
        }, .backend = gx.backendName(), .resolution = fb, .truncated = o.truncated }) catch {
            log.err("bench: report does not fit the buffer\n", .{});
            return;
        };
        var path_buf: [1024]u8 = undefined;
        const path = std.mem.printSentinel(&path_buf, "{s}", .{b.out_path}, 0) catch return;
        fileio.makeParentDirs(path);
        if (fileio.writeFile(path, w.buffered())) {
            log.info("bench: wrote {s} ({d} frames{s})\n", .{ b.out_path, lp.game.run.profiler.measuredFrames(), if (o.truncated) ", truncated" else "" });
        } else log.err("bench: cannot write {s}\n", .{b.out_path});
    }

    fn benchFrameDone(lp: *Loop) bool {
        const b = lp.cfg.bench orelse return false;
        lp.bench_n += 1;
        if (lp.bench_n == b.warmup) lp.game.run.profiler.reset();
        if (lp.bench_n < b.warmup + b.frames) return false;
        lp.finishBench(.{ .truncated = false });
        return true;
    }

    // sokol_app on X11 multiplies the window size by Xft.dpi / 96 whatever `high_dpi` says, so a 1600 x 900
    // request on a 2x desktop is a 3200 x 1800 framebuffer (four times the pixels, and a benchmark at a
    // resolution nobody asked for).
    fn undoX11Scale(lp: *const Loop) void {
        const cfg = lp.cfg;
        if (builtin.os.tag != .linux or cfg.offscreen or cfg.high_dpi or sapp.dpiScale() < 1.01) return;
        const display = sapp.x11GetDisplay() orelse return;
        const window: usize = @intFromPtr(sapp.x11GetWindow() orelse return);
        _ = XResizeWindow(display, window, @intCast(cfg.width), @intCast(cfg.height));
        _ = XFlush(display);
    }

    fn initCb(user_data: ?*anyopaque) callconv(.c) void {
        const lp: *Loop = @ptrCast(@alignCast(user_data));
        const game = lp.game;
        const cfg = lp.cfg;
        const gx = game.run.gfx;
        lp.undoX11Scale();
        if (builtin.os.tag == .macos and !cfg.offscreen and cfg.unthrottled and !cfg.vsync) gpu_frame_driver_start(sapp.macosGetWindow());
        gx.hot_reload = gx.hot_reload and !cfg.lockstep;
        game.input.live = !cfg.lockstep;
        const times = &game.run.startup;
        startup.Mark.begin(times, "window to init_cb").endAt(lp.run_start);
        const m_gfx = startup.Mark.begin(times, "gfx.init");
        gx.setup(.{ .graph = cfg.render_graph, .buffer_pool_size = cfg.buffer_pool_size, .image_pool_size = cfg.image_pool_size, .view_pool_size = cfg.view_pool_size, .uniform_buffer_size = cfg.uniform_buffer_size });
        game.run.assets.device = true;
        if (comptime build_options.editor) {
            game.run.assets.hot.app = game.run.app_name;
            for (cfg.render_graph.shader_dirs) |dir| game.run.assets.hot.addDir(dir);
        }
        if (cfg.shot_size) |sz| gx.setFixedSize(sz);
        m_gfx.end();
        game.audio.open(.{ .on = cfg.audio and !cfg.offscreen });
        game.input.pads.enabled = !cfg.offscreen;
        const m_game = startup.Mark.begin(times, "game.init");
        game.init(game.ctx);
        m_game.end();
        if (lp.editor) |h| h.init(h.ctx);
        lp.last = stm.now();
        if (fixedClock(cfg)) prof.useFixedClock(1_000_000_000);
    }

    fn frameCb(user_data: ?*anyopaque) callconv(.c) void {
        const lp: *Loop = @ptrCast(@alignCast(user_data));
        const game = &lp.game;
        const cfg = &lp.cfg;
        const run = game.run;
        const gx = run.gfx;
        const frame0_start = stm.now();
        gx.gpuTimerBegin();
        run.profiler.frameBegin();
        const zf = prof.zone("frame");
        const now = stm.now();
        var dt = stm.sec(stm.diff(now, lp.last));
        lp.last = now;
        if (dt > 0.25) dt = 0.25;
        if (run.frame_count == 0 and cfg.loading_frame and !cfg.lockstep and cfg.bench == null) {
            gx.beginFrame();
            gx.endFrame(.{ .profiler = run.profiler, .debug = &run.debug, .assets = run.assets });
            run.frame_count += 1;
            lp.last = stm.now();
            if (cfg.report_startup) log.info("startup: loading frame presented {d:.1} ms after run()\n", .{stm.ms(stm.since(lp.run_start))});
            zf.end();
            run.profiler.frameEnd();
            return;
        }
        const pace: Pace = if (lp.editor) |h| h.pace(h.ctx) else .{};
        const ticking = pace.running or pace.step;
        if (cfg.lockstep) {
            dt = app.tick_seconds;
            lp.acc = app.tick_seconds;
            if (fixedClock(cfg.*)) prof.advanceClock(16_666_667);
        } else if (pace.running) lp.acc += dt * pace.scale else lp.acc = if (pace.step) app.tick_seconds else 0;
        var ticks: u32 = 0;
        while (ticking and lp.acc >= app.tick_seconds) {
            if (cfg.max_ticks_per_frame) |limit| {
                if (ticks >= limit) {
                    lp.acc = @mod(lp.acc, app.tick_seconds);
                    break;
                }
            }
            ticks += 1;
            lp.acc -= app.tick_seconds;
            const zt = prof.zone("tick");
            game.runTick();
            zt.end();
            if (run.quit_requested) break;
        }
        const zr = prof.zone("render.record");
        const sim_dt = if (pace.running) dt * pace.scale else dt;
        gx.frame_dt = @floatCast(sim_dt);
        if (comptime build_options.editor) if (gx.hot_reload) run.assets.hot.poll(gx, dt);
        gx.beginFrame();
        if (lp.editor) |h| h.frame(h.ctx, dt);
        const alpha: f32 = if (cfg.lockstep or !pace.running) 1.0 else @floatCast(lp.acc / app.tick_seconds);
        run.link.run(alpha);
        game.render(game.ctx, alpha, @floatCast(sim_dt));
        if (lp.editor) |h| h.afterRender(h.ctx);
        zr.end();
        const zs = prof.zone("render.submit");
        gx.endFrame(.{ .profiler = run.profiler, .debug = &run.debug, .assets = run.assets });
        zs.end();
        const first_frame = if (cfg.loading_frame and !cfg.lockstep and cfg.bench == null) @as(u64, 1) else 0;
        if (run.frame_count == first_frame and cfg.report_startup) {
            startup.Mark.begin(&run.startup, "first frame").endAt(frame0_start);
            log.info("startup: first presented frame {d:.1} ms after run()\n", .{stm.ms(stm.since(lp.run_start))});
            run.startup.report();
        }
        run.frame_count += 1;
        zf.end();
        lp.sampleMem();
        run.profiler.frameEnd();
        if (lp.benchFrameDone()) {
            run.quit_requested = true;
            if (!cfg.offscreen) sapp.requestQuit();
        }
    }

    fn eventCb(ev: [*c]const sapp.Event, user_data: ?*anyopaque) callconv(.c) void {
        const lp: *Loop = @ptrCast(@alignCast(user_data));
        if (lp.editor) |h| {
            if (h.event(h.ctx, ev)) return;
            lp.game.input.onEvent(ev);
            return;
        }
        if (prof.enabled and ev.*.type == .KEY_DOWN and ev.*.key_code == .F3) {
            if (!ev.*.key_repeat) lp.game.run.profiler.toggleOverlay();
            return;
        }
        lp.game.input.onEvent(ev);
    }

    fn cleanupCb(user_data: ?*anyopaque) callconv(.c) void {
        const lp: *Loop = @ptrCast(@alignCast(user_data));
        const game = lp.game;
        lp.finishBench(.{ .truncated = true });
        if (lp.editor) |h| h.shutdown(h.ctx);
        game.shutdown(game.ctx);
        game.audio.close();
        game.run.assets.unload();
        game.run.assets.device = false;
        game.run.gfx.shutdownTimer();
        sokol.gfx.shutdown();
        if (lp.editor) |h| h.exit(h.ctx);
        // sokol_app does not return from `sapp.run` on macOS, so a failing exit code has to leave here.
        if (game.run.exit_code != 0) std.process.exit(game.run.exit_code);
    }

    fn offscreenWanted(lp: *const Loop) bool {
        if (!lp.cfg.offscreen or lp.cfg.headless) return false;
        const scripted = if (lp.editor) |h| h.scripted else false;
        if (offscreenBlocker(.{ .backend_can = gfx.offscreenSupported(), .editor = lp.editor != null, .scripted = scripted, .ends_itself = lp.cfg.ends_itself })) |w| {
            log.warn("app: not rendering offscreen, {s}; opening a window\n", .{w});
            return false;
        }
        return true;
    }

    // Every frame runs in an autorelease pool on macOS, which sokol_app provides in a window.
    fn runOffscreen(lp: *Loop) u8 {
        const cfg = &lp.cfg;
        cfg.offscreen = true;
        cfg.lockstep = true;
        const size = cfg.shot_size orelse math.Size{ .w = cfg.width, .h = cfg.height };
        cfg.shot_size = size;
        const gx = lp.game.run.gfx;
        gx.offscreen = true;
        gx.offscreen_scale = @as(f32, @floatFromInt(size.w)) / @as(f32, @floatFromInt(cfg.width));
        const pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
        if (!gx.createOffscreenDevice(size.w, size.h)) return 1;
        initCb(lp);
        if (builtin.os.tag == .macos) objc_autoreleasePoolPop(pool);
        while (!lp.game.run.quit_requested) {
            const frame_pool = if (builtin.os.tag == .macos) objc_autoreleasePoolPush() else null;
            frameCb(lp);
            if (builtin.os.tag == .macos) objc_autoreleasePoolPop(frame_pool);
        }
        cleanupCb(lp);
        gfx.destroyOffscreenDevice();
        return lp.game.run.exit_code;
    }
};

/// Why a run that asks for `app.Config.offscreen` opens a window instead, or null when it runs offscreen.
/// An offscreen run takes no input, so an editor session runs that way only when something ends it: a
/// script or the editor check (`scripted`), or its last `--shot-frames` screenshot (`ends_itself`).
pub fn offscreenBlocker(o: struct { backend_can: bool, editor: bool = false, scripted: bool = false, ends_itself: bool = false }) ?[]const u8 {
    if (!o.backend_can) return "this build's graphics backend needs a window (offscreen runs support Metal and Vulkan)";
    if (o.editor and !o.scripted and !o.ends_itself) return "no script drives this editor session and no --shot-frames screenshot ends it, so nothing would end it";
    return null;
}

test "an editor session runs offscreen only when a script drives it or its last screenshot ends it" {
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true }) == null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .ends_itself = true }) == null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .editor = true, .scripted = true }) == null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .editor = true, .ends_itself = true }) == null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = true, .editor = true }) != null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = false }) != null);
    try std.testing.expect(offscreenBlocker(.{ .backend_can = false, .editor = true, .scripted = true, .ends_itself = true }) != null);
}
