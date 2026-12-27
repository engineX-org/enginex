//! sprite2d: the built-in 2D drawing of the engine (`enginex.sprite2d`). Every scene is a scene file of
//! `Sprite2D` and light entities that the engine puts on the screen, with no drawing code in this
//! game.
//!
//!   zig build sprite2d -- [--scene=lit|lit_flat|regions|regions_lit|order|shadow|anim|anim_lit|turned_lit|specular|specular_moved|overlap_lit|specular_mesh]
//!                         [--shot=/abs/file.png] [--lockstep] [--offscreen]
//!
//! The rendered check is in `check_main.zig`:
//!   zig build test-sprite2d                      (window and GPU: the rendered check, `--check`)
//!
//! Keys: 1 to 9 pick one of the first nine scenes, Esc quits.
const e = @import("enginex");
const Scenes = @import("Scenes.zig");
const std = @import("std");

const Scene = Scenes.Scene;

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .lit,
        shot: ?[:0]const u8 = null,
    };

    flags: Flags,
    frame: u32,
    map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8, s9 }),
    scenes: Scenes,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "sprite2d";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .flags = o.flags, .frame = 0, .map = .{}, .scenes = Scenes.init(.{ .link = &o.ctx.run.link }), .gpa = o.gpa };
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

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        g.scenes.tick(dt);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8, .s9 }, 0..) |a, i| {
            if (g.map.justPressed(a)) g.scenes.setup(@fromBackingInt(@intCast(i)));
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.frame == 0) g.scenes.setup(g.flags.scene);
        if (g.flags.shot) |p| {
            if (g.frame == 12) gx.requestScreenshot(p);
            if (g.frame == 18) ctx.quit(0);
        }
        g.scenes.record(gx);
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
