//! Tests of the camera system through its public API: components in, `world.update`, views out.
//! Names start with "ecs:" so `zig build test-ecs` runs them too.
const camera2d = @import("camera2d.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const std = @import("std");
const stm = @import("sokol").time;

const World = ecs.World;
const Entity = ecs.Entity;
const Vec2 = m.Vec2;
const v2 = m.v2;
const Rect = m.Rect;
const Transform2D = physics2d.Transform2D;
const Body2D = physics2d.Body2D;
const alloc = std.testing.allocator;
const expectApprox = std.testing.expectApproxEqAbs;

const dt: f32 = 1.0 / 60.0;

fn installCamera(w: *World) void {
    camera2d.install(w, .{ .view_size = v2(1280, 720) });
}

fn tick(w: *World, n: usize) void {
    for (0..n) |_| w.update(dt);
}

fn target(w: *World, x: f32, y: f32) Entity {
    return w.spawn(.{Transform2D{ .pos = v2(x, y) }});
}

fn moveTo(w: *World, e: Entity, x: f32, y: f32) void {
    w.get(Transform2D, e).?.pos = v2(x, y);
}

fn posOf(w: *World, e: Entity) Vec2 {
    return w.get(Transform2D, e).?.pos;
}

test "ecs: camera follow with lerp damping matches the hand-written smoothing and converges" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 50);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .{ .lerp_per_second = 6 } } });
    w.update(dt);
    // pos += (target - pos) * (6 * dt).
    try expectApprox(100 * (6 * dt), posOf(&w, cam).x, 1e-4);
    try expectApprox(50 * (6 * dt), posOf(&w, cam).y, 1e-4);
    tick(&w, 120);
    try expectApprox(100, posOf(&w, cam).x, 0.01);
    try expectApprox(50, posOf(&w, cam).y, 0.01);
}

test "ecs: camera exponential damping gives the same motion at any tick rate" {
    var a = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&a);
    defer a.deinit();
    var b = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&b);
    defer b.deinit();
    const ta = target(&a, 200, 0);
    const tb = target(&b, 200, 0);
    const ca = a.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = ta, .damping = .{ .exp_per_second = 4 } } });
    const cb = b.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = tb, .damping = .{ .exp_per_second = 4 } } });
    for (0..60) |_| a.update(1.0 / 60.0);
    for (0..30) |_| b.update(1.0 / 30.0);
    try expectApprox(posOf(&a, ca).x, posOf(&b, cb).x, 0.01);
    try expectApprox(200 * (1 - @exp(@as(f32, -4))), posOf(&a, ca).x, 0.01);
}

test "ecs: camera follow offset is added to the target" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 10, 20);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .offset = v2(5, -150), .damping = .none } });
    w.update(dt);
    try expectApprox(15, posOf(&w, cam).x, 1e-4);
    try expectApprox(-130, posOf(&w, cam).y, 1e-4);
}

test "ecs: camera look-ahead leads by the distance in the facing direction and holds when slow" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = w.spawn(.{ Transform2D{}, Body2D{ .kind = .kinematic, .velocity = v2(120, 0) }, camera2d.Facing{ .dir = -1 } });
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraLookAhead2D{ .distance = 90, .min_speed = 40, .rate = 2.5 } });
    // One tick: eased by 1 - exp(-2.5 dt) of the way to -90.
    w.update(dt);
    try expectApprox(-90 * (1 - @exp(@as(f32, -2.5 * dt))), posOf(&w, cam).x, 1e-3);
    tick(&w, 300);
    try expectApprox(-90, posOf(&w, cam).x, 0.05);
    // Below min_speed the lead stays.
    w.get(Body2D, t).?.velocity.x = 10;
    tick(&w, 120);
    try expectApprox(-90, posOf(&w, cam).x, 0.05);
    // Without a Facing the sign of the velocity decides.
    w.remove(t, camera2d.Facing);
    w.get(Body2D, t).?.velocity.x = 100;
    tick(&w, 300);
    try expectApprox(90, posOf(&w, cam).x, 0.05);
}

test "ecs: camera look-ahead estimates speed from movement when the target has no body" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 0, 0);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraLookAhead2D{ .distance = 50, .min_speed = 40 } });
    for (0..300) |i| {
        moveTo(&w, t, @as(f32, @floatFromInt(i)) * 3.0, 0); // 180 px per second
        w.update(dt);
    }
    try expectApprox(299 * 3.0 + 50, posOf(&w, cam).x, 0.5);
}

test "ecs: camera dead zone holds the camera until the target leaves it" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 0, 0);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraDeadZone2D{ .half_size = v2(50, 30) } });
    tick(&w, 2);
    moveTo(&w, t, 40, -25);
    tick(&w, 2);
    try std.testing.expect(posOf(&w, cam).eql(v2(0, 0)));
    moveTo(&w, t, 80, -25);
    tick(&w, 1);
    // The target is now 50 px from the camera, on the edge of the zone; y still inside.
    try expectApprox(30, posOf(&w, cam).x, 1e-4);
    try expectApprox(0, posOf(&w, cam).y, 1e-4);
    moveTo(&w, t, 80, 100);
    tick(&w, 1);
    try expectApprox(70, posOf(&w, cam).y, 1e-4);
}

const regions = [_]camera2d.Region{
    .{ .rect = Rect.r(0, 0, 4000, 2000) }, // large: the view is clamped inside
    .{ .rect = Rect.r(5000, 0, 800, 600) }, // smaller than the 1280 x 720 view: centred
};

test "ecs: camera confiner clamps inside a large region and centres in a small one" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 100);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraConfiner2D{ .regions = &regions } });
    w.update(dt);
    // Half view is (640, 360): clamped to the region's top-left.
    try std.testing.expect(posOf(&w, cam).eql(v2(640, 360)));
    moveTo(&w, t, 3900, 1900);
    w.update(dt);
    try std.testing.expect(posOf(&w, cam).eql(v2(4000 - 640, 2000 - 360)));
    moveTo(&w, t, 5100, 100);
    w.update(dt);
    try std.testing.expect(posOf(&w, cam).eql(v2(5400, 300)));
    // Outside every region nothing is clamped.
    moveTo(&w, t, -500, -500);
    w.update(dt);
    try std.testing.expect(posOf(&w, cam).eql(v2(-500, -500)));
}

test "ecs: camera confiner probe point can differ from the target" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 100);
    const feet = target(&w, 5100, 100); // inside the small region
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraConfiner2D{ .regions = &regions, .probe = feet } });
    w.update(dt);
    try std.testing.expect(posOf(&w, cam).eql(v2(5400, 300)));
}

test "ecs: camera region rule frees an axis and scales the offset (the shaft)" {
    const shaft = [_]camera2d.Region{.{ .rect = Rect.r(0, 0, 2000, 4000), .free_y = true, .offset_scale = v2(1, 0.5) }};
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 3000);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .offset = v2(0, -150), .damping = .none }, camera2d.CameraConfiner2D{ .regions = &shaft } });
    w.update(dt);
    try expectApprox(640, posOf(&w, cam).x, 1e-4); // x clamped
    try expectApprox(3000 - 75, posOf(&w, cam).y, 1e-4); // y free, half the offset
}

test "ecs: camera world limits clamp after damping and centre when the world is smaller than the view" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, -1000, 5000);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .{ .lerp_per_second = 6 } }, camera2d.CameraConfiner2D{ .limits = Rect.r(0, 0, 3000, 1000) } });
    tick(&w, 600);
    try expectApprox(640, posOf(&w, cam).x, 1e-3);
    try expectApprox(1000 - 360, posOf(&w, cam).y, 1e-3);
    const small = w.spawn(.{ Transform2D{}, camera2d.Camera2D{ .priority = -1 }, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraConfiner2D{ .limits = Rect.r(0, 0, 1000, 500) } });
    w.update(dt);
    try std.testing.expect(posOf(&w, small).eql(v2(500, 250)));
}

test "ecs: camera zoom shrinks the visible area the confiner works with" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 0, 0);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{ .zoom = 2 }, camera2d.CameraFollow2D{ .target = t, .damping = .none }, camera2d.CameraConfiner2D{ .limits = Rect.r(0, 0, 3000, 2000) } });
    w.update(dt);
    try std.testing.expect(posOf(&w, cam).eql(v2(320, 180)));
}

test "ecs: camera shake is deterministic, follows the formula and decays to zero" {
    var a = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&a);
    defer a.deinit();
    var b = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&b);
    defer b.deinit();
    const ca = a.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraShake2D{} });
    const cb = b.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraShake2D{} });
    tick(&a, 1); // the live camera is known after the first tick
    tick(&b, 1);
    camera2d.addTrauma(&a, 0.7);
    camera2d.addTrauma(&b, 0.7);
    try expectApprox(0.7, a.get(camera2d.CameraShake2D, ca).?.trauma, 1e-6);
    // Trauma decays 1.6/s; offset = (sin(seed * 1.3) * 18, cos(seed * 1.7) * 14) * trauma^2, seed += 40 dt.
    var seed: f32 = dt * 40; // the first tick above advanced it already
    var trauma: f32 = 0.7;
    for (0..90) |_| {
        a.update(dt);
        b.update(dt);
        trauma = @max(trauma - dt * 1.6, 0);
        seed += dt * 40;
        const s = trauma * trauma;
        const off = a.get(camera2d.CameraShake2D, ca).?.offset;
        try expectApprox(@sin(seed * 1.3) * 18 * s, off.x, 0.01);
        try expectApprox(@cos(seed * 1.7) * 14 * s, off.y, 0.01);
        try std.testing.expect(off.eql(b.get(camera2d.CameraShake2D, cb).?.offset));
    }
    tick(&a, 60);
    try expectApprox(0, a.get(camera2d.CameraShake2D, ca).?.trauma, 0);
    try std.testing.expect(a.get(camera2d.CameraShake2D, ca).?.offset.eql(.{}));
    try std.testing.expect(camera2d.current(&a).shake.eql(.{}));
}

test "ecs: camera trauma is clamped to 1 and the shake scale turns it off" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraShake2D{} });
    tick(&w, 1);
    camera2d.addTrauma(&w, 0.8);
    camera2d.addTrauma(&w, 0.8);
    try expectApprox(1.0, w.get(camera2d.CameraShake2D, cam).?.trauma, 0);
    camera2d.setShakeScale(&w, 0);
    w.get(camera2d.CameraShake2D, cam).?.trauma = 0;
    camera2d.addTrauma(&w, 0.8);
    try expectApprox(0, w.get(camera2d.CameraShake2D, cam).?.trauma, 0);
    // The shake of the live view is on top of the camera position.
    camera2d.setShakeScale(&w, 1);
    camera2d.addTrauma(&w, 1.0);
    tick(&w, 3);
    const v = camera2d.current(&w);
    try std.testing.expect(!v.shake.eql(.{}));
    try std.testing.expect(v.eye().eql(v.center.add(v.shake)));
}

test "ecs: camera brain shows the highest priority camera with a cut" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const low = w.spawn(.{ Transform2D{ .pos = v2(100, 100) }, camera2d.Camera2D{ .priority = 0 } });
    tick(&w, 2);
    try std.testing.expect(camera2d.current(&w).center.eql(v2(100, 100)));
    try std.testing.expect(camera2d.brainOutput(&w, 0).live.eql(low));
    const high = w.spawn(.{ Transform2D{ .pos = v2(900, 400) }, camera2d.Camera2D{ .priority = 5 } });
    w.update(dt);
    try std.testing.expect(camera2d.current(&w).center.eql(v2(900, 400)));
    try std.testing.expect(camera2d.brainOutput(&w, 0).live.eql(high));
    // A cut does not interpolate: the half-way view is already the new one.
    try std.testing.expect(camera2d.viewAt(&w, 0, 0.5).center.eql(v2(900, 400)));
    // Disabling the high camera hands back to the low one.
    w.get(camera2d.Camera2D, high).?.enabled = false;
    w.update(dt);
    try std.testing.expect(camera2d.current(&w).center.eql(v2(100, 100)));
}

test "ecs: camera ties go to the camera enabled last, then to the lower entity" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const a = w.spawn(.{ Transform2D{ .pos = v2(1, 0) }, camera2d.Camera2D{} });
    const b = w.spawn(.{ Transform2D{ .pos = v2(2, 0) }, camera2d.Camera2D{} });
    tick(&w, 2);
    // Seen on the same tick: the lower entity index wins.
    try std.testing.expect(camera2d.brainOutput(&w, 0).live.eql(a));
    // Switch b off and on again: it is the most recently enabled now.
    w.get(camera2d.Camera2D, b).?.enabled = false;
    tick(&w, 2);
    w.get(camera2d.Camera2D, b).?.enabled = true;
    tick(&w, 2);
    try std.testing.expect(camera2d.brainOutput(&w, 0).live.eql(b));
}

test "ecs: camera eased blend passes through intermediate views and arrives exactly" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    _ = w.spawn(.{ Transform2D{ .pos = v2(0, 0) }, camera2d.Camera2D{ .priority = 0 } });
    tick(&w, 2);
    const cine = w.spawn(.{ Transform2D{ .pos = v2(600, 300) }, camera2d.Camera2D{ .priority = 1, .zoom = 2, .blend_in = camera2d.Blend.over(1.0) } });
    _ = cine;
    var last: f32 = 0;
    var mid_seen = false;
    for (0..80) |i| {
        w.update(dt);
        const v = camera2d.current(&w);
        // Monotonic, never past the target.
        try std.testing.expect(v.center.x >= last);
        try std.testing.expect(v.center.x <= 600);
        if (v.center.x > 1 and v.center.x < 599) {
            mid_seen = true;
            try std.testing.expect(v.zoom > 1 and v.zoom < 2);
        }
        last = v.center.x;
        if (i == 29) try std.testing.expect(v.center.x > 100 and v.center.x < 500);
    }
    try std.testing.expect(mid_seen);
    const v = camera2d.current(&w);
    try std.testing.expect(v.center.eql(v2(600, 300)));
    try std.testing.expectEqual(@as(f32, 2), v.zoom);
}

test "ecs: camera path reaches its end at the duration and stops" {
    const route = [_]Vec2{ v2(0, 0), v2(300, 0), v2(300, 100) };
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraPath2D{ .points = &route, .duration = 2.0 } });
    tick(&w, 60); // one second: half of the 400 px of path
    try expectApprox(200, posOf(&w, cam).x, 0.5);
    try expectApprox(0, posOf(&w, cam).y, 0.5);
    tick(&w, 59);
    try std.testing.expect(w.get(camera2d.CameraPath2D, cam).?.playing);
    tick(&w, 1);
    try std.testing.expect(posOf(&w, cam).eql(v2(300, 100)));
    try std.testing.expect(!w.get(camera2d.CameraPath2D, cam).?.playing);
    tick(&w, 10);
    try std.testing.expect(posOf(&w, cam).eql(v2(300, 100)));
}

test "ecs: camera path loops and ping-pongs" {
    const route = [_]Vec2{ v2(0, 0), v2(100, 0) };
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const lp = w.spawn(.{ Transform2D{}, camera2d.Camera2D{ .priority = 0 }, camera2d.CameraPath2D{ .points = &route, .duration = 1.0, .mode = .loop } });
    const pp = w.spawn(.{ Transform2D{}, camera2d.Camera2D{ .priority = 1 }, camera2d.CameraPath2D{ .points = &route, .duration = 1.0, .mode = .pingpong } });
    tick(&w, 90); // 1.5 s
    try expectApprox(50, posOf(&w, lp).x, 0.5);
    try expectApprox(50, posOf(&w, pp).x, 0.5); // on its way back
    tick(&w, 45); // 2.25 s: both a quarter into their second round
    try expectApprox(25, posOf(&w, lp).x, 0.5);
    try expectApprox(25, posOf(&w, pp).x, 0.5);
    try std.testing.expect(w.get(camera2d.CameraPath2D, lp).?.playing);
}

test "ecs: camera path eases" {
    const route = [_]Vec2{ v2(0, 0), v2(100, 0) };
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraPath2D{ .points = &route, .duration = 1.0, .ease = .in_quad } });
    tick(&w, 30);
    try expectApprox(25, posOf(&w, cam).x, 0.1);
}

test "ecs: camera game code can drive a camera by writing its transform" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
    for (0..10) |i| {
        moveTo(&w, cam, @floatFromInt(i * 10), 5);
        w.update(dt);
    }
    try std.testing.expect(camera2d.current(&w).center.eql(v2(90, 5)));
}

test "ecs: camera views interpolate between the previous and the current tick" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
    tick(&w, 2);
    moveTo(&w, cam, 100, 40);
    w.update(dt);
    const a0 = camera2d.viewAt(&w, 0, 0);
    const a5 = camera2d.viewAt(&w, 0, 0.5);
    const a1 = camera2d.viewAt(&w, 0, 1);
    try std.testing.expect(a0.center.eql(v2(0, 0)));
    try std.testing.expect(a5.center.eql(v2(50, 20)));
    try std.testing.expect(a1.center.eql(v2(100, 40)));
    // The shake offset is not interpolated.
    try std.testing.expect(a5.shake.eql(camera2d.current(&w).shake));
}

test "ecs: camera snap places cameras at once and cuts the view" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 100);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .offset = v2(0, -50), .damping = .{ .lerp_per_second = 6 } } });
    tick(&w, 3);
    moveTo(&w, t, 5000, 800);
    camera2d.snap(&w);
    try std.testing.expect(posOf(&w, cam).eql(v2(5000, 750)));
    try std.testing.expect(camera2d.current(&w).center.eql(v2(5000, 750)));
    try std.testing.expect(camera2d.viewAt(&w, 0, 0).center.eql(v2(5000, 750)));
    // The next tick eases from there, not from the old place.
    w.update(dt);
    try expectApprox(5000, posOf(&w, cam).x, 0.01);
}

test "ecs: camera snapCamera leaves other cameras alone" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 100);
    const a = w.spawn(.{ Transform2D{}, camera2d.Camera2D{ .priority = 1 }, camera2d.CameraFollow2D{ .target = t, .damping = .none } });
    const b = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .{ .lerp_per_second = 1 } } });
    tick(&w, 1);
    moveTo(&w, t, 1000, 0);
    camera2d.snapCamera(&w, b);
    try std.testing.expect(posOf(&w, b).eql(v2(1000, 0)));
    try std.testing.expect(posOf(&w, a).eql(v2(100, 100)));
}

test "ecs: camera outputs pick their own cameras" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const brain = w.resource(camera2d.CameraBrain2D).?;
    const second = brain.addOutput(Rect.r(0.5, 0, 0.5, 1)).?;
    try std.testing.expectEqual(@as(u8, 1), second);
    _ = w.spawn(.{ Transform2D{ .pos = v2(10, 0) }, camera2d.Camera2D{ .priority = 9 } });
    _ = w.spawn(.{ Transform2D{ .pos = v2(20, 0) }, camera2d.Camera2D{ .output = second } });
    tick(&w, 2);
    try std.testing.expect(camera2d.view(&w, 0).center.eql(v2(10, 0)));
    try std.testing.expect(camera2d.view(&w, second).center.eql(v2(20, 0)));
}

test "ecs: camera follow survives a destroyed target" {
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    installCamera(&w);
    defer w.deinit();
    const t = target(&w, 100, 0);
    const cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{}, camera2d.CameraFollow2D{ .target = t, .damping = .none } });
    tick(&w, 1);
    w.destroy(t);
    tick(&w, 3);
    try std.testing.expect(posOf(&w, cam).eql(v2(100, 0)));
}

test "ecs: camera confiner clamps the view by default and the target on request" {
    // The camera starts far right of the region; the target is inside it. With `.view` the
    // camera's own position is inside the region every tick. With `.target` only the goal is
    // clamped, so the camera eases in from outside.
    const region = [_]camera2d.Region{.{ .rect = Rect.r(0, 0, 4000, 2000) }};
    inline for (.{ .view, .target }) |mode| {
        var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = null });
        installCamera(&w);
        defer w.deinit();
        const t = target(&w, 2000, 1000);
        const cam = w.spawn(.{
            Transform2D{ .pos = v2(9000, 1000) },
            camera2d.Camera2D{},
            camera2d.CameraFollow2D{ .target = t, .damping = .{ .lerp_per_second = 6 } },
            camera2d.CameraConfiner2D{ .clamp = mode, .regions = &region },
        });
        w.update(dt);
        const x = posOf(&w, cam).x;
        if (mode == .view) {
            try std.testing.expect(x <= 4000 - 640);
        } else {
            try std.testing.expect(x > 4000 - 640);
        }
    }
}
