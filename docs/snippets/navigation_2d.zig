const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const nav2d = e.nav2d;
const steering = e.steering;
const physics2d = e.physics2d;
const Transform2D = physics2d.Transform2D;
const Body2D = physics2d.Body2D;
const Vec2 = e.math.Vec2;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world };
const L = physics2d.Layers(Layer);

fn wall(world: *e.ecs.World, x0: f32, y0: f32, x1: f32, y1: f32) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = .{ .x = (x0 + x1) / 2, .y = (y0 + y1) / 2 } },
        Body2D{ .kind = .static },
        L.Collider2D{ .shape = .{ .box = .{ .x = (x1 - x0) / 2, .y = (y1 - y0) / 2 } }, .layer = .world },
    });
}

const Room = struct { door: e.ecs.Entity };

fn spawnRoom(world: *e.ecs.World) Room {
    _ = wall(world, 0, 0, 400, 10);
    _ = wall(world, 0, 290, 400, 300);
    _ = wall(world, 0, 0, 10, 300);
    _ = wall(world, 390, 0, 400, 300);
    _ = wall(world, 190, 10, 210, 130);
    _ = wall(world, 190, 170, 210, 290);
    return .{ .door = wall(world, 195, 130, 205, 170) };
}

// ANCHOR: setup
fn installNav(world: *e.ecs.World) void {
    nav2d.install(world, .{});
    nav2d.bakeFrom(world, Layer);
    steering.install(world, .{ .seed = 1 });
    _ = world.spawn(.{nav2d.NavMesh2D{ .agent_radius = 9 }});
}

fn spawnWalker(world: *e.ecs.World, start: Vec2, target: Vec2) e.ecs.Entity {
    const agent: nav2d.NavAgent2D = .{ .speed = 110, .stopping_distance = 12, .goal = .{ .point = target } };
    return world.spawn(.{ Transform2D{ .pos = start }, agent, steering.SteerAgent{ .radius = 9, .max_speed = 110, .max_acceleration = 600 } });
}
// ANCHOR_END: setup

// ANCHOR: door
fn openDoor(world: *e.ecs.World, door: e.ecs.Entity) !void {
    world.destroy(door);
    try nav2d.rebake(world);
}
// ANCHOR_END: door

// ANCHOR: ship
fn writeMesh(world: *e.ecs.World, path: [:0]const u8) !void {
    var mesh = try nav2d.bakeWorld(world, Layer, gpa, null);
    defer mesh.deinit();
    const blob = try mesh.save(gpa);
    defer gpa.free(blob);
    try nav2d.save(path, blob);
}
// ANCHOR_END: ship

// ANCHOR: query
fn pathLength(world: *e.ecs.World, from: Vec2, to: Vec2) ?f32 {
    var path: nav2d.Path = .{};
    if (!nav2d.findPath(world, from, to, &path)) return null;
    if (path.status != .found) return null;
    return path.length();
}
// ANCHOR_END: query

test "2d navigation: a closed door blocks the way, and once it opens the agent walks through it to the target" {
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    const room = spawnRoom(&world);
    installNav(&world);
    const walker = spawnWalker(&world, .{ .x = 40, .y = 150 }, .{ .x = 350, .y = 150 });

    for (0..180) |_| world.update(dt);
    try std.testing.expect(world.get(Transform2D, walker).?.pos.x < 190);
    try std.testing.expectEqual(@as(?f32, null), pathLength(&world, .{ .x = 40, .y = 150 }, .{ .x = 350, .y = 150 }));

    try openDoor(&world, room.door);
    const across = pathLength(&world, .{ .x = 40, .y = 150 }, .{ .x = 350, .y = 150 }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 310), across, 1);

    for (0..600) |_| world.update(dt);
    try std.testing.expectEqual(nav2d.AgentState.arrived, world.get(nav2d.NavAgent2D, walker).?.state);
    try std.testing.expect(world.get(Transform2D, walker).?.pos.x > 300);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [96]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, ".zig-cache/tmp/{s}/level.navmesh2d", .{&tmp.sub_path}, 0);
    try writeMesh(&world, path);
    const bytes = e.fileio.readFile(path).?;
    defer e.fileio.alloc.free(bytes);
    try nav2d.setBaked(&world, bytes, null);
    try std.testing.expectApproxEqAbs(across, pathLength(&world, .{ .x = 40, .y = 150 }, .{ .x = 350, .y = 150 }).?, 0.01);
}
