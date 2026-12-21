//! mesh2d: draws 2D meshes (`enginex.mesh2d`) and measures them. A grid of test sprites is drawn as
//! quads, as meshes of the same rectangle, as trimmed meshes and as `Mesh2D` components, and the
//! pictures must be the same bytes. It is also the fill bench: a stack of Courier's big plates
//! drawn as quads and as trimmed meshes.
//!
//!   zig build mesh2d -- [--scene=quad|rect|trim|comp|lit_quad|lit_rect|lit_trim|lit_comp|real_quad|real_trim]
//!                       [--shot=/abs/file.png] [--res=1600x900] [--lockstep]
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
var mode: enum { view, check, bench, smaa_check, aa_add_check } = .view;
var smaa_graph = false;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 12;
var scene_arg: Scene = .trim;
var bench_image: [:0]const u8 = "examples/courier/assets/art/bg/outpost_mid.png";
var map: e.input.ActionMap(enum { quit }) = .{};

fn init(_: *anyopaque) void {
    scenes.init(mode != .bench, if (mode == .bench) bench_image else null) catch @panic("mesh2d: cannot start");
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
}

fn shutdown(_: *anyopaque) void {
    scenes.deinit();
}

fn tick(_: *anyopaque, _: f32, _: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    defer frame += 1;
    switch (mode) {
        .view => {
            if (frame == 0) scenes.setup(scene_arg);
            scenes.record(alpha);
            if (shot_path) |p| {
                if (frame == shot_frame) gfx.requestScreenshot(p);
                if (frame == shot_frame + 6) e.app.requestQuit(0);
            }
        },
        .bench => {
            if (frame == 0) scenes.setup(.bench);
            scenes.record(alpha);
        },
        .aa_add_check => {
            if (aa_add_check.drive(frame)) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.record(alpha);
        },
        .smaa_check => {
            if (smaa_check.drive(frame)) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.record(alpha);
        },
        .check => {
            if (check.drive(frame)) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.record(alpha);
        },
    }
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

fn argInt(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch default;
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

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    if (hasFlag(args, "trim-report")) return trimReport(args);
    shot_path = argValue(args, "shot");
    shot_frame = argInt(args, "shot-frame", 12);
    if (argValue(args, "scene")) |s| scene_arg = std.meta.stringToEnum(Scene, s) orelse {
        std.debug.print("mesh2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    if (argValue(args, "image")) |p| bench_image = p;
    scenes.bench_layers = argInt(args, "layers", 8);
    if (argValue(args, "mode")) |s| scenes.bench_mode = std.meta.stringToEnum(scenes.Mode, s) orelse {
        std.debug.print("mesh2d: unknown mode '{s}'\n", .{s});
        std.process.exit(2);
    };
    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| {
        mode = .bench;
        bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    }
    if (hasFlag(args, "check")) mode = .check;
    if (hasFlag(args, "smaa") or hasFlag(args, "smaa-check")) {
        smaa_graph = true;
        scene_arg = .smaa;
    }
    if (hasFlag(args, "smaa-check")) mode = .smaa_check;
    if (hasFlag(args, "aa-add-check")) mode = .aa_add_check;
    var shot_size: ?[2]i32 = null;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (w > 0 and h > 0) shot_size = .{ w, h };
    }
    if ((mode == .check or mode == .smaa_check or mode == .aa_add_check) and shot_size == null) shot_size = .{ 1600, 900 };
    var win: [2]i32 = .{ 1600, 900 };
    const exact = argValue(args, "res") != null and mode != .check and mode != .smaa_check and mode != .aa_add_check;
    if (exact) {
        win = shot_size.?;
        shot_size = null;
    }

    var dummy: u8 = 0;
    const lit_graph = mode != .bench;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "mesh2d",
        .width = win[0],
        .height = win[1],
        .high_dpi = !exact,
        .app_name = "Mesh2D",
        .audio = false,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep") or mode == .check or mode == .smaa_check or mode == .aa_add_check,
        .shot_size = shot_size,
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .render_graph = .{
            .name = if (smaa_graph) "smaa.zon" else if (lit_graph) "mesh2d.zon" else "plain.zon",
            .embedded = if (smaa_graph) @embedFile("smaa.zon") else if (lit_graph) @embedFile("mesh2d.zon") else @embedFile("plain.zon"),
            .path = if (argValue(args, "graph")) |g| g else if (smaa_graph) e.fileio.project_dir ++ "/smaa.zon" else if (lit_graph) e.fileio.project_dir ++ "/mesh2d.zon" else e.fileio.project_dir ++ "/plain.zon",
        },
    });
    std.process.exit(code);
}
