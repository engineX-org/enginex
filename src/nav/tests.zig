const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const tr = @import("../transform.zig");
const p3 = @import("../physics3d/physics3d.zig");
const nav = @import("nav.zig");

const Vec3 = m3.Vec3;
const alloc = std.testing.allocator;
const no_rot: m3.Quat = .{};

const settings: nav.BakeSettings = .{ .cell_size = 0.1, .cell_height = 0.1, .agent_radius = 0.4, .agent_height = 1.8, .max_climb = 0.3 };

fn room(g: *nav.Geometry, pillar: bool) !void {
    try g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    try g.addBox(Vec3.v(0, 2, -10.5), no_rot, Vec3.v(11, 2, 0.5));
    try g.addBox(Vec3.v(0, 2, 10.5), no_rot, Vec3.v(11, 2, 0.5));
    try g.addBox(Vec3.v(-10.5, 2, 0), no_rot, Vec3.v(0.5, 2, 11));
    try g.addBox(Vec3.v(10.5, 2, 0), no_rot, Vec3.v(0.5, 2, 11));
    if (pillar) try g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(1, 1, 1));
}

fn pen(g: *nav.Geometry) !void {
    try g.addBox(Vec3.v(6, 1, 4), no_rot, Vec3.v(2.5, 1, 0.25));
    try g.addBox(Vec3.v(6, 1, 8), no_rot, Vec3.v(2.5, 1, 0.25));
    try g.addBox(Vec3.v(3.75, 1, 6), no_rot, Vec3.v(0.25, 1, 2));
    try g.addBox(Vec3.v(8.25, 1, 6), no_rot, Vec3.v(0.25, 1, 2));
}

fn bakeRoom(pillar: bool, with_pen: bool) !nav.BakeResult {
    var g = nav.Geometry.init(alloc);
    defer g.deinit();
    try room(&g, pillar);
    if (with_pen) try pen(&g);
    return nav.bake(alloc, &g, settings);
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
    var mesh = try nav.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav.Path = .{};
    q.findPath(Vec3.v(-7, 0, 0.2), Vec3.v(7, 0, 0.2), &path);
    try std.testing.expectEqual(nav.PathStatus.found, path.status);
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

    var open: nav.Path = .{};
    q.findPath(Vec3.v(-7, 0, 5), Vec3.v(7, 0, 5), &open);
    try std.testing.expectEqual(nav.PathStatus.found, open.status);
    try std.testing.expectEqual(@as(u32, 2), open.len);
}

test "nav: a place no path leads to is partial, and the path ends at the nearest reachable point" {
    const baked = try bakeRoom(false, true);
    defer alloc.free(baked.blob);
    var mesh = try nav.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav.Path = .{};
    q.findPath(Vec3.v(-6, 0, 6), Vec3.v(6, 0, 6), &path);
    try std.testing.expectEqual(nav.PathStatus.partial, path.status);
    const end = path.slice()[path.len - 1];
    try std.testing.expect(horizontalDistanceToBox(end, 6, 6, 2.5, 2.25) > 0.3);
    try std.testing.expect(@sqrt((end.x - 6) * (end.x - 6) + (end.z - 6) * (end.z - 6)) < 4);

    var off: nav.Path = .{};
    q.findPath(Vec3.v(-6, 0, 6), Vec3.v(40, 0, 6), &off);
    try std.testing.expectEqual(nav.PathStatus.none, off.status);
    try std.testing.expectEqual(@as(u32, 0), off.len);
}

test "nav: the agent radius keeps the path off the walls" {
    const baked = try bakeRoom(false, false);
    defer alloc.free(baked.blob);
    var mesh = try nav.Mesh.load(baked.blob);
    defer mesh.deinit();
    var q = try mesh.query();
    defer q.deinit();

    var path: nav.Path = .{};
    q.findPath(Vec3.v(-9.9, 0, -9.9), Vec3.v(9.9, 0, 9.9), &path);
    try std.testing.expectEqual(nav.PathStatus.found, path.status);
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
    var mesh = try nav.Mesh.load(baked.blob);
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
    try std.testing.expectError(error.BadBlob, nav.Mesh.load(baked.blob[0 .. baked.blob.len - 1]));
    try std.testing.expectError(error.BadBlob, nav.Mesh.load(baked.blob[0 .. baked.blob.len / 2]));
    try std.testing.expectError(error.BadBlob, nav.Mesh.load(baked.blob[0..10]));
    try std.testing.expectError(error.BadBlob, nav.Mesh.load(&.{}));
    const damaged = try alloc.dupe(u8, baked.blob);
    defer alloc.free(damaged);
    damaged[damaged.len / 2] ^= 0x40;
    try std.testing.expectError(error.BadBlob, nav.Mesh.load(damaged));
    var ok = try nav.Mesh.load(baked.blob);
    ok.deinit();
}

test "nav: geometry with no floor or no triangles does not bake" {
    var g = nav.Geometry.init(alloc);
    defer g.deinit();
    try std.testing.expectError(error.NoGeometry, nav.bake(alloc, &g, settings));
    try g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(0.2, 0.2, 0.2));
    try std.testing.expectError(error.NoWalkable, nav.bake(alloc, &g, settings));
    var bad = settings;
    bad.cell_size = 0;
    try std.testing.expectError(error.BadSettings, nav.bake(alloc, &g, bad));
}

const Layer = enum { world, trigger };
const L = p3.Layers(Layer);
const Collider = L.Collider3D;

fn physicsWorld() !ecs.World {
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    p3.install(&w, .{ .layers = L.Matrix.none() });
    return w;
}

fn staticBox(w: *ecs.World, pos: Vec3, half: Vec3, layer: Layer) ecs.Entity {
    return w.spawn(.{ tr.Transform3D{ .pos = pos }, p3.Body3D{ .kind = .static }, Collider{ .shape = .{ .box = half }, .layer = layer, .is_trigger = layer == .trigger } });
}

test "nav: baking a world takes its static colliders and nothing else" {
    var w = try physicsWorld();
    defer w.deinit();
    nav.world.insert(&w);
    _ = staticBox(&w, Vec3.v(0, -0.5, 0), Vec3.v(10, 0.5, 10), .world);
    _ = staticBox(&w, Vec3.v(0, 1, 0), Vec3.v(1, 1, 1), .world);
    _ = staticBox(&w, Vec3.v(5, 1, 5), Vec3.v(2, 1, 2), .trigger);
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-5, 1, -5) }, p3.Body3D{}, Collider{ .shape = .{ .box = Vec3.v(2, 1, 2) }, .layer = .world } });
    const tri_mesh = p3.addMesh(&w, &.{ Vec3.v(-2, 0, -2), Vec3.v(-2, 0, 2), Vec3.v(2, 0, 2), Vec3.v(2, 0, -2) }, &.{ 0, 1, 2, 0, 2, 3 });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0.05, 7) }, p3.Body3D{ .kind = .static }, Collider{ .shape = .{ .mesh = tri_mesh }, .layer = .world } });
    w.update(0);

    const baked = try nav.bakeWorld(&w, Layer, alloc, settings);
    defer alloc.free(baked.blob);

    var g = nav.Geometry.init(alloc);
    defer g.deinit();
    try g.addBox(Vec3.v(0, -0.5, 0), no_rot, Vec3.v(10, 0.5, 10));
    try g.addBox(Vec3.v(0, 1, 0), no_rot, Vec3.v(1, 1, 1));
    try g.addMesh(Vec3.v(0, 0.05, 7), no_rot, &.{ Vec3.v(-2, 0, -2), Vec3.v(-2, 0, 2), Vec3.v(2, 0, 2), Vec3.v(2, 0, -2) }, &.{ 0, 1, 2, 0, 2, 3 });
    const by_hand = try nav.bake(alloc, &g, settings);
    defer alloc.free(by_hand.blob);
    try std.testing.expectEqualSlices(u8, by_hand.blob, baked.blob);

    try nav.setBlob(&w, baked.blob);
    try std.testing.expect(nav.ready(&w));
    var path: nav.Path = .{};
    try std.testing.expect(nav.findPath(&w, Vec3.v(-6, 0, 0), Vec3.v(6, 0, 0), &path));
    try std.testing.expectEqual(nav.PathStatus.found, path.status);
    try std.testing.expect(path.len >= 3);
    try std.testing.expect(nav.nearestPoint(&w, Vec3.v(0, 3, 0.5)) != null);
}

const Sample = struct { pos: Vec3, vel: Vec3, corner: Vec3, state: nav.AgentState };

fn runAgents(threads: u32, ticks: u32, out: []Sample) !void {
    var g = nav.Geometry.init(alloc);
    defer g.deinit();
    try room(&g, true);
    try pen(&g);
    const baked = try nav.bake(alloc, &g, settings);
    defer alloc.free(baked.blob);

    var w = try ecs.World.init(alloc, .{ .threads = threads });
    defer w.deinit();
    nav.install(&w);
    try nav.setBlob(&w, baked.blob);
    var agents: [12]ecs.Entity = undefined;
    for (&agents, 0..) |*a, i| {
        const f: f32 = @floatFromInt(i);
        var ag: nav.NavAgent = .{ .speed = 3 + f * 0.1, .repath_ticks = 7 + @as(u32, @intCast(i)) };
        ag.setTarget(Vec3.v(8 - f * 1.2, 0, if (i % 2 == 0) -6.0 else 6.0));
        a.* = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-8, 0, -8 + f * 1.4) }, ag });
    }
    for (0..ticks) |_| {
        w.update(1.0 / 60.0);
        for (agents) |a| {
            const ag = w.get(nav.NavAgent, a).?;
            const t = w.get(tr.Transform3D, a).?;
            t.pos = t.pos.add(ag.desired_velocity.scale(1.0 / 60.0));
        }
    }
    for (agents, 0..) |a, i| {
        const ag = w.get(nav.NavAgent, a).?;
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

test "nav: an agent follows a target entity that moves, and stops when asked" {
    var g = nav.Geometry.init(alloc);
    defer g.deinit();
    try room(&g, true);
    const baked = try nav.bake(alloc, &g, settings);
    defer alloc.free(baked.blob);
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    nav.install(&w);
    try nav.setBlob(&w, baked.blob);

    const target = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(7, 0, 0) }});
    var ag: nav.NavAgent = .{ .speed = 4, .stopping_distance = 1 };
    ag.setTargetEntity(target);
    const e = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-7, 0, 0.1) }, ag });
    for (0..900) |tick| {
        if (tick == 300) w.get(tr.Transform3D, target).?.pos = Vec3.v(-5, 0, 6);
        w.update(1.0 / 60.0);
        const a = w.get(nav.NavAgent, e).?;
        const t = w.get(tr.Transform3D, e).?;
        t.pos = t.pos.add(a.desired_velocity.scale(1.0 / 60.0));
        if (tick == 290) try std.testing.expectEqual(nav.AgentState.arrived, a.state);
    }
    const a = w.get(nav.NavAgent, e).?;
    const end = w.get(tr.Transform3D, e).?.pos;
    try std.testing.expectEqual(nav.AgentState.arrived, a.state);
    try std.testing.expect(@sqrt((end.x + 5) * (end.x + 5) + (end.z - 6) * (end.z - 6)) <= 1.1);
    try std.testing.expectEqual(@as(f32, 0), a.desired_velocity.length());

    w.get(nav.NavAgent, e).?.stop();
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(nav.AgentState.idle, w.get(nav.NavAgent, e).?.state);
}
