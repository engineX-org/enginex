//! Bakes a clip of one humanoid rig for another through the roles both bone maps fill. Both rigs are read in glTF
//! model space: +y up, +z forward. README, "Retargeting", describes the method.
//!
//!     const p = try plan(a, &src_rig, src_map, &tgt_rig, tgt_map, .{});
//!     const clip = try p.bake(a, &source_clip, duration);
const std = @import("std");
const hum = @import("humanoid.zig");
const clip_mod = @import("clip.zig");
const pose_mod = @import("pose.zig");
const kernel = @import("kernel.zig");

pub const Role = hum.Role;
pub const BoneMap = hum.BoneMap;
pub const Rows = pose_mod.Rows;
pub const Trs = pose_mod.Pose.JointTrs;
pub const Group = kernel.Group;

const Quat = [4]f64;
const Vec = [3]f64;
const Mat = [12]f64;

const q_id: Quat = .{ 0, 0, 0, 1 };

fn qmul(a: Quat, b: Quat) Quat {
    return .{
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    };
}

fn qconj(a: Quat) Quat {
    return .{ -a[0], -a[1], -a[2], a[3] };
}

fn qnorm(a: Quat) Quat {
    const l = @sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2] + a[3] * a[3]);
    if (l < 1e-20) return q_id;
    return .{ a[0] / l, a[1] / l, a[2] / l, a[3] / l };
}

fn qdot(a: Quat, b: Quat) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
}

fn qrot(q: Quat, v: Vec) Vec {
    const t: Vec = .{
        2 * (q[1] * v[2] - q[2] * v[1]),
        2 * (q[2] * v[0] - q[0] * v[2]),
        2 * (q[0] * v[1] - q[1] * v[0]),
    };
    return .{
        v[0] + q[3] * t[0] + (q[1] * t[2] - q[2] * t[1]),
        v[1] + q[3] * t[1] + (q[2] * t[0] - q[0] * t[2]),
        v[2] + q[3] * t[2] + (q[0] * t[1] - q[1] * t[0]),
    };
}

fn dot3(a: Vec, b: Vec) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn cross3(a: Vec, b: Vec) Vec {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn len3(a: Vec) f64 {
    return @sqrt(dot3(a, a));
}

fn sub3(a: Vec, b: Vec) Vec {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn swing(a: Vec, b: Vec) Quat {
    const d = dot3(a, b);
    if (d < -0.999999) {
        const axis = if (@abs(a[0]) < 0.9) cross3(a, .{ 1, 0, 0 }) else cross3(a, .{ 0, 1, 0 });
        const l = len3(axis);
        return .{ axis[0] / l, axis[1] / l, axis[2] / l, 0 };
    }
    const c = cross3(a, b);
    return qnorm(.{ c[0], c[1], c[2], 1 + d });
}

fn composeM(r: Quat, t: Vec, s: Vec) Mat {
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
        (1 - 2 * (yy + zz)) * s[0], 2 * (xy - wz) * s[1],       2 * (xz + wy) * s[2],       t[0],
        2 * (xy + wz) * s[0],       (1 - 2 * (xx + zz)) * s[1], 2 * (yz - wx) * s[2],       t[1],
        2 * (xz - wy) * s[0],       2 * (yz + wx) * s[1],       (1 - 2 * (xx + yy)) * s[2], t[2],
    };
}

fn mulM(a: Mat, b: Mat) Mat {
    var c: Mat = undefined;
    for (0..3) |i| for (0..4) |j| {
        const v = a[i * 4] * b[j] + a[i * 4 + 1] * b[4 + j] + a[i * 4 + 2] * b[8 + j];
        c[i * 4 + j] = if (j == 3) v + a[i * 4 + 3] else v;
    };
    return c;
}

const m_id: Mat = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 };

fn toM(r: Rows) Mat {
    var m: Mat = undefined;
    for (&m, r) |*o, x| o.* = x;
    return m;
}

fn transM(m: Mat) Vec {
    return .{ m[3], m[7], m[11] };
}

fn mulV(m: Mat, v: Vec) Vec {
    return .{
        m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
        m[4] * v[0] + m[5] * v[1] + m[6] * v[2],
        m[8] * v[0] + m[9] * v[1] + m[10] * v[2],
    };
}

fn solve3(m: Mat, v: Vec) Vec {
    const a = m[0];
    const b = m[1];
    const c = m[2];
    const d = m[4];
    const e = m[5];
    const f = m[6];
    const g = m[8];
    const h = m[9];
    const i = m[10];
    const co0 = e * i - f * h;
    const co1 = f * g - d * i;
    const co2 = d * h - e * g;
    var det = a * co0 + b * co1 + c * co2;
    if (@abs(det) < 1e-30) det = 1e-30;
    const inv = 1 / det;
    const r0 = [3]f64{ co0, c * h - b * i, b * f - c * e };
    const r1 = [3]f64{ co1, a * i - c * g, c * d - a * f };
    const r2 = [3]f64{ co2, b * g - a * h, a * e - b * d };
    return .{
        (r0[0] * v[0] + r0[1] * v[1] + r0[2] * v[2]) * inv,
        (r1[0] * v[0] + r1[1] * v[1] + r1[2] * v[2]) * inv,
        (r2[0] * v[0] + r2[1] * v[1] + r2[2] * v[2]) * inv,
    };
}

fn unit(v: Vec) Vec {
    const l = len3(v);
    if (l < 1e-12) return .{ 0, 0, 0 };
    return .{ v[0] / l, v[1] / l, v[2] / l };
}

fn rotOf(m: Mat) Quat {
    var c0 = unit(.{ m[0], m[4], m[8] });
    var c1: Vec = .{ m[1], m[5], m[9] };
    const p = dot3(c1, c0);
    c1 = unit(.{ c1[0] - p * c0[0], c1[1] - p * c0[1], c1[2] - p * c0[2] });
    var c2 = cross3(c0, c1);
    if (len3(c0) < 0.5 or len3(c1) < 0.5) {
        c0 = .{ 1, 0, 0 };
        c1 = .{ 0, 1, 0 };
        c2 = .{ 0, 0, 1 };
    }
    const m00 = c0[0];
    const m10 = c0[1];
    const m20 = c0[2];
    const m01 = c1[0];
    const m11 = c1[1];
    const m21 = c1[2];
    const m02 = c2[0];
    const m12 = c2[1];
    const m22 = c2[2];
    const tr = m00 + m11 + m22;
    var q: Quat = undefined;
    if (tr > 0) {
        const s = @sqrt(tr + 1) * 2;
        q = .{ (m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s, 0.25 * s };
    } else if (m00 > m11 and m00 > m22) {
        const s = @sqrt(1 + m00 - m11 - m22) * 2;
        q = .{ 0.25 * s, (m01 + m10) / s, (m02 + m20) / s, (m21 - m12) / s };
    } else if (m11 > m22) {
        const s = @sqrt(1 + m11 - m00 - m22) * 2;
        q = .{ (m01 + m10) / s, 0.25 * s, (m12 + m21) / s, (m02 - m20) / s };
    } else {
        const s = @sqrt(1 + m22 - m00 - m11) * 2;
        q = .{ (m02 + m20) / s, (m12 + m21) / s, 0.25 * s, (m10 - m01) / s };
    }
    return qnorm(q);
}

fn q32(q: Quat) [4]f32 {
    return .{ @floatCast(q[0]), @floatCast(q[1]), @floatCast(q[2]), @floatCast(q[3]) };
}

fn qf64(q: [4]f32) Quat {
    return .{ q[0], q[1], q[2], q[3] };
}

fn v64(v: [3]f32) Vec {
    return .{ v[0], v[1], v[2] };
}

fn composeTrs(t: Trs) Mat {
    return composeM(qnorm(qf64(t.r)), v64(t.t), v64(t.s));
}

/// The local transform of a glTF node matrix (16 floats, column major).
pub fn trsOfMatrix(g: [16]f32) Trs {
    var m: Mat = undefined;
    for (0..3) |r| for (0..4) |c| {
        m[r * 4 + c] = g[c * 4 + r];
    };
    const sx = len3(.{ m[0], m[4], m[8] });
    const sy = len3(.{ m[1], m[5], m[9] });
    const sz = len3(.{ m[2], m[6], m[10] });
    return .{ .r = q32(rotOf(m)), .t = .{ g[12], g[13], g[14] }, .s = .{ @floatCast(sx), @floatCast(sy), @floatCast(sz) } };
}

/// A skeleton as retargeting reads it. Joint indices follow the skin of the model or file it came from.
pub const Rig = struct {
    names: []const []const u8,
    /// The nearest joint ancestor of each joint, -1 for a root.
    parent: []const i16,
    /// Joint indices, parents before children.
    order: []const u16,
    /// The transform between a joint's parent joint and the joint's own local transform: the nodes between
    /// them that are not joints, or the nodes above a root. Identity when there are none.
    base: []const Rows,
    rest: []const Trs,
    rest_groups: []const Group,
    rest_world: []const Mat,

    pub fn joints(r: *const Rig) usize {
        return r.names.len;
    }

    pub fn init(a: std.mem.Allocator, names: []const []const u8, parent: []const i16, base: []const Rows, rest: []const Trs) std.mem.Allocator.Error!Rig {
        const n = names.len;
        const order = try a.alloc(u16, n);
        const placed = try a.alloc(bool, n);
        @memset(placed, false);
        var k: usize = 0;
        while (k < n) {
            const before = k;
            for (0..n) |j| {
                if (placed[j]) continue;
                if (parent[j] < 0 or placed[@intCast(parent[j])]) {
                    order[k] = @intCast(j);
                    k += 1;
                    placed[j] = true;
                }
            }
            if (k == before) {
                for (0..n) |j| if (!placed[j]) {
                    order[k] = @intCast(j);
                    k += 1;
                    placed[j] = true;
                };
            }
        }
        const ng = pose_mod.groupsFor(n);
        const groups = try a.alloc(Group, ng);
        @memset(groups, Group.identity);
        const gp: pose_mod.Pose = .{ .groups = groups };
        for (rest, 0..) |t, j| gp.setJoint(j, t);
        const rw = try a.alloc(Mat, n);
        for (order) |j| {
            const loc = mulM(toM(base[j]), composeTrs(rest[j]));
            rw[j] = if (parent[j] >= 0) mulM(rw[@intCast(parent[j])], loc) else loc;
        }
        return .{ .names = names, .parent = parent, .order = order, .base = base, .rest = rest, .rest_groups = groups, .rest_world = rw };
    }

    pub fn restPosition(r: *const Rig, j: usize) [3]f32 {
        const t = transM(r.rest_world[j]);
        return .{ @floatCast(t[0]), @floatCast(t[1]), @floatCast(t[2]) };
    }

    pub fn world(r: *const Rig, local: []const Trs, out: []Rows) void {
        var tmp: [pose_mod.max_joints]Mat = undefined;
        for (r.order) |j| {
            const loc = mulM(toM(r.base[j]), composeTrs(local[j]));
            tmp[j] = if (r.parent[j] >= 0) mulM(tmp[@intCast(r.parent[j])], loc) else loc;
            for (&out[j], tmp[j]) |*o, x| o.* = @floatCast(x);
        }
    }

    pub fn hipsHeight(r: *const Rig, m: BoneMap) ?f64 {
        const h = m.joint(.hips) orelse return null;
        var sum: f64 = 0;
        var n: f64 = 0;
        for ([_]Role{ .foot_l, .foot_r }) |fr| if (m.joint(fr)) |f| {
            sum += transM(r.rest_world[f])[1];
            n += 1;
        };
        if (n == 0) return null;
        const hh = transM(r.rest_world[h])[1] - sum / n;
        return if (hh > 1e-6) hh else null;
    }
};

pub const Options = struct {
    /// The factor on the translation of the hips; null takes the ratio of the hips heights.
    ratio: ?f32 = null,
    keep: []const Role = &.{},
};

pub const PlanError = error{ NoHips, NoSharedRoles, OutOfMemory };

pub const Plan = struct {
    src: *const Rig,
    tgt: *const Rig,
    src_of: []const i16,
    absolute: []const bool,
    keep: []const bool,
    swing_q: []const Quat,
    ratio: f64,
    shared: u32,

    pub fn bake(p: *const Plan, a: std.mem.Allocator, src_clip: *const clip_mod.Clip, duration: f32) std.mem.Allocator.Error!clip_mod.Clip {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const s = arena.allocator();
        const tgt = p.tgt;
        const src = p.src;
        const nt = tgt.joints();
        const ns = src.joints();
        const rate: f32 = @max(src_clip.header.rate, 30);
        const frames: usize = @max(2, @as(usize, @intFromFloat(@ceil(duration * rate - 1e-4))) + 1);
        const times = try s.alloc(f32, frames);
        for (times, 0..) |*t, i| t.* = @min(@as(f32, @floatFromInt(i)) / rate, duration);
        times[frames - 1] = duration;

        const rot_keys = try s.alloc([]f32, nt);
        const pos_keys = try s.alloc([]f32, nt);
        for (0..nt) |j| {
            rot_keys[j] = if (p.src_of[j] >= 0) try s.alloc(f32, frames * 4) else &.{};
            pos_keys[j] = if (p.src_of[j] >= 0 and (p.absolute[j] or p.keep[j])) try s.alloc(f32, frames * 3) else &.{};
        }

        const src_groups = try s.alloc(Group, src.rest_groups.len);
        const src_pose: pose_mod.Pose = .{ .groups = src_groups };
        const src_local = try s.alloc(Trs, ns);
        const src_world = try s.alloc(Mat, ns);
        const tgt_world = try s.alloc(Mat, nt);
        const src_rot_rest = try s.alloc(Quat, ns);
        for (0..ns) |j| src_rot_rest[j] = rotOf(src.rest_world[j]);
        const tgt_rot_rest = try s.alloc(Quat, nt);
        for (0..nt) |j| tgt_rot_rest[j] = rotOf(tgt.rest_world[j]);

        for (0..frames) |fi| {
            @memcpy(src_groups, src.rest_groups);
            src_clip.sample(src_pose, times[fi]);
            for (0..ns) |j| src_local[j] = src_pose.joint(j);
            for (src.order) |j| {
                const loc = mulM(toM(src.base[j]), composeTrs(src_local[j]));
                src_world[j] = if (src.parent[j] >= 0) mulM(src_world[@intCast(src.parent[j])], loc) else loc;
            }
            for (tgt.order) |j| {
                const par_world: Mat = if (tgt.parent[j] >= 0) tgt_world[@intCast(tgt.parent[j])] else m_id;
                const m = mulM(par_world, toM(tgt.base[j]));
                var trs = tgt.rest[j];
                const sj = p.src_of[j];
                if (sj >= 0) {
                    const si: usize = @intCast(sj);
                    const d = qmul(rotOf(src_world[si]), qconj(src_rot_rest[si]));
                    const want = qmul(d, qmul(p.swing_q[j], tgt_rot_rest[j]));
                    var q = qnorm(qmul(qconj(rotOf(m)), want));
                    if (fi > 0) {
                        const prev: Quat = .{ rot_keys[j][(fi - 1) * 4], rot_keys[j][(fi - 1) * 4 + 1], rot_keys[j][(fi - 1) * 4 + 2], rot_keys[j][(fi - 1) * 4 + 3] };
                        if (qdot(prev, q) < 0) q = .{ -q[0], -q[1], -q[2], -q[3] };
                    }
                    const qf = q32(q);
                    @memcpy(rot_keys[j][fi * 4 ..][0..4], &qf);
                    trs.r = qf;
                    if (p.absolute[j]) {
                        const disp = sub3(transM(src_world[si]), transM(src.rest_world[si]));
                        const want_pos: Vec = .{
                            transM(tgt.rest_world[j])[0] + p.ratio * disp[0],
                            transM(tgt.rest_world[j])[1] + p.ratio * disp[1],
                            transM(tgt.rest_world[j])[2] + p.ratio * disp[2],
                        };
                        const t = solve3(m, sub3(want_pos, transM(m)));
                        trs.t = .{ @floatCast(t[0]), @floatCast(t[1]), @floatCast(t[2]) };
                        @memcpy(pos_keys[j][fi * 3 ..][0..3], &trs.t);
                    } else if (p.keep[j]) {
                        const sp: Mat = if (src.parent[si] >= 0) mulM(src_world[@intCast(src.parent[si])], toM(src.base[si])) else toM(src.base[si]);
                        const d_local = sub3(v64(src_local[si].t), v64(src.rest[si].t));
                        const model = mulV(sp, d_local);
                        const scaled: Vec = .{ model[0] * p.ratio, model[1] * p.ratio, model[2] * p.ratio };
                        const back = solve3(m, scaled);
                        const rest_t = v64(tgt.rest[j].t);
                        trs.t = .{ @floatCast(rest_t[0] + back[0]), @floatCast(rest_t[1] + back[1]), @floatCast(rest_t[2] + back[2]) };
                        @memcpy(pos_keys[j][fi * 3 ..][0..3], &trs.t);
                    }
                }
                tgt_world[j] = mulM(m, composeTrs(trs));
            }
        }

        var raw: std.ArrayList(clip_mod.RawChannel) = .empty;
        for (0..nt) |j| {
            if (rot_keys[j].len > 0) try raw.append(s, .{ .joint = @intCast(j), .path = .rotation, .interp = .linear, .times = times, .values = rot_keys[j] });
            if (pos_keys[j].len > 0) try raw.append(s, .{ .joint = @intCast(j), .path = .translation, .interp = .linear, .times = times, .values = pos_keys[j] });
        }
        return clip_mod.bake(a, tgt.rest_groups, nt, duration, raw.items, .{});
    }
};

fn nearestMapped(tgt: *const Rig, src_of: []const i16, j: usize) ?usize {
    var p = tgt.parent[j];
    while (p >= 0) : (p = tgt.parent[@intCast(p)]) {
        if (src_of[@intCast(p)] >= 0) return @intCast(p);
    }
    return null;
}

fn aimRole(r: Role, part_name: []const u8) ?Role {
    return Role.of(part_name, r.side()) orelse Role.of(part_name, .none);
}

fn rolePos(rig: *const Rig, m: BoneMap, r: Role) ?Vec {
    return transM(rig.rest_world[m.joint(r) orelse return null]);
}

fn hipsFrame(src: *const Rig, sm: BoneMap, tgt: *const Rig, tm: BoneMap) ?Quat {
    var up_roles = [_]Role{ .neck, .head, .upper_chest, .chest, .spine };
    var up_t: ?Vec = null;
    var up_s: ?Vec = null;
    for (&up_roles) |r| {
        const ts = rolePos(tgt, tm, r) orelse continue;
        const ss = rolePos(src, sm, r) orelse continue;
        up_t = unit(sub3(ts, rolePos(tgt, tm, .hips).?));
        up_s = unit(sub3(ss, rolePos(src, sm, .hips).?));
        break;
    }
    const ut = up_t orelse return null;
    const us = up_s orelse return null;
    if (len3(ut) < 0.5 or len3(us) < 0.5) return null;
    const s1 = swing(ut, us);
    const lt = sub3(rolePos(tgt, tm, .upper_leg_l) orelse return s1, rolePos(tgt, tm, .upper_leg_r) orelse return s1);
    const ls = sub3(rolePos(src, sm, .upper_leg_l) orelse return s1, rolePos(src, sm, .upper_leg_r) orelse return s1);
    const lt1 = qrot(s1, lt);
    const pt = unit(sub3(lt1, scale3(us, dot3(lt1, us))));
    const ps = unit(sub3(ls, scale3(us, dot3(ls, us))));
    if (len3(pt) < 0.5 or len3(ps) < 0.5) return s1;
    const ang = std.math.atan2(dot3(cross3(pt, ps), us), dot3(pt, ps));
    const h = ang / 2;
    const s2: Quat = .{ us[0] * @sin(h), us[1] * @sin(h), us[2] * @sin(h), @cos(h) };
    return qnorm(qmul(s2, s1));
}

fn scale3(v: Vec, k: f64) Vec {
    return .{ v[0] * k, v[1] * k, v[2] * k };
}

/// Pairs the joints of two rigs by role and works out the swings. `src_map` indexes the joints of `src`,
/// `tgt_map` those of `tgt`.
pub fn plan(a: std.mem.Allocator, src: *const Rig, src_map: BoneMap, tgt: *const Rig, tgt_map: BoneMap, opts: Options) PlanError!Plan {
    const nt = tgt.joints();
    const src_of = try a.alloc(i16, nt);
    @memset(src_of, -1);
    const role_of = try a.alloc(?Role, nt);
    @memset(role_of, null);
    var shared: u32 = 0;
    for (Role.all) |r| {
        const tj = tgt_map.joint(r) orelse continue;
        const sj = src_map.joint(r) orelse continue;
        src_of[tj] = @intCast(sj);
        role_of[tj] = r;
        shared += 1;
    }
    if (src_map.joint(.hips) == null or tgt_map.joint(.hips) == null) return error.NoHips;
    if (shared == 0) return error.NoSharedRoles;

    const absolute = try a.alloc(bool, nt);
    const keep = try a.alloc(bool, nt);
    @memset(absolute, false);
    @memset(keep, false);
    for (0..nt) |j| {
        const r = role_of[j] orelse continue;
        absolute[j] = r == .root or r == .hips;
    }
    for (opts.keep) |r| if (tgt_map.joint(r)) |j| {
        if (src_of[j] >= 0 and !absolute[j]) keep[j] = true;
    };

    const swing_q = try a.alloc(Quat, nt);
    for (tgt.order) |j| {
        swing_q[j] = q_id;
        const r = role_of[j] orelse continue;
        if (r == .hips) if (hipsFrame(src, src_map, tgt, tgt_map)) |q| {
            swing_q[j] = q;
            continue;
        };
        var found = false;
        for (r.aims()) |part_name| {
            const ar = aimRole(r, part_name) orelse continue;
            const tc = tgt_map.joint(ar) orelse continue;
            const sc = src_map.joint(ar) orelse continue;
            const dt = unit(sub3(transM(tgt.rest_world[tc]), transM(tgt.rest_world[j])));
            const ds = unit(sub3(transM(src.rest_world[sc]), transM(src.rest_world[@intCast(src_of[j])])));
            if (len3(dt) < 0.5 or len3(ds) < 0.5) continue;
            swing_q[j] = swing(dt, ds);
            found = true;
            break;
        }
        if (!found) {
            if (nearestMapped(tgt, src_of, j)) |pj| swing_q[j] = swing_q[pj];
        }
    }

    var ratio: f64 = 1;
    if (opts.ratio) |x| {
        ratio = x;
    } else if (src.hipsHeight(src_map)) |hs| {
        if (tgt.hipsHeight(tgt_map)) |ht| ratio = ht / hs;
    }
    return .{ .src = src, .tgt = tgt, .src_of = src_of, .absolute = absolute, .keep = keep, .swing_q = swing_q, .ratio = ratio, .shared = shared };
}

/// Where `joint` of `rig` is in model space when the joints of `local` are posed, as three floats.
pub fn jointPosition(rig: *const Rig, local: []const Trs, joint: usize) [3]f32 {
    var rows: [pose_mod.max_joints]Rows = undefined;
    rig.world(local, rows[0..rig.joints()]);
    return .{ rows[joint][3], rows[joint][7], rows[joint][11] };
}
