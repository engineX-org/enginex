const e = @import("enginex");
const std = @import("std");

const Vec3 = e.math3d.Vec3;

// ANCHOR: det
const det = e.math.det;
const tau = 2 * std.math.pi;

fn heading(dir: Vec3) f32 {
    return det.atan2(dir.x, dir.z);
}

fn approach(rate: f32, dt: f32) f32 {
    return 1 - det.exp(-rate * dt);
}

fn wrap(angle: f32) f32 {
    return det.mod(angle, tau);
}
// ANCHOR_END: det

// ANCHOR: hash
const Hero = struct { pos: Vec3, hp: i32 };

fn heroHash(hero: Hero) u64 {
    var h: det.StateHash = .{};
    h.update(hero);
    return h.final();
}
// ANCHOR_END: hash

test "determinism: det functions take and return the same float type" {
    try std.testing.expectEqual(f32, @TypeOf(det.sin(@as(f32, 1))));
    try std.testing.expectEqual(f64, @TypeOf(det.sin(@as(f64, 1))));
    try std.testing.expectApproxEqAbs(@as(f32, 0), heading(Vec3.v(0, 0, 1)), 1e-6);
    try std.testing.expect(approach(4, 1.0 / 60.0) > 0);
    try std.testing.expectEqual(@as(f32, 0), wrap(-1e-30));
    try std.testing.expectApproxEqAbs(@as(f32, 1), wrap(1 + tau), 1e-5);
}

test "determinism: a state hash sees a change of one ulp" {
    const a: Hero = .{ .pos = Vec3.v(1, 2, 3), .hp = 10 };
    var b = a;
    b.pos.x = std.math.nextAfter(f32, a.pos.x, 2);
    try std.testing.expectEqual(heroHash(a), heroHash(a));
    try std.testing.expect(heroHash(a) != heroHash(b));
}
