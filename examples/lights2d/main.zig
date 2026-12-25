//! lights2d: a 2D game with no art that shows the soft lights of the engine (`enginex.lights2d`): point and
//! directional lights, shadows from occluder polygons that soften with the size of the light, normal
//! mapped sprites and light masks.
//!
//!   zig build lights2d -- [--scene=falloff|shadow|soft_small|soft_big|dir_small|dir_big|normal|masks|series]
//!                         [--shot=/abs/file.png] [--res=1600x900] [--fixed=WxH] [--lockstep]
//!
//! The rendered check and the bench are in `check_main.zig`:
//!   zig build test-lights2d                      (window and GPU: the rendered check, `--check`)
//!   zig build -Doptimize=ReleaseFast lights2d-check -- --bench=out.json --lights=16 --occluders=500
//!                                                --frames=600 --warmup=120 --no-vsync --unthrottled
//!
//! Keys: 1 to 9 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8, s9 }) = .{};

fn parseSize(text: []const u8) ?[2]i32 {
    var it = std.mem.splitScalar(u8, text, 'x');
    const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    if (w > 0 and h > 0) return .{ w, h };
    return null;
}

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .shadow,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 12,
        fixed: ?[:0]const u8 = null,
    };

    flags: Flags,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "lights2d";
        if (flags.fixed) |f| cfg.shot_size = parseSize(f);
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
        map.bind(.s8, &.{.{ .key = ._8 }});
        map.bind(.s9, &.{.{ .key = ._9 }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, _: f32) void {
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
        const order = [_]Scene{ .falloff, .shadow, .soft_small, .soft_big, .dir_small, .dir_big, .normal, .masks, .series };
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8, .s9 }, 0..) |a, i| {
            if (map.justPressed(a)) scenes.setup(order[i], .{});
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer frame += 1;
        if (frame == 0) scenes.setup(g.flags.scene, .{});
        scenes.animate(frame);
        scenes.record(frame);
        if (g.flags.shot) |p| {
            if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
            if (frame == g.flags.shot_frame + 6) ctx.quit(0);
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "lights2d",
        .graph = "lights2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
