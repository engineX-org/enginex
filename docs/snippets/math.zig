const e = @import("enginex");
const std = @import("std");

// ANCHOR: vec2
const m = e.math;

fn stepToward(pos: m.Vec2, goal: m.Vec2, speed: f32, dt: f32) m.Vec2 {
    const step = goal.sub(pos).limitLength(speed * dt);
    return pos.add(step);
}

const room = m.Rect.r(0, 0, 320, 180);
// ANCHOR_END: vec2

// ANCHOR: color
const sky = m.Color.hex("6e8bb3");
const shade = sky.lerp(m.Color.black, 0.5).withAlpha(0.8);
// ANCHOR_END: color

// ANCHOR: vec3
const m3 = e.math3d;

fn placeOnPath(start: m3.Vec3, heading_rad: f32, metres: f32) m3.Mat4 {
    const rot = m3.Quat.axisAngle(m3.Vec3.up, heading_rad);
    const pos = start.add(rot.rotate(m3.Vec3.forward).scale(metres));
    return m3.Mat4.compose(pos, rot, m3.Vec3.one);
}
// ANCHOR_END: vec3

// ANCHOR: rng
fn spawnPoints(seed: u64, out: []m.Vec2) void {
    var rng = m.Rng.init(seed);
    for (out) |*p| p.* = m.v2(rng.range(0, room.size.x), rng.range(0, room.size.y));
}
// ANCHOR_END: rng

test "math: a step toward a goal is at most speed times dt and stops at the goal, y grows downward" {
    const p = stepToward(m.v2(0, 0), m.v2(100, 0), 60, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 30), p.x, 1e-4);
    try std.testing.expect(stepToward(m.v2(99, 0), m.v2(100, 0), 60, 0.5).eql(m.v2(100, 0)));
    try std.testing.expectEqual(@as(f32, -1), m.Vec2.up.y);
    try std.testing.expect(room.hasPoint(m.v2(10, 10)));
    try std.testing.expect(!room.hasPoint(room.end()));
    try std.testing.expect(!room.intersects(m.Rect.r(320, 0, 10, 10)));
}

test "math: a colour is sRGB as written and toLinear converts it for lighting" {
    try std.testing.expectApproxEqAbs(@as(f32, 0x6e) / 255.0, sky.r, 1e-6);
    try std.testing.expectEqual(@as(f32, 0.8), shade.a);
    try std.testing.expectApproxEqAbs(sky.r * 0.5, shade.r, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2140), m.Color.rgb(0.5, 0.5, 0.5).toLinear().r, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), m.Color.fromLinear(0.2140, 0, 0).r, 1e-3);
}

test "math3d: -z is forward and y is up, and a quarter turn about up faces -x" {
    const xf = placeOnPath(.{}, std.math.pi / 2.0, 10);
    try std.testing.expect(xf.position().approx(m3.v3(-10, 0, 0), 1e-4));
    try std.testing.expect(xf.transformDir(m3.Vec3.forward).approx(m3.v3(-1, 0, 0), 1e-5));
    try std.testing.expect(xf.inverseAffine().transformPoint(xf.position()).approx(.{}, 1e-4));
}

test "math: the same seed gives the same points" {
    var a: [8]m.Vec2 = undefined;
    var b: [8]m.Vec2 = undefined;
    spawnPoints(7, &a);
    spawnPoints(7, &b);
    for (a, b) |pa, pb| {
        try std.testing.expect(pa.eql(pb));
        try std.testing.expect(room.hasPoint(pa));
    }
}
