//! Manual check of two render graph outputs: one world, two cameras, each with its own
//! background and HUD canvas, and a layer that only the left camera shows.
//!
//!   zig build split-demo -- [--shot=/abs/file.png] [--graph=examples/split_demo/split.zon]
const std = @import("std");
const e = @import("enginex");
const gfx = e.gfx;
const m = e.math;
const Color = m.Color;
const v2 = m.v2;
const Rect = m.Rect;

var tick_n: u32 = 0;
var shot_path: ?[:0]const u8 = null;

fn init(_: *anyopaque) void {}
fn shutdown(_: *anyopaque) void {}

fn tick(_: *anyopaque, _: f32, _: f32) void {
    tick_n += 1;
}

fn render(_: *anyopaque, _: f32, _: f32) void {
    const halves = [2]Rect{ Rect.r(0, 0, 0.5, 1), Rect.r(0.5, 0, 0.5, 1) };
    gfx.setOutputs(&halves);
    const t: f32 = @floatFromInt(tick_n);
    // The left camera drifts over the grid, the right one sits further out and zoomed in.
    gfx.setOutputView(0, .{ .center = v2(200 + 120 * @sin(t * 0.02), 150), .zoom = 1 });
    gfx.setOutputView(1, .{ .center = v2(600, 200), .zoom = 2, .layer_mask = 0b1011 });
    for (0..2) |o| {
        const out: u8 = @intCast(o);
        const lw = gfx.view_w * 0.5;
        const bg = gfx.layerFor("bg", out);
        bg.gradientRect(.{ .size = v2(lw, gfx.view_h) }, if (o == 0) Color.hex("27406b") else Color.hex("5b2a45"), Color.hex("101018"));
        const hud = gfx.layerFor("hud", out);
        hud.rect(Rect.r(16, 16, 120, 28), if (o == 0) Color.hex("e8c547") else Color.hex("6ad1b3"));
    }
    const world = gfx.layer("world");
    for (0..12) |ix| for (0..8) |iy| {
        const fx: f32 = @floatFromInt(ix);
        const fy: f32 = @floatFromInt(iy);
        const c = if ((ix + iy) % 2 == 0) Color.hex("d9d9d9") else Color.hex("3a3a44");
        world.rect(Rect.r(fx * 100, fy * 80, 96, 76), c);
    };
    const secret = gfx.layer("secret");
    secret.rect(Rect.r(150, 100, 240, 120), Color.hex("ff4f4f"));
    if (shot_path) |p| if (tick_n == 30) {
        gfx.requestScreenshot(p);
    } else if (tick_n == 36) e.app.requestQuit(0);
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    var graph: [:0]const u8 = e.fileio.project_dir ++ "/split.zon";
    for (args[1..]) |a| {
        if (std.mem.startsWith(u8, a, "--shot=")) shot_path = a[7..];
        if (std.mem.startsWith(u8, a, "--graph=")) graph = a[8..];
    }
    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "Render graph: two outputs",
        .app_name = "SplitDemo",
        .audio = false,
        .lockstep = shot_path != null,
        .render_graph = .{ .name = "split.zon", .embedded = @embedFile("split.zon"), .path = graph },
    });
    std.process.exit(code);
}
