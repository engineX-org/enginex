//! culling2d: a 2D game that shows the culling of the canvas (`gfx.culling`) and checks it. A big world is
//! drawn through one camera, a zoomed camera and two cameras side by side, with parallax plates, rotated and
//! scaled sprites, meshes and soft lights at the edge of the view. It is also the stress bench.
//!
//!   zig build culling2d -- [--scene=single|zoom|split] [--no-cull] [--shot=/abs/file.png]
//!                          [--res=1600x900] [--lockstep]
//!   zig build test-culling2d                       (window and GPU: the rendered check, `--check`)
//!   zig build -Doptimize=ReleaseFast culling2d -- --bench=out.json --sprites=20000 [--no-cull]
//!                          --frames=600 --warmup=120 --no-vsync --unthrottled --res=1600x900
//!
//! Keys: Esc quits.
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
var scene_arg: Scene = .single;
var map: e.input.ActionMap(enum { quit }) = .{};

fn init(_: *anyopaque) void {
    scenes.init() catch @panic("culling2d: cannot start");
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
}

fn shutdown(_: *anyopaque) void {}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    scenes.tick(dt);
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
}

fn render(_: *anyopaque, _: f32, _: f32) void {
    defer frame += 1;
    switch (mode) {
        .view => {
            if (frame == 0) scenes.setup(scene_arg);
            scenes.record(frame);
            if (shot_path) |p| {
                if (frame == shot_frame) gfx.requestScreenshot(p);
                if (frame == shot_frame + 6) e.app.requestQuit(0);
            }
        },
        .bench => {
            scenes.setup(.bench);
            scenes.record(frame);
        },
        .check => {
            const r = check.drive(frame);
            if (r.done) |code| {
                e.app.requestQuit(code);
                return;
            }
            scenes.record(r.frame);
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
        std.debug.print("culling2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    scenes.bench_sprites = argInt(args, "sprites", 20000);
    scenes.bench_lights = argInt(args, "lights", 8);
    if (hasFlag(args, "no-cull")) gfx.culling = false;
    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| {
        mode = .bench;
        bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    }
    if (hasFlag(args, "check")) mode = .check;
    var shot_size: ?[2]i32 = null;
    if (mode == .check) shot_size = .{ 1600, 900 };
    var win: [2]i32 = .{ 1600, 900 };
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (w > 0 and h > 0 and mode != .check) win = .{ w, h };
    }
    const exact = argValue(args, "res") != null and mode != .check;

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "culling2d",
        .width = win[0],
        .height = win[1],
        .high_dpi = !exact,
        .app_name = "Culling2D",
        .audio = false,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep") or mode == .check,
        .shot_size = shot_size,
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .render_graph = .{
            .name = "culling2d.zon",
            .embedded = @embedFile("culling2d.zon"),
            .path = argValue(args, "graph") orelse e.fileio.project_dir ++ "/culling2d.zon",
        },
    });
    std.process.exit(code);
}
