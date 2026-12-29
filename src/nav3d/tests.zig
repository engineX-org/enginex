const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const nav3d = @import("nav3d.zig");
const p3 = @import("../physics3d/physics3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const alloc = std.testing.allocator;
const no_rot: m3.Quat = .{};

const settings: nav3d.BakeSettings = .{ .cell_size = 0.1, .cell_height = 0.1, .agent_radius = 0.4, .agent_height = 1.8, .max_climb = 0.3 };

fn room(o: struct { g: *nav3d.Geometry, pillar: bool }) !void {
    try o.g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    try o.g.addBox(Vec3.v(0, 2, -10.5), no_rot, Vec3.v(11, 2, 0.5));
    try o.g.addBox(Vec3.v(0, 2, 10.5), no_rot, Vec3.v(11, 2, 0.5));
    try o.g.addBox(Vec3.v(-10.5, 2, 0), no_rot, Vec3.v(0.5, 2, 11));
    try o.g.addBox(Vec3.v(10.5, 2, 0), no_rot, Vec3.v(0.5, 2, 11));
    if (o.pillar) try o.g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(1, 1, 1));
}

fn pen(g: *nav3d.Geometry) !void {
    try g.addBox(Vec3.v(6, 1, 4), no_rot, Vec3.v(2.5, 1, 0.25));
    try g.addBox(Vec3.v(6, 1, 8), no_rot, Vec3.v(2.5, 1, 0.25));
    try g.addBox(Vec3.v(3.75, 1, 6), no_rot, Vec3.v(0.25, 1, 2));
    try g.addBox(Vec3.v(8.25, 1, 6), no_rot, Vec3.v(0.25, 1, 2));
}

fn bakeRoom(pillar: bool, with_pen: bool) !nav3d.BakeResult {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try room(.{ .g = &g, .pillar = pillar });
    if (with_pen) try pen(&g);
    return nav3d.bake(alloc, &g, settings);
}

fn horizontalDistanceToBox(p: Vec3, cx: f32, cz: f32, hx: f32, hz: f32) f32 {
    const dx = @max(0, @abs(p.x - cx) - hx);
    const dz = @max(0, @abs(p.z - cz) - hz);
    return @sqrt(dx * dx + dz * dz);
}

fn pathLength(p: []const Vec3) f32 {
    var len: f32 = 0;
    for (p[1..], 0..) |c, i| len += c.sub(p[i]).length();
    return len;
}

test "nav: a path crosses the room around the pillar" {
    const baked = try bakeRoom(true, false);
    defer alloc.free(baked.blob);
    var mesh = try nav3d.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav3d.Path = .{};
    q.findPath(Vec3.v(-7, 0, 0.2), Vec3.v(7, 0, 0.2), &path);
    try std.testing.expectEqual(nav3d.PathStatus.found, path.status);
    const c = path.slice();
    try std.testing.expect(c.len >= 3);
    try std.testing.expectApproxEqAbs(@as(f32, -7), c[0].x, 0.2);
    try std.testing.expectApproxEqAbs(@as(f32, 7), c[c.len - 1].x, 0.2);
    try std.testing.expect(pathLength(c) > 14.0);
    try std.testing.expect(pathLength(c) < 16.5);
    for (c[1..], 0..) |b, i| {
        const a = c[i];
        for (0..21) |s| {
            const p = a.lerp(b, @as(f32, @floatFromInt(s)) / 20);
            try std.testing.expect(horizontalDistanceToBox(p, 0, 0, 1, 1) > 0.3);
        }
    }

    var open: nav3d.Path = .{};
    q.findPath(Vec3.v(-7, 0, 5), Vec3.v(7, 0, 5), &open);
    try std.testing.expectEqual(nav3d.PathStatus.found, open.status);
    try std.testing.expectEqual(@as(u32, 2), open.len);
}

test "nav: a place no path leads to is partial, and the path ends at the nearest reachable point" {
    const baked = try bakeRoom(false, true);
    defer alloc.free(baked.blob);
    var mesh = try nav3d.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav3d.Path = .{};
    q.findPath(Vec3.v(-6, 0, 6), Vec3.v(6, 0, 6), &path);
    try std.testing.expectEqual(nav3d.PathStatus.partial, path.status);
    const end = path.slice()[path.len - 1];
    try std.testing.expect(horizontalDistanceToBox(end, 6, 6, 2.5, 2.25) > 0.3);
    try std.testing.expect(@sqrt((end.x - 6) * (end.x - 6) + (end.z - 6) * (end.z - 6)) < 4);

    var off: nav3d.Path = .{};
    q.findPath(Vec3.v(-6, 0, 6), Vec3.v(40, 0, 6), &off);
    try std.testing.expectEqual(nav3d.PathStatus.none, off.status);
    try std.testing.expectEqual(@as(u32, 0), off.len);
}

test "nav: the agent radius keeps the path off the walls" {
    const baked = try bakeRoom(false, false);
    defer alloc.free(baked.blob);
    var mesh = try nav3d.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav3d.Path = .{};
    q.findPath(Vec3.v(-9.9, 0, -9.9), Vec3.v(9.9, 0, 9.9), &path);
    try std.testing.expectEqual(nav3d.PathStatus.found, path.status);
    for (path.slice()) |p| {
        try std.testing.expect(@abs(p.x) <= 10 - settings.agent_radius + settings.cell_size);
        try std.testing.expect(@abs(p.z) <= 10 - settings.agent_radius + settings.cell_size);
    }
    const near = q.nearestPoint(Vec3.v(9.95, 0, 0)).?;
    try std.testing.expect(near.x <= 10 - settings.agent_radius + settings.cell_size);
    try std.testing.expect(near.x >= 10 - settings.agent_radius - 2 * settings.cell_size);
}

test "nav: a ray over the mesh stops at the pillar and passes where the floor is open" {
    const baked = try bakeRoom(true, false);
    defer alloc.free(baked.blob);
    var mesh = try nav3d.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    const hit = q.raycast(Vec3.v(-7, 0, 0), Vec3.v(7, 0, 0)).?;
    try std.testing.expect(hit.x < -1 and hit.x > -2.2);
    try std.testing.expect(q.raycast(Vec3.v(-7, 0, 5), Vec3.v(7, 0, 5)) == null);
}

test "nav: two bakes of one level give the same bytes" {
    const a = try bakeRoom(true, true);
    defer alloc.free(a.blob);
    const b = try bakeRoom(true, true);
    defer alloc.free(b.blob);
    try std.testing.expect(a.polygons > 4);
    try std.testing.expectEqualSlices(u8, a.blob, b.blob);
    const no_pen = try bakeRoom(true, false);
    defer alloc.free(no_pen.blob);
    try std.testing.expect(!std.mem.eql(u8, a.blob, no_pen.blob));
}

test "nav: the room bakes to the bytes pinned here, on every machine" {
    const baked = try bakeRoom(true, true);
    defer alloc.free(baked.blob);
    try std.testing.expectEqual(@as(usize, 4580), baked.blob.len);
    try std.testing.expectEqual(@as(u32, 29), baked.polygons);
    try std.testing.expectEqual(@as(u64, 0x4a1794e80d4c6712), std.hash.Wyhash.hash(0, baked.blob));
}

test "nav: a truncated or damaged blob does not load" {
    const baked = try bakeRoom(true, false);
    defer alloc.free(baked.blob);
    try std.testing.expectError(error.BadBlob, nav3d.Mesh.load(baked.blob[0 .. baked.blob.len - 1]));
    try std.testing.expectError(error.BadBlob, nav3d.Mesh.load(baked.blob[0 .. baked.blob.len / 2]));
    try std.testing.expectError(error.BadBlob, nav3d.Mesh.load(baked.blob[0..10]));
    try std.testing.expectError(error.BadBlob, nav3d.Mesh.load(&.{}));
    const damaged = try alloc.dupe(u8, baked.blob);
    defer alloc.free(damaged);
    damaged[damaged.len / 2] ^= 0x40;
    try std.testing.expectError(error.BadBlob, nav3d.Mesh.load(damaged));
    var ok = try nav3d.Mesh.load(baked.blob);
    ok.deinit();
}

test "nav: geometry with no floor or no triangles does not bake" {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try std.testing.expectError(error.NoGeometry, nav3d.bake(alloc, &g, settings));
    try g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(0.2, 0.2, 0.2));
    try std.testing.expectError(error.NoWalkable, nav3d.bake(alloc, &g, settings));
    var bad = settings;
    bad.cell_size = 0;
    try std.testing.expectError(error.BadSettings, nav3d.bake(alloc, &g, bad));
}

const Layer = enum { world, trigger };
const L = p3.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider3D;

fn physicsWorld(link: ?*ecs.RunLink) !ecs.World {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = link });
    p3.install(&w, .{ .layers = L.Matrix.none() });
    return w;
}

fn staticBox(w: *ecs.World, pos: Vec3, half: Vec3, layer: Layer) ecs.Entity {
    return w.spawn(.{ tr.Transform3D{ .pos = pos }, p3.Body3D{ .kind = .static }, Collider{ .shape = .{ .box = half }, .layer = layer, .is_trigger = layer == .trigger } });
}

test "nav: baking a world takes its static colliders and nothing else" {
    var w = try physicsWorld(null);
    defer w.deinit();
    nav3d.world.insert(&w);
    _ = staticBox(&w, Vec3.v(0, -0.5, 0), Vec3.v(10, 0.5, 10), .world);
    _ = staticBox(&w, Vec3.v(0, 1, 0), Vec3.v(1, 1, 1), .world);
    _ = staticBox(&w, Vec3.v(5, 1, 5), Vec3.v(2, 1, 2), .trigger);
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-5, 1, -5) }, p3.Body3D{}, Collider{ .shape = .{ .box = Vec3.v(2, 1, 2) }, .layer = .world } });
    const tri_mesh = p3.addMesh(&w, &.{ Vec3.v(-2, 0, -2), Vec3.v(-2, 0, 2), Vec3.v(2, 0, 2), Vec3.v(2, 0, -2) }, &.{ 0, 1, 2, 0, 2, 3 });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0.05, 7) }, p3.Body3D{ .kind = .static }, Collider{ .shape = .{ .mesh = tri_mesh }, .layer = .world } });
    w.update(0);

    const baked = try nav3d.bakeWorld(&w, Layer, alloc, settings);
    defer alloc.free(baked.blob);

    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    try g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(1, 1, 1));
    try g.addMesh(Vec3.v(0, 0.05, 7), no_rot, &.{ Vec3.v(-2, 0, -2), Vec3.v(-2, 0, 2), Vec3.v(2, 0, 2), Vec3.v(2, 0, -2) }, &.{ 0, 1, 2, 0, 2, 3 });
    const by_hand = try nav3d.bake(alloc, &g, settings);
    defer alloc.free(by_hand.blob);
    try std.testing.expectEqualSlices(u8, by_hand.blob, baked.blob);

    try nav3d.setBlob(&w, baked.blob);
    try std.testing.expect(nav3d.ready(&w));
    var path: nav3d.Path = .{};
    try std.testing.expect(nav3d.findPath(&w, Vec3.v(-6, 0, 0), Vec3.v(6, 0, 0), &path));
    try std.testing.expectEqual(nav3d.PathStatus.found, path.status);
    try std.testing.expect(path.len >= 3);
    try std.testing.expect(nav3d.nearestPoint(&w, Vec3.v(0, 3, 0.5)) != null);
}

test "nav: the polygons of a baked room are outlines on its floor that cover what an agent can reach" {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    for ([_]Vec3{ Vec3.v(0, 2, -10.3), Vec3.v(0, 2, 10.3) }) |at| try g.addBox(at, no_rot, Vec3.v(10.6, 2, 0.3));
    for ([_]Vec3{ Vec3.v(-10.3, 2, 0), Vec3.v(10.3, 2, 0) }) |at| try g.addBox(at, no_rot, Vec3.v(0.3, 2, 10.6));
    const baked = try nav3d.bake(alloc, &g, settings);
    defer alloc.free(baked.blob);
    var mesh = try nav3d.Mesh.load(baked.blob);
    defer mesh.deinit();

    try std.testing.expect(baked.polygons > 0);
    try std.testing.expectEqual(baked.polygons, mesh.polygonCount());
    try std.testing.expect(mesh.polygon(mesh.polygonCount()) == null);
    var area: f32 = 0;
    for (0..mesh.polygonCount()) |i| {
        const poly = mesh.polygon(@intCast(i)).?;
        const cs = poly.slice();
        try std.testing.expect(cs.len >= 3 and cs.len <= nav3d.Polygon.max_corners);
        for (cs, 0..) |c, k| {
            try std.testing.expect(c.y > -1e-3 and c.y < 2 * settings.cell_height + 1e-3);
            try std.testing.expect(@abs(c.x) <= 10 - settings.agent_radius + settings.cell_size);
            try std.testing.expect(@abs(c.z) <= 10 - settings.agent_radius + settings.cell_size);
            const n = cs[(k + 1) % cs.len];
            area += (c.z * n.x - c.x * n.z) * 0.5;
        }
    }
    const reach = 20 - 2 * settings.agent_radius;
    try std.testing.expectApproxEqRel(reach * reach, area, 0.03);
}

fn levelWorld(order: [3]u8, wall_x: f32, link: ?*ecs.RunLink) !ecs.World {
    var w = try physicsWorld(link);
    nav3d.install(&w);
    nav3d.bakeFrom(&w, Layer);
    for (order) |which| switch (which) {
        0 => _ = staticBox(&w, Vec3.v(0, -0.5, 0), Vec3.v(10, 0.5, 10), .world),
        1 => _ = staticBox(&w, Vec3.v(wall_x, 1, 0), Vec3.v(0.3, 1, 4), .world),
        else => _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(4, 0.5, 4), .rot = m3.Quat.axisAngle(Vec3.up, 0.5) }, p3.Body3D{ .kind = .static }, Collider{ .shape = .{ .cylinder = .{ .half_height = 0.5, .radius = 1 } }, .layer = .world } }),
    };
    _ = w.spawn(.{nav3d.NavMesh3D{ .cell_size = 0.2 }});
    return w;
}

fn agentRegistry() scene.Registry {
    return scene.Registry.init(.{ tr.Transform3D, nav3d.NavMesh3D, nav3d.NavAgent3D });
}

fn sceneWithAgent(comptime agent: []const u8) [:0]const u8 {
    return
    \\.{ .version = 1, .entities = .{
    \\  .{ .id = 1, .components = .{ .NavMesh3D = .{ .cell_size = 0.2 } } },
    \\  .{ .id = 2, .components = .{ .Transform3D = .{ .pos = .{ .x = 6, .y = 0, .z = 0 } } } },
    \\  .{ .id = 3, .components = .{
    \\    .Transform3D = .{ .pos = .{ .x = -6, .y = 0, .z = 0 } },
    \\    .NavAgent3D = .{ .speed = 4, .stopping_distance = 0.2
    ++ agent ++
        \\ },
        \\  } },
        \\} }
    ;
}

const Walked = struct { agent: nav3d.NavAgent3D, pos: Vec3 };

fn walkFromScene(comptime agent: []const u8) !Walked {
    var w = try physicsWorld(null);
    defer w.deinit();
    nav3d.install(&w);
    nav3d.bakeFrom(&w, Layer);
    _ = staticBox(&w, Vec3.v(0, -0.5, 0), Vec3.v(10, 0.5, 10), .world);
    _ = staticBox(&w, Vec3.v(0, 1, 0), Vec3.v(0.3, 1, 4), .world);
    const reg = agentRegistry();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&w, &prefabs, "agent.scene", sceneWithAgent(agent), .{});
    defer loaded.deinit();
    const baked = try nav3d.bakeLevel(&w, alloc);
    defer alloc.free(baked.blob);
    try nav3d.setBlob(&w, baked.blob);
    const e = loaded.find(3).?;
    const dt: f32 = 1.0 / 60.0;
    var i: u32 = 0;
    while (i < 600) : (i += 1) {
        w.update(dt);
        const a = w.get(nav3d.NavAgent3D, e).?;
        if (a.state == .arrived) break;
        const t = w.get(tr.Transform3D, e).?;
        t.pos = t.pos.add(a.desired_velocity.scale(dt));
    }
    return .{ .agent = w.get(nav3d.NavAgent3D, e).?.*, .pos = w.get(tr.Transform3D, e).?.pos };
}

test "nav: an agent loaded from a scene walks to the entity its goal names, with no game call" {
    const end = try walkFromScene(", .goal = .{ .entity = 2 }");
    try std.testing.expectEqual(nav3d.AgentState.arrived, end.agent.state);
    try std.testing.expect(@abs(end.pos.x - 6) < 0.5 and @abs(end.pos.z) < 0.5);
}

test "nav: an agent loaded from a scene walks to the point its goal names, with no game call" {
    const end = try walkFromScene(", .goal = .{ .point = .{ .x = 6, .y = 0, .z = 5 } }");
    try std.testing.expectEqual(nav3d.AgentState.arrived, end.agent.state);
    try std.testing.expect(@abs(end.pos.x - 6) < 0.5 and @abs(end.pos.z - 5) < 0.5);
}

test "nav: an agent loaded from a scene without a goal stays idle where it stands" {
    const end = try walkFromScene("");
    try std.testing.expectEqual(nav3d.NavAgent3D.Goal.none, end.agent.goal);
    try std.testing.expectEqual(nav3d.AgentState.idle, end.agent.state);
    try std.testing.expectEqual(Vec3.v(-6, 0, 0), end.pos);
}

test "nav: a scene file with the old target or target_entity fields keeps the agent unread and names goal" {
    var w = try physicsWorld(null);
    defer w.deinit();
    const reg = agentRegistry();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    inline for (.{ ", .target_entity = 2", ", .target = .{ .x = 6, .y = 0, .z = 5 }" }) |old| {
        var kept = try scene.loadBytes(&w, &prefabs, "agent.scene", sceneWithAgent(old), .{ .quiet = true });
        defer kept.deinit();
        try std.testing.expectEqual(@as(usize, 1), kept.problems.len);
        try std.testing.expect(std.mem.find(u8, kept.problems[0], "unknown field .target") != null);
        try std.testing.expect(std.mem.find(u8, kept.problems[0], ".goal") != null);
    }
}

test "nav: the source hash follows the static colliders and the bake settings, and nothing else" {
    var w = try levelWorld(.{ 0, 1, 2 }, 0, null);
    defer w.deinit();
    const h0 = nav3d.sourceHash(&w).?;

    var other_order = try levelWorld(.{ 2, 1, 0 }, 0, null);
    defer other_order.deinit();
    try std.testing.expectEqual(h0, nav3d.sourceHash(&other_order).?);
    var moved_wall = try levelWorld(.{ 0, 1, 2 }, 0.5, null);
    defer moved_wall.deinit();
    try std.testing.expect(nav3d.sourceHash(&moved_wall).? != h0);

    const zone = staticBox(&w, Vec3.v(5, 1, 5), Vec3.v(2, 1, 2), .trigger);
    const crate = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-5, 1, -5) }, p3.Body3D{}, Collider{ .shape = .{ .box = Vec3.v(1, 1, 1) }, .layer = .world } });
    const walker = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-6, 0, 0) }, nav3d.NavAgent3D{} });
    try std.testing.expectEqual(h0, nav3d.sourceHash(&w).?);
    w.get(tr.Transform3D, zone).?.pos = Vec3.v(1, 1, 1);
    w.get(tr.Transform3D, crate).?.pos = Vec3.v(2, 1, 2);
    w.get(tr.Transform3D, walker).?.pos = Vec3.v(3, 0, 3);
    w.get(nav3d.NavAgent3D, walker).?.speed = 9;
    try std.testing.expectEqual(h0, nav3d.sourceHash(&w).?);

    const wall = staticBox(&w, Vec3.v(-3, 1, 6), Vec3.v(2, 1, 0.3), .world);
    const with_wall = nav3d.sourceHash(&w).?;
    try std.testing.expect(with_wall != h0);
    w.get(tr.Transform3D, wall).?.pos = Vec3.v(-3, 1, 6.25);
    const wall_moved = nav3d.sourceHash(&w).?;
    try std.testing.expect(wall_moved != with_wall and wall_moved != h0);
    w.get(tr.Transform3D, wall).?.pos = Vec3.v(-3, 1, 6);
    w.get(Collider, wall).?.shape = .{ .box = Vec3.v(2, 1, 0.4) };
    try std.testing.expect(nav3d.sourceHash(&w).? != with_wall);
    w.destroy(wall);
    try std.testing.expectEqual(h0, nav3d.sourceHash(&w).?);

    nav3d.firstNavMesh(&w).?.agent_radius = 0.6;
    try std.testing.expect(nav3d.sourceHash(&w).? != h0);
}

test "nav: the kept level hash is computed once, and again after the level is said to have changed" {
    var w = try levelWorld(.{ 0, 1, 2 }, 0, null);
    defer w.deinit();
    const wall = staticBox(&w, Vec3.v(-3, 1, 6), Vec3.v(2, 1, 0.3), .world);
    const first = nav3d.levelHash(&w).?;
    for (0..10) |_| try std.testing.expectEqual(first, nav3d.levelHash(&w).?);
    try std.testing.expectEqual(@as(u32, 1), nav3d.sourceHashRuns(&w));
    w.get(tr.Transform3D, wall).?.pos = Vec3.v(-3, 1, 7);
    try std.testing.expectEqual(first, nav3d.levelHash(&w).?);
    nav3d.levelChanged(&w);
    try std.testing.expect(nav3d.levelHash(&w).? != first);
    try std.testing.expectEqual(nav3d.sourceHash(&w).?, nav3d.levelHash(&w).?);
    try std.testing.expectEqual(@as(u32, 3), nav3d.sourceHashRuns(&w));
}

test "nav: a world told its layer type bakes what bakeWorld bakes, and one that was not says so" {
    var w = try levelWorld(.{ 0, 1, 2 }, 0, null);
    defer w.deinit();
    const by_layer = try nav3d.bakeWorld(&w, Layer, alloc, null);
    defer alloc.free(by_layer.blob);
    const level = try nav3d.bakeLevel(&w, alloc);
    defer alloc.free(level.blob);
    try std.testing.expectEqualSlices(u8, by_layer.blob, level.blob);

    var plain = try physicsWorld(null);
    defer plain.deinit();
    nav3d.install(&plain);
    try std.testing.expectError(error.NoBakeSource, nav3d.bakeLevel(&plain, alloc));
    try std.testing.expect(nav3d.sourceHash(&plain) == null);
}

test "nav: the mesh and an agent's path are drawn as debug shapes, the next corner marked" {
    if (!debug.compiled) return error.SkipZigTest;
    var shapes: debug.Shapes = .{};
    defer shapes.deinit();
    var list: ecs.RunLink = .{ .gpa = alloc, .debug = &shapes };
    defer list.deinit();
    var w = try levelWorld(.{ 0, 1, 2 }, 0, &list);
    defer w.deinit();
    const baked = try nav3d.bakeLevel(&w, alloc);
    defer alloc.free(baked.blob);
    try nav3d.setBlob(&w, baked.blob);
    const mesh = nav3d.loadedMesh(&w).?;
    var edges: usize = 0;
    for (0..mesh.polygonCount()) |i| edges += mesh.polygon(@intCast(i)).?.len;

    const d = debug.of(&w);
    try std.testing.expectEqual(baked.polygons, nav3d.drawMesh(&w, d, .{}));
    try std.testing.expectEqual(edges, debug.lines(&w, .d3).len);
    debug.clear(&w);

    const walker = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-6, 0, 0) }, nav3d.NavAgent3D{ .goal = .{ .point = Vec3.v(6, 0, 0) } } });
    var preview: nav3d.Path = .{};
    try std.testing.expect(nav3d.previewPath(&w, walker, &preview));
    try std.testing.expectEqual(nav3d.PathStatus.found, preview.status);
    try std.testing.expect(preview.len >= 3);
    try std.testing.expectEqual(@as(usize, 0), w.get(nav3d.NavAgent3D, walker).?.path().len);
    try std.testing.expect(nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = walker, .preview = false }) == null);
    const marked = nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = walker, .preview = true }).?;
    try std.testing.expectEqual(preview.corners[1], marked);
    try std.testing.expect(@abs(marked.z) > 4);
    try std.testing.expectEqual(@as(usize, preview.len - 1 + 3 + 32), debug.lines(&w, .d3).len);
    debug.clear(&w);

    w.get(nav3d.NavAgent3D, walker).?.setGoal(.{ .point = Vec3.v(6, 0, 0) });
    w.update(1.0 / 60.0);
    const live = w.get(nav3d.NavAgent3D, walker).?;
    try std.testing.expectEqual(live.next_corner, nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = walker, .preview = false }).?);
    debug.clear(&w);
    try std.testing.expect(nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = w.spawn(.{tr.Transform3D{}}), .preview = true }) == null);

    const idler = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-6, 0, 2) }, nav3d.NavAgent3D{} });
    try std.testing.expect(!nav3d.previewPath(&w, idler, &preview));
    try std.testing.expect(nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = idler, .preview = true }) == null);
    try std.testing.expectEqual(@as(usize, 0), debug.lines(&w, .d3).len);
    w.get(nav3d.NavAgent3D, idler).?.goal = .{ .entity = walker };
    try std.testing.expect(nav3d.previewPath(&w, idler, &preview));
    try std.testing.expect(nav3d.drawAgentPath(.{ .w = &w, .d = d, .e = idler, .preview = true }) != null);
}

const Sample = struct { pos: Vec3, vel: Vec3, corner: Vec3, state: nav3d.AgentState };

fn runAgents(threads: u32, ticks: u32, out: []Sample) !void {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try room(.{ .g = &g, .pillar = true });
    try pen(&g);
    const baked = try nav3d.bake(alloc, &g, settings);
    defer alloc.free(baked.blob);

    var w = try ecs.World.init(.{ .gpa = alloc, .threads = threads, .link = null });
    defer w.deinit();
    nav3d.install(&w);
    try nav3d.setBlob(&w, baked.blob);
    var agents: [12]ecs.Entity = undefined;
    for (&agents, 0..) |*a, i| {
        const f: f32 = @floatFromInt(i);
        var ag: nav3d.NavAgent3D = .{ .speed = 3 + f * 0.1, .repath_ticks = 7 + @as(u32, @intCast(i)) };
        ag.setGoal(.{ .point = Vec3.v(8 - f * 1.2, 0, if (i % 2 == 0) -6.0 else 6.0) });
        a.* = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-8, 0, -8 + f * 1.4) }, ag });
    }
    for (0..ticks) |_| {
        w.update(1.0 / 60.0);
        for (agents) |a| {
            const ag = w.get(nav3d.NavAgent3D, a).?;
            const t = w.get(tr.Transform3D, a).?;
            t.pos = t.pos.add(ag.desired_velocity.scale(1.0 / 60.0));
        }
    }
    for (agents, 0..) |a, i| {
        const ag = w.get(nav3d.NavAgent3D, a).?;
        out[i] = .{ .pos = w.get(tr.Transform3D, a).?.pos, .vel = ag.desired_velocity, .corner = ag.next_corner, .state = ag.state };
    }
}

test "nav: agents walk to their targets around the room, the same with 0 and 4 workers" {
    var serial: [12]Sample = undefined;
    var parallel: [12]Sample = undefined;
    try runAgents(0, 600, &serial);
    try runAgents(4, 600, &parallel);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&serial), std.mem.sliceAsBytes(&parallel));
    var arrived: u32 = 0;
    for (serial) |s| {
        try std.testing.expect(horizontalDistanceToBox(s.pos, 0, 0, 1, 1) > 0.3);
        arrived += @intFromBool(s.state == .arrived);
    }
    try std.testing.expect(arrived >= 6);
}

fn roomWorld(blob: []const u8) !ecs.World {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    nav3d.install(&w);
    try nav3d.setBlob(&w, blob);
    return w;
}

fn walk(w: *ecs.World, e: ecs.Entity, ticks: u32) void {
    for (0..ticks) |_| {
        w.update(1.0 / 60.0);
        const a = w.get(nav3d.NavAgent3D, e).?;
        const t = w.get(tr.Transform3D, e).?;
        t.pos = t.pos.add(a.desired_velocity.scale(1.0 / 60.0));
    }
}

test "nav: an agent whose goal entity is destroyed mid-walk stops where it is and its goal becomes none" {
    const baked = try bakeRoom(true, false);
    defer alloc.free(baked.blob);
    var w = try roomWorld(baked.blob);
    defer w.deinit();
    const target = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(7, 0, 0) }});
    var ag: nav3d.NavAgent3D = .{ .speed = 4, .stopping_distance = 0.5 };
    ag.setGoal(.{ .entity = target });
    const e = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-7, 0, 0.1) }, ag });
    walk(&w, e, 60);
    try std.testing.expectEqual(nav3d.AgentState.moving, w.get(nav3d.NavAgent3D, e).?.state);
    const here = w.get(tr.Transform3D, e).?.pos;
    try std.testing.expect(here.x > -6);

    w.destroy(target);
    walk(&w, e, 60);
    const a = w.get(nav3d.NavAgent3D, e).?;
    try std.testing.expectEqual(nav3d.NavAgent3D.Goal.none, a.goal);
    try std.testing.expectEqual(nav3d.AgentState.idle, a.state);
    try std.testing.expectEqual(Vec3{}, a.desired_velocity);
    try std.testing.expectEqual(here, w.get(tr.Transform3D, e).?.pos);
}

test "nav: an agent walks to the world position of a goal entity that is the child of a moved entity" {
    const baked = try bakeRoom(true, false);
    defer alloc.free(baked.blob);
    var w = try roomWorld(baked.blob);
    defer w.deinit();
    const parent = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(4, 0, -3) }});
    const target = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(3, 0, 3) }, tr.ChildOf{ .parent = parent } });
    var ag: nav3d.NavAgent3D = .{ .speed = 4, .stopping_distance = 0.3 };
    ag.setGoal(.{ .entity = target });
    const e = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-7, 0, 0.1) }, ag });
    var preview: nav3d.Path = .{};
    try std.testing.expect(nav3d.previewPath(&w, e, &preview));
    const last = preview.slice()[preview.len - 1];
    try std.testing.expect(@abs(last.x - 7) < 0.3 and @abs(last.z) < 0.3);
    walk(&w, e, 600);
    try std.testing.expectEqual(nav3d.AgentState.arrived, w.get(nav3d.NavAgent3D, e).?.state);
    const end = w.get(tr.Transform3D, e).?.pos;
    try std.testing.expect(@abs(end.x - 7) < 0.5 and @abs(end.z) < 0.5);
}

test "nav: an agent follows a target entity that moves, and stops when asked" {
    var g = nav3d.Geometry.init(alloc);
    defer g.deinit();
    try room(.{ .g = &g, .pillar = true });
    const baked = try nav3d.bake(alloc, &g, settings);
    defer alloc.free(baked.blob);
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    nav3d.install(&w);
    try nav3d.setBlob(&w, baked.blob);

    const target = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(7, 0, 0) }});
    var ag: nav3d.NavAgent3D = .{ .speed = 4, .stopping_distance = 1 };
    ag.setGoal(.{ .entity = target });
    const e = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-7, 0, 0.1) }, ag });
    for (0..900) |tick| {
        if (tick == 300) w.get(tr.Transform3D, target).?.pos = Vec3.v(-5, 0, 6);
        w.update(1.0 / 60.0);
        const a = w.get(nav3d.NavAgent3D, e).?;
        const t = w.get(tr.Transform3D, e).?;
        t.pos = t.pos.add(a.desired_velocity.scale(1.0 / 60.0));
        if (tick == 290) try std.testing.expectEqual(nav3d.AgentState.arrived, a.state);
    }
    const a = w.get(nav3d.NavAgent3D, e).?;
    const end = w.get(tr.Transform3D, e).?.pos;
    try std.testing.expectEqual(nav3d.AgentState.arrived, a.state);
    try std.testing.expect(@sqrt((end.x + 5) * (end.x + 5) + (end.z - 6) * (end.z - 6)) <= 1.1);
    try std.testing.expectEqual(@as(f32, 0), a.desired_velocity.length());

    w.get(nav3d.NavAgent3D, e).?.stop();
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(nav3d.AgentState.idle, w.get(nav3d.NavAgent3D, e).?.state);
}
