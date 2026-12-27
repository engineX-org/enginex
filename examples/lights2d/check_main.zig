//! The rendered check and the bench of lights2d. `zig build test-lights2d` runs `--check`; `zig build
//! lights2d-check -- --bench=out.json --lights=16 --occluders=500` runs the bench. The game is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const Scenes = @import("Scenes.zig");

const Game = struct {
    pub const Flags = struct {
        repeat: u32 = 1,
        lights: u32 = 8,
        occluders: u32 = 200,
        check: bool = false,
    };

    flags: Flags,
    opts: Scenes.Opts,
    frame: u32,
    scenes: *Scenes,
    check: check.Check,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "lights2d";
        if (flags.check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ .w = 1600, .h = 900 };
        }
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        if (!o.flags.check and o.ctx.flags.bench == null) {
            log.err("lights2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        const scenes = try Scenes.create(.{ .gpa = o.gpa, .link = &o.ctx.run.link });
        g.* = .{ .flags = o.flags, .opts = .{ .lights = o.flags.lights, .occluders = o.flags.occluders }, .frame = 0, .scenes = scenes, .check = .{ .scenes = scenes }, .gpa = o.gpa };
        o.ctx.gfx.lights2d.bench_repeat = o.flags.repeat;
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.flags.check) {
            if (g.check.drive(gx, g.frame)) |code| {
                ctx.quit(code);
                return;
            }
            g.scenes.animate(check.seriesFrame(g.frame));
            g.scenes.record(gx, g.frame);
        } else {
            if (g.frame == 0) g.scenes.setup(gx, .bench, g.opts);
            g.scenes.record(gx, g.frame);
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
