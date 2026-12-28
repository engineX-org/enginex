const e = @import("enginex");
const finished = @import("src/main.zig");
const std = @import("std");

const m = e.math;
const physics2d = e.physics2d;
const text = e.text;
const Crystal = finished.Crystal;
const Layer = finished.Layer;
const Move = finished.Move;
const Player = finished.Player;
const Transform2D = e.transform.Transform2D;
const installPhysics = finished.installPhysics;
const run = finished.run;

const Act = enum { left, right, jump, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, physics2d.Layers(Layer).Collider2D, Crystal };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .key = .UP }, .{ .key = .W }, .{ .button = .a } });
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
        run(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .jump = g.map.justPressed(.jump) });
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        var found = false;
        var it = ctx.world.query(.{Crystal}).chunks();
        while (it.next()) |ch| for (ch.slice(Crystal)) |c| {
            found = found or c.taken;
        };
        const line = if (found) "You found the crystal" else "Arrow keys or A and D run, Space jumps";
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), line, null);
    }
};
// ANCHOR_END: game

fn play(world: *e.ecs.World, ticks: usize, move: Move) void {
    const dt: f32 = @floatCast(e.app.tick_seconds);
    for (0..ticks) |_| {
        run(world, dt, move);
        world.update(dt);
    }
}

test "2d platformer, step 5: the crystal stays lifted away in the level once its tweens end" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, finished.options);
    defer h.deinit();
    const w = h.ctx.world;
    const level = h.ctx.scenes.first().?;
    physics2d.teleport(w, level.find(2).?, m.v2(1560, 228));
    play(w, 30, .{ .x = 1 });
    h.tick(90);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.scenes.count());
    try std.testing.expect(w.get(Crystal, level.find(40).?).?.taken);
    try std.testing.expectEqual(m.v2(0, 0), w.get(Transform2D, level.find(40).?).?.scale);
}
