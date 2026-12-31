//! The tests of the game. `zig build test` runs them: each starts the game headless through `e.app.Harness`.
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const Game = game.Game;
const Mover = game.Mover;
const options = game.options;
const push = game.push;
const Transform3D = e.transform.Transform3D;
const render3d = e.render3d;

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
    try std.testing.expectEqual(@as(usize, 1), w.query(.{render3d.DirectionalLight3D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{render3d.PointLight3D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.camera3d.Camera3D}).count());
    try std.testing.expectEqual(@as(usize, 1), w.query(.{render3d.Environment}).count());
}

test "a body that enters a trigger raises a trigger event, as src/project.zon lets the player touch a pickup" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "coin", .components = .{ .Transform3D = .{}, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .sphere = 0.5 }, .layer = .pickup, .is_trigger = true } } },
        \\    .{ .id = 2, .name = "player", .components = .{ .Transform3D = .{}, .Body3D = .{ .kind = .kinematic }, .Collider3D = .{ .shape = .{ .sphere = 0.5 }, .layer = .player } } },
        \\} }
    );
    h.tick(1);
    var cursor: e.ecs.Events(e.physics3d.Event).Cursor = .{};
    const events = h.ctx.world.resource(e.ecs.Events(e.physics3d.Event)).?.read(&cursor);
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expectEqual(e.physics3d.EventKind.trigger_enter, events[0].kind);
}

test "a touch rule tweens a field of the entity it touches, as the game installs the animation" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "pad", .components = .{ .Transform3D = .{}, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .sphere = 0.5 }, .layer = .pickup, .is_trigger = true }, .OnTouch = .{ .rules = .{ .{ .actions = .{ .{ .tween = .{ .target = .other, .path = "Mover.speed", .to = .{ .float = 9 }, .seconds = 0.5 } } } } } } } },
        \\    .{ .id = 2, .name = "player", .components = .{ .Transform3D = .{}, .Body3D = .{ .kind = .kinematic }, .Collider3D = .{ .shape = .{ .sphere = 0.5 }, .layer = .player }, .Mover = .{} } },
        \\} }
    );
    h.tick(60);
    var q = h.ctx.world.query(.{Mover}).chunks();
    try std.testing.expectEqual(@as(f32, 9), q.next().?.slice(Mover)[0].speed);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(h.ctx.world).total);
}
