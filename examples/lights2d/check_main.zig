//! The rendered check and the bench of lights2d. `zig build test-lights2d` runs `--check`; `zig build
//! lights2d-check -- --bench=out.json --lights=16 --occluders=500` runs the bench. The game is `main.zig`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const scenes = @import("scenes.zig");
const check = @import("check.zig");

var frame: u32 = 0;

const Game = struct {
    pub const Flags = struct {
        repeat: u32 = 1,
        lights: u32 = 8,
        occluders: u32 = 200,
        check: bool = false,
    };

    flags: Flags,
    opts: scenes.Opts,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "lights2d";
        if (flags.check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ 1600, 900 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        if (!flags.check and ctx.flags.bench == null) {
            log.err("lights2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        g.* = .{ .flags = flags, .opts = .{ .lights = flags.lights, .occluders = flags.occluders } };
        e.lights2d.bench_repeat = flags.repeat;
        try scenes.init();
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (g.flags.check) {
            if (check.drive(frame)) |code| {
                ctx.quit(code);
                return;
            }
            scenes.animate(check.seriesFrame(frame));
            scenes.record(frame);
        } else {
            if (frame == 0) scenes.setup(.bench, g.opts);
            scenes.record(frame);
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "lights2d",
        .graph = "lights2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
