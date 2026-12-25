//! particles2d: GPU particles in 2D (`enginex.particles2d`).
//!
//!   zig build particles2d -- [--scene=burst|sheet|blend|cull|fountain|lit|demo]
//!                            [--shot=/abs/file.png] [--shot-frame=N] [--res=1280x720] [--lockstep]
//!
//! The rendered check and the fill bench are in `check_main.zig`:
//!   zig build test-particles2d                    (window and GPU: the rendered check, `--check` then `--check --repeat`)
//!   zig build -Doptimize=ReleaseFast particles2d-check -- --bench=out.json --amount=100000 [--additive]
//!         --frames=600 --warmup=120 --no-vsync --unthrottled --res=1280x720
//!
//! Keys: 1 to 7 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7 }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .demo,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 200,
    };

    flags: Flags,

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "particles2d";
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags };
        try scenes.init();
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
        map.bind(.s1, &.{.{ .key = ._1 }});
        map.bind(.s2, &.{.{ .key = ._2 }});
        map.bind(.s3, &.{.{ .key = ._3 }});
        map.bind(.s4, &.{.{ .key = ._4 }});
        map.bind(.s5, &.{.{ .key = ._5 }});
        map.bind(.s6, &.{.{ .key = ._6 }});
        map.bind(.s7, &.{.{ .key = ._7 }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
        const order = [_]Scene{ .burst, .sheet, .blend, .cull, .fountain, .lit, .demo };
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7 }, 0..) |a, i| {
            if (map.justPressed(a)) scenes.setup(order[i]);
        }
        scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (frame == 0) scenes.setup(g.flags.scene);
        scenes.record(e.math.v2(0, 0));
        if (g.flags.shot) |p| {
            if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
            if (frame == g.flags.shot_frame + 6) ctx.quit(0);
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
