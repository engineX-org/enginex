//! Shadow map math: cascade splits and fitting for the sun, projection for spot lights.
//!
//! Cascades are cut from the camera's view range with the "practical split scheme" (a blend of
//! even and logarithmic splits by `lambda`). Each cascade is an orthographic box fitted around the
//! bounding sphere of its frustum slice, so its size does not change when the camera turns, and its
//! origin is snapped to whole shadow-map texels, so a point of the world moves over the same texel
//! grid whatever the camera does and edges do not shimmer.
//!
//! Cascades live in a 2 x 2 atlas (`atlasRect`), spot shadows in another one.
//!
//! A point light has six 90 degree faces, one tile each, in a `faces_per_light` x
//! `max_point_shadows` grid of one 2D depth target: column = face, row = the light's shadow slot.
//! The shader rebuilds each face's projection from the light's position and range, so the face
//! basis (`point_faces`), the near plane and the guard band here and in `pbr.glsl` must agree.
const lights = @import("lights.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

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

    /// The cascade that holds the sphere at `center`, light travelling along `dir`, with `caster_extension` metres of
    /// room behind it for casters outside it. The box snaps to whole texels, so it does not shimmer as the sphere moves.
    pub fn around(o: struct { center: Vec3, radius: f32, dir: Vec3, resolution: f32, caster_extension: f32, z_far: f32 = 0 }) Cascade {
        const center = o.center;
        const radius = @ceil(o.radius * 16) / 16;
        const texel = 2 * radius / o.resolution;

        const f = o.dir.normalized();
        const up_hint = if (@abs(f.y) > 0.99) Vec3.right else Vec3.up;
        const right = f.cross(up_hint).normalized();
        const up = right.cross(f);
        var cx = center.dot(right);
        var cy = center.dot(up);
        const cz = center.dot(f);
        cx = @floor(cx / texel + 0.5) * texel;
        cy = @floor(cy / texel + 0.5) * texel;
        const back = radius + o.caster_extension;
        const eye = right.scale(cx).add(up.scale(cy)).add(f.scale(cz - back));
        const view: Mat4 = .{ .m = .{
            right.x,         up.x,         -f.x,       0,
            right.y,         up.y,         -f.y,       0,
            right.z,         up.z,         -f.z,       0,
            -right.dot(eye), -up.dot(eye), f.dot(eye), 1,
        } };
        const proj = Mat4.orthographic(.{ .l = -radius, .r_ = radius, .b = -radius, .t = radius, .near = 0, .far = back + radius });
        return .{ .view_proj = proj.mul(view), .texel = texel, .radius = radius, .far_depth = o.z_far };
    }
};

/// Camera data the fitting needs.
pub const CameraFrustum = struct {
    /// Camera to world.
    world: Mat4,
    /// tan of the half angles.
    half_x: f32,
    half_y: f32,
    ortho: bool = false,

    /// Fits an orthographic shadow box around the slice of the camera frustum between depths
    /// `z_near` and `z_far`, for light direction `dir` (the way light travels), a shadow map of
    /// `resolution` texels, and `caster_extension` metres of room behind the slice for casters that
    /// are not in view.
    pub fn fitCascade(cam: CameraFrustum, o: struct { z_near: f32, z_far: f32, dir: Vec3, resolution: f32, caster_extension: f32 }) Cascade {
        var sum = Vec3{};
        var corners: [8]Vec3 = undefined;
        var k: usize = 0;
        for ([_]f32{ o.z_near, o.z_far }) |d| {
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
        return Cascade.around(.{ .center = center, .radius = radius, .dir = o.dir, .resolution = o.resolution, .caster_extension = o.caster_extension, .z_far = o.z_far });
    }
};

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
    const base = (camAt(Vec3.v(0, 2, 0), 0)).fitCascade(.{ .z_near = 0.1, .z_far = 20, .dir = dir, .resolution = 2048, .caster_extension = 50 });
    const turned = (camAt(Vec3.v(0, 2, 0), 1.3)).fitCascade(.{ .z_near = 0.1, .z_far = 20, .dir = dir, .resolution = 2048, .caster_extension = 50 });
    try testing.expectEqual(base.radius, turned.radius);
    const phase0 = texelPhase(base, p);
    var rng = std.Random.DefaultPrng.init(7);
    for (0..50) |_| {
        const r = rng.random();
        const pos = Vec3.v((r.float(f32) - 0.5) * 40, r.float(f32) * 5, (r.float(f32) - 0.5) * 40);
        const c = (camAt(pos, (r.float(f32) - 0.5) * 6)).fitCascade(.{ .z_near = 0.1, .z_far = 20, .dir = dir, .resolution = 2048, .caster_extension = 50 });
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
    const c = (cam).fitCascade(.{ .z_near = 5, .z_far = 25, .dir = Vec3.v(-0.5, -1, 0.3), .resolution = 2048, .caster_extension = 30 });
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

pub const faces_per_light = 6;
/// Texels around a face that the tile holds beyond the 90 degrees, so a filter at the edge stays
/// inside the tile.
pub const point_guard_texels = 2;

/// Direction and up vector of the six faces: +x, -x, +y, -y, +z, -z.
pub const point_faces = [faces_per_light]struct { fwd: Vec3, up: Vec3 }{
    .{ .fwd = Vec3.v(1, 0, 0), .up = Vec3.v(0, 1, 0) },
    .{ .fwd = Vec3.v(-1, 0, 0), .up = Vec3.v(0, 1, 0) },
    .{ .fwd = Vec3.v(0, 1, 0), .up = Vec3.v(0, 0, -1) },
    .{ .fwd = Vec3.v(0, -1, 0), .up = Vec3.v(0, 0, 1) },
    .{ .fwd = Vec3.v(0, 0, 1), .up = Vec3.v(0, 1, 0) },
    .{ .fwd = Vec3.v(0, 0, -1), .up = Vec3.v(0, 1, 0) },
};

/// The face a direction from the light falls on: the axis it is longest on, ties to x then y.
pub fn pointFace(d: Vec3) u32 {
    const ax = @abs(d.x);
    const ay = @abs(d.y);
    const az = @abs(d.z);
    if (ax >= ay and ax >= az) return if (d.x >= 0) 0 else 1;
    if (ay >= az) return if (d.y >= 0) 2 else 3;
    return if (d.z >= 0) 4 else 5;
}

/// Side of one tile of a point shadow target of `w` x `h` texels: 6 across, `max_point_shadows` down.
pub fn pointTile(w: u32, h: u32) u32 {
    return @min(w / faces_per_light, h / lights.max_point_shadows);
}

/// Pixel rectangle of face `face` of the light in `slot`: x, y, w, h.
pub fn pointRect(slot: u32, face: u32, tile: u32) [4]u32 {
    return .{ face * tile, slot * tile, tile, tile };
}

/// Tangent of the half angle a tile spans: 1 plus the guard band.
pub fn pointTanHalf(tile: u32) f32 {
    const t: f32 = @floatFromInt(tile);
    return 1.0 / (1.0 - 2.0 * point_guard_texels / t);
}

pub fn pointNear(range: f32) f32 {
    return @max(0.05, range * 0.01);
}

/// View-projection of one face of a point light's shadow map.
pub fn pointMatrix(pos: Vec3, face: u32, range: f32, tile: u32) Mat4 {
    const f = point_faces[face];
    const fov = 2.0 * std.math.atan(pointTanHalf(tile));
    return Mat4.perspective(fov, 1, pointNear(range), range).mul(Mat4.lookAt(pos, pos.add(f.fwd), f.up));
}

/// False when the face's pyramid (the light to the corners of the far plane) lies outside one
/// plane of `cam`, so no fragment of the view can fall on the face.
pub fn pointFaceInView(cam: m3.Frustum, pos: Vec3, face: u32, range: f32) bool {
    const f = point_faces[face];
    const right = f.fwd.cross(f.up).scale(range);
    const up = f.up.scale(range);
    const c = pos.add(f.fwd.scale(range));
    const pts = [5]Vec3{ pos, c.add(right).add(up), c.add(right).sub(up), c.sub(right).add(up), c.sub(right).sub(up) };
    for (cam.planes) |pln| {
        var inside = false;
        for (pts) |p| if (pln.distance(p) >= 0) {
            inside = true;
            break;
        };
        if (!inside) return false;
    }
    return true;
}

pub const PointCandidate = struct {
    /// Distance to the camera over the light's range: lower wins.
    score: f32,
    /// The light's entity, then its gather order, break ties.
    id: u32,
    order: u32,
    /// Where the caller keeps the light.
    light: u32,

    fn before(a: PointCandidate, b: PointCandidate) bool {
        if (a.score != b.score) return a.score < b.score;
        if (a.id != b.id) return a.id < b.id;
        return a.order < b.order;
    }
};

/// Keeps the `max_point_shadows` best candidates whatever the order they are offered in.
pub const PointPicker = struct {
    items: [lights.max_point_shadows]PointCandidate = undefined,
    n: usize = 0,

    pub fn offer(self: *PointPicker, c: PointCandidate) void {
        var i = self.n;
        if (i == self.items.len) {
            if (!c.before(self.items[i - 1])) return;
            i -= 1;
        } else self.n += 1;
        while (i > 0 and c.before(self.items[i - 1])) : (i -= 1) self.items[i] = self.items[i - 1];
        self.items[i] = c;
    }

    /// Best first: the index is the shadow slot.
    pub fn picked(self: *const PointPicker) []const PointCandidate {
        return self.items[0..self.n];
    }
};

test "shadow: every direction lands inside the clip box of the face it is assigned" {
    // A pure map from direction to face; the public interface reaches it only through pixels.
    var rng = std.Random.DefaultPrng.init(11);
    const r = rng.random();
    const tile = 512;
    const inner = 1.0 - 2.0 * point_guard_texels / @as(f32, tile);
    for (0..2000) |_| {
        const d = Vec3.v(r.float(f32) * 2 - 1, r.float(f32) * 2 - 1, r.float(f32) * 2 - 1);
        if (d.lengthSq() < 1e-3) continue;
        const pos = Vec3.v(r.float(f32) * 10 - 5, r.float(f32) * 10 - 5, r.float(f32) * 10 - 5);
        const face = pointFace(d);
        const vp = pointMatrix(pos, face, 20, tile);
        const clip = vp.transform4(pos.add(d.normalized().scale(10)));
        try testing.expect(clip.w > 0);
        try testing.expect(@abs(clip.x / clip.w) <= inner + 1e-4);
        try testing.expect(@abs(clip.y / clip.w) <= inner + 1e-4);
        try testing.expect(clip.z / clip.w >= 0 and clip.z / clip.w <= 1);
    }
    try testing.expectEqual(@as(u32, 1), pointFace(Vec3.v(-1, 0.5, 0.5)));
    try testing.expectEqual(@as(u32, 3), pointFace(Vec3.v(0.2, -1, 0.9)));
    try testing.expectEqual(@as(u32, 4), pointFace(Vec3.v(0, 0, 1)));
}

test "shadow: point faces are tiles of the atlas and a face skips views it cannot reach" {
    try testing.expectEqual(@as(u32, 512), pointTile(3072, 2048));
    try testing.expectEqual(@as(u32, 256), pointTile(3072, 1024));
    try testing.expectEqual([4]u32{ 1536, 1024, 512, 512 }, pointRect(2, 3, 512));
    // A camera at the origin looking down -z, a light behind it: only its -z face reaches the view.
    const cam = m3.Frustum.fromViewProj(Mat4.perspective(1.0, 1.5, 0.1, 30).mul(Mat4.lookAt(Vec3.v(0, 0, 0), Vec3.v(0, 0, -1), Vec3.up)));
    const light = Vec3.v(0, 0, 10);
    try testing.expect(pointFaceInView(cam, light, 5, 15));
    try testing.expect(!pointFaceInView(cam, light, 4, 15));
    try testing.expect(!pointFaceInView(cam, light, 0, 15));
}

test "shadow: the point picker keeps the best in a fixed order whatever the offer order" {
    var cands: [7]PointCandidate = undefined;
    for (&cands, 0..) |*c, i| c.* = .{ .score = @floatFromInt(@as(u32, @intCast(i % 4))), .id = @intCast(100 - i), .order = @intCast(i), .light = @intCast(i) };
    var a = PointPicker{};
    for (cands) |c| a.offer(c);
    try testing.expectEqual(@as(usize, lights.max_point_shadows), a.picked().len);
    var rng = std.Random.DefaultPrng.init(3);
    for (0..20) |_| {
        var mix = cands;
        rng.random().shuffle(PointCandidate, &mix);
        var b = PointPicker{};
        for (mix) |c| b.offer(c);
        for (a.picked(), b.picked()) |x, y| try testing.expectEqual(x.light, y.light);
    }
    // Lights 0 and 4 score 0: the lower entity id (the higher index here) goes first.
    try testing.expectEqual(@as(u32, 4), a.picked()[0].light);
    try testing.expectEqual(@as(u32, 0), a.picked()[1].light);
}
