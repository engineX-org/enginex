//! lights2d: a 2D game with no art that shows the soft lights of the engine (`enginex.lights2d`): point and
//! directional lights, shadows from occluder polygons that soften with the size of the light, normal
//! mapped sprites and light masks. It is also their rendered check.
//!
//!   zig build lights2d -- [--scene=falloff|shadow|soft_small|soft_big|dir_small|dir_big|normal|masks|series]
//!                         [--shot=/abs/file.png] [--res=1600x900] [--lockstep]
//!   zig build test-lights2d                      (window and GPU: the rendered check, `--check`)
//!   zig build -Doptimize=ReleaseFast lights2d -- --bench=out.json --lights=16 --occluders=500
//!                                                --frames=600 --warmup=120 --no-vsync --unthrottled
//!
//! Keys: 1 to 9 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var mode: enum { view, check, bench } = .view;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 12;
var scene_arg: Scene = .shadow;
var bench_opts: scenes.Opts = .{};
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8, s9 }) = .{};

fn init(_: *anyopaque) void {
    scenes.init() catch @panic("lights2d: cannot start");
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

fn shutdown(_: *anyopaque) void {
    scenes.deinit();
}

fn tick(_: *anyopaque, _: f32, _: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    const order = [_]Scene{ .falloff, .shadow, .soft_small, .soft_big, .dir_small, .dir_big, .normal, .masks, .series };
    inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8, .s9 }, 0..) |a, i| {
        if (map.justPressed(a)) scenes.setup(order[i], bench_opts);
    }
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    defer frame += 1;
    switch (mode) {
        .view => {
            if (frame == 0) scenes.setup(scene_arg, bench_opts);
            scenes.animate(frame);
            scenes.record(alpha, frame);
            if (shot_path) |p| {
                if (frame == shot_frame) gfx.requestScreenshot(p);
                if (frame == shot_frame + 6) e.app.requestQuit(0);
            }
        },
        .bench => {
            if (frame == 0) scenes.setup(.bench, bench_opts);
            scenes.record(alpha, frame);
        },
        .check => {
            if (check.drive(frame)) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.animate(check.seriesFrame(frame));
            scenes.record(alpha, frame);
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

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    shot_path = argValue(args, "shot");
    shot_frame = argInt(args, "shot-frame", 12);
    if (argValue(args, "scene")) |s| scene_arg = std.meta.stringToEnum(Scene, s) orelse {
        std.debug.print("lights2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    e.lights2d.bench_repeat = argInt(args, "repeat", 1);
    bench_opts = .{ .lights = argInt(args, "lights", 8), .occluders = argInt(args, "occluders", 200) };
    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| {
        mode = .bench;
        bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    }
    if (hasFlag(args, "check")) mode = .check;
    var shot_size: ?[2]i32 = null;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (w > 0 and h > 0) shot_size = .{ w, h };
    }
    if (argValue(args, "fixed")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (w > 0 and h > 0) shot_size = .{ w, h };
    }
    if (mode == .check and shot_size == null) shot_size = .{ 1600, 900 };
    // --res with a bench or a view asks for a window of exactly that many pixels.
    var win: [2]i32 = .{ 1600, 900 };
    const exact = argValue(args, "res") != null and mode != .check;
    if (exact) {
        win = shot_size.?;
        shot_size = null;
    }

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "lights2d",
        .width = win[0],
        .height = win[1],
        .high_dpi = !exact,
        .app_name = "Lights2D",
        .audio = false,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep") or mode == .check,
        .shot_size = shot_size,
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .render_graph = .{
            .name = "lights2d.zon",
            .embedded = @embedFile("lights2d.zon"),
            .path = if (argValue(args, "graph")) |g| g else e.fileio.project_dir ++ "/lights2d.zon",
        },
    });
    std.process.exit(code);
}
