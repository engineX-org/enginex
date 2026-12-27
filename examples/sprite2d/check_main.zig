//! The rendered check of sprite2d: `zig build test-sprite2d` runs `--check`. The game is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const Scenes = @import("Scenes.zig");

const Game = struct {
    frame: u32,
    scenes: Scenes,
    check: check.Check,
    gpa: std.mem.Allocator,

    pub const Flags = struct {
        check: bool = false,
    };

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "sprite2d";
        cfg.lockstep = true;
        cfg.shot_size = .{ .w = 1600, .h = 900 };
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .frame = 0, .scenes = Scenes.init(.{ .link = &o.ctx.run.link }), .check = .{}, .gpa = o.gpa };
        if (!o.flags.check) {
            log.err("sprite2d-check: needs --check\n", .{});
            std.process.exit(2);
        }
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, _: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.check.drive(gx, &g.scenes, g.frame)) |code| {
            ctx.quit(code);
            return;
        }
        g.scenes.record(gx);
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
