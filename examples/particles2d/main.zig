//! particles2d: GPU particles in 2D (`enginex.particles2d`) and their rendered check.
//!
//!   zig build particles2d -- [--scene=burst|sheet|blend|cull|fountain|lit|demo|bench]
//!                            [--shot=/abs/file.png] [--shot-frame=N] [--res=1280x720] [--lockstep] [--cpu]
//!   zig build test-particles2d                    (window and GPU: the rendered check, `--check` then `--check --repeat`)
//!   zig build -Doptimize=ReleaseFast particles2d -- --bench=out.json --amount=100000 [--additive]
//!         --frames=600 --warmup=120 --no-vsync --unthrottled --res=1280x720
//!
//! `--cpu` simulates on the CPU where compute shaders exist. Keys: 1 to 7 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var mode: enum { view, check, bench } = .view;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 200;
var scene_arg: Scene = .demo;
var check_state: check.Check = .{};
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7 }) = .{};

fn init(_: *anyopaque) void {
    scenes.init() catch @panic("particles2d: cannot start");
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    map.bind(.s1, &.{.{ .key = ._1 }});
    map.bind(.s2, &.{.{ .key = ._2 }});
    map.bind(.s3, &.{.{ .key = ._3 }});
    map.bind(.s4, &.{.{ .key = ._4 }});
    map.bind(.s5, &.{.{ .key = ._5 }});
    map.bind(.s6, &.{.{ .key = ._6 }});
    map.bind(.s7, &.{.{ .key = ._7 }});
}

fn shutdown(_: *anyopaque) void {
    scenes.deinit();
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    const order = [_]Scene{ .burst, .sheet, .blend, .cull, .fountain, .lit, .demo };
    inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7 }, 0..) |a, i| {
        if (map.justPressed(a)) scenes.setup(order[i]);
    }
    scenes.tick(dt);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    defer frame += 1;
    switch (mode) {
        .view => {
            if (frame == 0) scenes.setup(scene_arg);
            scenes.record(alpha, e.math.v2(0, 0));
            if (shot_path) |p| {
                if (frame == shot_frame) gfx.requestScreenshot(p);
                if (frame == shot_frame + 6) e.app.requestQuit(0);
            }
        },
        .bench => {
            if (frame == 0) scenes.setup(.bench);
            scenes.record(alpha, e.math.v2(0, 0));
        },
        .check => {
            if (check_state.drive(frame)) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.record(alpha, check_state.eye);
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
    shot_frame = argInt(args, "shot-frame", 200);
    if (argValue(args, "scene")) |s| scene_arg = std.meta.stringToEnum(Scene, s) orelse {
        std.debug.print("particles2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    scenes.bench_amount = argInt(args, "amount", 10_000);
    scenes.bench_additive = hasFlag(args, "additive");
    e.particles2d.force_cpu = hasFlag(args, "cpu");
    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| {
        mode = .bench;
        bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    }
    if (hasFlag(args, "check")) {
        mode = .check;
        check_state.repeat = hasFlag(args, "repeat");
    }
    var shot_size: ?[2]i32 = null;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (w > 0 and h > 0) shot_size = .{ w, h };
    }
    if (mode == .check and shot_size == null) shot_size = .{ 1280, 720 };
    var win: [2]i32 = .{ 1280, 720 };
    const exact = argValue(args, "res") != null and mode != .check;
    if (exact) {
        win = shot_size.?;
        shot_size = null;
    }

    var dummy: u8 = 0;
    const lit_graph = mode != .bench;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "particles2d",
        .width = win[0],
        .height = win[1],
        .high_dpi = !exact,
        .app_name = "Particles2D",
        .audio = false,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep") or mode == .check,
        .shot_size = shot_size,
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .render_graph = .{
            .name = if (lit_graph) "particles2d.zon" else "plain.zon",
            .embedded = if (lit_graph) @embedFile("particles2d.zon") else @embedFile("plain.zon"),
            .path = if (argValue(args, "graph")) |g| g else if (lit_graph) e.fileio.project_dir ++ "/particles2d.zon" else e.fileio.project_dir ++ "/plain.zon",
        },
    });
    std.process.exit(code);
}
