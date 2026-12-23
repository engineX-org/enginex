//! {{name}}: a cube you move with the arrow keys or WASD, on a ground lit by a sun and a lamp.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const std = @import("std");
const e = @import("enginex");

const m = e.math;
const text = e.text;
const r3d = e.r3d;
const Transform3D = e.transform.Transform3D;

/// Components named in `components` can be written in scene files and edited.
pub const Mover = struct {
    /// Metres per second.
    speed: f32 = 5,
};

/// Where the player pushes: `x` to the right, `z` towards the camera, each from -1 to 1.
pub const Move = struct { x: f32 = 0, z: f32 = 0 };

const Act = enum { left, right, forward, back, quit };

pub const Game = struct {
    pub const components = .{Mover};

    map: e.input.ActionMap(Act) = .{},
    font: ?text.FontVar = null,
    ticks: u32 = 0,

    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install3D(ctx.world);
        r3d.camera3d.install(ctx.world);
        r3d.install(ctx.world);
    }

    pub fn init(g: *Game, _: *e.app.Ctx) !void {
        g.* = .{};
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.forward, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.back, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn deinit(_: *Game) void {
        r3d.render.shutdown();
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        if (ctx.mode != .headless) return;
        ctx.world.update(0);
        r3d.camera3d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.ticks += 1;
        if (g.font == null and g.ticks == 4 and ctx.mode != .headless) {
            g.font = .{ .font = text.loadFontUpTo("fonts/Cinzel.ttf", 126) };
            text.finish();
        }
        g.map.update();
        if (g.map.justPressed(.quit)) ctx.quit(0);
        push(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .z = g.map.axis(.forward, .back) });
    }

    pub fn render(g: *Game, _: *e.app.Ctx, _: f32) void {
        const font = if (g.font) |*f| f else return;
        const style: text.Style = .{ .font = font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(e.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the cube", null);
    }
};

pub fn push(world: *e.ecs.World, dt: f32, move: Move) void {
    var it = world.query(.{ *Transform3D, Mover }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform3D), ch.slice(Mover)) |*t, mv| {
            const len = @sqrt(move.x * move.x + move.z * move.z);
            if (len == 0) continue;
            const k = mv.speed * dt / @max(len, 1);
            t.pos.x += move.x * k;
            t.pos.z += move.z * k;
        }
    }
}

pub const options: e.app.Options = .{
    .name = "{{name}}",
    .scene = "scenes/main.scene",
    .graph = "{{graph}}",
    .files = @import("game_files").files,
    .audio = false,
    .high_dpi = false,
    .loading_frame = true,
    .editor = .{ .new_entity_components = &.{"Transform3D"}, .grid = 1 },
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}

test "the cube moves at its speed and the scene has a sun, a lamp and a camera" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const w = h.ctx.world;
    var q = w.query(.{ Transform3D, Mover }).chunks();
    const ch = q.next().?;
    const start = ch.slice(Transform3D)[0].pos;
    for (0..60) |_| push(w, 1.0 / 60.0, .{ .x = 1 });
    const moved = ch.slice(Transform3D)[0].pos;
    try std.testing.expectApproxEqAbs(ch.slice(Mover)[0].speed, moved.x - start.x, 0.05);
    try std.testing.expectEqual(start.z, moved.z);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{r3d.DirectionalLight}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{r3d.PointLight}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{r3d.Camera3D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{r3d.Environment}).count());
    for ([_][]const u8{ "Mover", "Transform3D", "MeshRenderer", "Tween", "AnimGraph", "Body3D" }) |name| {
        try std.testing.expect(h.ctx.registry.find(name) != null);
    }
}
