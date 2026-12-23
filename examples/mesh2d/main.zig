//! mesh2d: draws 2D meshes (`enginex.mesh2d`) and measures them. A grid of test sprites is drawn as
//! quads, as meshes of the same rectangle, as trimmed meshes and as `Mesh2D` components, and the
//! pictures must be the same bytes. It is also the fill bench: a stack of Courier's big plates
//! drawn as quads and as trimmed meshes.
//!
//!   zig build mesh2d -- [--scene=quad|rect|trim|comp|lit_quad|lit_rect|lit_trim|lit_comp|real_quad|real_trim]
//!                       [--shot=/abs/file.png] [--res=1600x900] [--lockstep] [--check]
//!   zig build test-mesh2d                          (window and GPU: the rendered check, `--check`)
//!   zig build mesh2d -- --smaa                     (slanted edges through the SMAA present pass)
//!   zig build test-mesh2d-aa-add                   (window and GPU: Add to graph for FXAA and SMAA, `--aa-add-check`)
//!   zig build test-mesh2d-smaa                     (window and GPU: SMAA's rendered check, `--smaa-check`)
//!   zig build -Doptimize=ReleaseFast mesh2d -- --bench=out.json --mode=quad|trim --layers=16
//!         [--image=examples/courier/assets/art/bg/outpost_mid.png] --frames=600 --warmup=120
//!         --no-vsync --unthrottled --res=1600x900
//!   zig build mesh2d -- --trim-report [file.png ...]  (vertices and area of art files, no window)
//!
//! Keys: Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");
const smaa_check = @import("smaa_check.zig");
const aa_add_check = @import("aa_add_check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var map: e.input.ActionMap(enum { quit }) = .{};

const Mode = enum { view, check, bench, smaa_check, aa_add_check };

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .trim,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 12,
        image: [:0]const u8 = "examples/courier/assets/art/bg/outpost_mid.png",
        layers: u32 = 8,
        mode: scenes.Mode = .quad,
        check: bool = false,
        smaa: bool = false,
        smaa_check: bool = false,
        aa_add_check: bool = false,
    };

    flags: Flags,
    mode: Mode,

    fn modeOf(bench: bool, flags: Flags) Mode {
        if (flags.aa_add_check) return .aa_add_check;
        if (flags.smaa_check) return .smaa_check;
        if (flags.check) return .check;
        return if (bench) .bench else .view;
    }

    pub fn graphName(ctx: *e.app.Ctx, flags: Flags) []const u8 {
        if (flags.smaa or flags.smaa_check) return "smaa.zon";
        return if (modeOf(ctx.flags.bench != null, flags) == .bench) "plain.zon" else "mesh2d.zon";
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "mesh2d";
        if (flags.check or flags.smaa_check or flags.aa_add_check) {
            cfg.lockstep = true;
            if (cfg.shot_size == null) cfg.shot_size = .{ 1600, 900 };
        }
    }

    pub fn init(g: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        g.* = .{ .flags = flags, .mode = modeOf(ctx.flags.bench != null, flags) };
        if (flags.smaa or flags.smaa_check) g.flags.scene = .smaa;
        scenes.bench_layers = flags.layers;
        scenes.bench_mode = flags.mode;
        try scenes.init(g.mode != .bench, if (g.mode == .bench) flags.image else null);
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
        switch (g.mode) {
            .view => {
                if (frame == 0) scenes.setup(g.flags.scene);
                scenes.record(alpha);
                if (g.flags.shot) |p| {
                    if (frame == g.flags.shot_frame) gfx.requestScreenshot(p);
                    if (frame == g.flags.shot_frame + 6) ctx.quit(0);
                }
            },
            .bench => {
                if (frame == 0) scenes.setup(.bench);
                scenes.record(alpha);
            },
            .aa_add_check => {
                if (aa_add_check.drive(frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                scenes.record(alpha);
            },
            .smaa_check => {
                if (smaa_check.drive(frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                scenes.record(alpha);
            },
            .check => {
                if (check.drive(frame)) |code| {
                    ctx.quit(code);
                    return;
                }
                scenes.record(alpha);
            },
        }
    }
};

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

/// Trims the art files named on the command line (or Courier's) and prints what is left, with no window.
fn trimReport(args: []const [:0]const u8) void {
    const gpa = e.fileio.alloc;
    var any = false;
    for (args[1..]) |a| {
        if (!std.mem.endsWith(u8, a, ".png")) continue;
        any = true;
        reportOne(gpa, a);
    }
    if (!any) for (scenes.real_paths) |p| reportOne(gpa, p);
}

fn reportOne(gpa: std.mem.Allocator, path: [:0]const u8) void {
    const img = gfx.readImageFile(path) orelse {
        std.debug.print("mesh2d: cannot read {s}\n", .{path});
        return;
    };
    defer img.deinit();
    var mesh = e.mesh2d.trim(gpa, img.px, @intCast(img.w), @intCast(img.h), .{}) catch return;
    defer mesh.deinit(gpa);
    var quad = e.mesh2d.rectMesh(gpa, @intCast(img.w), @intCast(img.h)) catch return;
    defer quad.deinit(gpa);
    const cov = e.mesh2d.coverageGaps(gpa, mesh, img.px, @intCast(img.w), @intCast(img.h), 0) catch return;
    std.debug.print("{s}: {d} x {d}, {d} vertices, {d} triangles, {d:.1} % of the rectangle, missed {d}, doubled {d}\n", .{ path, img.w, img.h, mesh.vertices.len, mesh.triangleCount(), mesh.area() / quad.area() * 100, cov.missed, cov.doubled });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (hasFlag(args, "trim-report")) return trimReport(args);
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
