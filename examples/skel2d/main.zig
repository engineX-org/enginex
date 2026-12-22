//! skel2d: a jointed 2D character (`enginex.skel2d`) walking under a point light, with a normal map that turns
//! with its bones. The animation graph plays idle and walk by a speed and a wave of the right arm by a
//! second parameter. It is also the rendered check of 2D skeletal animation.
//!
//!   zig build skel2d -- [--scene=hero|still|seam|plate_rest|plate_turned|plate_ref|plate_mirror]
//!                       [--shot=/abs/file.png] [--lockstep] [--offscreen]
//!   zig build test-skel2d-render                 (rendered check, `--check`, runs offscreen)
//!
//! Keys: hold D or Right to walk, W to wave, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var checking = false;
var shot_path: ?[:0]const u8 = null;
var scene_arg: Scene = .hero;
var walking = false;
var map: e.input.ActionMap(enum { quit, walk, wave }) = .{};

fn init(_: *anyopaque) void {
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    map.bind(.walk, &.{ .{ .key = .D }, .{ .key = .RIGHT } });
    map.bind(.wave, &.{.{ .key = .W }});
}

fn shutdown(_: *anyopaque) void {
    scenes.deinit();
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (!checking) {
        walking = shot_path != null or map.pressed(.walk);
        scenes.setSpeed(if (walking) 1 else 0);
        scenes.setWave(if (map.pressed(.wave)) 1 else 0);
    }
    scenes.tick(dt);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    defer frame += 1;
    if (checking) {
        if (check.drive(frame)) |code| {
            e.app.requestQuit(code);
            return;
        }
    } else {
        if (frame == 0) scenes.setup(scene_arg);
        if (shot_path) |p| {
            if (frame == 60) gfx.requestScreenshot(p);
            if (frame == 66) e.app.requestQuit(0);
        }
    }
    scenes.record(alpha);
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

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    if (argValue(args, "assets")) |a| e.fileio.setAssetRoot(a) else if (!e.fileio.useDefaultAssetRoot()) {
        std.debug.print("skel2d: cannot find the assets folder (pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    shot_path = argValue(args, "shot");
    if (argValue(args, "scene")) |s| scene_arg = std.meta.stringToEnum(Scene, s) orelse {
        std.debug.print("skel2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    checking = hasFlag(args, "check");

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "skel2d",
        .width = 1600,
        .height = 900,
        .app_name = "Skel2D",
        .audio = false,
        .offscreen = hasFlag(args, "offscreen"),
        .lockstep = hasFlag(args, "lockstep") or checking,
        .shot_size = if (checking) .{ 1600, 900 } else null,
        .render_graph = .{
            .name = "skel2d.zon",
            .embedded = @embedFile("skel2d.zon"),
            .path = argValue(args, "graph") orelse e.fileio.projectFile("/skel2d.zon"),
        },
    });
    std.process.exit(code);
}
