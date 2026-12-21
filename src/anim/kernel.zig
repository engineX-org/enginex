//! The arithmetic of the skeletal sampler, written once for a whole group of four joints
//! (`T = Vec4`) and for a single joint of a group (`T = f32`). Both give the same bits: every
//! operation is an IEEE add, subtract, multiply, divide or square root in a fixed order, the
//! trigonometry is `enginex.math.det`, and nothing is fused or reassociated.
//!
//! `exact = false` selects a faster variant (fused multiply-add and a tree-ordered dot product).
//! The engine uses `exact = true` everywhere.
const std = @import("std");
const det = @import("../det.zig");

pub const lanes = 4;
pub const Vec4 = @Vector(lanes, f32);
pub const Mask4 = @Vector(lanes, bool);

/// The local transforms of four joints, one component per vector.
pub const Group = struct {
    r: [4]Vec4,
    t: [3]Vec4,
    s: [3]Vec4,

    pub const identity: Group = .{
        .r = .{ @splat(0), @splat(0), @splat(0), @splat(1) },
        .t = .{ @splat(0), @splat(0), @splat(0) },
        .s = .{ @splat(1), @splat(1), @splat(1) },
    };

    pub const floats = 40;

    /// The 40 floats of the group, rotation x y z w, translation, scale, four lanes each.
    pub fn toFloats(g: *const Group) [floats]f32 {
        var out: [floats]f32 = undefined;
        inline for (0..4) |k| out[k * 4 ..][0..4].* = g.r[k];
        inline for (0..3) |k| out[16 + k * 4 ..][0..4].* = g.t[k];
        inline for (0..3) |k| out[28 + k * 4 ..][0..4].* = g.s[k];
        return out;
    }

    pub fn fromFloats(f: *const [floats]f32) Group {
        var g: Group = undefined;
        inline for (0..4) |k| g.r[k] = f[k * 4 ..][0..4].*;
        inline for (0..3) |k| g.t[k] = f[16 + k * 4 ..][0..4].*;
        inline for (0..3) |k| g.s[k] = f[28 + k * 4 ..][0..4].*;
        return g;
    }
};

pub inline fn laneGet(v: Vec4, l: usize) f32 {
    const a: [lanes]f32 = v;
    return a[l];
}

pub inline fn laneSet(v: *Vec4, l: usize, x: f32) void {
    var a: [lanes]f32 = v.*;
    a[l] = x;
    v.* = a;
}

/// Rotation pairs whose dot product is at or below this take the spherical path; above it the
/// normalised lerp is within 1e-6 radians of it.
pub const slerp_dot: f32 = 0.9995;

pub const Mode = enum(u8) { linear, cubic };

/// How one group of a baked clip is interpolated. `live` is 1 for a lane that interpolates and 0 for a
/// lane that holds its first key (a step channel or a constant), for rotation, translation, scale.
pub const GroupMeta = struct {
    pose_group: u16,
    mode: [3]Mode,
    live: [3]Vec4,
};

pub fn slerpLane(a: [4]f32, b: [4]f32, u: f32) [4]f32 {
    @setFloatMode(.strict);
    var bb = b;
    var d = ((a[0] * bb[0] + a[1] * bb[1]) + a[2] * bb[2]) + a[3] * bb[3];
    if (d < 0) {
        for (&bb) |*x| x.* = -x.*;
        d = -d;
    }
    if (d > slerp_dot) {
        var q: [4]f32 = undefined;
        for (0..4) |k| {
            const m = (bb[k] - a[k]) * u;
            q[k] = m + a[k];
        }
        const l2 = ((q[0] * q[0] + q[1] * q[1]) + q[2] * q[2]) + q[3] * q[3];
        const inv = 1.0 / @sqrt(l2);
        return .{ q[0] * inv, q[1] * inv, q[2] * inv, q[3] * inv };
    }
    const th = det.acos(@min(d, 1.0));
    const sn = det.sin(th);
    const wa = det.sin((1 - u) * th) / sn;
    const wb = det.sin(u * th) / sn;
    var q: [4]f32 = undefined;
    for (0..4) |k| q[k] = a[k] * wa + bb[k] * wb;
    return q;
}

pub fn Kern(comptime T: type, comptime exact: bool) type {
    const is_vec = T != f32;
    return struct {
        pub inline fn at(v: Vec4, lane: usize) T {
            return if (is_vec) v else laneGet(v, lane);
        }
        pub inline fn put(p: *Vec4, lane: usize, v: T) void {
            if (is_vec) p.* = v else laneSet(p, lane, v);
        }
        pub inline fn splat(x: f32) T {
            return if (is_vec) @splat(x) else x;
        }
        inline fn mad(a: T, b: T, c: T) T {
            if (exact) {
                @setFloatMode(.strict);
                const m = a * b;
                return m + c;
            }
            return @mulAdd(T, a, b, c);
        }
        inline fn dot4(a: [4]T, b: [4]T) T {
            if (exact) {
                @setFloatMode(.strict);
                return ((a[0] * b[0] + a[1] * b[1]) + a[2] * b[2]) + a[3] * b[3];
            }
            return mad(a[1], b[1], a[0] * b[0]) + mad(a[3], b[3], a[2] * b[2]);
        }
        inline fn normalize(q: [4]T) [4]T {
            const inv = splat(1) / @sqrt(dot4(q, q));
            return .{ q[0] * inv, q[1] * inv, q[2] * inv, q[3] * inv };
        }
        inline fn lerp(a: T, b: T, u: T) T {
            return mad(b - a, u, a);
        }
        inline fn hermCoef(u: T) [4]T {
            if (exact) {
                @setFloatMode(.strict);
                const uu = u * u;
                const uuu = uu * u;
                return .{ splat(2) * uuu - splat(3) * uu + splat(1), uuu - splat(2) * uu + u, splat(-2) * uuu + splat(3) * uu, uuu - uu };
            }
            const uu = u * u;
            const uuu = uu * u;
            return .{ mad(splat(2), uuu, mad(splat(-3), uu, splat(1))), mad(splat(-2), uu, uuu) + u, mad(splat(-2), uuu, splat(3) * uu), uuu - uu };
        }
        inline fn herm(p0: T, m0: T, p1: T, m1: T, h: [4]T) T {
            if (exact) {
                @setFloatMode(.strict);
                return ((p0 * h[0] + m0 * h[1]) + p1 * h[2]) + m1 * h[3];
            }
            return mad(m1, h[3], mad(p1, h[2], mad(m0, h[1], p0 * h[0])));
        }
        inline fn load4(g: [4]Vec4, lane: usize) [4]T {
            return .{ at(g[0], lane), at(g[1], lane), at(g[2], lane), at(g[3], lane) };
        }
        inline fn laneOf(q: [4]T, l: usize) [4]f32 {
            return if (is_vec) .{ q[0][l], q[1][l], q[2][l], q[3][l] } else q;
        }
        inline fn setLane(q: *[4]T, l: usize, v: [4]f32) void {
            if (is_vec) {
                inline for (0..4) |k| q[k][l] = v[k];
            } else q.* = v;
        }

        inline fn slerpLanes(q: *[4]T, ra: [4]T, rb: [4]T, u: T, mask: u8, lane: usize) void {
            if (is_vec) {
                inline for (0..lanes) |l| {
                    if ((mask >> l) & 1 != 0) setLane(q, l, slerpLane(laneOf(ra, l), laneOf(rb, l), u[l]));
                }
            } else if ((mask >> @intCast(lane)) & 1 != 0) setLane(q, 0, slerpLane(ra, rb, u));
        }

        /// One group of a baked clip at fraction `u` of the pair `a`, `b`. `ta` and `tb` are the
        /// tangents of the two samples when the group has cubic channels.
        pub inline fn sampleGroup(meta: *const GroupMeta, a: *const Group, b: *const Group, ta: ?*const Group, tb: ?*const Group, slerp_mask: u8, u: f32, out: *Group, lane: usize) void {
            {
                const uv = splat(u) * at(meta.live[0], lane);
                const ra = load4(a.r, lane);
                const rb = load4(b.r, lane);
                var q: [4]T = undefined;
                if (meta.mode[0] == .linear or ta == null) {
                    inline for (0..4) |k| q[k] = lerp(ra[k], rb[k], uv);
                    q = normalize(q);
                    if (slerp_mask != 0) slerpLanes(&q, ra, rb, uv, slerp_mask, lane);
                } else {
                    const h = hermCoef(uv);
                    inline for (0..4) |k| q[k] = herm(ra[k], at(ta.?.r[k], lane), rb[k], at(tb.?.r[k], lane), h);
                    q = normalize(q);
                }
                inline for (0..4) |k| put(&out.r[k], lane, q[k]);
            }
            inline for (.{ 1, 2 }) |attr| {
                const pa = if (attr == 1) &a.t else &a.s;
                const pb = if (attr == 1) &b.t else &b.s;
                const po = if (attr == 1) &out.t else &out.s;
                const uv = splat(u) * at(meta.live[attr], lane);
                if (meta.mode[attr] == .linear or ta == null) {
                    inline for (0..3) |k| put(&po[k], lane, lerp(at(pa[k], lane), at(pb[k], lane), uv));
                } else {
                    const h = hermCoef(uv);
                    const tga = if (attr == 1) &ta.?.t else &ta.?.s;
                    const tgb = if (attr == 1) &tb.?.t else &tb.?.s;
                    inline for (0..3) |k| put(&po[k], lane, herm(at(pa[k], lane), at(tga[k], lane), at(pb[k], lane), at(tgb[k], lane), h));
                }
            }
        }

        /// `out = a` blended toward `b` by `w`: the short way round for rotations, spherical when the two
        /// rotations are more than a few degrees apart.
        pub inline fn blendGroup(a: *const Group, b: *const Group, w: f32, out: *Group, lane: usize) void {
            const ra = load4(a.r, lane);
            const rb = load4(b.r, lane);
            const d = dot4(ra, rb);
            const neg = if (is_vec) d < splat(0) else d < 0;
            var rbs: [4]T = undefined;
            inline for (0..4) |k| rbs[k] = if (is_vec) @select(f32, neg, -rb[k], rb[k]) else (if (neg) -rb[k] else rb[k]);
            const u = splat(w);
            var q: [4]T = undefined;
            inline for (0..4) |k| q[k] = lerp(ra[k], rbs[k], u);
            q = normalize(q);
            if (is_vec) {
                inline for (0..lanes) |l| {
                    if (@abs(d[l]) <= slerp_dot) setLane(&q, l, slerpLane(laneOf(ra, l), laneOf(rb, l), w));
                }
            } else if (@abs(d) <= slerp_dot) q = slerpLane(ra, rb, w);
            inline for (0..4) |k| put(&out.r[k], lane, q[k]);
            inline for (0..3) |k| {
                put(&out.t[k], lane, lerp(at(a.t[k], lane), at(b.t[k], lane), u));
                put(&out.s[k], lane, lerp(at(a.s[k], lane), at(b.s[k], lane), u));
            }
        }
    };
}
