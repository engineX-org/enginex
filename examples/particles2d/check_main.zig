//! The rendered check and the fill bench of particles2d. `zig build test-particles2d` runs `--check` and
//! `--check --repeat`; `zig build particles2d-check -- --bench=out.json --amount=100000` runs the bench. The game is
//! `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const Scenes = @import("Scenes.zig");

const Game = struct {
    pub const Flags = struct {
        amount: u32 = 10_000,
        additive: bool = false,
        check: bool = false,
        repeat: bool = false,
    };

    check: bool,
    frame: u32,
    scenes: *Scenes,
    check_state: check.Check,
    gpa: std.mem.Allocator,

    pub fn graphName(ctx: *e.app.Ctx, flags: Flags) []const u8 {
        return if (ctx.flags.bench != null and !flags.check) "plain.zon" else "particles2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "particles2d";
        if (flags.check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ .w = 1280, .h = 720 };
        }
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        if (!o.flags.check and o.ctx.flags.bench == null) {
            log.err("particles2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        const scenes = try Scenes.create(.{ .gpa = o.gpa, .link = &o.ctx.run.link, .bench_amount = o.flags.amount, .bench_additive = o.flags.additive });
        g.* = .{ .check = o.flags.check, .frame = 0, .scenes = scenes, .check_state = .{ .scenes = scenes, .repeat = o.flags.repeat }, .gpa = o.gpa };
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
        if (g.check) {
            if (g.check_state.drive(gx, g.frame)) |code| {
                ctx.quit(code);
                return;
            }
            g.scenes.record(gx, g.check_state.eye);
        } else {
            if (g.frame == 0) g.scenes.setup(gx, .bench);
            g.scenes.record(gx, e.math.v2(0, 0));
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "particles2d",
        .graph = "particles2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1280,
        .height = 720,
    });
}
