//! The rendered check of sprite2d: `zig build test-sprite2d` runs `--check`. The game is `main.zig`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const Scenes = @import("scenes.zig");
const check = @import("check.zig");

const Game = struct {
    frame: u32,
    scenes: Scenes,
    check: check.Check,

    pub const Flags = struct {
        check: bool = false,
    };

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "sprite2d";
        cfg.lockstep = true;
        cfg.shot_size = .{ 1600, 900 };
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .frame = 0, .scenes = Scenes.init(), .check = .{} };
        if (!flags.check) {
            log.err("sprite2d-check: needs --check\n", .{});
            std.process.exit(2);
        }
    }

    pub fn deinit(g: *Game) void {
        g.scenes.deinit();
    }

    pub fn tick(g: *Game, _: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer g.frame += 1;
        if (g.check.drive(&g.scenes, g.frame)) |code| {
            ctx.quit(code);
            return;
        }
        g.scenes.record();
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
