const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const nav3d = e.nav3d;
const physics3d = e.physics3d;
const Transform3D = physics3d.Transform3D;
const Body3D = physics3d.Body3D;
const Vec3 = physics3d.Vec3;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world, player };
const L = physics3d.Layers(Layer);

fn box(world: *e.ecs.World, pos: Vec3, half: Vec3) void {
    _ = world.spawn(.{
        Transform3D{ .pos = pos },
        Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = half }, .layer = .world },
    });
}

fn spawnRoom(world: *e.ecs.World) void {
    var m = L.Matrix.none();
    m.collide(.player, .world);
    physics3d.install(world, .{ .layers = m });
    box(world, .{ .y = -0.5 }, .{ .x = 10, .y = 0.5, .z = 10 });
    box(world, .{ .y = 1 }, .{ .x = 1, .y = 1, .z = 1 });
}

// ANCHOR: mesh
fn spawnNavMesh(world: *e.ecs.World) void {
    _ = world.spawn(.{nav3d.NavMesh3D{ .asset = "level.navmesh", .agent_radius = 0.4, .agent_height = 1.8 }});
}
// ANCHOR_END: mesh

// ANCHOR: bake
fn bakeLevel(world: *e.ecs.World, path: [:0]const u8) !void {
    world.update(0);
    const baked = try nav3d.bakeWorld(world, Layer, gpa, null);
    defer gpa.free(baked.blob);
    try nav3d.save(path, baked.blob);
}
// ANCHOR_END: bake

// ANCHOR: agent
fn spawnWalker(world: *e.ecs.World, from: Vec3, to: Vec3) e.ecs.Entity {
    const agent: nav3d.NavAgent3D = .{ .speed = 3, .stopping_distance = 0.5, .goal = .{ .point = to } };
    return world.spawn(.{
        Transform3D{ .pos = from },
        physics3d.PrevTransform3D{},
        Body3D{ .kind = .character },
        physics3d.CharacterState3D{},
        L.Collider3D{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } }, .offset = .{ .y = 0.8 }, .layer = .player },
        agent,
    });
}

fn followPaths(world: *e.ecs.World) void {
    var it = world.query(.{ *Body3D, nav3d.NavAgent3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body3D), ch.slice(nav3d.NavAgent3D)) |*body, agent| {
            body.velocity.x = agent.desired_velocity.x;
            body.velocity.z = agent.desired_velocity.z;
        }
    }
}

fn installWalkers(world: *e.ecs.World) void {
    nav3d.install(world);
    world.addSystemIn(.update, .game, "walkers.follow", followPaths);
}
// ANCHOR_END: agent

// ANCHOR: query
fn pathAcross(world: *e.ecs.World, from: Vec3, to: Vec3) nav3d.Path {
    var path: nav3d.Path = .{};
    _ = nav3d.findPath(world, from, to, &path);
    return path;
}
// ANCHOR_END: query

test "navigation: a baked room gives a path around the pillar and an agent walks it to the target" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [96]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, ".zig-cache/tmp/{s}/level.navmesh", .{&tmp.sub_path}, 0);

    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    spawnRoom(&world);
    spawnNavMesh(&world);
    try bakeLevel(&world, path);

    const bytes = e.fileio.readFile(path).?;
    defer e.fileio.alloc.free(bytes);
    installWalkers(&world);
    try nav3d.setBlob(&world, bytes);

    const corners = pathAcross(&world, .{ .x = -7, .z = 0.2 }, .{ .x = 7, .z = 0.2 });
    try std.testing.expectEqual(nav3d.PathStatus.found, corners.status);
    try std.testing.expect(corners.len >= 3);
    try std.testing.expectEqual(nav3d.PathStatus.none, pathAcross(&world, .{ .x = -7 }, .{ .x = 40 }).status);

    const walker = spawnWalker(&world, .{ .x = -7, .z = 0.2 }, .{ .x = 7, .z = 0.2 });
    for (0..600) |_| world.update(dt);
    try std.testing.expectEqual(nav3d.AgentState.arrived, world.get(nav3d.NavAgent3D, walker).?.state);
    try std.testing.expect(world.get(Transform3D, walker).?.pos.x > 6);
}
