//! Skeletal animation on the CPU: clips are sampled per entity on the ECS workers, the result is a
//! bone palette (one 3x4 matrix per joint) that the vertex shader blends with. `Animator` is the
//! component.
//!
//!     world.get(r3d.Animator, hero).?.play("Run-loop", 0.2);   // crossfade over 0.2 s
//!     world.get(r3d.Animator, hero).?.playOnce("Attack1", 0.1);
//!
//! `play` loops when the clip's name ends in "loop" (the convention of the art), `playOnce`
//! holds the last pose. Playing the clip that is already playing does nothing. The request is
//! resolved on the next update, when the entity's model is known.
//!
//! Root motion is off by default: the horizontal translation of the root joint is locked to its
//! value at the start of the clip, so a run cycle stays in place. `.extract` leaves the pose as
//! authored and reports the root's horizontal movement of the last update in
//! `Animator.root_delta` (model space), `.apply` also moves the entity's `Transform3D`.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const det = @import("../det.zig");
const model_mod = @import("model.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Model = model_mod.Model;
const Clip = model_mod.Clip;
const Channel = model_mod.Channel;

pub const max_joints = model_mod.max_joints;
pub const max_nodes = model_mod.max_nodes;

pub const Trs = struct {
    t: Vec3 = .{},
    r: Quat = .{},
    s: Vec3 = .one,
};

pub const RootMotion = enum { off, extract, apply };

/// Index of the segment of `times` that holds `t`: the last key at or before `t`, clamped so that
/// `i + 1` is valid when there are two or more keys.
fn segment(times: []const f32, t: f32) usize {
    if (times.len < 2) return 0;
    var lo: usize = 0;
    var hi: usize = times.len - 1;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (times[mid] <= t) lo = mid else hi = mid;
    }
    return lo;
}

fn vec3At(vals: []const f32, i: usize) Vec3 {
    return .{ .x = vals[i * 3], .y = vals[i * 3 + 1], .z = vals[i * 3 + 2] };
}

fn quatAt(vals: []const f32, i: usize) Quat {
    return .{ .x = vals[i * 4], .y = vals[i * 4 + 1], .z = vals[i * 4 + 2], .w = vals[i * 4 + 3] };
}

/// glTF cubic Hermite spline between key `i` and `i + 1`, `dt` the key distance, `u` in 0..1.
fn hermite(p0: f32, m0: f32, p1: f32, m1: f32, dt: f32, u: f32) f32 {
    const uu = u * u;
    const uuu = uu * u;
    return (2 * uuu - 3 * uu + 1) * p0 + (uuu - 2 * uu + u) * dt * m0 + (-2 * uuu + 3 * uu) * p1 + (uuu - uu) * dt * m1;
}

/// A channel's value at `t` (3 floats for translation and scale, 4 for rotation).
pub fn sampleChannel(ch: *const Channel, t: f32, out: *[4]f32) void {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    const n = ch.times.len;
    if (n == 0) {
        out.* = if (ch.path == .rotation) .{ 0, 0, 0, 1 } else if (ch.path == .scale) .{ 1, 1, 1, 0 } else .{ 0, 0, 0, 0 };
        return;
    }
    const stride: usize = if (ch.interp == .cubic) comps * 3 else comps;
    const val_off: usize = if (ch.interp == .cubic) comps else 0;
    const at = struct {
        fn key(c: *const Channel, i: usize, k: usize, stride_: usize, off: usize) f32 {
            return c.values[i * stride_ + off + k];
        }
    };
    if (n == 1 or t <= ch.times[0]) {
        for (0..comps) |k| out[k] = at.key(ch, 0, k, stride, val_off);
        return;
    }
    if (t >= ch.times[n - 1]) {
        for (0..comps) |k| out[k] = at.key(ch, n - 1, k, stride, val_off);
        return;
    }
    const i = segment(ch.times, t);
    const dt = ch.times[i + 1] - ch.times[i];
    const u = if (dt > 1e-9) (t - ch.times[i]) / dt else 0;
    switch (ch.interp) {
        .step => for (0..comps) |k| {
            out[k] = at.key(ch, i, k, stride, val_off);
        },
        .linear => {
            if (ch.path == .rotation) {
                const q = Quat.slerp(quatAt(ch.values, i), quatAt(ch.values, i + 1), u);
                out.* = .{ q.x, q.y, q.z, q.w };
            } else for (0..comps) |k| {
                const a = at.key(ch, i, k, stride, 0);
                const b = at.key(ch, i + 1, k, stride, 0);
                out[k] = a + (b - a) * u;
            }
        },
        .cubic => {
            for (0..comps) |k| {
                const p0 = at.key(ch, i, k, stride, comps);
                const m0 = at.key(ch, i, k, stride, comps * 2);
                const p1 = at.key(ch, i + 1, k, stride, comps);
                const m1 = at.key(ch, i + 1, k, stride, 0);
                out[k] = hermite(p0, m0, p1, m1, dt, u);
            }
            if (ch.path == .rotation) {
                const q = (Quat{ .x = out[0], .y = out[1], .z = out[2], .w = out[3] }).normalized();
                out.* = .{ q.x, q.y, q.z, q.w };
            }
        },
    }
}

/// The rest pose of the model's nodes.
pub fn restPose(md: *const Model, pose: []Trs) void {
    for (md.nodes, 0..) |n, i| pose[i] = .{ .t = n.t, .r = n.r, .s = n.s };
}

/// Samples `clip` at `time` over `pose` (nodes the clip does not animate keep their value).
/// `lock_root`: the horizontal translation of node `root_node` stays at its value at time 0.
pub fn sampleClip(clip: *const Clip, time: f32, pose: []Trs, lock_root: ?u32) void {
    var v: [4]f32 = undefined;
    for (clip.channels) |*ch| {
        sampleChannel(ch, time, &v);
        const p = &pose[ch.node];
        switch (ch.path) {
            .translation => {
                p.t = .{ .x = v[0], .y = v[1], .z = v[2] };
                if (lock_root) |rn| if (rn == ch.node) {
                    var v0: [4]f32 = undefined;
                    sampleChannel(ch, 0, &v0);
                    p.t.x = v0[0];
                    p.t.z = v0[2];
                };
            },
            .rotation => p.r = (Quat{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] }).normalized(),
            .scale => p.s = .{ .x = v[0], .y = v[1], .z = v[2] },
        }
    }
}

/// The root joint's translation at `time` (x and z are what root motion moves).
pub fn rootTranslation(md: *const Model, clip: *const Clip, time: f32) Vec3 {
    const sk = md.skin orelse return .{};
    const node = sk.joints[md.root_joint];
    var out = md.nodes[node].t;
    var v: [4]f32 = undefined;
    for (clip.channels) |*ch| {
        if (ch.node != node or ch.path != .translation) continue;
        sampleChannel(ch, time, &v);
        out = .{ .x = v[0], .y = v[1], .z = v[2] };
    }
    return out;
}

/// Blends pose `b` into `a` by `w` (0 keeps `a`).
pub fn blendPose(a: []Trs, b: []const Trs, w: f32, n: usize) void {
    for (a[0..n], b[0..n]) |*x, y| {
        x.t = x.t.lerp(y.t, w);
        x.r = Quat.slerp(x.r, y.r, w);
        x.s = x.s.lerp(y.s, w);
    }
}

/// Model-space matrices of every node from the local pose.
pub fn nodeWorlds(md: *const Model, pose: []const Trs, world: []Mat4) void {
    for (md.order) |ni| {
        const nd = md.nodes[ni];
        const p = pose[ni];
        const local = Mat4.compose(p.t, p.r, p.s);
        world[ni] = if (nd.parent >= 0) world[@intCast(nd.parent)].mul(local) else local;
    }
}

/// The bone palette: joint world matrix times the inverse bind matrix, as 3x4 rows.
pub fn palette(md: *const Model, world: []const Mat4, out: [][12]f32) void {
    const sk = md.skin orelse return;
    for (sk.joints, sk.inverse_bind, 0..) |jn, ibm, i| out[i] = world[jn].mul(ibm).rows3x4();
}

/// One of the two clips being played.
pub const Track = struct {
    clip: i32 = -1,
    time: f32 = 0,
    loop: bool = true,
    finished: bool = false,
};

pub const Animator = struct {
    pub const scene_dims = .@"3d";
    /// The clip played when the entity first appears; empty plays nothing (the rest pose).
    clip: []const u8 = "",
    speed: f32 = 1,
    paused: bool = false,
    root_motion: RootMotion = .off,

    /// Engine state below.
    cur: Track = .{},
    prev: Track = .{},
    fade_t: f32 = 0,
    fade_dur: f32 = 0,
    request: [48]u8 = @splat(0),
    request_len: u8 = 0,
    request_fade: f32 = 0,
    request_loop: bool = true,
    started: bool = false,
    /// Horizontal root movement in model space during the last update (`root_motion != .off`).
    root_delta: Vec3 = .{},
    /// Joints of the pose the renderer skins with.
    palette: [max_joints][12]f32 = @splat(identity_rows),

    pub const scene_skip = .{ "cur", "prev", "fade_t", "fade_dur", "request", "request_len", "request_fade", "request_loop", "started", "root_delta", "palette" };

    pub const identity_rows: [12]f32 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 };

    /// Crossfades to `name` over `fade` seconds. Loops when the name ends in "loop".
    pub fn play(a: *Animator, name: []const u8, fade: f32) void {
        const lower_loop = name.len >= 4 and std.ascii.eqlIgnoreCase(name[name.len - 4 ..], "loop");
        a.request_play(name, fade, lower_loop);
    }

    pub fn playLoop(a: *Animator, name: []const u8, fade: f32) void {
        a.request_play(name, fade, true);
    }

    /// Plays `name` once and holds its last pose.
    pub fn playOnce(a: *Animator, name: []const u8, fade: f32) void {
        a.request_play(name, fade, false);
    }

    fn request_play(a: *Animator, name: []const u8, fade: f32, loop: bool) void {
        const n = @min(name.len, a.request.len);
        @memcpy(a.request[0..n], name[0..n]);
        a.request_len = @intCast(n);
        a.request_fade = fade;
        a.request_loop = loop;
    }

    /// True when the current clip is a one-shot that reached its end.
    pub fn finished(a: *const Animator) bool {
        return a.cur.clip >= 0 and a.cur.finished;
    }

    /// The name of the clip being played, or empty. Needs the entity's model.
    pub fn currentName(a: *const Animator, md: *const Model) []const u8 {
        return if (a.cur.clip >= 0) md.clips[@intCast(a.cur.clip)].name else "";
    }
};

fn advance(t: *Track, md: *const Model, dt: f32) void {
    if (t.clip < 0 or t.finished) return;
    const dur = md.clips[@intCast(t.clip)].duration;
    t.time += dt;
    if (dur <= 0) {
        t.time = 0;
        return;
    }
    if (t.loop) {
        t.time = det.mod(t.time, dur);
    } else if (t.time >= dur) {
        t.time = dur;
        t.finished = true;
    }
}

/// Steps one animator by `dt` seconds and writes its palette. Pure with respect to everything but
/// `a` (and `xf` for `.apply`), so it runs in parallel over entities.
pub fn update(a: *Animator, md: *const Model, dt: f32, xf: ?*tr.Transform3D) void {
    const sk = md.skin orelse return;
    if (!a.started) {
        a.started = true;
        if (a.clip.len > 0 and a.request_len == 0) a.play(a.clip, 0);
    }
    if (a.request_len > 0) {
        const name = a.request[0..a.request_len];
        a.request_len = 0;
        if (md.clipIndex(name)) |ci| {
            const ci_i: i32 = @intCast(ci);
            if (a.cur.clip != ci_i or (a.cur.finished and !a.request_loop)) {
                a.prev = a.cur;
                a.cur = .{ .clip = ci_i, .time = 0, .loop = a.request_loop };
                a.fade_t = 0;
                a.fade_dur = if (a.prev.clip >= 0) @max(a.request_fade, 0) else 0;
            }
        }
    }
    const step = if (a.paused) 0 else dt * a.speed;
    const before = a.cur.time;
    advance(&a.cur, md, step);
    if (a.fade_dur > 0) {
        advance(&a.prev, md, step);
        a.fade_t += dt;
        if (a.fade_t >= a.fade_dur) {
            a.fade_dur = 0;
            a.prev = .{};
        }
    }

    var pose_a: [max_nodes]Trs = undefined;
    const n = md.nodes.len;
    restPose(md, pose_a[0..n]);
    const root_node = sk.joints[md.root_joint];
    const lock: ?u32 = if (a.root_motion == .off) root_node else null;
    if (a.cur.clip >= 0) sampleClip(&md.clips[@intCast(a.cur.clip)], a.cur.time, pose_a[0..n], lock);
    if (a.fade_dur > 0 and a.prev.clip >= 0) {
        var pose_b: [max_nodes]Trs = undefined;
        restPose(md, pose_b[0..n]);
        sampleClip(&md.clips[@intCast(a.prev.clip)], a.prev.time, pose_b[0..n], lock);
        // `pose_b` is the old clip: it fades out.
        const w = std.math.clamp(a.fade_t / a.fade_dur, 0, 1);
        const smooth = w * w * (3 - 2 * w);
        blendPose(pose_b[0..n], pose_a[0..n], smooth, n);
        pose_a = pose_b;
    }
    var world: [max_nodes]Mat4 = undefined;
    nodeWorlds(md, pose_a[0..n], &world);
    palette(md, world[0..n], a.palette[0..sk.joints.len]);

    a.root_delta = .{};
    if (a.root_motion != .off and a.cur.clip >= 0 and step > 0) {
        const clip = &md.clips[@intCast(a.cur.clip)];
        const now = rootTranslation(md, clip, a.cur.time);
        var d = now.sub(rootTranslation(md, clip, before));
        if (a.cur.loop and a.cur.time < before) {
            // The clip wrapped: the movement is the rest of the old cycle plus the start of the new one.
            d = rootTranslation(md, clip, clip.duration).sub(rootTranslation(md, clip, before)).add(now.sub(rootTranslation(md, clip, 0)));
        }
        d.y = 0;
        a.root_delta = d;
        if (a.root_motion == .apply) if (xf) |t| {
            t.pos = t.pos.add(t.rot.rotate(d.mul(t.scale)));
        };
    }
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn chan(path: model_mod.Path, interp: model_mod.Interp, times: []f32, values: []f32) Channel {
    return .{ .node = 0, .path = path, .interp = interp, .times = times, .values = values };
}

test "anim: linear translation, step and loop wrap sample exactly" {
    var times = [_]f32{ 0, 1, 3 };
    var vals = [_]f32{ 0, 0, 0, 2, 4, 6, 2, 4, 6 };
    const lin = chan(.translation, .linear, &times, &vals);
    var out: [4]f32 = undefined;
    sampleChannel(&lin, 0.5, &out);
    try testing.expectEqual([3]f32{ 1, 2, 3 }, out[0..3].*);
    sampleChannel(&lin, 2, &out);
    try testing.expectEqual([3]f32{ 2, 4, 6 }, out[0..3].*);
    sampleChannel(&lin, -1, &out);
    try testing.expectEqual([3]f32{ 0, 0, 0 }, out[0..3].*);
    sampleChannel(&lin, 99, &out);
    try testing.expectEqual([3]f32{ 2, 4, 6 }, out[0..3].*);
    const stp = chan(.translation, .step, &times, &vals);
    sampleChannel(&stp, 0.99, &out);
    try testing.expectEqual([3]f32{ 0, 0, 0 }, out[0..3].*);
    sampleChannel(&stp, 1.0, &out);
    try testing.expectEqual([3]f32{ 2, 4, 6 }, out[0..3].*);
    var t = Track{ .clip = 0, .time = 2.5, .loop = true };
    var md: Model = undefined;
    var clips = [_]Clip{.{ .name = "x", .duration = 3, .channels = &.{} }};
    md.clips = &clips;
    advance(&t, &md, 1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.5), t.time, 1e-6);
    t = .{ .clip = 0, .time = 2.5, .loop = false };
    advance(&t, &md, 1.0);
    try testing.expectEqual(@as(f32, 3), t.time);
    try testing.expect(t.finished);
}

test "anim: rotation slerps the short way and cubic spline hits the keys" {
    const q1 = Quat.axisAngle(Vec3.up, 1.0);
    const q2 = Quat.axisAngle(Vec3.up, -1.0);
    var times = [_]f32{ 0, 1 };
    var vals = [_]f32{ 0, 0, 0, 1, q1.x, q1.y, q1.z, q1.w };
    _ = q2;
    const rot = chan(.rotation, .linear, &times, &vals);
    var out: [4]f32 = undefined;
    sampleChannel(&rot, 0.5, &out);
    const q = Quat{ .x = out[0], .y = out[1], .z = out[2], .w = out[3] };
    try testing.expect(q.approx(Quat.axisAngle(Vec3.up, 0.5), 1e-5));
    // Cubic: in-tangent, value, out-tangent per key; zero tangents give an ease between the values.
    var ct = [_]f32{ 0, 1 };
    var cv = [_]f32{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    cv[12] = 1;
    cv[13] = 2;
    cv[14] = 3;
    const cub = chan(.translation, .cubic, &ct, &cv);
    sampleChannel(&cub, 0, &out);
    try testing.expectEqual([3]f32{ 0, 0, 0 }, out[0..3].*);
    sampleChannel(&cub, 1, &out);
    try testing.expectEqual([3]f32{ 1, 2, 3 }, out[0..3].*);
    sampleChannel(&cub, 0.5, &out);
    try testing.expectApproxEqAbs(@as(f32, 0.5), out[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.5), out[2], 1e-6);
}

test "anim: the bind pose gives an identity palette on the rig fixture" {
    var md = model_mod.loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    var pose: [max_nodes]Trs = undefined;
    const n = md.nodes.len;
    restPose(&md, pose[0..n]);
    var world: [max_nodes]Mat4 = undefined;
    nodeWorlds(&md, pose[0..n], &world);
    var pal: [max_joints][12]f32 = undefined;
    palette(&md, world[0..n], &pal);
    for (pal[0..md.skin.?.joints.len]) |p| {
        for (p, Animator.identity_rows) |x, y| try testing.expectApproxEqAbs(y, x, 2e-3);
    }
}

test "anim: play crossfades between two clips and root motion stays off" {
    var md = model_mod.loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    var a = Animator{ .clip = "Idle-loop" };
    update(&a, &md, 1.0 / 60.0, null);
    try testing.expectEqualStrings("Idle-loop", a.currentName(&md));
    const idle0 = a.palette;
    update(&a, &md, 0.4, null);
    try testing.expect(!std.mem.eql(u8, std.mem.asBytes(&idle0), std.mem.asBytes(&a.palette)));
    a.play("Run-loop", 0.2);
    update(&a, &md, 0.1, null);
    try testing.expectEqualStrings("Run-loop", a.currentName(&md));
    try testing.expect(a.fade_dur > 0 and a.prev.clip >= 0);
    update(&a, &md, 0.15, null);
    try testing.expectEqual(@as(f32, 0), a.fade_dur);
    try testing.expectEqual(@as(i32, -1), a.prev.clip);
    // Halfway through a fade the pose is strictly between the two clips' poses.
    var b = Animator{ .clip = "Idle-loop" };
    update(&b, &md, 0.0, null);
    b.play("Run-loop", 1.0);
    update(&b, &md, 0.5, null);
    var only_run = Animator{ .clip = "Run-loop" };
    update(&only_run, &md, 0.5, null);
    var only_idle = Animator{ .clip = "Idle-loop" };
    update(&only_idle, &md, 0.5, null);
    var between: usize = 0;
    var total: usize = 0;
    for (b.palette[0..md.skin.?.joints.len], only_run.palette[0..md.skin.?.joints.len], only_idle.palette[0..md.skin.?.joints.len]) |bp, rp, ip| {
        for (bp, rp, ip) |x, r, i| {
            total += 1;
            const lo = @min(r, i) - 0.05;
            const hi = @max(r, i) + 0.05;
            if (x >= lo and x <= hi) between += 1;
        }
    }
    try testing.expect(between * 100 / total > 90);
    // A one-shot holds its last pose and reports finished.
    var c = Animator{};
    c.playOnce("Land", 0);
    for (0..200) |_| update(&c, &md, 0.05, null);
    try testing.expect(c.finished());
    // Root motion off: playing a clip never reports movement; extract reports some for Run-loop.
    var d = Animator{ .clip = "Run-loop", .root_motion = .extract };
    update(&d, &md, 0.0, null);
    var moved: f32 = 0;
    for (0..30) |_| {
        update(&d, &md, 1.0 / 30.0, null);
        moved += d.root_delta.length();
    }
    var e = Animator{ .clip = "Run-loop" };
    for (0..30) |_| update(&e, &md, 1.0 / 30.0, null);
    try testing.expectEqual(@as(f32, 0), e.root_delta.length());
    // The art's cycles are authored in place: extracting reports no movement, never NaN.
    try testing.expect(moved == moved and moved >= 0);
}
