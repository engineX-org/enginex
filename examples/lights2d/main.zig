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
const e = @import("enginex");
const Scenes = @import("Scenes.zig");
const std = @import("std");

const Scene = Scenes.Scene;

fn parseSize(text: []const u8) ?e.math.Size {
    var it = std.mem.splitScalar(u8, text, 'x');
    const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    if (w > 0 and h > 0) return .{ .w = w, .h = h };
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
    frame: u32,
    map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8, s9 }),
    scenes: *Scenes,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "lights2d";
        if (flags.fixed) |f| cfg.shot_size = parseSize(f);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{ .flags = o.flags, .frame = 0, .map = .{}, .scenes = try Scenes.create(.{ .gpa = o.gpa, .link = &o.ctx.run.link }), .gpa = o.gpa };
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        g.map.bind(.s1, &.{.{ .key = ._1 }});
        g.map.bind(.s2, &.{.{ .key = ._2 }});
        g.map.bind(.s3, &.{.{ .key = ._3 }});
        g.map.bind(.s4, &.{.{ .key = ._4 }});
        g.map.bind(.s5, &.{.{ .key = ._5 }});
        g.map.bind(.s6, &.{.{ .key = ._6 }});
        g.map.bind(.s7, &.{.{ .key = ._7 }});
        g.map.bind(.s8, &.{.{ .key = ._8 }});
        g.map.bind(.s9, &.{.{ .key = ._9 }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        const order = [_]Scene{ .falloff, .shadow, .soft_small, .soft_big, .dir_small, .dir_big, .normal, .masks, .series };
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8, .s9 }, 0..) |a, i| {
            if (g.map.justPressed(a)) g.scenes.setup(gx, order[i], .{});
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.frame == 0) g.scenes.setup(gx, g.flags.scene, .{});
        g.scenes.animate(g.frame);
        g.scenes.record(gx, g.frame);
        if (g.flags.shot) |p| {
            if (g.frame == g.flags.shot_frame) gx.requestScreenshot(p);
            if (g.frame == g.flags.shot_frame + 6) ctx.quit(0);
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
