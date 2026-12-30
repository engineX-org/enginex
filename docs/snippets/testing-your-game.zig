const e = @import("enginex");
const std = @import("std");

const Transform2D = e.transform.Transform2D;

// ANCHOR: game
pub const Mover = struct { speed: f32 = 60 };

pub const Game = struct {
    pub const components = .{Mover};

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        var it = ctx.world.query(.{ *Transform2D, Mover }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Mover)) |*t, mv| t.pos.x += mv.speed * dt;
        }
    }
};

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
    .{
        .path = "scenes/main.scene",
        .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "crate", .components = .{ .Transform2D = .{}, .Mover = .{} } },
        \\} }
        ,
    },
};

const options: e.app.Options = .{ .name = "my_game", .files = &files, .assets = false, .audio = false };
// ANCHOR_END: game

fn crateX(h: *e.app.Harness(Game)) f32 {
    var q = h.ctx.world.query(.{ Transform2D, Mover }).chunks();
    return q.next().?.slice(Transform2D)[0].pos.x;
}

// ANCHOR: harness
test "the crate moves one speed per second" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.tick(60);
    try std.testing.expectApproxEqAbs(@as(f32, 60), crateX(&h), 0.01);
}
// ANCHOR_END: harness

// ANCHOR: workers
test "the same ticks give the same state with 0 and 4 workers" {
    var one = try e.app.Harness(Game).initWorkers(std.testing.allocator, options, 0);
    defer one.deinit();
    var four = try e.app.Harness(Game).initWorkers(std.testing.allocator, options, 4);
    defer four.deinit();
    one.tick(120);
    four.tick(120);
    var a: e.math.det.StateHash = .{};
    a.update(crateX(&one));
    var b: e.math.det.StateHash = .{};
    b.update(crateX(&four));
    try std.testing.expectEqual(a.final(), b.final());
}
// ANCHOR_END: workers

// ANCHOR: reload
test "a scene that does not load is reported and the open scene stays" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.reload("not a scene");
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "scenes/main.scene") != null);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.query(.{Mover}).count());
}
// ANCHOR_END: reload

// ANCHOR: save
test "a saved scene loads back to the same text" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const first = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(first);
    h.reload(first);
    const second = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
}
// ANCHOR_END: save

// ANCHOR: input
const Act = enum { boost, stop };

pub const Driven = struct {
    map: e.input.ActionMap(Act) = bindings(),
    x: f32 = 0,

    fn bindings() e.input.ActionMap(Act) {
        var map: e.input.ActionMap(Act) = .{};
        map.bind(.boost, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        map.bind(.stop, &.{.{ .axis = .{ .axis = .left_x, .dir = -1 } }});
        return map;
    }

    pub fn tick(g: *Driven, ctx: *e.app.Ctx, _: f32) void {
        g.map.update(ctx.input);
        if (g.map.pressed(.boost)) g.x += 1;
    }
};

test "a boost moves the game for as long as it is held" {
    var h = try e.app.Harness(Driven).init(std.testing.allocator, .{ .name = "driven", .assets = false, .audio = false });
    defer h.deinit();

    try h.press(.{ .action = .{ .map = .boost } });
    h.tick(5);
    try std.testing.expectEqual(@as(f32, 5), h.game.x);

    try h.release(.{ .key = .SPACE });
    h.tick(5);
    try std.testing.expectEqual(@as(f32, 5), h.game.x);

    try h.tap(.{ .target = .{ .button = .a }, .ticks = 3 });
    try std.testing.expectEqual(@as(f32, 8), h.game.x);

    try std.testing.expectError(error.NoInjectableBinding, h.press(.{ .action = .{ .map = .stop } }));
}
// ANCHOR_END: input
