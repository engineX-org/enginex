//! skel2d: a jointed 2D character (`enginex.skel2d`) walking under a point light, with a normal map that turns
//! with its bones. The animation graph plays idle and walk by a speed and a wave of the right arm by a
//! second parameter. It is also the rendered check of 2D skeletal animation.
//!
//!   zig build skel2d -- [--scene=hero|still|seam|plate_rest|plate_turned|plate_ref|plate_mirror]
//!                       [--shot=/abs/file.png] [--lockstep] [--offscreen]
//!   zig build test-skel2d-render                 (rendered check, `--check`, runs offscreen)
//!
//! Keys: hold D or Right to walk, W to wave, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit, walk, wave }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .hero,
        shot: ?[:0]const u8 = null,
        check: bool = false,
    };

    flags: Flags,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "skel2d";
        cfg.lockstep = cfg.lockstep or flags.check;
        if (flags.check) cfg.shot_size = .{ 1600, 900 };
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags };
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
        map.bind(.walk, &.{ .{ .key = .D }, .{ .key = .RIGHT } });
        map.bind(.wave, &.{.{ .key = .W }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
        if (!g.flags.check) {
            const walking = g.flags.shot != null or map.pressed(.walk);
            scenes.setSpeed(if (walking) 1 else 0);
            scenes.setWave(if (map.pressed(.wave)) 1 else 0);
        }
        scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        defer frame += 1;
        if (g.flags.check) {
            if (check.drive(frame)) |code| {
                ctx.quit(code);
                return;
            }
        } else {
            if (frame == 0) scenes.setup(g.flags.scene);
            if (g.flags.shot) |p| {
                if (frame == 60) gfx.requestScreenshot(p);
                if (frame == 66) ctx.quit(0);
            }
        }
        scenes.record(alpha);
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
