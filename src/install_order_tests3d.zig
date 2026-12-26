const camera3d = @import("camera3d.zig");
const det = @import("det.zig");
const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const log = @import("log.zig");
const nav3d = @import("nav3d/nav3d.zig");
const physics3d = @import("physics3d/physics3d.zig");
const render3d = @import("render3d/render3d.zig");
const std = @import("std");
const steering = @import("steering/steering.zig");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world, hero };
const L = physics3d.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider3D;
const Transform3D = tr.Transform3D;
const Body3D = physics3d.Body3D;
const Vec3 = physics3d.Vec3;

const Hero = struct {};
const Marker = struct {};
const ViewLog = struct { hash: det.StateHash = .{} };

fn pushHero(q: ecs.Query(.{ *Body3D, Hero })) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body3D)) |*b| b.velocity.x = 2;
    }
}

fn moveMarker(q: ecs.Query(.{ *Transform3D, Marker })) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform3D)) |*t| t.pos.x += 0.05;
    }
}

fn readView(w: *ecs.World) void {
    w.resource(ViewLog).?.hash.update(camera3d.current(w).pos);
}

const Module = enum { physics, camera, nav, steering, render };

fn installModule(w: *ecs.World, which: Module) void {
    switch (which) {
        .physics => {
            var mx = L.Matrix.none();
            mx.collide(.hero, .world);
            physics3d.install(w, .{ .layers = mx, .max_bodies = 64, .workers = 1 });
        },
        .camera => camera3d.install(w),
        .nav => nav3d.install(w),
        .steering => steering.install(w, .{ .seed = 5 }),
        .render => {
            render3d.install(w);
            render3d.collider.install(w, Layer);
        },
    }
}

fn permutation(index: usize) [5]Module {
    var rest = [5]Module{ .physics, .camera, .nav, .steering, .render };
    var out: [5]Module = undefined;
    var k = index;
    var n: usize = 5;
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

fn installGame(w: *ecs.World) void {
    w.addSystem(.update, pushHero);
    w.addSystemIn(.post_update, .view, "test.readView", readView);
}

fn run(o: struct { order: [5]Module, game_first: bool }) !u64 {
    return runInstalled(o.order, o.game_first, 1);
}

fn runInstalled(order: [5]Module, game_first: bool, times: usize) !u64 {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    defer render3d.assets.unloadAll();
    w.insertResource(ViewLog{});
    if (game_first) installGame(&w);
    for (0..times) |_| {
        for (order) |which| installModule(&w, which);
        tr.install3D(&w);
    }
    if (!game_first) installGame(&w);
    w.addSystem(.post_update, moveMarker);

    _ = w.spawn(.{ Transform3D{}, Body3D{ .kind = .static }, Collider{ .shape = .{ .box = .{ .x = 30, .y = 0.5, .z = 30 } }, .layer = .world } });
    const hero = w.spawn(.{ Transform3D{ .pos = Vec3.v(-5, 3, 0) }, Body3D{}, Collider{ .shape = .{ .sphere = 0.5 }, .layer = .hero }, Hero{} });
    const marker = w.spawn(.{ Transform3D{ .pos = Vec3.v(0, 0, 0) }, Marker{} });
    _ = w.spawn(.{ Transform3D{}, camera3d.Camera3D{}, camera3d.ThirdPersonOrbit{ .target = marker, .distance = 5, .damping = .none } });
    const agent = w.spawn(.{ Transform3D{ .pos = Vec3.v(0, 1, -10) }, steering.SteerAgent{}, steering.SteerGoal{ .kind = .seek, .point = .{ .x = 5, .y = 5 } } });

    var h: det.StateHash = .{};
    for (0..180) |_| {
        w.update(dt);
        h.update(w.get(Transform3D, hero).?.pos);
        h.update(w.get(Transform3D, agent).?.pos);
        h.update(w.get(Transform3D, marker).?.pos);
        h.update(camera3d.current(&w).pos);
    }
    h.update(w.resource(ViewLog).?.hash.final());
    try std.testing.expect(w.get(Transform3D, hero).?.pos.x > -4);
    try std.testing.expect(camera3d.current(&w).pos.x > 1);
    return h.final();
}

test "camera3d: physics3d, camera3d, nav3d, steering and render3d give one state in every install order" {
    const expected = try run(.{ .order = .{ .physics, .camera, .nav, .steering, .render }, .game_first = false });
    for (0..120) |i| {
        const order = permutation(i);
        const got = try run(.{ .order = order, .game_first = i % 2 == 0 });
        if (got != expected) log.err("install order {any} changed the state\n", .{order});
        try std.testing.expectEqual(expected, got);
    }
}

test "camera3d: installing every module a second time changes nothing" {
    const order: [5]Module = .{ .physics, .camera, .nav, .steering, .render };
    try std.testing.expectEqual(try runInstalled(order, false, 1), try runInstalled(order, false, 2));
}

test "camera3d: installDefaults in a 3D build gives a world that propagates transforms and follows a camera target" {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
    defer w.deinit();
    defer render3d.assets.unloadAll();
    @import("enginex.zig").installDefaults(&w);
    const parent = w.spawn(.{Transform3D{ .pos = Vec3.v(100, 0, 0) }});
    const child = w.spawn(.{ Transform3D{ .pos = Vec3.v(10, 0, 0) }, tr.ChildOf{ .parent = parent } });
    _ = w.spawn(.{ Transform3D{}, camera3d.Camera3D{}, camera3d.ThirdPersonOrbit{ .target = child, .distance = 5, .damping = .none } });
    for (0..30) |_| w.update(dt);
    try std.testing.expectEqual(@as(f32, 110), w.get(tr.GlobalTransform3D, child).?.pos.x);
    try std.testing.expect(camera3d.current(&w).pos.x > 50);
}
