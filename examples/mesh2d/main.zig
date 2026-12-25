//! mesh2d: draws 2D meshes (`enginex.mesh2d`). A grid of test sprites is drawn as quads, as meshes of the
//! same rectangle, as trimmed meshes and as `Mesh2D` components, and the pictures must be the same bytes.
//!
//!   zig build mesh2d -- [--scene=quad|rect|trim|comp|lit_quad|lit_rect|lit_trim|lit_comp|real_quad|real_trim]
//!                       [--shot=/abs/file.png] [--res=1600x900] [--lockstep]
//!   zig build mesh2d -- --smaa                     (slanted edges through the SMAA present pass)
//!
//! The rendered checks, the fill bench and the trim report are in `check_main.zig`:
//!   zig build test-mesh2d                          (window and GPU: the rendered check, `--check`)
//!   zig build test-mesh2d-aa-add                   (window and GPU: Add to graph for FXAA and SMAA, `--aa-add-check`)
//!   zig build test-mesh2d-smaa                     (window and GPU: SMAA's rendered check, `--smaa-check`)
//!   zig build -Doptimize=ReleaseFast mesh2d-check -- --bench=out.json --mode=quad|trim --layers=16
//!         [--image=examples/courier/assets/art/bg/outpost_mid.png] --frames=600 --warmup=120
//!         --no-vsync --unthrottled --res=1600x900
//!   zig build mesh2d-check -- --trim-report [file.png ...]  (vertices and area of art files, no window)
//!
//! Keys: Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit }) = .{};

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .trim,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 12,
        smaa: bool = false,
    };

    flags: Flags,

    pub fn graphName(_: *e.app.Ctx, flags: Flags) []const u8 {
        return if (flags.smaa) "smaa.zon" else "mesh2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "mesh2d";
    }

    pub fn init(g: *Game, _: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags };
        if (flags.smaa) g.flags.scene = .smaa;
        try scenes.init(true, null);
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn deinit(_: *Game) void {
        scenes.deinit();
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, _: f32) void {
        map.update();
        if (map.justPressed(.quit)) ctx.quit(0);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        defer frame += 1;
        if (frame == 0) scenes.setup(g.flags.scene);
        scenes.record(alpha);
        if (g.flags.shot) |p| {
            if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
            if (frame == g.flags.shot_frame + 6) ctx.quit(0);
        }
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "mesh2d",
        .graph = "mesh2d.zon",
        .files = @import("game_files").files,
        .assets = false,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
