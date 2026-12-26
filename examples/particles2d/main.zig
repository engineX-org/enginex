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
const e = @import("enginex");
const Scenes = @import("Scenes.zig");
const std = @import("std");

const gfx = e.gfx;
const Scene = Scenes.Scene;

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .demo,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 200,
    };

    flags: Flags,
    frame: u32,
    map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7 }),
    scenes: *Scenes,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "particles2d";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{ .flags = o.flags, .frame = 0, .map = .{}, .scenes = try Scenes.create(.{ .gpa = o.gpa, .draw = &o.ctx.run.draw }), .gpa = o.gpa };
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        g.map.bind(.s1, &.{.{ .key = ._1 }});
        g.map.bind(.s2, &.{.{ .key = ._2 }});
        g.map.bind(.s3, &.{.{ .key = ._3 }});
        g.map.bind(.s4, &.{.{ .key = ._4 }});
        g.map.bind(.s5, &.{.{ .key = ._5 }});
        g.map.bind(.s6, &.{.{ .key = ._6 }});
        g.map.bind(.s7, &.{.{ .key = ._7 }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        const order = [_]Scene{ .burst, .sheet, .blend, .cull, .fountain, .lit, .demo };
        inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7 }, 0..) |a, i| {
            if (g.map.justPressed(a)) g.scenes.setup(order[i]);
        }
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer g.frame += 1;
        if (g.frame == 0) g.scenes.setup(g.flags.scene);
        g.scenes.record(e.math.v2(0, 0));
        if (g.flags.shot) |p| {
            if (g.frame == g.flags.shot_frame) gfx.requestScreenshot(p);
            if (g.frame == g.flags.shot_frame + 6) ctx.quit(0);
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
