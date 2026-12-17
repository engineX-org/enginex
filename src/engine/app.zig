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

pub const Config = struct {
    title: [:0]const u8 = "Courier",
    width: i32 = 1600,
    height: i32 = 900,
    headless: bool = false,
    audio: bool = true,
};

var game: Game = undefined;
var cfg: Config = .{};
var acc: f64 = 0;
var last: u64 = 0;
pub var time_scale: f32 = 1.0;
pub var quit_requested = false;
pub var exit_code: u8 = 0;
pub var frame_count: u64 = 0;
pub var fullscreen = false;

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
    gfx.init();
    audio.init(cfg.audio);
    input.gamepad.init(true);
    game.init(game.ctx);
    last = stm.now();
}

fn frameCb() callconv(.c) void {
    const now = stm.now();
    var dt = stm.sec(stm.diff(now, last));
    last = now;
    if (dt > 0.25) dt = 0.25;
    acc += dt;
    while (acc >= TICK) {
        acc -= TICK;
        input.beginTick();
        game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
        input.endTick();
        if (quit_requested) break;
    }
    gfx.beginFrame();
    game.render(game.ctx, @floatCast(acc / TICK), @floatCast(dt));
    gfx.endFrame();
    frame_count += 1;
}

fn eventCb(ev: [*c]const sapp.Event) callconv(.c) void {
    input.onEvent(ev);
}

fn cleanupCb() callconv(.c) void {
    game.shutdown(game.ctx);
    audio.shutdown();
    sokol.gfx.shutdown();
}

pub fn run(g: Game, c: Config) u8 {
    game = g;
    cfg = c;
    if (c.headless) {
        gfx.headless = true;
        gfx.setHeadlessSize(1280, 720);
        audio.init(false);
        game.init(game.ctx);
        while (!quit_requested) {
            input.beginTick();
            game.tick(game.ctx, @floatCast(TICK * time_scale), @floatCast(TICK));
            input.endTick();
            // Headless still records frames so render-side state machines advance.
            gfx.beginFrame();
            game.render(game.ctx, 0, @floatCast(TICK));
            frame_count += 1;
        }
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
        .high_dpi = true,
        .window_title = c.title,
        .logger = .{ .func = sokol.log.func },
    });
    return exit_code;
}
