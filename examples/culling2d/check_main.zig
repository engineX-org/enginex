//! The rendered check and the stress bench of culling2d. `zig build test-culling2d` runs `--check`; `zig build
//! culling2d-check -- --bench=out.json --sprites=20000` runs the bench. The game is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const Scenes = @import("Scenes.zig");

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
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "culling2d";
        if (flags.check) {
            cfg.lockstep = true;
            cfg.shot_size = .{ .w = 1600, .h = 900 };
        }
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const gx = o.ctx.gfx;
        if (!o.flags.check and o.ctx.flags.bench == null) {
            log.err("culling2d-check: needs --check or --bench=<file>\n", .{});
            std.process.exit(2);
        }
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{ .check = o.flags.check, .frame = 0, .scenes = try Scenes.create(.{ .gpa = o.gpa, .link = &o.ctx.run.link, .bench_sprites = o.flags.sprites, .bench_lights = o.flags.lights }), .state = .{}, .gpa = o.gpa };
        if (o.flags.no_cull) gx.culling = false;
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
            const r = g.state.drive(gx, g.scenes, g.frame);
            if (r.done) |code| {
                ctx.quit(code);
                return;
            }
            g.scenes.record(gx, r.frame);
        } else {
            g.scenes.setup(gx, .bench);
            g.scenes.record(gx, g.frame);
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
