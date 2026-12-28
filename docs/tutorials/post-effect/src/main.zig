//! post-effect: the game of the post effect tutorial in the guide. The crate of `enginex init --2d`
//! under its lamp, drawn through a pixelate pass whose pixel size Q and E change.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const e = @import("enginex");
const std = @import("std");

const m = e.math;
const text = e.text;
const Transform2D = e.transform.Transform2D;

pub const Mover = struct {
    /// World units per second.
    speed: f32 = 260,
};

/// Where the player pushes, each axis from -1 to 1.
pub const Move = struct { x: f32 = 0, y: f32 = 0 };

// ANCHOR: pixel_size
/// The name of the pixel size uniform: the pass, then the parameter of its material.
pub const pixel_size_uniform = "pixelate.pixel_size";

/// The pixel size of the running graph's pixelate pass, or null when the graph has no such pass.
pub fn pixelSize(gfx: *e.gfx.Gfx) ?f32 {
    var v: [4]f32 = undefined;
    _ = gfx.getUniform(pixel_size_uniform, &v) orelse return null;
    return v[0];
}

/// Moves the pixel size by `step` pixels of the window, within 1 to 32, and returns the size it set.
pub fn stepPixelSize(gfx: *e.gfx.Gfx, step: f32) !f32 {
    const size = pixelSize(gfx) orelse return error.UnknownUniform;
    const next = std.math.clamp(size + step, 1, 32);
    try gfx.setUniform(pixel_size_uniform, next);
    return next;
}
// ANCHOR_END: pixel_size

const Act = enum { left, right, up, down, finer, coarser, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{Mover};

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.up, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.down, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.finer, &.{.{ .key = .Q }});
        g.map.bind(.coarser, &.{.{ .key = .E }});
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.transform.settle2D(ctx.world);
        e.camera2d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        push(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .y = g.map.axis(.up, .down) });
        if (g.map.justPressed(.finer) or g.map.justPressed(.coarser)) {
            _ = stepPixelSize(ctx.gfx, g.map.axis(.finer, .coarser)) catch |err| ctx.report("pixel size: {t}", .{err});
        }
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the crate", null);
        var buf: [64]u8 = undefined;
        const line = std.mem.print(&buf, "Pixel size {d}: Q and E change it", .{pixelSize(ctx.gfx) orelse 0}) catch return;
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 48), line, null);
    }
};
// ANCHOR_END: game

pub fn push(world: *e.ecs.World, dt: f32, move: Move) void {
    var it = world.query(.{ *Transform2D, Mover }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Mover)) |*t, b| {
            const v = m.v2(move.x, move.y);
            const len = v.length();
            if (len == 0) continue;
            t.pos = t.pos.add(v.scale(b.speed * dt / @max(len, 1)));
        }
    }
}

// ANCHOR: options
pub const options: e.app.Options = .{
    .name = "post-effect",
    .scene = "scenes/main.scene",
    .graph = "post_effect.zon",
    .files = @import("game_files").files,
    .audio = false,
    .shaders = &.{e.gfx.Program.of(@import("shd_pixelate"), "pixelate")},
};
// ANCHOR_END: options

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

test "the crate moves at its speed and the lamp, sprite and camera load with the scene" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    var q = w.query(.{ Transform2D, Mover }).chunks();
    const ch = q.next().?;
    const start = ch.slice(Transform2D)[0].pos;
    for (0..60) |_| push(w, 1.0 / 60.0, .{ .x = 1 });
    const moved = ch.slice(Transform2D)[0].pos.sub(start);
    try std.testing.expectApproxEqAbs(ch.slice(Mover)[0].speed, moved.x, 1);
    try std.testing.expectEqual(@as(f32, 0), moved.y);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.sprite2d.Sprite2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.lights2d.PointLight2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.camera2d.Camera2D}).count());
}

test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "scenes/main.scene") != null);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{e.sprite2d.Sprite2D}).count());
}

fn projectFile(path: []const u8) [:0]const u8 {
    for (options.files) |f| if (std.mem.eql(u8, f.path, path)) return f.bytes;
    @panic("not a project file");
}

// ANCHOR: test
test "the pixelate pass draws with the material on the game's shader, and a step keeps its pixel size within 1 to 32" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{
        .name = options.graph,
        .embedded = projectFile(options.graph),
        .materials = &.{.{ .name = "materials/pixelate.material", .text = projectFile("materials/pixelate.material") }},
    }));
    try std.testing.expectEqual(@as(?f32, 12), pixelSize(h.ctx.gfx));
    try std.testing.expectEqual(@as(f32, 13), try stepPixelSize(h.ctx.gfx, 1));
    try std.testing.expectEqual(@as(?f32, 13), pixelSize(h.ctx.gfx));
    try std.testing.expectEqual(@as(f32, 1), try stepPixelSize(h.ctx.gfx, -100));
    try std.testing.expectEqual(@as(f32, 32), try stepPixelSize(h.ctx.gfx, 100));
}
// ANCHOR_END: test
