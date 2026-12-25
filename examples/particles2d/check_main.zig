//! The rendered check and the fill bench of particles2d. `zig build test-particles2d` runs `--check` and
//! `--check --repeat`; `zig build particles2d-check -- --bench=out.json --amount=100000` runs the bench. The game is
//! `main.zig`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const scenes = @import("scenes.zig");
const check = @import("check.zig");

var frame: u32 = 0;
var check_state: check.Check = .{};

const Game = struct {
    pub const Flags = struct {
        amount: u32 = 10_000,
        additive: bool = false,
        check: bool = false,
        repeat: bool = false,
    };

    check: bool,

    pub fn graphName(ctx: *e.app.Ctx, flags: Flags) []const u8 {
        return if (ctx.flags.bench != null and !flags.check) "plain.zon" else "particles2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "particles2d";
        if (flags.check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ 1280, 720 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        if (!flags.check and ctx.flags.bench == null) {
            log.err("particles2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        g.* = .{ .check = flags.check };
        scenes.bench_amount = flags.amount;
        scenes.bench_additive = flags.additive;
        check_state.repeat = flags.repeat;
        try scenes.init();
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, _: *e.app.Ctx, dt: f32) void {
        scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (g.check) {
            if (check_state.drive(frame)) |code| {
                ctx.quit(code);
                return;
            }
            scenes.record(check_state.eye);
        } else {
            if (frame == 0) scenes.setup(.bench);
            scenes.record(e.math.v2(0, 0));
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
