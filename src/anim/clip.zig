//! A baked skeletal clip and the sampler that reads it.
//!
//! A clip is uniformly sampled: `header.rate` samples per second, each sample holds the local transform
//! of every animated joint group (`kernel.Group`, four joints). Between two samples a group is
//! interpolated with `linear` (normalised lerp for rotations, spherical for the pairs the bake flagged)
//! or `cubic` (Hermite with the tangents the bake stored). Lanes that do not move hold their value.
//!
//!     const clip = try bake(arena, skeleton.rest, joints, duration, channels, .{});
//!     clip.sample(pose, 0.4);                       // all animated joints
//!     const root = clip.sampleJoint(0, 0.4);         // one joint, the same bits
//!
//! The bake picks the lowest rate of `bake_rates` at which the clip stays within `Tolerance` of the source
//! keys and every step key is on a sample, and reports what it kept in `Clip.report`. The clip holds one
//! sample more than its times need, a copy of the last, so that the end of the clip starts an interval
//! and a step channel shows its last key at `duration`.
//!
//! Format. `encode` and `decode` write the clip as a versioned byte string: magic, `version`, `codec`,
//! then the payload of that codec. `Codec.raw` is the uniform samples above. A decoder refuses a version
//! or codec it does not know, so another codec (a compressed one) can replace the payload later.
const std = @import("std");
const det = @import("../det.zig");
const kernel = @import("kernel.zig");
const pose_mod = @import("pose.zig");

pub const Group = kernel.Group;
pub const Vec4 = kernel.Vec4;
pub const GroupMeta = kernel.GroupMeta;
pub const Pose = pose_mod.Pose;
pub const lanes = kernel.lanes;
pub const max_groups = pose_mod.max_groups;

pub const version: u16 = 1;
pub const magic: u32 = 0x4e415845;

pub const Codec = enum(u8) { raw = 0 };

pub const Header = struct {
    version: u16 = version,
    codec: Codec = .raw,
    joints: u16,
    groups: u16,
    samples: u32,
    rate: f32,
    duration: f32,
};

pub const Path = enum { translation, rotation, scale };
pub const Interp = enum { linear, step, cubic };

/// A source channel: keys of one joint's translation, rotation (x y z w) or scale. Cubic channels hold
/// in-tangent, value, out-tangent per key, as glTF does.
pub const RawChannel = struct {
    joint: u16,
    path: Path,
    interp: Interp,
    times: []const f32,
    values: []const f32,
};

pub const Tolerance = struct {
    /// Largest difference of a translation or scale component from the source keys.
    vec: f32 = 1e-4,
    /// Largest distance between the unit quaternions of the source and the clip.
    rot: f32 = 1e-4,
};

/// What the bake kept, measured against the source keys at every segment midpoint and every key time.
pub const Report = struct {
    rate: f32 = 0,
    max_vec: f32 = 0,
    max_rot: f32 = 0,
    pairs: u32 = 0,
    slerp_pairs: u32 = 0,
    within_tolerance: bool = true,
};

pub const Clip = struct {
    header: Header,
    meta: []const GroupMeta,
    /// `samples * meta.len` groups, sample-major.
    samples: []const Group,
    /// The tangent of each sample, scaled by the sample interval, or empty when no group is cubic.
    tangents: []const Group,
    /// Per pair of samples and group, bit l set when lane l of the rotation takes the spherical path;
    /// empty when none does.
    slerp: []const u8,
    /// Group index in the clip of each pose group, 255 when the clip does not animate it.
    lookup: [max_groups]u8,
    report: Report = .{},

    const Loc = struct { i: usize, u: f32 };

    fn locate(c: *const Clip, t: f32) Loc {
        @setFloatMode(.strict);
        const tt = if (t >= 0) @min(t, c.header.duration) else 0;
        const f = tt * c.header.rate;
        const last: usize = c.header.samples - 2;
        var i: usize = @intFromFloat(@min(f, @as(f32, @floatFromInt(last))));
        if (i > last) i = last;
        return .{ .i = i, .u = @min(f - @as(f32, @floatFromInt(i)), 1) };
    }

    inline fn pair(c: *const Clip, loc: Loc, k: usize) struct { a: *const Group, b: *const Group, ta: ?*const Group, tb: ?*const Group, mask: u8 } {
        const ng = c.meta.len;
        const ia = loc.i * ng + k;
        return .{
            .a = &c.samples[ia],
            .b = &c.samples[ia + ng],
            .ta = if (c.tangents.len > 0) &c.tangents[ia] else null,
            .tb = if (c.tangents.len > 0) &c.tangents[ia + ng] else null,
            .mask = if (c.slerp.len > 0) c.slerp[ia] else 0,
        };
    }

    /// Writes the animated joints of the clip at `t` seconds (clamped to the clip) into `pose`.
    pub fn sample(c: *const Clip, pose: Pose, t: f32) void {
        const K = kernel.Kern(Vec4, true);
        const loc = c.locate(t);
        for (c.meta, 0..) |*m, k| {
            const p = c.pair(loc, k);
            K.sampleGroup(m, p.a, p.b, p.ta, p.tb, p.mask, loc.u, &pose.groups[m.pose_group], 0);
        }
    }

    /// The same as `sample` one joint at a time; it gives the same bits.
    pub fn sampleScalar(c: *const Clip, pose: Pose, t: f32) void {
        const loc = c.locate(t);
        for (c.meta, 0..) |*m, k| {
            const p = c.pair(loc, k);
            for (0..lanes) |l| groupLane(m, p.a, p.b, p.ta, p.tb, p.mask, loc.u, &pose.groups[m.pose_group], l);
        }
    }

    /// One joint at `t`, or null when the clip does not animate it. Root motion and sockets read this;
    /// it is the same arithmetic as `sample`, lane by lane.
    pub fn sampleJoint(c: *const Clip, joint: usize, t: f32) ?Pose.JointTrs {
        const k = c.lookup[joint / lanes];
        if (k == 255) return null;
        const loc = c.locate(t);
        const p = c.pair(loc, k);
        var out: Group = undefined;
        const l = joint % lanes;
        groupLane(&c.meta[k], p.a, p.b, p.ta, p.tb, p.mask, loc.u, &out, l);
        const pose: Pose = .{ .groups = @as(*[1]Group, &out) };
        return pose.joint(joint % lanes);
    }
};

pub const empty: Clip = .{
    .header = .{ .joints = 0, .groups = 0, .samples = 0, .rate = 1, .duration = 0 },
    .meta = &.{},
    .samples = &.{},
    .tangents = &.{},
    .slerp = &.{},
    .lookup = @splat(255),
};

noinline fn groupLane(m: *const GroupMeta, a: *const Group, b: *const Group, ta: ?*const Group, tb: ?*const Group, mask: u8, u: f32, out: *Group, lane: usize) void {
    kernel.Kern(f32, true).sampleGroup(m, a, b, ta, tb, mask, u, out, lane);
}

fn rawDefault(path: Path) [4]f64 {
    return switch (path) {
        .rotation => .{ 0, 0, 0, 1 },
        .scale => .{ 1, 1, 1, 0 },
        .translation => .{ 0, 0, 0, 0 },
    };
}

fn normalize64(q: [4]f64) [4]f64 {
    const l = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (l < 1e-20) return .{ 0, 0, 0, 1 };
    return .{ q[0] / l, q[1] / l, q[2] / l, q[3] / l };
}

fn slerp64(a: [4]f64, b0: [4]f64, u: f64) [4]f64 {
    var b = b0;
    var d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
    if (d < 0) {
        for (&b) |*x| x.* = -x.*;
        d = -d;
    }
    if (d > kernel.slerp_dot) {
        var q: [4]f64 = undefined;
        for (0..4) |k| q[k] = a[k] + (b[k] - a[k]) * u;
        return normalize64(q);
    }
    const th = det.acos(@min(d, 1.0));
    const s = det.sin(th);
    const wa = det.sin((1 - u) * th) / s;
    const wb = det.sin(u * th) / s;
    var q: [4]f64 = undefined;
    for (0..4) |k| q[k] = a[k] * wa + b[k] * wb;
    return q;
}

const Seg = struct { i: usize, dt: f64, u: f64 };

fn segment(times: []const f32, t: f64) Seg {
    var lo: usize = 0;
    var hi: usize = times.len - 1;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (@as(f64, times[mid]) <= t) lo = mid else hi = mid;
    }
    const dt: f64 = @as(f64, times[lo + 1]) - @as(f64, times[lo]);
    const u = if (dt > 1e-9) (t - times[lo]) / dt else 0;
    return .{ .i = lo, .dt = dt, .u = u };
}

fn key(ch: RawChannel, i: usize, k: usize, off: usize) f64 {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    const stride: usize = if (ch.interp == .cubic) comps * 3 else comps;
    return ch.values[i * stride + off + k];
}

/// The channel at `t` in double precision, with glTF's rules: the first key before the first time, the
/// last key after the last, spherical interpolation of linear rotations, Hermite for cubic ones.
pub fn evalRaw(ch: RawChannel, t: f64) [4]f64 {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    var out = rawDefault(ch.path);
    const n = ch.times.len;
    if (n == 0) return out;
    const voff: usize = if (ch.interp == .cubic) comps else 0;
    if (n == 1 or t <= ch.times[0] or t >= ch.times[n - 1]) {
        const i: usize = if (n == 1 or t <= ch.times[0]) 0 else n - 1;
        for (0..comps) |k| out[k] = key(ch, i, k, voff);
        return out;
    }
    const sp = segment(ch.times, t);
    switch (ch.interp) {
        .step => for (0..comps) |k| {
            out[k] = key(ch, sp.i, k, voff);
        },
        .linear => {
            if (ch.path == .rotation) {
                var a: [4]f64 = undefined;
                var b: [4]f64 = undefined;
                for (0..4) |k| {
                    a[k] = key(ch, sp.i, k, 0);
                    b[k] = key(ch, sp.i + 1, k, 0);
                }
                return slerp64(a, b, sp.u);
            }
            for (0..comps) |k| {
                const a = key(ch, sp.i, k, 0);
                out[k] = a + (key(ch, sp.i + 1, k, 0) - a) * sp.u;
            }
        },
        .cubic => {
            const u = sp.u;
            const uu = u * u;
            const uuu = uu * u;
            for (0..comps) |k| {
                const p0 = key(ch, sp.i, k, comps);
                const m0 = key(ch, sp.i, k, comps * 2);
                const p1 = key(ch, sp.i + 1, k, comps);
                const m1 = key(ch, sp.i + 1, k, 0);
                out[k] = (2 * uuu - 3 * uu + 1) * p0 + (uuu - 2 * uu + u) * sp.dt * m0 + (-2 * uuu + 3 * uu) * p1 + (uuu - uu) * sp.dt * m1;
            }
            if (ch.path == .rotation) return normalize64(out);
        },
    }
    return out;
}

fn derivRaw(ch: RawChannel, t: f64) [4]f64 {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    var d: [4]f64 = .{ 0, 0, 0, 0 };
    const n = ch.times.len;
    if (n < 2 or t <= ch.times[0] or t >= ch.times[n - 1]) return d;
    const sp = segment(ch.times, t);
    const u = sp.u;
    const uu = u * u;
    var v: [4]f64 = .{ 0, 0, 0, 0 };
    for (0..comps) |k| {
        const p0 = key(ch, sp.i, k, comps);
        const m0 = key(ch, sp.i, k, comps * 2);
        const p1 = key(ch, sp.i + 1, k, comps);
        const m1 = key(ch, sp.i + 1, k, 0);
        v[k] = (2 * uu * u - 3 * uu + 1) * p0 + (uu * u - 2 * uu + u) * sp.dt * m0 + (-2 * uu * u + 3 * uu) * p1 + (uu * u - uu) * sp.dt * m1;
        d[k] = ((6 * uu - 6 * u) * p0 + (-6 * uu + 6 * u) * p1) / sp.dt + (3 * uu - 4 * u + 1) * m0 + (3 * uu - 2 * u) * m1;
    }
    if (ch.path != .rotation) return d;
    const l = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2] + v[3] * v[3]);
    const q = normalize64(v);
    const qd = q[0] * d[0] + q[1] * d[1] + q[2] * d[2] + q[3] * d[3];
    for (0..4) |k| d[k] = (d[k] - q[k] * qd) / l;
    return d;
}

const Kind = enum { constant, step, linear, cubic };

const LaneInfo = struct {
    ch: [3]?u32 = .{ null, null, null },
    kind: [3]Kind = .{ .constant, .constant, .constant },
};

pub const bake_rates = [_]f32{ 24, 30, 48, 60, 90, 120, 240 };

fn attrOf(p: Path) usize {
    return switch (p) {
        .rotation => 0,
        .translation => 1,
        .scale => 2,
    };
}

fn restValue(rest: []const Group, joint: usize, attr: usize) [4]f64 {
    return getLaneValue(&rest[joint / lanes], attr, joint % lanes);
}

fn setLaneValue(g: *Group, attr: usize, l: usize, v: [4]f64) void {
    switch (attr) {
        0 => for (0..4) |k| kernel.laneSet(&g.r[k], l, @floatCast(v[k])),
        1 => for (0..3) |k| kernel.laneSet(&g.t[k], l, @floatCast(v[k])),
        else => for (0..3) |k| kernel.laneSet(&g.s[k], l, @floatCast(v[k])),
    }
}

fn getLaneValue(g: *const Group, attr: usize, l: usize) [4]f64 {
    const lg = kernel.laneGet;
    return switch (attr) {
        0 => .{ lg(g.r[0], l), lg(g.r[1], l), lg(g.r[2], l), lg(g.r[3], l) },
        1 => .{ lg(g.t[0], l), lg(g.t[1], l), lg(g.t[2], l), 0 },
        else => .{ lg(g.s[0], l), lg(g.s[1], l), lg(g.s[2], l), 0 },
    };
}

const Source = struct {
    joints: usize,
    rest: []const Group,
    duration: f32,
    raw: []const RawChannel,
    info: []const LaneInfo,

    fn value(s: *const Source, joint: usize, attr: usize, t: f64) [4]f64 {
        if (s.info[joint].ch[attr]) |ci| return evalRaw(s.raw[ci], t);
        return restValue(s.rest, joint, attr);
    }
};

fn bakeAt(alloc: std.mem.Allocator, src: *const Source, rate: f32, groups: []const u16) !Clip {
    const duration = src.duration;
    const ns_real: usize = @max(2, @as(usize, @intFromFloat(@ceil(@as(f64, duration) * rate - 1e-6))) + 1);
    const ns = ns_real + 1;
    const ng = groups.len;
    const samples = try alloc.alloc(Group, ns * ng);
    var any_cubic = false;
    const meta = try alloc.alloc(GroupMeta, ng);
    var lookup: [max_groups]u8 = @splat(255);
    for (groups, 0..) |pg, k| {
        lookup[pg] = @intCast(k);
        meta[k] = .{ .pose_group = pg, .mode = .{ .linear, .linear, .linear }, .live = .{ @splat(0), @splat(0), @splat(0) } };
        for (0..3) |attr| {
            var n_lin: u32 = 0;
            var n_cub: u32 = 0;
            for (0..lanes) |l| {
                const j = @as(usize, pg) * lanes + l;
                if (j >= src.joints) continue;
                switch (src.info[j].kind[attr]) {
                    .linear => n_lin += 1,
                    .cubic => n_cub += 1,
                    else => {},
                }
            }
            const cubic = n_cub > 0 and n_lin == 0;
            if (cubic) any_cubic = true;
            meta[k].mode[attr] = if (cubic) .cubic else .linear;
            for (0..lanes) |l| {
                const j = @as(usize, pg) * lanes + l;
                const live = j < src.joints and (src.info[j].kind[attr] == .linear or src.info[j].kind[attr] == .cubic);
                kernel.laneSet(&meta[k].live[attr], l, if (live) 1 else 0);
            }
        }
    }
    const tangents: []Group = if (any_cubic) try alloc.alloc(Group, ns * ng) else &.{};
    if (any_cubic) @memset(tangents, std.mem.zeroes(Group));
    const inv_rate: f64 = 1.0 / @as(f64, rate);
    var prev_rot: [max_groups * lanes][4]f64 = undefined;
    for (0..ns_real) |si| {
        const t = @min(@as(f64, @floatFromInt(si)) * inv_rate, @as(f64, duration));
        for (groups, 0..) |pg, k| {
            const g = &samples[si * ng + k];
            g.* = src.rest[pg];
            for (0..lanes) |l| {
                const j = @as(usize, pg) * lanes + l;
                if (j >= src.joints) continue;
                for (0..3) |attr| {
                    var v = src.value(j, attr, t);
                    var sign: f64 = 1;
                    if (attr == 0) {
                        v = normalize64(v);
                        if (si > 0) {
                            const p = prev_rot[j];
                            if (v[0] * p[0] + v[1] * p[1] + v[2] * p[2] + v[3] * p[3] < 0) {
                                sign = -1;
                                for (&v) |*x| x.* = -x.*;
                            }
                        }
                        prev_rot[j] = v;
                    }
                    setLaneValue(g, attr, l, v);
                    if (any_cubic and src.info[j].kind[attr] == .cubic and meta[k].mode[attr] == .cubic) {
                        var d = derivRaw(src.raw[src.info[j].ch[attr].?], t);
                        for (&d) |*x| x.* *= inv_rate * sign;
                        setLaneValue(&tangents[si * ng + k], attr, l, d);
                    }
                }
            }
        }
    }
    for (0..ng) |k| {
        samples[ns_real * ng + k] = samples[(ns_real - 1) * ng + k];
        if (any_cubic) tangents[ns_real * ng + k] = tangents[(ns_real - 1) * ng + k];
    }
    var slerp: []u8 = &.{};
    var slerp_pairs: u32 = 0;
    var pairs: u32 = 0;
    {
        var masks = try alloc.alloc(u8, (ns - 1) * ng);
        @memset(masks, 0);
        for (0..ns - 1) |si| for (0..ng) |k| {
            if (meta[k].mode[0] != .linear) continue;
            for (0..lanes) |l| {
                if (kernel.laneGet(meta[k].live[0], l) == 0) continue;
                const a = getLaneValue(&samples[si * ng + k], 0, l);
                const b = getLaneValue(&samples[(si + 1) * ng + k], 0, l);
                const d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
                pairs += 1;
                if (d <= kernel.slerp_dot) {
                    masks[si * ng + k] |= @as(u8, 1) << @intCast(l);
                    slerp_pairs += 1;
                }
            }
        };
        if (slerp_pairs > 0) slerp = masks else alloc.free(masks);
    }
    return .{
        .header = .{ .joints = @intCast(src.joints), .groups = @intCast(ng), .samples = @intCast(ns), .rate = rate, .duration = duration },
        .meta = meta,
        .samples = samples,
        .tangents = tangents,
        .slerp = slerp,
        .lookup = lookup,
        .report = .{ .rate = rate, .pairs = pairs, .slerp_pairs = slerp_pairs },
    };
}

fn chordError(a: [4]f64, b: [4]f64) f64 {
    var d: f64 = 0;
    for (0..4) |k| d += a[k] * b[k];
    const s: f64 = if (d < 0) -1 else 1;
    var e: f64 = 0;
    for (0..4) |k| e += (a[k] - s * b[k]) * (a[k] - s * b[k]);
    return @sqrt(e);
}

fn measure(src: *const Source, clip: *const Clip) Report {
    var rep = clip.report;
    const rate: f64 = clip.header.rate;
    const ns: usize = clip.header.samples;
    const dur: f64 = src.duration;
    for (src.raw) |ch| {
        if (ch.interp == .step or src.info[ch.joint].ch[attrOf(ch.path)] == null) continue;
        const joint: usize = ch.joint;
        const attr = attrOf(ch.path);
        const check = struct {
            fn at(s: *const Source, c: *const Clip, chan: RawChannel, j: usize, a: usize, t: f64, r: *Report) void {
                const want = evalRaw(chan, t);
                const jt = c.sampleJoint(j, @floatCast(t)) orelse return;
                if (a == 0) {
                    const got: [4]f64 = .{ jt.r[0], jt.r[1], jt.r[2], jt.r[3] };
                    r.max_rot = @max(r.max_rot, @as(f32, @floatCast(chordError(want, got))));
                } else {
                    const v = if (a == 1) jt.t else jt.s;
                    var e: f64 = 0;
                    for (0..3) |k| e = @max(e, @abs(want[k] - v[k]));
                    r.max_vec = @max(r.max_vec, @as(f32, @floatCast(e)));
                }
                _ = s;
            }
        };
        for (0..ns - 1) |i| {
            const t = @min((@as(f64, @floatFromInt(i)) + 0.5) / rate, dur);
            check.at(src, clip, ch, joint, attr, t, &rep);
        }
        for (ch.times) |tk| check.at(src, clip, ch, joint, attr, @min(@as(f64, tk), dur), &rep);
    }
    return rep;
}

fn stepsAligned(src: *const Source, rate: f32) bool {
    for (src.raw) |ch| {
        if (ch.interp != .step) continue;
        for (ch.times) |tk| {
            const f = @as(f64, tk) * rate;
            if (@abs(f - @round(f)) > 1e-3) return false;
        }
    }
    return true;
}

/// Bakes the source channels of a clip of `joints` joints, whose rest pose is `rest`, into a sampled
/// clip. Channels of the same joint and path: the last one wins. All memory comes from `alloc`, which
/// should be an arena that lives as long as the clip.
pub fn bake(alloc: std.mem.Allocator, rest: []const Group, joints: usize, duration: f32, raw: []const RawChannel, tol: Tolerance) std.mem.Allocator.Error!Clip {
    var scratch_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    const info = try scratch.alloc(LaneInfo, joints);
    @memset(info, .{});
    for (raw, 0..) |ch, ci| {
        if (ch.joint >= joints or ch.times.len == 0) continue;
        const a = attrOf(ch.path);
        info[ch.joint].ch[a] = @intCast(ci);
        info[ch.joint].kind[a] = if (ch.times.len < 2) .constant else switch (ch.interp) {
            .step => .step,
            .linear => .linear,
            .cubic => .cubic,
        };
    }
    var group_used: [max_groups]bool = @splat(false);
    for (info, 0..) |li, j| {
        if (li.ch[0] != null or li.ch[1] != null or li.ch[2] != null) group_used[j / lanes] = true;
    }
    var groups: std.ArrayList(u16) = .empty;
    for (group_used, 0..) |u, g| if (u) try groups.append(scratch, @intCast(g));
    const src: Source = .{ .joints = joints, .rest = rest, .duration = duration, .raw = raw, .info = info };

    var best: ?Clip = null;
    for (bake_rates) |rate| {
        var c = try bakeAt(scratch, &src, rate, groups.items);
        c.report = measure(&src, &c);
        const ok = c.report.max_vec <= tol.vec and c.report.max_rot <= tol.rot and stepsAligned(&src, rate);
        c.report.within_tolerance = ok;
        if (ok) {
            best = c;
            break;
        }
        if (best == null or c.report.max_rot + c.report.max_vec < best.?.report.max_rot + best.?.report.max_vec) best = c;
    }
    return clone(alloc, best.?);
}

fn clone(alloc: std.mem.Allocator, c: Clip) std.mem.Allocator.Error!Clip {
    var out = c;
    out.meta = try alloc.dupe(GroupMeta, c.meta);
    out.samples = try alloc.dupe(Group, c.samples);
    out.tangents = if (c.tangents.len > 0) try alloc.dupe(Group, c.tangents) else &.{};
    out.slerp = if (c.slerp.len > 0) try alloc.dupe(u8, c.slerp) else &.{};
    return out;
}

pub const DecodeError = error{ BadMagic, UnsupportedVersion, UnsupportedCodec, Truncated, OutOfMemory };

fn putBytes(list: *std.ArrayList(u8), alloc: std.mem.Allocator, v: anytype) !void {
    try list.appendSlice(alloc, std.mem.sliceAsBytes(v));
}

/// The clip as bytes (little-endian, the byte order of every target the engine supports).
pub fn encode(alloc: std.mem.Allocator, c: *const Clip) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const h = c.header;
    const fixed = [_]u32{ magic, @as(u32, h.version) | (@as(u32, @backingInt(h.codec)) << 16), @as(u32, h.joints) | (@as(u32, h.groups) << 16), h.samples, @bitCast(h.rate), @bitCast(h.duration), @intFromBool(c.tangents.len > 0), @intFromBool(c.slerp.len > 0) };
    try putBytes(&out, alloc, &fixed);
    for (c.meta) |m| {
        const mh = [_]u32{ m.pose_group, @backingInt(m.mode[0]) | (@as(u32, @backingInt(m.mode[1])) << 8) | (@as(u32, @backingInt(m.mode[2])) << 16) };
        try putBytes(&out, alloc, &mh);
        for (m.live) |v| {
            const a: [4]f32 = v;
            try putBytes(&out, alloc, &a);
        }
    }
    for (c.samples) |*g| try putBytes(&out, alloc, &g.toFloats());
    for (c.tangents) |*g| try putBytes(&out, alloc, &g.toFloats());
    try putBytes(&out, alloc, c.slerp);
    return out.items;
}

fn readGroup(bytes: []const u8, p: *usize) DecodeError!Group {
    const n = Group.floats * 4;
    if (p.* + n > bytes.len) return error.Truncated;
    var f: [Group.floats]f32 = undefined;
    @memcpy(std.mem.sliceAsBytes(&f), bytes[p.*..][0..n]);
    p.* += n;
    return Group.fromFloats(&f);
}

pub fn decode(alloc: std.mem.Allocator, bytes: []const u8) DecodeError!Clip {
    var p: usize = 0;
    const Rd = struct {
        fn take(b: []const u8, pos: *usize, n: usize) DecodeError![]const u8 {
            if (pos.* + n > b.len) return error.Truncated;
            defer pos.* += n;
            return b[pos.*..][0..n];
        }
        fn u32_(b: []const u8, pos: *usize) DecodeError!u32 {
            return std.mem.readInt(u32, (try take(b, pos, 4))[0..4], .little);
        }
    };
    if (try Rd.u32_(bytes, &p) != magic) return error.BadMagic;
    const vc = try Rd.u32_(bytes, &p);
    if (vc & 0xffff != version) return error.UnsupportedVersion;
    if (vc >> 16 != @backingInt(Codec.raw)) return error.UnsupportedCodec;
    const jg = try Rd.u32_(bytes, &p);
    const ns = try Rd.u32_(bytes, &p);
    const rate: f32 = @bitCast(try Rd.u32_(bytes, &p));
    const duration: f32 = @bitCast(try Rd.u32_(bytes, &p));
    const has_tan = try Rd.u32_(bytes, &p) != 0;
    const has_slerp = try Rd.u32_(bytes, &p) != 0;
    const ng: usize = jg >> 16;
    if (ns < 2 or ng > max_groups) return error.Truncated;
    const meta = try alloc.alloc(GroupMeta, ng);
    var lookup: [max_groups]u8 = @splat(255);
    for (meta, 0..) |*m, k| {
        const pg = try Rd.u32_(bytes, &p);
        const modes = try Rd.u32_(bytes, &p);
        if (pg >= max_groups) return error.Truncated;
        m.pose_group = @intCast(pg);
        lookup[pg] = @intCast(k);
        for (0..3) |a| m.mode[a] = if ((modes >> @intCast(8 * a)) & 0xff == 0) .linear else .cubic;
        for (0..3) |a| {
            const raw = try Rd.take(bytes, &p, 16);
            var v: [4]f32 = undefined;
            @memcpy(std.mem.asBytes(&v), raw);
            m.live[a] = v;
        }
    }
    const n = @as(usize, ns) * ng;
    const samples = try alloc.alloc(Group, n);
    for (samples) |*g| g.* = try readGroup(bytes, &p);
    var tangents: []Group = &.{};
    if (has_tan) {
        tangents = try alloc.alloc(Group, n);
        for (tangents) |*g| g.* = try readGroup(bytes, &p);
    }
    var slerp: []u8 = &.{};
    if (has_slerp) {
        slerp = try alloc.alloc(u8, (ns - 1) * ng);
        @memcpy(slerp, try Rd.take(bytes, &p, slerp.len));
    }
    return .{
        .header = .{ .joints = @intCast(jg & 0xffff), .groups = @intCast(ng), .samples = ns, .rate = rate, .duration = duration },
        .meta = meta,
        .samples = samples,
        .tangents = tangents,
        .slerp = slerp,
        .lookup = lookup,
    };
}
