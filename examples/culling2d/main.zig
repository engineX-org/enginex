//! culling2d: a 2D game that shows the culling of the canvas (`Gfx.culling`) and checks it. A big world is
//! drawn through one camera, a zoomed camera and two cameras side by side, with parallax plates, rotated and
//! scaled sprites, meshes and soft lights at the edge of the view.
//!
//!   zig build culling2d -- [--scene=single|zoom|split] [--no-cull] [--shot=/abs/file.png]
//!                          [--res=1600x900] [--lockstep]
//!
//! The rendered check and the stress bench are in `check_main.zig`:
//!   zig build test-culling2d                       (window and GPU: the rendered check, `--check`)
//!   zig build -Doptimize=ReleaseFast culling2d-check -- --bench=out.json --sprites=20000 [--no-cull]
//!                          --frames=600 --warmup=120 --no-vsync --unthrottled --res=1600x900
//!
//! Keys: Esc quits.
const e = @import("enginex");
const Scenes = @import("Scenes.zig");
const std = @import("std");

const Scene = Scenes.Scene;

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .single,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 12,
        no_cull: bool = false,
    };

    flags: Flags,
    frame: u32,
    map: e.input.ActionMap(enum { quit }),
    scenes: *Scenes,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "culling2d";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const gx = o.ctx.gfx;
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.* = .{ .flags = o.flags, .frame = 0, .map = .{}, .scenes = try Scenes.create(.{ .gpa = o.gpa, .link = &o.ctx.run.link }), .gpa = o.gpa };
        if (o.flags.no_cull) gx.culling = false;
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.frame == 0) g.scenes.setup(gx, g.flags.scene);
        g.scenes.record(gx, g.frame);
        if (g.flags.shot) |p| {
            if (g.frame == g.flags.shot_frame) gx.requestScreenshot(p);
            if (g.frame == g.flags.shot_frame + 6) ctx.quit(0);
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
