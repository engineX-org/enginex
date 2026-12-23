//! culling2d: a 2D game that shows the culling of the canvas (`gfx.culling`) and checks it. A big world is
//! drawn through one camera, a zoomed camera and two cameras side by side, with parallax plates, rotated and
//! scaled sprites, meshes and soft lights at the edge of the view. It is also the stress bench.
//!
//!   zig build culling2d -- [--scene=single|zoom|split] [--no-cull] [--shot=/abs/file.png]
//!                          [--res=1600x900] [--lockstep] [--check]
//!   zig build test-culling2d                       (window and GPU: the rendered check, `--check`)
//!   zig build -Doptimize=ReleaseFast culling2d -- --bench=out.json --sprites=20000 [--no-cull]
//!                          --frames=600 --warmup=120 --no-vsync --unthrottled --res=1600x900
//!
//! Keys: Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .single,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 12,
        sprites: u32 = 20000,
        lights: u32 = 8,
        no_cull: bool = false,
        check: bool = false,
    };

    flags: Flags,
    bench: bool,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "culling2d";
        if (flags.check) {
            cfg.lockstep = true;
            cfg.shot_size = .{ 1600, 900 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags, .bench = ctx.flags.bench != null };
        scenes.bench_sprites = flags.sprites;
        scenes.bench_lights = flags.lights;
        if (flags.no_cull) gfx.culling = false;
        try scenes.init();
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        scenes.tick(dt);
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (g.flags.check) {
            const r = check.drive(frame);
            if (r.done) |code| {
                ctx.quit(code);
                return;
            }
            scenes.record(r.frame);
        } else if (g.bench) {
            scenes.setup(.bench);
            scenes.record(frame);
        } else {
            if (frame == 0) scenes.setup(g.flags.scene);
            scenes.record(frame);
            if (g.flags.shot) |p| {
                if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
                if (frame == g.flags.shot_frame + 6) ctx.quit(0);
            }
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
