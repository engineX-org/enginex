//! Poses of a skeleton and the stages that turn one into a bone palette. A pose holds the local
//! transform of every joint in groups of four (`Group`, structure of arrays); blending, sampling a clip
//! and (later) the animation graph and IK all read and write this one type.
//!
//!     var arena: PoseArena = undefined;
//!     arena.reset();
//!     const a = arena.pose(skeleton);                 // starts at the rest pose
//!     clip.sample(a, 0.4);
//!     const b = arena.pose(skeleton);
//!     clip.sample(b, 0.9);
//!     Pose.blend(a, a, b, 0.25);
//!     skeleton.palette(a, &palette_rows);              // one 3x4 matrix per joint
//!
//! A scratch pose lives in a `PoseArena` on the stack of the code that evaluates one entity; only the
//! palette that comes out is kept, in the frame's palette buffer. All arithmetic is exact: the same
//! bits on every CPU, with no fused multiply-add.
const std = @import("std");
pub const kernel = @import("kernel.zig");

pub const Group = kernel.Group;
pub const Vec4 = kernel.Vec4;
pub const lanes = kernel.lanes;
pub const max_joints = 64;
pub const max_groups = max_joints / lanes;

/// A 3x4 affine matrix as three rows of four floats.
pub const Rows = [12]f32;
pub const identity_rows: Rows = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 };

pub fn groupsFor(joints: usize) usize {
    return (joints + lanes - 1) / lanes;
}

const K = kernel.Kern(Vec4, true);
const KS = kernel.Kern(f32, true);

pub const Pose = struct {
    groups: []Group,

    pub fn copy(dst: Pose, src: Pose) void {
        @memcpy(dst.groups, src.groups);
    }

    /// `out = a` blended toward `b` by `w`. `out` may be `a` or `b`.
    pub fn blend(out: Pose, a: Pose, b: Pose, w: f32) void {
        for (out.groups, a.groups, b.groups) |*o, *x, *y| K.blendGroup(x, y, w, o, 0);
    }

    /// The same as `blend` one joint at a time; it gives the same bits.
    pub fn blendScalar(out: Pose, a: Pose, b: Pose, w: f32) void {
        for (out.groups, a.groups, b.groups) |*o, *x, *y| {
            for (0..lanes) |l| blendLane(x, y, w, o, l);
        }
    }

    pub const JointTrs = struct { r: [4]f32, t: [3]f32, s: [3]f32 };

    pub fn joint(p: Pose, j: usize) JointTrs {
        const g = &p.groups[j / lanes];
        const l = j % lanes;
        return .{
            .r = .{ kernel.laneGet(g.r[0], l), kernel.laneGet(g.r[1], l), kernel.laneGet(g.r[2], l), kernel.laneGet(g.r[3], l) },
            .t = .{ kernel.laneGet(g.t[0], l), kernel.laneGet(g.t[1], l), kernel.laneGet(g.t[2], l) },
            .s = .{ kernel.laneGet(g.s[0], l), kernel.laneGet(g.s[1], l), kernel.laneGet(g.s[2], l) },
        };
    }

    pub fn setJoint(p: Pose, j: usize, v: JointTrs) void {
        const g = &p.groups[j / lanes];
        const l = j % lanes;
        for (0..4) |k| kernel.laneSet(&g.r[k], l, v.r[k]);
        for (0..3) |k| {
            kernel.laneSet(&g.t[k], l, v.t[k]);
            kernel.laneSet(&g.s[k], l, v.s[k]);
        }
    }
};

noinline fn blendLane(a: *const Group, b: *const Group, w: f32, out: *Group, lane: usize) void {
    KS.blendGroup(a, b, w, out, lane);
}

/// Scratch poses for one evaluation: a bump allocator over a fixed buffer, reset when the entity is done.
pub const PoseArena = struct {
    buf: [8 * max_groups]Group,
    used: usize,

    /// A pose of `sk`, set to its rest pose.
    pub fn pose(ar: *PoseArena, sk: *const Skeleton) Pose {
        const n = sk.rest.len;
        std.debug.assert(ar.used + n <= ar.buf.len);
        const p: Pose = .{ .groups = ar.buf[ar.used..][0..n] };
        @memcpy(p.groups, sk.rest);
        ar.used += n;
        return p;
    }

    pub fn reset(ar: *PoseArena) void {
        ar.used = 0;
    }
};

pub const Skeleton = struct {
    joints: u32,
    /// Joint index of each joint's nearest joint ancestor, -1 for a root.
    parent: []const i16,
    /// Joint indices, parents before children.
    order: []const u16,
    /// Bit j is set when joint j has a transform of its own between it and its parent joint (a node
    /// that is not a joint, or a root's parents). `base[j]` is that transform at rest.
    has_base: u64,
    base: []const Rows,
    inverse_bind: []const Rows,
    /// `inverse_bind` of four joints at a time, element-major: `inverse_bind_groups[g][k][l]` is
    /// element k of joint 4g + l.
    inverse_bind_groups: []const [12]Vec4,
    rest: []const Group,
    root_joint: u16,

    const Scratch = struct {
        local: [12][max_joints]f32 align(16),
        world: [12][max_joints]f32 align(16),
    };

    /// The world matrix of `joint` in model space, from the local poses of the joint and its ancestors.
    /// It is the same arithmetic as `palette`, so a socket reads the bits the skin does.
    pub fn jointWorld(sk: *const Skeleton, pose: Pose, joint: usize) Rows {
        var chain: [max_joints]u16 = undefined;
        var n: usize = 0;
        var j: i32 = @intCast(joint);
        while (j >= 0) : (j = sk.parent[@intCast(j)]) {
            chain[n] = @intCast(j);
            n += 1;
        }
        var w: Rows = identity_rows;
        var i = n;
        while (i > 0) {
            i -= 1;
            const jj = chain[i];
            if ((sk.has_base >> @intCast(jj)) & 1 != 0) w = mulRows(f32, w, sk.base[jj]);
            const jt = pose.joint(jj);
            w = mulRows(f32, w, composeRows(f32, jt.r, jt.t, jt.s));
        }
        return w;
    }

    /// The bone palette: world matrix times inverse bind, one row set per joint, `out.len == joints`.
    pub fn palette(sk: *const Skeleton, pose: Pose, out: []Rows) void {
        sk.paletteImpl(true, pose, out);
    }

    /// The same as `palette` one joint at a time; it gives the same bits.
    pub fn paletteScalar(sk: *const Skeleton, pose: Pose, out: []Rows) void {
        sk.paletteImpl(false, pose, out);
    }

    fn paletteImpl(sk: *const Skeleton, comptime simd: bool, pose: Pose, out: []Rows) void {
        var sc: Scratch = undefined;
        const ng = pose.groups.len;
        for (pose.groups, 0..) |*g, gi| {
            if (simd) {
                const rows = composeRows(Vec4, g.r, g.t, g.s);
                inline for (0..12) |k| sc.local[k][gi * lanes ..][0..lanes].* = rows[k];
            } else {
                for (0..lanes) |l| {
                    const rows = composeRows(f32, laneArr(g.r, l), laneArr3(g.t, l), laneArr3(g.s, l));
                    inline for (0..12) |k| sc.local[k][gi * lanes + l] = rows[k];
                }
            }
        }
        for (sk.order) |j| {
            var loc: Rows = undefined;
            inline for (0..12) |k| loc[k] = sc.local[k][j];
            var w: Rows = identity_rows;
            const p = sk.parent[j];
            if (p >= 0) inline for (0..12) |k| {
                w[k] = sc.world[k][@intCast(p)];
            };
            if ((sk.has_base >> @intCast(j)) & 1 != 0) w = mulRows(f32, w, sk.base[j]);
            w = mulRows(f32, w, loc);
            inline for (0..12) |k| sc.world[k][j] = w[k];
        }
        for (0..ng) |gi| {
            if (simd) {
                var w: [12]Vec4 = undefined;
                inline for (0..12) |k| w[k] = sc.world[k][gi * lanes ..][0..lanes].*;
                const res = mulRows(Vec4, w, sk.inverse_bind_groups[gi]);
                for (0..lanes) |l| {
                    const j = gi * lanes + l;
                    if (j < sk.joints) inline for (0..12) |k| {
                        out[j][k] = kernel.laneGet(res[k], l);
                    };
                }
            } else {
                for (0..lanes) |l| {
                    const j = gi * lanes + l;
                    if (j >= sk.joints) break;
                    var w: Rows = undefined;
                    inline for (0..12) |k| w[k] = sc.world[k][j];
                    out[j] = mulRows(f32, w, sk.inverse_bind[j]);
                }
            }
        }
    }
};

inline fn laneArr(v: [4]Vec4, l: usize) [4]f32 {
    return .{ kernel.laneGet(v[0], l), kernel.laneGet(v[1], l), kernel.laneGet(v[2], l), kernel.laneGet(v[3], l) };
}

inline fn laneArr3(v: [3]Vec4, l: usize) [3]f32 {
    return .{ kernel.laneGet(v[0], l), kernel.laneGet(v[1], l), kernel.laneGet(v[2], l) };
}

/// The 3x4 matrix of translate * rotate * scale, rows of four, for one joint (`T = f32`) or four (`T = Vec4`).
pub fn composeRows(comptime T: type, r: [4]T, t: [3]T, s: [3]T) [12]T {
    @setFloatMode(.strict);
    const one: T = if (T == f32) 1 else @splat(1);
    const two: T = if (T == f32) 2 else @splat(2);
    const xx = r[0] * r[0];
    const yy = r[1] * r[1];
    const zz = r[2] * r[2];
    const xy = r[0] * r[1];
    const xz = r[0] * r[2];
    const yz = r[1] * r[2];
    const wx = r[3] * r[0];
    const wy = r[3] * r[1];
    const wz = r[3] * r[2];
    return .{
        (one - two * (yy + zz)) * s[0], two * (xy - wz) * s[1],         two * (xz + wy) * s[2],         t[0],
        two * (xy + wz) * s[0],         (one - two * (xx + zz)) * s[1], two * (yz - wx) * s[2],         t[1],
        two * (xz - wy) * s[0],         two * (yz + wx) * s[1],         (one - two * (xx + yy)) * s[2], t[2],
    };
}

/// `a * b` for 3x4 affine matrices; the rounding order is fixed, so one joint and four joints at a time agree.
pub fn mulRows(comptime T: type, a: [12]T, b: [12]T) [12]T {
    @setFloatMode(.strict);
    var c: [12]T = undefined;
    inline for (0..3) |i| {
        inline for (0..4) |j| {
            const v = (a[i * 4] * b[j] + a[i * 4 + 1] * b[4 + j]) + a[i * 4 + 2] * b[8 + j];
            c[i * 4 + j] = if (j == 3) v + a[i * 4 + 3] else v;
        }
    }
    return c;
}
