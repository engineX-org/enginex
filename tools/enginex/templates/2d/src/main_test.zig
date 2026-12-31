//! The tests of the game. `zig build test` runs them: each starts the game headless through `e.app.Harness`.
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const Game = game.Game;
const Mover = game.Mover;
const options = game.options;
const push = game.push;
const Transform2D = e.transform.Transform2D;

test "the crate moves at its speed and the sprite, lamps and camera load with the scene" {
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
    try std.testing.expectEqual(try std.fmt.parseInt(usize, "{{lamps}}", 10), w.query(.{e.lights2d.PointLight2D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.camera2d.Camera2D}).count());
}

test "the keys of src/project.zon move the crate" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    var q = h.ctx.world.query(.{ Transform2D, Mover }).chunks();
    const crate = &q.next().?.slice(Transform2D)[0];
    const start = crate.pos.x;
    try h.tap(.{ .target = .{ .key = .D }, .ticks = 10 });
    try std.testing.expect(crate.pos.x > start);
    try h.tap(.{ .target = .{ .action = .{ .map = .left } }, .ticks = 20 });
    try std.testing.expect(crate.pos.x < start);
}

test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "scenes/main.scene") != null);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{e.sprite2d.Sprite2D}).count());
}

test "a body that enters a trigger raises a trigger event, as src/project.zon lets the player touch a pickup" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "coin", .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true } } },
        \\    .{ .id = 2, .name = "player", .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .player } } },
        \\} }
    );
    h.tick(1);
    var cursor: e.ecs.Events(e.physics2d.Event).Cursor = .{};
    const events = h.ctx.world.resource(e.ecs.Events(e.physics2d.Event)).?.read(&cursor);
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expectEqual(e.physics2d.EventKind.trigger_enter, events[0].kind);
}

test "a touch rule tweens a field of the entity it touches, as the game installs the animation" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "pad", .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true }, .OnTouch = .{ .rules = .{ .{ .actions = .{ .{ .tween = .{ .target = .other, .path = "Mover.speed", .to = .{ .float = 500 }, .seconds = 0.5 } } } } } } } },
        \\    .{ .id = 2, .name = "player", .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .player }, .Mover = .{} } },
        \\} }
    );
    h.tick(60);
    var q = h.ctx.world.query(.{Mover}).chunks();
    try std.testing.expectEqual(@as(f32, 500), q.next().?.slice(Mover)[0].speed);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(h.ctx.world).total);
}
