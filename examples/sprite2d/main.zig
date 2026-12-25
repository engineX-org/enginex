//! sprite2d: the built-in 2D drawing of the engine (`enginex.sprite2d`). Every scene is a scene file of
//! `Sprite2D` and light entities that the engine puts on the screen, with no drawing code in this
//! game. It is also their rendered check.
//!
//!   zig build sprite2d -- [--scene=lit|lit_flat|regions|regions_lit|order|shadow|anim|anim_lit|turned_lit|specular|specular_moved|overlap_lit|specular_mesh]
//!                         [--shot=/abs/file.png] [--check] [--lockstep] [--offscreen]
//!   zig build test-sprite2d                      (window and GPU: the rendered check, `--check`)
//!
//! Keys: 1 to 9 pick one of the first nine scenes, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8, s9 }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .lit,
        shot: ?[:0]const u8 = null,
        check: bool = false,
    };

    flags: Flags,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "sprite2d";
        cfg.lockstep = cfg.lockstep or flags.check;
        if (flags.check) cfg.shot_size = .{ 1600, 900 };
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags };
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
        map.bind(.s1, &.{.{ .key = ._1 }});
        map.bind(.s2, &.{.{ .key = ._2 }});
        map.bind(.s3, &.{.{ .key = ._3 }});
        map.bind(.s4, &.{.{ .key = ._4 }});
        map.bind(.s5, &.{.{ .key = ._5 }});
        map.bind(.s6, &.{.{ .key = ._6 }});
        map.bind(.s7, &.{.{ .key = ._7 }});
        map.bind(.s8, &.{.{ .key = ._8 }});
        map.bind(.s9, &.{.{ .key = ._9 }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        map.update();
        scenes.tick(dt);
        if (map.justPressed(.quit)) ctx.quit(0);
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8, .s9 }, 0..) |a, i| {
            if (map.justPressed(a)) scenes.setup(@fromBackingInt(@intCast(i)));
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (g.flags.check) {
            if (check.drive(frame)) |code| {
                ctx.quit(code);
                return;
            }
        } else {
            if (frame == 0) scenes.setup(g.flags.scene);
            if (g.flags.shot) |p| {
                if (frame == 12) gfx.requestScreenshot(p);
                if (frame == 18) ctx.quit(0);
            }
        }
        scenes.record();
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
