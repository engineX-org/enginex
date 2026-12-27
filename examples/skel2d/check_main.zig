//! The rendered check of skel2d: `zig build test-skel2d-render` runs `--check`. The game is `main.zig`.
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
        cfg.title = "skel2d";
        cfg.lockstep = true;
        cfg.shot_size = .{ .w = 1600, .h = 900 };
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .frame = 0, .scenes = Scenes.init(.{ .link = &o.ctx.run.link }), .check = .{ .scenes = &g.scenes }, .gpa = o.gpa };
        if (!o.flags.check) {
            log.err("skel2d-check: needs --check\n", .{});
            std.process.exit(2);
        }
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        const gx = ctx.gfx;
        g.scenes.tick(dt);
        defer g.frame += 1;
        if (g.check.drive(gx, g.frame)) |code| ctx.quit(code);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        const gx = ctx.gfx;
        g.scenes.record(gx, alpha);
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "skel2d",
        .graph = "skel2d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
