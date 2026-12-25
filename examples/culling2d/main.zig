//! culling2d: a 2D game that shows the culling of the canvas (`gfx.culling`) and checks it. A big world is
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
const std = @import("std");
const e = @import("enginex");
const Scenes = @import("scenes.zig");

const gfx = e.gfx;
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

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "culling2d";
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags, .frame = 0, .map = .{}, .scenes = try Scenes.create(.{ .gpa = e.fileio.alloc }) };
        if (flags.no_cull) gfx.culling = false;
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn deinit(g: *Game) void {
        g.scenes.deinit();
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
        g.map.update();
        if (g.map.justPressed(.quit)) ctx.quit(0);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer g.frame += 1;
        if (g.frame == 0) g.scenes.setup(g.flags.scene);
        g.scenes.record(g.frame);
        if (g.flags.shot) |p| {
            if (g.frame == g.flags.shot_frame) gfx.requestScreenshot(p);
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
