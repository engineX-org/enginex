//! Shadow map math: cascade splits and fitting for the sun, projection for spot lights.
//!
//! Cascades are cut from the camera's view range with the "practical split scheme" (a blend of
//! even and logarithmic splits by `lambda`). Each cascade is an orthographic box fitted around the
//! bounding sphere of its frustum slice, so its size does not change when the camera turns, and its
//! origin is snapped to whole shadow-map texels, so a point of the world moves over the same texel
//! grid whatever the camera does and edges do not shimmer.
//!
//! Cascades live in a 2 x 2 atlas (`atlasRect`), spot shadows in another one.
const std = @import("std");
const m3 = @import("../math3d.zig");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

pub const max_cascades = 4;

/// Boundaries of `n` cascades over [near, far]: `out[0] = near`, `out[n] = far`.
pub fn splits(near: f32, far: f32, n: u32, lambda: f32, out: *[max_cascades + 1]f32) void {
    const cnt: f32 = @floatFromInt(n);
    out[0] = near;
    var i: u32 = 1;
    while (i < n) : (i += 1) {
        const k = @as(f32, @floatFromInt(i)) / cnt;
        const log = near * std.math.pow(f32, far / near, k);
        const uni = near + (far - near) * k;
        out[i] = lambda * log + (1 - lambda) * uni;
    }
    out[n] = far;
}

pub const Cascade = struct {
    /// World to the cascade's clip space (depth 0..1).
    view_proj: Mat4,
    /// World size of one shadow texel.
    texel: f32,
    /// Half size of the box, metres.
    radius: f32,
    /// The light's right, up and forward in world space, for the normal offset.
    far_depth: f32,
};

/// Camera data the fitting needs.
pub const CameraFrustum = struct {
    /// Camera to world.
    world: Mat4,
    /// tan of the half angles.
    half_x: f32,
    half_y: f32,
    ortho: bool = false,
};

/// Fits an orthographic shadow box around the slice of the camera frustum between depths
/// `z_near` and `z_far`, for light direction `dir` (the way light travels), a shadow map of
/// `resolution` texels, and `caster_extension` metres of room behind the slice for casters that
/// are not in view.
pub fn fitCascade(cam: CameraFrustum, z_near: f32, z_far: f32, dir: Vec3, resolution: f32, caster_extension: f32) Cascade {
    var sum = Vec3{};
    var corners: [8]Vec3 = undefined;
    var k: usize = 0;
    for ([_]f32{ z_near, z_far }) |d| {
        for ([_]f32{ -1, 1 }) |sx| for ([_]f32{ -1, 1 }) |sy| {
            const local = if (cam.ortho) Vec3.v(sx * cam.half_x, sy * cam.half_y, -d) else Vec3.v(sx * cam.half_x * d, sy * cam.half_y * d, -d);
            corners[k] = cam.world.transformPoint(local);
            sum = sum.add(corners[k]);
            k += 1;
        };
    }
    const center = sum.scale(1.0 / 8.0);
    var radius: f32 = 0;
    for (corners) |p| radius = @max(radius, p.sub(center).length());
    // Round up so small changes of the field of view do not resize the box every frame.
    radius = @ceil(radius * 16) / 16;
    const texel = 2 * radius / resolution;

    const f = dir.normalized();
    const up_hint = if (@abs(f.y) > 0.99) Vec3.right else Vec3.up;
    const right = f.cross(up_hint).normalized();
    const up = right.cross(f);
    // Snap the centre to the texel grid in light space.
    var cx = center.dot(right);
    var cy = center.dot(up);
    const cz = center.dot(f);
    cx = @floor(cx / texel + 0.5) * texel;
    cy = @floor(cy / texel + 0.5) * texel;
    const back = radius + caster_extension;
    const eye = right.scale(cx).add(up.scale(cy)).add(f.scale(cz - back));
    const view: Mat4 = .{ .m = .{
        right.x,         up.x,         -f.x,         0,
        right.y,         up.y,         -f.y,         0,
        right.z,         up.z,         -f.z,         0,
        -right.dot(eye), -up.dot(eye), f.dot(eye),   1,
    } };
    const proj = Mat4.orthographic(-radius, radius, -radius, radius, 0, back + radius);
    return .{ .view_proj = proj.mul(view), .texel = texel, .radius = radius, .far_depth = z_far };
}

/// View-projection of a spot light's shadow map.
pub fn spotMatrix(pos: Vec3, dir: Vec3, outer_deg: f32, range: f32) Mat4 {
    const f = dir.normalized();
    const up_hint = if (@abs(f.y) > 0.99) Vec3.right else Vec3.up;
    const fov = std.math.degreesToRadians(@min(2 * outer_deg + 4, 170));
    const near = @max(0.05, range * 0.01);
    return Mat4.perspective(fov, 1, near, range).mul(Mat4.lookAt(pos, pos.add(f), up_hint));
}

/// Pixel rectangle of tile `i` of a 2 x 2 atlas of `size` x `size` texels: x, y, w, h.
pub fn atlasRect(i: u32, size: u32) [4]u32 {
    const half = size / 2;
    return .{ (i % 2) * half, (i / 2) * half, half, half };
}

const testing = std.testing;

test "shadow: splits are monotonic, start at near and end at far; lambda picks even or log" {
    var s: [max_cascades + 1]f32 = undefined;
    splits(0.1, 100, 4, 0, &s);
    try testing.expectEqual(@as(f32, 0.1), s[0]);
    try testing.expectEqual(@as(f32, 100), s[4]);
    try testing.expectApproxEqAbs(@as(f32, 25.075), s[1], 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 50.05), s[2], 1e-3);
    splits(0.1, 100, 4, 1, &s);
    try testing.expectApproxEqAbs(@as(f32, 0.1 * std.math.pow(f32, 1000, 0.25)), s[1], 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 0.1 * std.math.pow(f32, 1000, 0.5)), s[2], 1e-3);
    splits(0.1, 100, 4, 0.8, &s);
    for (0..4) |i| try testing.expect(s[i] < s[i + 1]);
    splits(1, 50, 1, 0.7, &s);
    try testing.expectEqual(@as(f32, 1), s[0]);
    try testing.expectEqual(@as(f32, 50), s[1]);
}

fn camAt(pos: Vec3, yaw: f32) CameraFrustum {
    const q = m3.Quat.axisAngle(Vec3.up, yaw);
    const ty = @tan(0.5);
    return .{ .world = Mat4.compose(pos, q, Vec3.one), .half_x = ty * 16.0 / 9.0, .half_y = ty };
}

fn texelPhase(c: Cascade, p: Vec3) [2]f32 {
    // Where p falls inside a shadow texel, 0..1 on both axes.
    const clip = c.view_proj.transform4(p);
    const res: f32 = 2048;
    const tx = (clip.x * 0.5 + 0.5) * res;
    const ty = (clip.y * 0.5 + 0.5) * res;
    return .{ tx - @floor(tx), ty - @floor(ty) };
}

test "shadow: cascade box size does not depend on where the camera looks, and texels stay put" {
    const dir = Vec3.v(0.3, -1, 0.2);
    const p = Vec3.v(3.7, 0.4, -11.2);
    const base = fitCascade(camAt(Vec3.v(0, 2, 0), 0), 0.1, 20, dir, 2048, 50);
    const turned = fitCascade(camAt(Vec3.v(0, 2, 0), 1.3), 0.1, 20, dir, 2048, 50);
    try testing.expectEqual(base.radius, turned.radius);
    const phase0 = texelPhase(base, p);
    var rng = std.Random.DefaultPrng.init(7);
    for (0..50) |_| {
        const r = rng.random();
        const pos = Vec3.v((r.float(f32) - 0.5) * 40, r.float(f32) * 5, (r.float(f32) - 0.5) * 40);
        const c = fitCascade(camAt(pos, (r.float(f32) - 0.5) * 6), 0.1, 20, dir, 2048, 50);
        try testing.expectEqual(base.radius, c.radius);
        const ph = texelPhase(c, p);
        // Same position inside the texel (phase wraps at 0/1).
        for (0..2) |i| {
            var d = @abs(ph[i] - phase0[i]);
            d = @min(d, 1 - d);
            try testing.expect(d < 0.02);
        }
    }
}

test "shadow: every point of the cascade's frustum slice lands inside its clip box" {
    const cam = camAt(Vec3.v(1, 3, 2), 0.4);
    const c = fitCascade(cam, 5, 25, Vec3.v(-0.5, -1, 0.3), 2048, 30);
    for ([_]f32{ 5, 25 }) |d| for ([_]f32{ -1, 1 }) |sx| for ([_]f32{ -1, 1 }) |sy| {
        const w = cam.world.transformPoint(Vec3.v(sx * cam.half_x * d, sy * cam.half_y * d, -d));
        const clip = c.view_proj.transform4(w);
        try testing.expect(@abs(clip.x) <= 1.0 + 1e-3 and @abs(clip.y) <= 1.0 + 1e-3);
        try testing.expect(clip.z >= 0 and clip.z <= 1);
    };
}

test "shadow: a spot matrix puts the cone axis at the centre of the map" {
    const pos = Vec3.v(2, 5, 1);
    const m = spotMatrix(pos, Vec3.v(0, -1, 0), 30, 12);
    const clip = m.transform4(Vec3.v(2, 1, 1));
    try testing.expectApproxEqAbs(@as(f32, 0), clip.x / clip.w, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0), clip.y / clip.w, 1e-4);
    const rect = atlasRect(3, 2048);
    try testing.expectEqual([4]u32{ 1024, 1024, 1024, 1024 }, rect);
}
