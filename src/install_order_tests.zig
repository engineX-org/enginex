const camera2d = @import("camera2d/camera2d.zig");
const det = @import("det.zig");
const ecs = @import("ecs/ecs.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const nav2d = @import("nav2d/nav2d.zig");
const physics2d = @import("physics2d/physics2d.zig");
const std = @import("std");
const steering = @import("steering/steering.zig");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world, hero };
const L = physics2d.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider2D;
const Transform2D = tr.Transform2D;
const Body2D = physics2d.Body2D;

const Hero = struct {};
const Marker = struct {};

const ViewLog = struct { hash: det.StateHash = .{} };

fn pushHero(q: ecs.Query(.{ *Body2D, Hero })) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body2D)) |*b| b.velocity.x = 90;
    }
}

fn moveMarker(q: ecs.Query(.{ *Transform2D, Marker })) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D)) |*t| t.pos.x += 1.5;
    }
}

fn readView(w: *ecs.World) void {
    const views = w.resource(ViewLog).?;
    const v = camera2d.current(w);
    views.hash.update(v.center);
    views.hash.update(v.zoom);
}

const Module = enum { physics, camera, nav, steering };

fn installModule(w: *ecs.World, which: Module) void {
    switch (which) {
        .physics => {
            var mx = L.Matrix.none();
            mx.collide(.hero, .world);
            physics2d.install(w, .{ .layers = mx, .gravity = m.v2(0, 600), .workers = 1 });
        },
        .camera => camera2d.install(w, .{}),
        .nav => nav2d.install(w, .{}),
        .steering => steering.install(w, .{ .seed = 5 }),
    }
}

fn installGame(w: *ecs.World) void {
    w.addSystem(.update, pushHero);
    w.addSystemIn(.post_update, .view, "test.readView", readView);
}

fn permutation(index: usize) [4]Module {
    var rest = [4]Module{ .physics, .camera, .nav, .steering };
    var out: [4]Module = undefined;
    var k = index;
    var n: usize = 4;
    for (&out) |*slot| {
        const pick = k % n;
        k /= n;
        slot.* = rest[pick];
        var i = pick;
        while (i + 1 < n) : (i += 1) rest[i] = rest[i + 1];
        n -= 1;
    }
    return out;
}

fn run(o: struct { order: [4]Module, game_first: bool }) !u64 {
    return runInstalled(o.order, o.game_first, 1);
}

fn runInstalled(order: [4]Module, game_first: bool, times: usize) !u64 {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    w.insertResource(ViewLog{});
    if (game_first) installGame(&w);
    for (0..times) |_| {
        for (order) |which| installModule(&w, which);
        tr.install2D(&w);
    }
    if (!game_first) installGame(&w);
    w.addSystem(.post_update, moveMarker);

    const g = nav2d.geometry;
    for ([_]nav2d.Obstacle{ g.wall(0, 0, 400, 10), g.wall(0, 290, 400, 300), g.wall(0, 0, 10, 300), g.wall(390, 0, 400, 300), g.circle(200, 150, 20) }) |o| {
        _ = w.spawn(.{ Transform2D{ .pos = o.pos, .rot = o.rot }, Body2D{ .kind = .static }, Collider{ .shape = o.shape, .layer = .world } });
    }
    nav2d.bakeFrom(&w, Layer);
    _ = w.spawn(.{nav2d.NavMesh2D{ .agent_radius = 9 }});

    const hero = w.spawn(.{ Transform2D{ .pos = .{ .x = 60, .y = 100 } }, Body2D{ .kind = .dynamic }, Collider{ .shape = .{ .circle = 8 }, .layer = .hero }, Hero{} });
    const marker = w.spawn(.{ Transform2D{ .pos = .{ .x = 60, .y = 200 } }, Marker{} });
    _ = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = marker } });
    var na: nav2d.NavAgent2D = .{ .speed = 100, .stopping_distance = 20 };
    na.setGoal(.{ .point = .{ .x = 350, .y = 150 } });
    const agent = w.spawn(.{ Transform2D{ .pos = .{ .x = 40, .y = 150 } }, na, steering.SteerAgent{ .radius = 9, .max_speed = 100, .max_acceleration = 600 } });

    var h: det.StateHash = .{};
    for (0..240) |_| {
        w.update(dt);
        h.update(w.get(Transform2D, hero).?.pos);
        h.update(w.get(Transform2D, agent).?.pos);
        h.update(w.get(Transform2D, marker).?.pos);
        h.update(camera2d.current(&w).center);
    }
    h.update(w.resource(ViewLog).?.hash.final());
    try std.testing.expect(w.get(Transform2D, agent).?.pos.x > 200);
    try std.testing.expect(camera2d.current(&w).center.x > 150);
    return h.final();
}

test "ecs: physics2d, camera2d, nav2d and steering give one state in every install order, before or after the game's systems" {
    const expected = try run(.{ .order = .{ .physics, .camera, .nav, .steering }, .game_first = false });
    for ([_]bool{ false, true }) |game_first| {
        for (0..24) |i| {
            const order = permutation(i);
            const got = try run(.{ .order = order, .game_first = game_first });
            if (got != expected) log.err("install order {any} (game first: {}) changed the state\n", .{ order, game_first });
            try std.testing.expectEqual(expected, got);
        }
    }
}

test "ecs: installing every module a second time changes nothing" {
    const expected = try runInstalled(.{ .physics, .camera, .nav, .steering }, false, 1);
    try std.testing.expectEqual(expected, try runInstalled(.{ .physics, .camera, .nav, .steering }, false, 2));
}

test "ecs: installDefaults in a 2D build gives a world that propagates transforms and follows a camera target" {
    if (@import("profile.zig").has3d) return error.SkipZigTest;
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    @import("enginex.zig").installDefaults(&w);
    const parent = w.spawn(.{Transform2D{ .pos = .{ .x = 100, .y = 0 } }});
    const child = w.spawn(.{ Transform2D{ .pos = .{ .x = 10, .y = 0 } }, tr.ChildOf{ .parent = parent } });
    _ = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = child } });
    for (0..30) |_| w.update(dt);
    try std.testing.expectEqual(@as(f32, 110), w.get(tr.GlobalTransform2D, child).?.pos.x);
    try std.testing.expect(camera2d.current(&w).center.x > 50);
}

const SeenCollisions = struct { count: usize = 0 };

fn recordSeenCollisions(in: ecs.EventReader(physics2d.Event), seen: ecs.ResMut(SeenCollisions)) void {
    seen.get().count = in.read().len;
}

fn reactionsMatch(react_set: bool) !bool {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    w.insertResource(SeenCollisions{});
    if (react_set) {
        w.addSystemIn(.post_update, .react, "test.record", recordSeenCollisions);
    } else {
        w.addSystem(.post_update, recordSeenCollisions);
    }
    installModule(&w, .physics);
    _ = w.spawn(.{ Transform2D{ .pos = .{ .x = 100, .y = 200 } }, Body2D{ .kind = .static }, Collider{ .shape = .{ .box = .{ .x = 200, .y = 10 } }, .layer = .world } });
    _ = w.spawn(.{ Transform2D{ .pos = .{ .x = 100, .y = 100 } }, Body2D{ .kind = .dynamic }, Collider{ .shape = .{ .circle = 8 }, .layer = .hero } });
    var saw_events = false;
    var all_match = true;
    var cursor: ecs.Events(physics2d.Event).Cursor = .{};
    for (0..120) |_| {
        w.update(dt);
        const now = w.resource(ecs.Events(physics2d.Event)).?.read(&cursor).len;
        if (now > 0) saw_events = true;
        if (now != w.resource(SeenCollisions).?.count) all_match = false;
    }
    try std.testing.expect(saw_events);
    return all_match;
}

test "ecs: a system in the set .react added before physics2d.install sees the collision events of its own tick" {
    try std.testing.expect(try reactionsMatch(true));
}

test "ecs: a plain game system added before physics2d.install sees the collision events of the tick before" {
    try std.testing.expect(!try reactionsMatch(false));
}
