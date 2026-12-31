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
//! palette that comes out is kept, in the frame's palette buffer. The arithmetic runs in optimized float
//! mode: it is deterministic on one machine and binary, and not bit-identical across CPUs.
pub const kernel = @import("kernel.zig");

const std = @import("std");

pub const Group = kernel.Group;
pub const Vec4 = kernel.Vec4;
pub const lanes = kernel.lanes;
pub const max_joints = 256;
pub const JointBits = @Int(.unsigned, max_joints);
pub const max_groups = max_joints / lanes;

/// A 3x4 affine matrix as three rows of four floats.
pub const Rows = [12]f32;
pub const identity_rows: Rows = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 };

pub fn groupsFor(joints: usize) usize {
    return (joints + lanes - 1) / lanes;
}

const K = kernel.Kern(Vec4);
const KS = kernel.Kern(f32);

pub const Pose = struct {
    groups: []Group,

    pub fn copy(dst: Pose, src: Pose) void {
        @memcpy(dst.groups, src.groups);
    }

    /// `out = a` blended toward `b` by `w`. `out` may be `a` or `b`.
    pub fn blend(out: Pose, a: Pose, b: Pose, w: f32) void {
        for (out.groups, a.groups, b.groups) |*o, *x, *y| K.blendGroup(x, y, w, o, 0);
    }

    /// The same as `blend` one joint at a time; the two agree within rounding error.
    pub fn blendScalar(out: Pose, a: Pose, b: Pose, w: f32) void {
        for (out.groups, a.groups, b.groups) |*o, *x, *y| {
            for (0..lanes) |l| blendLane(x, y, w, o, l);
        }
    }

    /// The joints of `mask` take `a` blended toward `b` by `w`; the others keep `a`. `out` may be `a`.
    pub fn blendMasked(out: Pose, a: Pose, b: Pose, w: f32, mask: *const JointMask) void {
        for (out.groups, a.groups, b.groups, mask.groups[0..out.groups.len]) |*o, *x, *y, m| {
            var t: Group = undefined;
            K.blendGroup(x, y, w, &t, 0);
            selectGroup(o, m, &t, x);
        }
    }

    /// The joints of `mask` get the difference between `add` and `rest` put on top of `base`, scaled by
    /// `w`; the others keep `base`. Rotations compose as `base * nlerp(identity, rest^-1 * add, w)`.
    /// `out` may be `base`.
    pub fn addMasked(out: Pose, args: struct { base: Pose, add: Pose, rest: Pose, w: f32, mask: *const JointMask }) void {
        for (out.groups, args.base.groups, args.add.groups, args.rest.groups, args.mask.groups[0..out.groups.len]) |*o, *x, *y, *r, m| {
            var t: Group = undefined;
            addGroup(&t, x, y, r, args.w);
            selectGroup(o, m, &t, x);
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

/// Which joints of a pose a layer touches: one lane per joint, four joints to a group.
pub const JointMask = struct {
    groups: [max_groups]kernel.Mask4 = @splat(@as(kernel.Mask4, @splat(false))),
};

fn selectGroup(o: *Group, m: kernel.Mask4, yes: *const Group, no: *const Group) void {
    inline for (0..4) |k| o.r[k] = @select(f32, m, yes.r[k], no.r[k]);
    inline for (0..3) |k| {
        o.t[k] = @select(f32, m, yes.t[k], no.t[k]);
        o.s[k] = @select(f32, m, yes.s[k], no.s[k]);
    }
}

fn qmul(a: [4]Vec4, b: [4]Vec4) [4]Vec4 {
    @setFloatMode(.optimized);
    return .{
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    };
}

fn addGroup(o: *Group, base: *const Group, add: *const Group, rest: *const Group, w: f32) void {
    @setFloatMode(.optimized);
    const wv: Vec4 = @splat(w);
    const zero: Vec4 = @splat(0);
    const conj = [4]Vec4{ -rest.r[0], -rest.r[1], -rest.r[2], rest.r[3] };
    var d = qmul(conj, add.r);
    const neg = d[3] < zero;
    inline for (0..4) |k| d[k] = @select(f32, neg, -d[k], d[k]);
    var q = [4]Vec4{ d[0] * wv, d[1] * wv, d[2] * wv, (@as(Vec4, @splat(1)) - wv) + d[3] * wv };
    const inv = @as(Vec4, @splat(1)) / @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    inline for (0..4) |k| q[k] *= inv;
    o.r = qmul(base.r, q);
    inline for (0..3) |k| {
        o.t[k] = base.t[k] + wv * (add.t[k] - rest.t[k]);
        o.s[k] = base.s[k] + wv * (add.s[k] - rest.s[k]);
    }
}

noinline fn blendLane(a: *const Group, b: *const Group, w: f32, out: *Group, lane: usize) void {
    KS.blendGroup(a, b, w, out, lane);
}

/// Scratch poses for one evaluation: a bump allocator over a fixed buffer, reset when the entity is done.
pub const PoseArena = struct {
    buf: [16 * max_groups]Group,
    used: usize,
    /// The most `used` has been since the last `reset`, in groups.
    peak: usize,

    /// A pose of `sk`, set to its rest pose.
    pub fn pose(ar: *PoseArena, sk: *const Skeleton) Pose {
        const n = sk.rest.len;
        std.debug.assert(ar.used + n <= ar.buf.len);
        const p: Pose = .{ .groups = ar.buf[ar.used..][0..n] };
        @memcpy(p.groups, sk.rest);
        ar.used += n;
        ar.peak = @max(ar.peak, ar.used);
        return p;
    }

    pub fn reset(ar: *PoseArena) void {
        ar.used = 0;
        ar.peak = 0;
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
    has_base: JointBits,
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
    /// It is the arithmetic of `palette`, so a socket matches the skin within rounding error.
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

    fn movingBase(sk: *const Skeleton, joint: usize) ?Rows {
        if ((sk.has_base >> @intCast(joint)) & 1 == 0) return null;
        const b = sk.base[joint];
        if (std.mem.eql(f32, &b, &identity_rows)) return null;
        return b;
    }

    pub fn placed(sk: *const Skeleton, joint: usize, t: [3]f32) [3]f32 {
        const b = sk.movingBase(joint) orelse return t;
        return .{
            b[0] * t[0] + b[1] * t[1] + b[2] * t[2] + b[3],
            b[4] * t[0] + b[5] * t[1] + b[6] * t[2] + b[7],
            b[8] * t[0] + b[9] * t[1] + b[10] * t[2] + b[11],
        };
    }

    pub fn holdHorizontal(sk: *const Skeleton, pose: Pose, joint: usize, at: [3]f32) void {
        var j = pose.joint(joint);
        const b = sk.movingBase(joint) orelse {
            j.t[0] = at[0];
            j.t[2] = at[2];
            return pose.setJoint(joint, j);
        };
        const now = sk.placed(joint, j.t);
        const want = sk.placed(joint, at);
        const d = [3]f32{ want[0] - now[0], 0, want[2] - now[2] };
        const a = [9]f32{ b[0], b[1], b[2], b[4], b[5], b[6], b[8], b[9], b[10] };
        const det = a[0] * (a[4] * a[8] - a[5] * a[7]) - a[1] * (a[3] * a[8] - a[5] * a[6]) + a[2] * (a[3] * a[7] - a[4] * a[6]);
        if (det == 0) return;
        const inv = [9]f32{
            (a[4] * a[8] - a[5] * a[7]) / det, (a[2] * a[7] - a[1] * a[8]) / det, (a[1] * a[5] - a[2] * a[4]) / det,
            (a[5] * a[6] - a[3] * a[8]) / det, (a[0] * a[8] - a[2] * a[6]) / det, (a[2] * a[3] - a[0] * a[5]) / det,
            (a[3] * a[7] - a[4] * a[6]) / det, (a[1] * a[6] - a[0] * a[7]) / det, (a[0] * a[4] - a[1] * a[3]) / det,
        };
        for (0..3) |r| j.t[r] += inv[r * 3] * d[0] + inv[r * 3 + 1] * d[1] + inv[r * 3 + 2] * d[2];
        pose.setJoint(joint, j);
    }

    /// The bone palette: world matrix times inverse bind, one row set per joint, `out.len == joints`.
    pub fn palette(sk: *const Skeleton, pose: Pose, out: []Rows) void {
        sk.paletteImpl(.simd, pose, out);
    }

    /// The same as `palette` one joint at a time; the two agree within rounding error.
    pub fn paletteScalar(sk: *const Skeleton, pose: Pose, out: []Rows) void {
        sk.paletteImpl(.scalar, pose, out);
    }

    fn paletteImpl(sk: *const Skeleton, comptime how: enum { simd, scalar }, pose: Pose, out: []Rows) void {
        var sc: Scratch = undefined;
        const ng = pose.groups.len;
        for (pose.groups, 0..) |*g, gi| {
            if (how == .simd) {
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
            if (how == .simd) {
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
pub fn composeRows(T: type, r: [4]T, t: [3]T, s: [3]T) [12]T {
    @setFloatMode(.optimized);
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

/// `a * b` for 3x4 affine matrices.
pub fn mulRows(T: type, a: [12]T, b: [12]T) [12]T {
    @setFloatMode(.optimized);
    var c: [12]T = undefined;
    inline for (0..3) |i| {
        inline for (0..4) |j| {
            const v = a[i * 4] * b[j] + a[i * 4 + 1] * b[4 + j] + a[i * 4 + 2] * b[8 + j];
            c[i * 4 + j] = if (j == 3) v + a[i * 4 + 3] else v;
        }
    }
    return c;
}
