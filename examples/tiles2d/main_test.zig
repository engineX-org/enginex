//! The tests of tiles2d. `zig build test` runs them: each starts the game headless through `e.app.Harness`
//! on `scenes/level.scene`, whose map is 40 x 22 cells of 32 world units (8 texel tiles at scale 4).
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const m = e.math;
const tilemap2d = e.tilemap2d;
const Transform2D = e.transform.Transform2D;
const alloc = std.testing.allocator;

const grass = 0;
const wall = 1;
const water = 2;
const spikes = 4;
const crate = 5;
const sand = 6;

fn start() !e.app.Harness(game.Game) {
    return e.app.Harness(game.Game).init(alloc, game.options);
}

fn entity(h: *e.app.Harness(game.Game), id: u32) e.ecs.Entity {
    return h.ctx.scenes.first().?.find(id).?;
}

fn mapOf(h: *e.app.Harness(game.Game)) tilemap2d.Map {
    return tilemap2d.Map.of(h.ctx.world, entity(h, 2)).?;
}

fn heroAt(h: *e.app.Harness(game.Game)) m.Vec2 {
    return h.ctx.world.get(Transform2D, entity(h, 3)).?.pos;
}

fn place(h: *e.app.Harness(game.Game), cell: tilemap2d.Cell) void {
    e.physics2d.teleport(h.ctx.world, entity(h, 3), game.levelMap(h.ctx.world).?.worldOf(cell));
}

fn walkFor(h: *e.app.Harness(game.Game), dir: m.Vec2, ticks: u32) void {
    for (0..ticks) |_| {
        game.walk(h.ctx.world, dir);
        h.ctx.world.update(1.0 / 60.0);
    }
}

test "the game reads and changes cells, and converts between cells and world points" {
    var h = try start();
    defer h.deinit();
    const map = mapOf(&h);
    try std.testing.expectEqual(@as(u32, 40), map.map.columns);
    try std.testing.expectEqual(@as(u16, wall), map.get(0, 0));
    try std.testing.expectEqual(@as(u16, wall), map.get(14, 3));
    try std.testing.expectEqual(@as(u16, sand), map.get(20, 10));
    try std.testing.expectEqual(@as(u16, crate), map.get(30, 4));
    try std.testing.expectEqual(tilemap2d.empty, map.get(27, 19));
    try std.testing.expectEqual(tilemap2d.empty, map.get(-1, 3));
    try std.testing.expectEqual(tilemap2d.empty, map.get(40, 3));

    map.set(5, 5, spikes);
    try std.testing.expectEqual(@as(u16, spikes), map.get(5, 5));
    map.set(99, 5, spikes);
    map.fillRect(.{ .x = 36, .y = 18, .w = 10, .h = 10, .tile = water });
    try std.testing.expectEqual(@as(u16, water), map.get(39, 21));
    try std.testing.expectEqual(@as(u16, wall), map.get(35, 21));
    try std.testing.expectEqual(@as(usize, 4), map.floodFill(26, 19, sand));
    try std.testing.expectEqual(@as(u16, sand), map.get(29, 19));
    try std.testing.expectEqual(@as(u16, grass), map.get(25, 19));

    const grid = map;
    try std.testing.expectEqual(m.v2(16, 16), grid.worldOf(.{ .x = 0, .y = 0 }));
    try std.testing.expectEqual(m.v2(3 * 32 + 16, 2 * 32 + 16), grid.worldOf(.{ .x = 3, .y = 2 }));
    try std.testing.expectEqual(tilemap2d.Cell{ .x = 3, .y = 2 }, grid.cellAt(m.v2(96, 64)).?);
    try std.testing.expectEqual(tilemap2d.Cell{ .x = 3, .y = 2 }, grid.cellAt(m.v2(127.9, 95.9)).?);
    try std.testing.expectEqual(tilemap2d.Cell{ .x = -1, .y = 0 }, grid.cellAt(m.v2(-0.1, 0)).?);
    for ([_]tilemap2d.Cell{ .{ .x = 0, .y = 0 }, .{ .x = 39, .y = 21 }, .{ .x = -4, .y = 30 } }) |c| try std.testing.expectEqual(c, grid.cellAt(grid.worldOf(c)).?);

    try std.testing.expectEqualStrings("spikes", grid.tile(.{ .x = 5, .y = 5 }).?.name);
    try std.testing.expectEqual(@as(i32, 1), grid.tile(.{ .x = 5, .y = 5 }).?.value);
    try std.testing.expect(grid.tile(.{ .x = 50, .y = 5 }) == null);
    try std.testing.expect(grid.walkable(.{ .x = 2, .y = 2 }));
    try std.testing.expect(!grid.walkable(.{ .x = 0, .y = 0 }));
    try std.testing.expect(!grid.walkable(.{ .x = 5, .y = 15 }));
    try std.testing.expect(!grid.walkable(.{ .x = -1, .y = 2 }));

    map.resize(20, 30);
    try std.testing.expectEqual(@as(u16, wall), map.get(14, 3));
    try std.testing.expectEqual(tilemap2d.empty, map.get(25, 3));
    try std.testing.expectEqual(tilemap2d.empty, map.get(3, 25));
    try std.testing.expectEqual(@as(u32, 30), map.map.rows);
}

test "the hero stops at a wall tile, touching the map, and walks over water, which is not solid" {
    var h = try start();
    defer h.deinit();
    place(&h, .{ .x = 11, .y = 3 });
    var touched = false;
    const queue = h.ctx.world.resource(e.ecs.Events(e.physics2d.Event)).?;
    var cursor: e.ecs.Events(e.physics2d.Event).Cursor = .{};
    _ = queue.read(&cursor);
    for (0..60) |_| {
        walkFor(&h, m.v2(1, 0), 1);
        for (queue.read(&cursor)) |ev| {
            if (ev.kind == .collision_enter and (ev.a.eql(entity(&h, 2)) or ev.b.eql(entity(&h, 2)))) touched = true;
        }
    }
    const wall_left = 14 * 32;
    const stopped = heroAt(&h).x;
    try std.testing.expect(stopped < wall_left - 10 and stopped > wall_left - 14);
    try std.testing.expect(touched);

    place(&h, .{ .x = 7, .y = 12 });
    walkFor(&h, m.v2(0, 1), 120);
    try std.testing.expectEqual(tilemap2d.Cell{ .x = 7, .y = 20 }, game.levelMap(h.ctx.world).?.cellAt(heroAt(&h)).?);
}

test "a wall the game paints blocks the hero from the next tick, and a wall it clears lets the hero through" {
    var h = try start();
    defer h.deinit();
    const map = mapOf(&h);
    map.fillRect(.{ .x = 8, .y = 1, .w = 1, .h = 6, .tile = wall });
    place(&h, .{ .x = 5, .y = 3 });
    walkFor(&h, m.v2(1, 0), 60);
    try std.testing.expect(heroAt(&h).x < 8 * 32);
    map.fillRect(.{ .x = 8, .y = 1, .w = 1, .h = 6, .tile = grass });
    map.set(14, 3, tilemap2d.empty);
    walkFor(&h, m.v2(1, 0), 120);
    try std.testing.expect(heroAt(&h).x > 15 * 32);
}

test "the hero that walks into the spikes, which are trigger tiles and block nothing, is back at the start" {
    var h = try start();
    defer h.deinit();
    place(&h, .{ .x = 22, .y = 13 });
    walkFor(&h, .{}, 3);
    try std.testing.expectEqual(tilemap2d.Cell{ .x = 22, .y = 13 }, mapOf(&h).cellAt(heroAt(&h)).?);
    var ticks: u32 = 0;
    while (ticks < 60 and heroAt(&h).x != 112) : (ticks += 1) walkFor(&h, m.v2(0, 1), 1);
    try std.testing.expect(ticks > 5 and ticks < 30);
    try std.testing.expectEqual(@as(f32, 112), heroAt(&h).x);
    try std.testing.expectApproxEqAbs(@as(f32, 112), heroAt(&h).y, 4);
    try std.testing.expect(mapOf(&h).tile(.{ .x = 22, .y = 15 }).?.trigger);
}

test "the hero crosses the ledge, a one-way tile, going up the screen and stops on it coming down" {
    var h = try start();
    defer h.deinit();
    const ledge_top = 5 * 32 + 16;
    place(&h, .{ .x = 17, .y = 7 });
    walkFor(&h, m.v2(0, -1), 90);
    try std.testing.expect(heroAt(&h).y < ledge_top - 32);

    place(&h, .{ .x = 17, .y = 3 });
    walkFor(&h, m.v2(0, 1), 90);
    try std.testing.expectApproxEqAbs(@as(f32, ledge_top - 11), heroAt(&h).y, 1.5);
}

test "the scene file keeps the cells in one line, and a saved scene loads the cells the game changed" {
    var h = try start();
    defer h.deinit();
    const saved = try h.saveScene(alloc);
    defer alloc.free(saved);
    const file = e.fileio.readFile("examples/tiles2d/scenes/level.scene") orelse return error.TestUnexpectedResult;
    defer e.fileio.alloc.free(file);
    try std.testing.expectEqualStrings(file, saved);
    try std.testing.expect(std.mem.count(u8, saved, "\n") < 40);

    const map = mapOf(&h);
    map.fillRect(.{ .x = 1, .y = 1, .w = 38, .h = 20, .tile = sand });
    map.set(2, 2, crate);
    const changed = try h.saveScene(alloc);
    defer alloc.free(changed);
    try std.testing.expect(std.mem.find(u8, changed, ".cells = \"1*41 6*38 1*2 6 5 6*36 1*2 6*38 ") != null);
    h.reload(changed);
    const again = mapOf(&h);
    try std.testing.expectEqual(@as(u16, crate), again.get(2, 2));
    try std.testing.expectEqual(@as(u16, sand), again.get(38, 20));
    try std.testing.expectEqual(@as(u16, wall), again.get(39, 20));
}

test "an agent of nav2d walks around the wall tiles and the water, through the door" {
    var h = try start();
    defer h.deinit();
    const w = h.ctx.world;
    e.nav2d.install(w, .{});
    e.nav2d.bakeFrom(w, game.Layer);
    _ = w.spawn(.{e.nav2d.NavMesh2D{ .agent_radius = 10 }});
    const map = mapOf(&h);
    var agent: e.nav2d.NavAgent2D = .{ .speed = 200, .stopping_distance = 4 };
    agent.setGoal(.{ .point = map.worldOf(.{ .x = 17, .y = 3 }) });
    const walker = w.spawn(.{ Transform2D{ .pos = map.worldOf(.{ .x = 11, .y = 3 }) }, agent });
    var through_door = false;
    for (0..600) |_| {
        w.update(1.0 / 60.0);
        const a = w.get(e.nav2d.NavAgent2D, walker).?;
        const t = w.get(Transform2D, walker).?;
        t.pos = t.pos.add(a.desired_velocity.scale(1.0 / 60.0));
        const grid = mapOf(&h);
        const cell = grid.cellAt(t.pos).?;
        try std.testing.expect(grid.walkable(cell));
        if (cell.x == 14 and cell.y == 6) through_door = true;
        if (a.state == .arrived) break;
    }
    try std.testing.expectEqual(e.nav2d.AgentState.arrived, w.get(e.nav2d.NavAgent2D, walker).?.state);
    try std.testing.expect(through_door);
}
