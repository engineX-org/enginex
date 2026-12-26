//! 3D math for the renderer, the transform hierarchy and the camera rigs: `Vec3`, `Quat`, `Mat4`,
//! planes, boxes and the view frustum. Right-handed, y up, -z forward, like glTF. Matrices are
//! column-major (`m[col * 4 + row]`), so they upload to a GLSL `mat4` as they are. Projections map
//! depth to 0..1 (Metal and D3D11 clip space); the shader compiler remaps it for OpenGL.
const dmath = @import("det.zig");
const std = @import("std");

pub const Vec3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub const zero: Vec3 = .{};
    pub const one: Vec3 = .{ .x = 1, .y = 1, .z = 1 };
    pub const up: Vec3 = .{ .y = 1 };
    pub const forward: Vec3 = .{ .z = -1 };
    pub const right: Vec3 = .{ .x = 1 };

    pub inline fn v(x: f32, y: f32, z: f32) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }
    pub inline fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }
    pub inline fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }
    pub inline fn scale(a: Vec3, k: f32) Vec3 {
        return .{ .x = a.x * k, .y = a.y * k, .z = a.z * k };
    }
    pub inline fn mul(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x * b.x, .y = a.y * b.y, .z = a.z * b.z };
    }
    pub inline fn neg(a: Vec3) Vec3 {
        return .{ .x = -a.x, .y = -a.y, .z = -a.z };
    }
    pub inline fn dot(a: Vec3, b: Vec3) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }
    pub inline fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.y * b.z - a.z * b.y, .y = a.z * b.x - a.x * b.z, .z = a.x * b.y - a.y * b.x };
    }
    pub inline fn lengthSq(a: Vec3) f32 {
        return a.dot(a);
    }
    pub inline fn length(a: Vec3) f32 {
        return @sqrt(a.dot(a));
    }
    pub fn normalized(a: Vec3) Vec3 {
        const l = a.length();
        return if (l > 1e-20) a.scale(1.0 / l) else .{};
    }
    pub fn lerp(a: Vec3, b: Vec3, t: f32) Vec3 {
        return a.add(b.sub(a).scale(t));
    }
    pub fn min(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = @min(a.x, b.x), .y = @min(a.y, b.y), .z = @min(a.z, b.z) };
    }
    pub fn max(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y), .z = @max(a.z, b.z) };
    }
    pub fn eql(a: Vec3, b: Vec3) bool {
        return a.x == b.x and a.y == b.y and a.z == b.z;
    }
    pub fn approx(a: Vec3, b: Vec3, eps: f32) bool {
        return @abs(a.x - b.x) <= eps and @abs(a.y - b.y) <= eps and @abs(a.z - b.z) <= eps;
    }
};

pub inline fn v3(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

pub const Vec4 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 0,

    pub inline fn xyz(a: Vec4) Vec3 {
        return .{ .x = a.x, .y = a.y, .z = a.z };
    }
};

/// A rotation. Unit length is the caller's duty; `normalized` repairs drift.
pub const Quat = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 1,

    pub const identity: Quat = .{};

    pub fn axisAngle(axis: Vec3, angle: f32) Quat {
        const a = axis.normalized();
        const s = dmath.sin(angle * 0.5);
        return .{ .x = a.x * s, .y = a.y * s, .z = a.z * s, .w = dmath.cos(angle * 0.5) };
    }

    /// Yaw about +y, pitch about +x, roll about +z, applied in the order roll, pitch, yaw (a camera's).
    pub fn fromEuler(pitch: f32, yaw: f32, roll: f32) Quat {
        const qy = axisAngle(Vec3.up, yaw);
        const qx = axisAngle(Vec3.right, pitch);
        const qz = axisAngle(.{ .z = 1 }, roll);
        return qy.mul(qx).mul(qz);
    }

    /// Hamilton product: `a.mul(b)` rotates by `b` first, then by `a`.
    pub fn mul(a: Quat, b: Quat) Quat {
        return .{
            .w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
            .x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            .y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            .z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        };
    }

    pub fn conjugate(a: Quat) Quat {
        return .{ .x = -a.x, .y = -a.y, .z = -a.z, .w = a.w };
    }

    pub fn dot(a: Quat, b: Quat) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    }

    pub fn normalized(a: Quat) Quat {
        const l = @sqrt(a.dot(a));
        if (l < 1e-20) return identity;
        const k = 1.0 / l;
        return .{ .x = a.x * k, .y = a.y * k, .z = a.z * k, .w = a.w * k };
    }

    pub fn rotate(q: Quat, p: Vec3) Vec3 {
        // p + 2w (u x p) + 2 u x (u x p)
        const u = Vec3{ .x = q.x, .y = q.y, .z = q.z };
        const t = u.cross(p).scale(2);
        return p.add(t.scale(q.w)).add(u.cross(t));
    }

    /// Shortest-arc spherical interpolation (normalised lerp for nearly equal rotations).
    pub fn slerp(a: Quat, b0: Quat, t: f32) Quat {
        var b = b0;
        var d = a.dot(b);
        if (d < 0) {
            b = .{ .x = -b.x, .y = -b.y, .z = -b.z, .w = -b.w };
            d = -d;
        }
        if (d > 0.9995) {
            return (Quat{
                .x = a.x + (b.x - a.x) * t,
                .y = a.y + (b.y - a.y) * t,
                .z = a.z + (b.z - a.z) * t,
                .w = a.w + (b.w - a.w) * t,
            }).normalized();
        }
        const th = dmath.acos(@min(d, 1.0));
        const s = dmath.sin(th);
        const wa = dmath.sin((1 - t) * th) / s;
        const wb = dmath.sin(t * th) / s;
        return .{ .x = a.x * wa + b.x * wb, .y = a.y * wa + b.y * wb, .z = a.z * wa + b.z * wb, .w = a.w * wa + b.w * wb };
    }

    /// The rotation that looks along `dir` (-z) with `up` as the up hint.
    pub fn lookRotation(dir: Vec3, up_hint: Vec3) Quat {
        const f = dir.normalized();
        if (f.lengthSq() < 0.5) return identity;
        var r = f.cross(up_hint).normalized();
        if (r.lengthSq() < 0.5) r = f.cross(Vec3.right).normalized();
        const u = r.cross(f);
        // Columns: right, up, -forward.
        return fromBasis(r, u, f.neg());
    }

    pub fn fromBasis(x: Vec3, y: Vec3, z: Vec3) Quat {
        const m00 = x.x;
        const m11 = y.y;
        const m22 = z.z;
        const tr = m00 + m11 + m22;
        var q: Quat = undefined;
        if (tr > 0) {
            const s = @sqrt(tr + 1.0) * 2;
            q = .{ .w = 0.25 * s, .x = (y.z - z.y) / s, .y = (z.x - x.z) / s, .z = (x.y - y.x) / s };
        } else if (m00 > m11 and m00 > m22) {
            const s = @sqrt(1.0 + m00 - m11 - m22) * 2;
            q = .{ .w = (y.z - z.y) / s, .x = 0.25 * s, .y = (y.x + x.y) / s, .z = (z.x + x.z) / s };
        } else if (m11 > m22) {
            const s = @sqrt(1.0 + m11 - m00 - m22) * 2;
            q = .{ .w = (z.x - x.z) / s, .x = (y.x + x.y) / s, .y = 0.25 * s, .z = (z.y + y.z) / s };
        } else {
            const s = @sqrt(1.0 + m22 - m00 - m11) * 2;
            q = .{ .w = (x.y - y.x) / s, .x = (z.x + x.z) / s, .y = (z.y + y.z) / s, .z = 0.25 * s };
        }
        return q.normalized();
    }

    pub fn approx(a: Quat, b: Quat, eps: f32) bool {
        // q and -q are the same rotation.
        const s: f32 = if (a.dot(b) < 0) -1 else 1;
        return @abs(a.x - s * b.x) <= eps and @abs(a.y - s * b.y) <= eps and @abs(a.z - s * b.z) <= eps and @abs(a.w - s * b.w) <= eps;
    }

    /// Pitch (x), yaw (y) and roll (z) of `fromEuler`, each in radians. Looking straight up or down
    /// (pitch within a hair of 90 degrees) yaw is 0 and roll holds the whole turn.
    pub fn toEuler(q: Quat) Vec3 {
        const f = q.rotate(Vec3.forward);
        const yaw = if (@abs(f.x) + @abs(f.z) < 1e-5) 0 else dmath.atan2(-f.x, -f.z);
        const pitch = dmath.atan2(f.y, @sqrt(f.x * f.x + f.z * f.z));
        const r = q.rotate(Vec3.right);
        const flat_right = Vec3.v(dmath.cos(yaw), 0, -dmath.sin(yaw));
        const up_ref = flat_right.cross(f);
        const roll = dmath.atan2(r.dot(up_ref), r.dot(flat_right));
        return .{ .x = pitch, .y = yaw, .z = roll };
    }
};

pub const Mat4 = extern struct {
    m: [16]f32 = identity.m,

    pub const identity: Mat4 = .{ .m = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } };

    pub inline fn at(a: *const Mat4, row: usize, col: usize) f32 {
        return a.m[col * 4 + row];
    }

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        var r: Mat4 = undefined;
        inline for (0..4) |c| {
            inline for (0..4) |rw| {
                r.m[c * 4 + rw] = a.m[0 * 4 + rw] * b.m[c * 4 + 0] + a.m[1 * 4 + rw] * b.m[c * 4 + 1] + a.m[2 * 4 + rw] * b.m[c * 4 + 2] + a.m[3 * 4 + rw] * b.m[c * 4 + 3];
            }
        }
        return r;
    }

    pub fn translation(p: Vec3) Mat4 {
        var r = identity;
        r.m[12] = p.x;
        r.m[13] = p.y;
        r.m[14] = p.z;
        return r;
    }

    pub fn scaling(s: Vec3) Mat4 {
        var r = identity;
        r.m[0] = s.x;
        r.m[5] = s.y;
        r.m[10] = s.z;
        return r;
    }

    pub fn fromQuat(q: Quat) Mat4 {
        const xx = q.x * q.x;
        const yy = q.y * q.y;
        const zz = q.z * q.z;
        const xy = q.x * q.y;
        const xz = q.x * q.z;
        const yz = q.y * q.z;
        const wx = q.w * q.x;
        const wy = q.w * q.y;
        const wz = q.w * q.z;
        return .{ .m = .{
            1 - 2 * (yy + zz), 2 * (xy + wz),     2 * (xz - wy),     0,
            2 * (xy - wz),     1 - 2 * (xx + zz), 2 * (yz + wx),     0,
            2 * (xz + wy),     2 * (yz - wx),     1 - 2 * (xx + yy), 0,
            0,                 0,                 0,                 1,
        } };
    }

    /// translate * rotate * scale.
    pub fn compose(p: Vec3, q: Quat, s: Vec3) Mat4 {
        var r = fromQuat(q);
        r.m[0] *= s.x;
        r.m[1] *= s.x;
        r.m[2] *= s.x;
        r.m[4] *= s.y;
        r.m[5] *= s.y;
        r.m[6] *= s.y;
        r.m[8] *= s.z;
        r.m[9] *= s.z;
        r.m[10] *= s.z;
        r.m[12] = p.x;
        r.m[13] = p.y;
        r.m[14] = p.z;
        return r;
    }

    pub fn transformPoint(a: Mat4, p: Vec3) Vec3 {
        return .{
            .x = a.m[0] * p.x + a.m[4] * p.y + a.m[8] * p.z + a.m[12],
            .y = a.m[1] * p.x + a.m[5] * p.y + a.m[9] * p.z + a.m[13],
            .z = a.m[2] * p.x + a.m[6] * p.y + a.m[10] * p.z + a.m[14],
        };
    }

    pub fn transformDir(a: Mat4, p: Vec3) Vec3 {
        return .{
            .x = a.m[0] * p.x + a.m[4] * p.y + a.m[8] * p.z,
            .y = a.m[1] * p.x + a.m[5] * p.y + a.m[9] * p.z,
            .z = a.m[2] * p.x + a.m[6] * p.y + a.m[10] * p.z,
        };
    }

    /// Full 4x4 transform with the perspective divide; `w` is returned in `.w`.
    pub fn transform4(a: Mat4, p: Vec3) Vec4 {
        return .{
            .x = a.m[0] * p.x + a.m[4] * p.y + a.m[8] * p.z + a.m[12],
            .y = a.m[1] * p.x + a.m[5] * p.y + a.m[9] * p.z + a.m[13],
            .z = a.m[2] * p.x + a.m[6] * p.y + a.m[10] * p.z + a.m[14],
            .w = a.m[3] * p.x + a.m[7] * p.y + a.m[11] * p.z + a.m[15],
        };
    }

    pub fn position(a: Mat4) Vec3 {
        return .{ .x = a.m[12], .y = a.m[13], .z = a.m[14] };
    }

    pub fn axis(a: Mat4, i: usize) Vec3 {
        return .{ .x = a.m[i * 4], .y = a.m[i * 4 + 1], .z = a.m[i * 4 + 2] };
    }

    pub fn transposed(a: Mat4) Mat4 {
        var r: Mat4 = undefined;
        inline for (0..4) |c| inline for (0..4) |rw| {
            r.m[c * 4 + rw] = a.m[rw * 4 + c];
        };
        return r;
    }

    /// Inverse of a rotation + translation + (non-zero) scale matrix, which is all a transform is.
    pub fn inverseAffine(a: Mat4) Mat4 {
        const c0 = a.axis(0);
        const c1 = a.axis(1);
        const c2 = a.axis(2);
        const s0 = c0.lengthSq();
        const s1 = c1.lengthSq();
        const s2 = c2.lengthSq();
        const q0 = if (s0 > 1e-30) c0.scale(1.0 / s0) else Vec3{};
        const q1 = if (s1 > 1e-30) c1.scale(1.0 / s1) else Vec3{};
        const q2 = if (s2 > 1e-30) c2.scale(1.0 / s2) else Vec3{};
        const t = a.position();
        var r = identity;
        r.m[0] = q0.x;
        r.m[4] = q0.y;
        r.m[8] = q0.z;
        r.m[1] = q1.x;
        r.m[5] = q1.y;
        r.m[9] = q1.z;
        r.m[2] = q2.x;
        r.m[6] = q2.y;
        r.m[10] = q2.z;
        r.m[12] = -(q0.x * t.x + q0.y * t.y + q0.z * t.z);
        r.m[13] = -(q1.x * t.x + q1.y * t.y + q1.z * t.z);
        r.m[14] = -(q2.x * t.x + q2.y * t.y + q2.z * t.z);
        return r;
    }

    /// General inverse (cofactor expansion). Returns identity for a singular matrix.
    pub fn inverse(a: Mat4) Mat4 {
        const m = a.m;
        var inv: [16]f32 = undefined;
        inv[0] = m[5] * m[10] * m[15] - m[5] * m[11] * m[14] - m[9] * m[6] * m[15] + m[9] * m[7] * m[14] + m[13] * m[6] * m[11] - m[13] * m[7] * m[10];
        inv[4] = -m[4] * m[10] * m[15] + m[4] * m[11] * m[14] + m[8] * m[6] * m[15] - m[8] * m[7] * m[14] - m[12] * m[6] * m[11] + m[12] * m[7] * m[10];
        inv[8] = m[4] * m[9] * m[15] - m[4] * m[11] * m[13] - m[8] * m[5] * m[15] + m[8] * m[7] * m[13] + m[12] * m[5] * m[11] - m[12] * m[7] * m[9];
        inv[12] = -m[4] * m[9] * m[14] + m[4] * m[10] * m[13] + m[8] * m[5] * m[14] - m[8] * m[6] * m[13] - m[12] * m[5] * m[10] + m[12] * m[6] * m[9];
        inv[1] = -m[1] * m[10] * m[15] + m[1] * m[11] * m[14] + m[9] * m[2] * m[15] - m[9] * m[3] * m[14] - m[13] * m[2] * m[11] + m[13] * m[3] * m[10];
        inv[5] = m[0] * m[10] * m[15] - m[0] * m[11] * m[14] - m[8] * m[2] * m[15] + m[8] * m[3] * m[14] + m[12] * m[2] * m[11] - m[12] * m[3] * m[10];
        inv[9] = -m[0] * m[9] * m[15] + m[0] * m[11] * m[13] + m[8] * m[1] * m[15] - m[8] * m[3] * m[13] - m[12] * m[1] * m[11] + m[12] * m[3] * m[9];
        inv[13] = m[0] * m[9] * m[14] - m[0] * m[10] * m[13] - m[8] * m[1] * m[14] + m[8] * m[2] * m[13] + m[12] * m[1] * m[10] - m[12] * m[2] * m[9];
        inv[2] = m[1] * m[6] * m[15] - m[1] * m[7] * m[14] - m[5] * m[2] * m[15] + m[5] * m[3] * m[14] + m[13] * m[2] * m[7] - m[13] * m[3] * m[6];
        inv[6] = -m[0] * m[6] * m[15] + m[0] * m[7] * m[14] + m[4] * m[2] * m[15] - m[4] * m[3] * m[14] - m[12] * m[2] * m[7] + m[12] * m[3] * m[6];
        inv[10] = m[0] * m[5] * m[15] - m[0] * m[7] * m[13] - m[4] * m[1] * m[15] + m[4] * m[3] * m[13] + m[12] * m[1] * m[7] - m[12] * m[3] * m[5];
        inv[14] = -m[0] * m[5] * m[14] + m[0] * m[6] * m[13] + m[4] * m[1] * m[14] - m[4] * m[2] * m[13] - m[12] * m[1] * m[6] + m[12] * m[2] * m[5];
        inv[3] = -m[1] * m[6] * m[11] + m[1] * m[7] * m[10] + m[5] * m[2] * m[11] - m[5] * m[3] * m[10] - m[9] * m[2] * m[7] + m[9] * m[3] * m[6];
        inv[7] = m[0] * m[6] * m[11] - m[0] * m[7] * m[10] - m[4] * m[2] * m[11] + m[4] * m[3] * m[10] + m[8] * m[2] * m[7] - m[8] * m[3] * m[6];
        inv[11] = -m[0] * m[5] * m[11] + m[0] * m[7] * m[9] + m[4] * m[1] * m[11] - m[4] * m[3] * m[9] - m[8] * m[1] * m[7] + m[8] * m[3] * m[5];
        inv[15] = m[0] * m[5] * m[10] - m[0] * m[6] * m[9] - m[4] * m[1] * m[10] + m[4] * m[2] * m[9] + m[8] * m[1] * m[6] - m[8] * m[2] * m[5];
        const det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
        if (@abs(det) < 1e-30) return identity;
        const k = 1.0 / det;
        for (&inv) |*x| x.* *= k;
        return .{ .m = inv };
    }

    pub fn lookAt(eye: Vec3, target: Vec3, up_hint: Vec3) Mat4 {
        const f = target.sub(eye).normalized();
        var s = f.cross(up_hint).normalized();
        if (s.lengthSq() < 0.5) s = f.cross(Vec3.right).normalized();
        const u = s.cross(f);
        return .{ .m = .{
            s.x,         u.x,         -f.x,       0,
            s.y,         u.y,         -f.y,       0,
            s.z,         u.z,         -f.z,       0,
            -s.dot(eye), -u.dot(eye), f.dot(eye), 1,
        } };
    }

    /// Right-handed perspective, depth 0 (near) to 1 (far), `fov_y` in radians.
    pub fn perspective(fov_y: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y * 0.5);
        var r: Mat4 = .{ .m = @splat(0) };
        r.m[0] = f / aspect;
        r.m[5] = f;
        r.m[10] = far / (near - far);
        r.m[11] = -1;
        r.m[14] = near * far / (near - far);
        return r;
    }

    /// Right-handed orthographic box, depth 0 (near) to 1 (far).
    pub fn orthographic(o: struct { l: f32, r_: f32, b: f32, t: f32, near: f32, far: f32 }) Mat4 {
        var r = identity;
        r.m[0] = 2.0 / (o.r_ - o.l);
        r.m[5] = 2.0 / (o.t - o.b);
        r.m[10] = 1.0 / (o.near - o.far);
        r.m[12] = -(o.r_ + o.l) / (o.r_ - o.l);
        r.m[13] = -(o.t + o.b) / (o.t - o.b);
        r.m[14] = o.near / (o.near - o.far);
        return r;
    }

    pub fn approx(a: Mat4, b: Mat4, eps: f32) bool {
        for (a.m, b.m) |x, y| if (@abs(x - y) > eps) return false;
        return true;
    }

    /// The upper 3x4 as three rows of four floats, for per-instance data and bone palettes.
    pub fn rows3x4(a: Mat4) [12]f32 {
        return .{
            a.m[0], a.m[4], a.m[8],  a.m[12],
            a.m[1], a.m[5], a.m[9],  a.m[13],
            a.m[2], a.m[6], a.m[10], a.m[14],
        };
    }
};

pub const Plane = extern struct {
    n: Vec3 = .{},
    d: f32 = 0,

    pub fn distance(p: Plane, x: Vec3) f32 {
        return p.n.dot(x) + p.d;
    }

    pub fn normalized(p: Plane) Plane {
        const l = p.n.length();
        if (l < 1e-20) return p;
        return .{ .n = p.n.scale(1.0 / l), .d = p.d / l };
    }
};

pub const Aabb = extern struct {
    min: Vec3 = .{ .x = std.math.inf(f32), .y = std.math.inf(f32), .z = std.math.inf(f32) },
    max: Vec3 = .{ .x = -std.math.inf(f32), .y = -std.math.inf(f32), .z = -std.math.inf(f32) },

    pub fn grow(a: *Aabb, p: Vec3) void {
        a.min = a.min.min(p);
        a.max = a.max.max(p);
    }
    pub fn center(a: Aabb) Vec3 {
        return a.min.add(a.max).scale(0.5);
    }
    pub fn extents(a: Aabb) Vec3 {
        return a.max.sub(a.min).scale(0.5);
    }
    pub fn isEmpty(a: Aabb) bool {
        return a.min.x > a.max.x;
    }
    /// The box that contains this box after `xf`.
    pub fn transformed(a: Aabb, xf: Mat4) Aabb {
        const c = xf.transformPoint(a.center());
        const e = a.extents();
        const ex = @abs(xf.m[0]) * e.x + @abs(xf.m[4]) * e.y + @abs(xf.m[8]) * e.z;
        const ey = @abs(xf.m[1]) * e.x + @abs(xf.m[5]) * e.y + @abs(xf.m[9]) * e.z;
        const ez = @abs(xf.m[2]) * e.x + @abs(xf.m[6]) * e.y + @abs(xf.m[10]) * e.z;
        return .{ .min = .{ .x = c.x - ex, .y = c.y - ey, .z = c.z - ez }, .max = .{ .x = c.x + ex, .y = c.y + ey, .z = c.z + ez } };
    }
};

/// Six planes with normals pointing inside.
pub const Frustum = struct {
    planes: [6]Plane,

    /// From a view-projection matrix of depth range 0..1.
    pub fn fromViewProj(vp: Mat4) Frustum {
        const r0 = [4]f32{ vp.m[0], vp.m[4], vp.m[8], vp.m[12] };
        const r1 = [4]f32{ vp.m[1], vp.m[5], vp.m[9], vp.m[13] };
        const r2 = [4]f32{ vp.m[2], vp.m[6], vp.m[10], vp.m[14] };
        const r3 = [4]f32{ vp.m[3], vp.m[7], vp.m[11], vp.m[15] };
        var f: Frustum = undefined;
        const mk = struct {
            fn p(a: [4]f32, b: [4]f32, sign: f32) Plane {
                return (Plane{ .n = .{ .x = a[0] + sign * b[0], .y = a[1] + sign * b[1], .z = a[2] + sign * b[2] }, .d = a[3] + sign * b[3] }).normalized();
            }
        };
        f.planes[0] = mk.p(r3, r0, 1); // left
        f.planes[1] = mk.p(r3, r0, -1); // right
        f.planes[2] = mk.p(r3, r1, 1); // bottom
        f.planes[3] = mk.p(r3, r1, -1); // top
        f.planes[4] = (Plane{ .n = .{ .x = r2[0], .y = r2[1], .z = r2[2] }, .d = r2[3] }).normalized(); // near (depth >= 0)
        f.planes[5] = mk.p(r3, r2, -1); // far
        return f;
    }

    /// False when the box is entirely outside one plane.
    pub fn intersectsAabb(f: Frustum, b: Aabb) bool {
        const c = b.center();
        const e = b.extents();
        for (f.planes) |p| {
            const r = e.x * @abs(p.n.x) + e.y * @abs(p.n.y) + e.z * @abs(p.n.z);
            if (p.distance(c) + r < 0) return false;
        }
        return true;
    }

    pub fn intersectsSphere(f: Frustum, c: Vec3, radius: f32) bool {
        for (f.planes) |p| if (p.distance(c) < -radius) return false;
        return true;
    }
};

const testing = std.testing;

test "math3d: quaternion rotates like its matrix and slerp hits the ends" {
    const q = Quat.axisAngle(v3(0, 1, 0), std.math.pi / 2.0);
    const p = q.rotate(v3(1, 0, 0));
    try testing.expect(p.approx(v3(0, 0, -1), 1e-5));
    const mp = Mat4.fromQuat(q).transformDir(v3(1, 0, 0));
    try testing.expect(mp.approx(p, 1e-5));
    const s0 = Quat.slerp(Quat.identity, q, 0);
    const s1 = Quat.slerp(Quat.identity, q, 1);
    try testing.expect(s0.approx(Quat.identity, 1e-5));
    try testing.expect(s1.approx(q, 1e-5));
    const half = Quat.slerp(Quat.identity, q, 0.5).rotate(v3(1, 0, 0));
    try testing.expect(half.approx(Quat.axisAngle(v3(0, 1, 0), std.math.pi / 4.0).rotate(v3(1, 0, 0)), 1e-5));
}

test "math3d: matrix inverse, affine inverse and compose agree" {
    const m = Mat4.compose(v3(1, 2, 3), Quat.axisAngle(v3(1, 1, 0), 0.7), v3(2, 2, 2));
    try testing.expect(m.mul(m.inverse()).approx(Mat4.identity, 1e-4));
    try testing.expect(m.inverseAffine().approx(m.inverse(), 1e-4));
    const pr = Mat4.perspective(1.0, 1.5, 0.1, 100);
    try testing.expect(pr.mul(pr.inverse()).approx(Mat4.identity, 1e-4));
}

test "math3d: frustum culls a box behind the camera" {
    const view = Mat4.lookAt(v3(0, 0, 5), v3(0, 0, 0), Vec3.up);
    const vp = Mat4.perspective(1.0, 1.0, 0.1, 50).mul(view);
    const f = Frustum.fromViewProj(vp);
    try testing.expect(f.intersectsAabb(.{ .min = v3(-1, -1, -1), .max = v3(1, 1, 1) }));
    try testing.expect(!f.intersectsAabb(.{ .min = v3(-1, -1, 9), .max = v3(1, 1, 11) }));
    try testing.expect(!f.intersectsAabb(.{ .min = v3(100, -1, -1), .max = v3(102, 1, 1) }));
    try testing.expect(f.intersectsSphere(v3(0, 0, 0), 0.5));
}

test "math3d: euler round trip and look rotation" {
    const q = Quat.fromEuler(0.3, -0.8, 0.0);
    const e = q.toEuler();
    try testing.expectApproxEqAbs(@as(f32, 0.3), e.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -0.8), e.y, 1e-4);
    const l = Quat.lookRotation(v3(1, 0, 0), Vec3.up);
    try testing.expect(l.rotate(Vec3.forward).approx(v3(1, 0, 0), 1e-5));
}

test "math3d: looking straight up or down reads as yaw 0 with the roll carrying the turn" {
    const half_pi: f32 = std.math.pi / 2.0;
    for ([_]f32{ half_pi, -half_pi }) |pitch| {
        const q = Quat.fromEuler(pitch, 0.7, 0.2);
        const e = q.toEuler();
        try testing.expectEqual(@as(f32, 0), e.y);
        try testing.expectApproxEqAbs(pitch, e.x, 1e-4);
        try testing.expect(Quat.fromEuler(e.x, e.y, e.z).approx(q, 1e-4) or Quat.fromEuler(e.x, e.y, e.z).approx(.{ .x = -q.x, .y = -q.y, .z = -q.z, .w = -q.w }, 1e-4));
    }
}
