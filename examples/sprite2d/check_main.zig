//! The rendered check of sprite2d: `zig build test-sprite2d` runs `--check`. The game is `main.zig`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const scenes = @import("scenes.zig");
const check = @import("check.zig");

var frame: u32 = 0;

const Game = struct {
    pub const Flags = struct {
        check: bool = false,
    };

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "sprite2d";
        cfg.lockstep = true;
        cfg.shot_size = .{ 1600, 900 };
    }

    pub fn init(_: *Game, _: *e.app.Ctx, flags: Flags) !void {
        if (!flags.check) {
            log.err("sprite2d-check: needs --check\n", .{});
            std.process.exit(2);
        }
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, _: *e.app.Ctx, dt: f32) void {
        scenes.tick(dt);
    }

    pub fn render(_: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (check.drive(frame)) |code| {
            ctx.quit(code);
            return;
        }
        scenes.record();
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "sprite2d",
        .graph = "sprite2d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
