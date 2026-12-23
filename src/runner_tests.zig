const std = @import("std");
const app = @import("app.zig");
const ecs = @import("ecs/ecs.zig");
const transform = @import("transform.zig");
const scene = @import("scene/scene.zig");

const scene_text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 10, 20 } } } } } }";

const Game = struct {
    loads: u32 = 0,
    ticks: u32 = 0,
    reload_at: u32 = 5,
    stray_at: u32 = 3,

    pub fn sceneLoaded(g: *Game, _: *app.Ctx) void {
        g.loads += 1;
    }

    pub fn tick(g: *Game, ctx: *app.Ctx, _: f32) void {
        g.ticks += 1;
        var it = ctx.world.query(.{*transform.Transform2D}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(transform.Transform2D)) |*t| t.pos.x += 1;
        }
        if (g.ticks == g.stray_at) _ = ctx.world.spawn(.{transform.Transform2D{}});
        if (g.ticks == g.reload_at) ctx.reloadScene();
    }
};

const options: app.Options = .{
    .name = "reload-test",
    .scene = "main.scene",
    .files = &.{.{ .path = "main.scene", .bytes = scene_text }},
    .assets = false,
    .audio = false,
};

fn startX(h: *app.Harness(Game)) f32 {
    var it = h.ctx.world.query(.{transform.Transform2D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(transform.Transform2D)) |t| return t.pos.x;
    }
    return std.math.nan(f32);
}

test "runner: ctx.reloadScene after a tick builds the world again from the scene and runs sceneLoaded" {
    var h = try app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const world = h.ctx.world;
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);

    h.tick(4);
    try std.testing.expectEqual(@as(f32, 14), startX(&h));
    try std.testing.expectEqual(@as(u32, 2), world.alive);
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);

    h.tick(1);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try std.testing.expectEqual(@as(f32, 10), startX(&h));
    try std.testing.expectEqual(@as(u32, 1), world.alive);
    try std.testing.expect(world == h.ctx.world);

    h.tick(2);
    try std.testing.expectEqual(@as(f32, 12), startX(&h));
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
}
