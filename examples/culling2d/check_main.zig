//! The rendered check and the stress bench of culling2d. `zig build test-culling2d` runs `--check`; `zig build
//! culling2d-check -- --bench=out.json --sprites=20000` runs the bench. The game is `main.zig`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const Scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;

const Game = struct {
    pub const Flags = struct {
        sprites: u32 = 20000,
        lights: u32 = 8,
        no_cull: bool = false,
        check: bool = false,
    };

    check: bool,
    frame: u32,
    scenes: *Scenes,
    state: check.Check,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "culling2d";
        if (flags.check) {
            cfg.lockstep = true;
            cfg.shot_size = .{ 1600, 900 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        if (!flags.check and ctx.flags.bench == null) {
            log.err("culling2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        g.* = .{ .check = flags.check, .frame = 0, .scenes = try Scenes.create(.{ .gpa = e.fileio.alloc, .bench_sprites = flags.sprites, .bench_lights = flags.lights }), .state = .{} };
        if (flags.no_cull) gfx.culling = false;
    }

    pub fn deinit(g: *Game) void {
        g.scenes.deinit();
    }

    pub fn tick(g: *Game, _: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer g.frame += 1;
        if (g.check) {
            const r = g.state.drive(g.scenes, g.frame);
            if (r.done) |code| {
                ctx.quit(code);
                return;
            }
            g.scenes.record(r.frame);
        } else {
            g.scenes.setup(.bench);
            g.scenes.record(g.frame);
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "culling2d",
        .graph = "culling2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
