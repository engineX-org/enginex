//! sprite2d: the built-in 2D drawing of the engine (`enginex.sprite2d`). Every scene is a scene file of
//! `Sprite2D` and light entities that `sprite2d.draw` puts on the screen, with no drawing code in this
//! game. It is also their rendered check.
//!
//!   zig build sprite2d -- [--scene=lit|lit_flat|regions|regions_lit|order|shadow|anim|anim_lit]
//!                         [--shot=/abs/file.png] [--lockstep] [--offscreen]
//!   zig build test-sprite2d                      (window and GPU: the rendered check, `--check`)
//!
//! Keys: 1 to 8 pick a scene, Esc quits.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");
const check = @import("check.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

var frame: u32 = 0;
var checking = false;
var shot_path: ?[:0]const u8 = null;
var scene_arg: Scene = .lit;
var map: e.input.ActionMap(enum { quit, s1, s2, s3, s4, s5, s6, s7, s8 }) = .{};

fn init(_: *anyopaque) void {
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    map.bind(.s1, &.{.{ .key = ._1 }});
    map.bind(.s2, &.{.{ .key = ._2 }});
    map.bind(.s3, &.{.{ .key = ._3 }});
    map.bind(.s4, &.{.{ .key = ._4 }});
    map.bind(.s5, &.{.{ .key = ._5 }});
    map.bind(.s6, &.{.{ .key = ._6 }});
    map.bind(.s7, &.{.{ .key = ._7 }});
    map.bind(.s8, &.{.{ .key = ._8 }});
}

fn shutdown(_: *anyopaque) void {
    scenes.deinit();
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    map.update();
    scenes.tick(dt);
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    inline for (.{ .s1, .s2, .s3, .s4, .s5, .s6, .s7, .s8 }, 0..) |a, i| {
        if (map.justPressed(a)) scenes.setup(@fromBackingInt(@intCast(i)));
    }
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
            if (frame == 12) gfx.requestScreenshot(p);
            if (frame == 18) e.app.requestQuit(0);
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
        std.debug.print("sprite2d: cannot find the assets folder (pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    shot_path = argValue(args, "shot");
    if (argValue(args, "scene")) |s| scene_arg = std.meta.stringToEnum(Scene, s) orelse {
        std.debug.print("sprite2d: unknown scene '{s}'\n", .{s});
        std.process.exit(2);
    };
    checking = hasFlag(args, "check");

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "sprite2d",
        .width = 1600,
        .height = 900,
        .app_name = "Sprite2D",
        .audio = false,
        .offscreen = hasFlag(args, "offscreen"),
        .lockstep = hasFlag(args, "lockstep") or checking,
        .shot_size = if (checking) .{ 1600, 900 } else null,
        .render_graph = .{
            .name = "sprite2d.zon",
            .embedded = @embedFile("sprite2d.zon"),
            .path = argValue(args, "graph") orelse e.fileio.projectFile("/sprite2d.zon"),
        },
    });
    std.process.exit(code);
}
