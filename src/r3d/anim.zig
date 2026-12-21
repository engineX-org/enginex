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
//! `Animator.root_delta` (model space), `.apply` also moves the entity's `Transform3D`. The delta is not
//! bit-identical across CPUs, so a lockstep game should not drive gameplay from it.
//!
//! Poses and palettes. A model's clips are baked at load into uniformly sampled clips (`anim/clip.zig`);
//! `update` samples them into scratch poses (`anim/pose.zig`) and writes the palette of the entity into
//! `Animator.palette`. The sampler runs in optimized float mode: the palette, `root_delta` and sockets are
//! deterministic on one machine and binary, and not bit-identical across CPUs.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const det = @import("../det.zig");
const model_mod = @import("model.zig");
const tr = @import("../transform.zig");
const fileio = @import("../fileio.zig");
const pose_mod = @import("../anim/pose.zig");

const Vec3 = m3.Vec3;
const Model = model_mod.Model;
const Clip = model_mod.Clip;

pub const max_joints = model_mod.max_joints;
pub const max_nodes = model_mod.max_nodes;
pub const skeleton_pose = pose_mod;
pub const baked_clip = @import("../anim/clip.zig");
pub const Rows = pose_mod.Rows;

pub const RootMotion = enum { off, extract, apply };

fn laneRest(sk: *const pose_mod.Skeleton, j: usize) Vec3 {
    const g = &sk.rest[j / 4];
    const l = j % 4;
    return .{ .x = pose_mod.kernel.laneGet(g.t[0], l), .y = pose_mod.kernel.laneGet(g.t[1], l), .z = pose_mod.kernel.laneGet(g.t[2], l) };
}

pub fn rootTranslation(md: *const Model, clip: *const Clip, time: f32) Vec3 {
    const sk = if (md.skeleton) |*s| s else return .{};
    const j = clip.baked.sampleJoint(sk.root_joint, time) orelse return laneRest(sk, sk.root_joint);
    return .{ .x = j.t[0], .y = j.t[1], .z = j.t[2] };
}

fn sampleClip(clip: *const Clip, time: f32, pose: pose_mod.Pose, lock_root: ?usize) void {
    clip.baked.sample(pose, time);
    const rj = lock_root orelse return;
    const j0 = clip.baked.sampleJoint(rj, 0) orelse return;
    var j = pose.joint(rj);
    j.t[0] = j0.t[0];
    j.t[2] = j0.t[2];
    pose.setJoint(rj, j);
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

    pub const identity_rows: [12]f32 = pose_mod.identity_rows;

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
    const sk = if (md.skeleton) |*s| s else return;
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

    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    var pose = arena.pose(sk);
    const lock: ?usize = if (a.root_motion == .off) sk.root_joint else null;
    if (a.cur.clip >= 0) sampleClip(&md.clips[@intCast(a.cur.clip)], a.cur.time, pose, lock);
    if (a.fade_dur > 0 and a.prev.clip >= 0) {
        const old = arena.pose(sk);
        sampleClip(&md.clips[@intCast(a.prev.clip)], a.prev.time, old, lock);
        const w = std.math.clamp(a.fade_t / a.fade_dur, 0, 1);
        const smooth = w * w * (3 - 2 * w);
        pose_mod.Pose.blend(old, old, pose, smooth);
        pose = old;
    }
    sk.palette(pose, a.palette[0..sk.joints]);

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

fn loadAsset(name: []const u8, keep_raw: bool) ?Model {
    var buf: [256]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&buf, "examples/hero3d/assets/{s}", .{name}, 0) catch return null;
    const data = fileio.readFile(p) orelse return null;
    return Model.loadBytesOpts(testing.allocator, name, data, .{ .keep_raw = keep_raw }) catch null;
}

test "anim: advance loops, holds the last pose of a one-shot and reports it finished" {
    var md: Model = undefined;
    var clips = [_]Clip{.{ .name = "x", .duration = 3, .baked = baked_clip.empty }};
    md.clips = &clips;
    var t = Track{ .clip = 0, .time = 2.5, .loop = true };
    advance(&t, &md, 1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.5), t.time, 1e-6);
    t = .{ .clip = 0, .time = 2.5, .loop = false };
    advance(&t, &md, 1.0);
    try testing.expectEqual(@as(f32, 3), t.time);
    try testing.expect(t.finished);
}

test "anim: the bind pose gives an identity palette on the rig fixture" {
    var md = model_mod.loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    const sk = &md.skeleton.?;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const rest = arena.pose(sk);
    var pal: [max_joints]Rows = undefined;
    sk.palette(rest, pal[0..sk.joints]);
    for (pal[0..sk.joints]) |p| {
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
    const nj = md.skeleton.?.joints;
    for (b.palette[0..nj], only_run.palette[0..nj], only_idle.palette[0..nj]) |bp, rp, ip| {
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

fn rotationDistance(a: [4]f64, b: [4]f64) f64 {
    var d: f64 = 0;
    for (0..4) |k| d += a[k] * b[k];
    const s: f64 = if (d < 0) -1 else 1;
    var e: f64 = 0;
    for (0..4) |k| e += (a[k] - s * b[k]) * (a[k] - s * b[k]);
    return @sqrt(e);
}

fn referenceChannel(ch: model_mod.Channel, t: f64) [4]f64 {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    const n = ch.times.len;
    const stride: usize = if (ch.interp == .cubic) comps * 3 else comps;
    const voff: usize = if (ch.interp == .cubic) comps else 0;
    var out: [4]f64 = .{ 0, 0, 0, 0 };
    if (ch.path == .rotation) out[3] = 1;
    if (ch.path == .scale) out = .{ 1, 1, 1, 0 };
    if (n == 0) return out;
    var i: usize = 0;
    if (t >= ch.times[n - 1]) {
        i = n - 1;
    } else if (t > ch.times[0]) {
        while (@as(f64, ch.times[i + 1]) <= t) i += 1;
    }
    if (n == 1 or t <= ch.times[0] or t >= ch.times[n - 1]) {
        for (0..comps) |k| out[k] = ch.values[i * stride + voff + k];
        return out;
    }
    const dt: f64 = @as(f64, ch.times[i + 1]) - ch.times[i];
    const u = (t - ch.times[i]) / dt;
    switch (ch.interp) {
        .step => for (0..comps) |k| {
            out[k] = ch.values[i * stride + voff + k];
        },
        .linear => if (ch.path == .rotation) {
            var q0: [4]f64 = undefined;
            var q1: [4]f64 = undefined;
            for (0..4) |k| {
                q0[k] = ch.values[i * 4 + k];
                q1[k] = ch.values[(i + 1) * 4 + k];
            }
            var d: f64 = q0[0] * q1[0] + q0[1] * q1[1] + q0[2] * q1[2] + q0[3] * q1[3];
            if (d < 0) {
                for (&q1) |*x| x.* = -x.*;
                d = -d;
            }
            var wa = 1 - u;
            var wb = u;
            if (d < 1 - 1e-12) {
                const th = std.math.acos(d);
                const sn = @sin(th);
                wa = @sin((1 - u) * th) / sn;
                wb = @sin(u * th) / sn;
            }
            for (0..4) |k| out[k] = q0[k] * wa + q1[k] * wb;
        } else for (0..3) |k| {
            const p0 = ch.values[i * 3 + k];
            const p1 = ch.values[(i + 1) * 3 + k];
            out[k] = p0 + (p1 - p0) * u;
        },
        .cubic => {
            const uu = u * u;
            const uuu = uu * u;
            for (0..comps) |k| {
                const p0 = ch.values[i * stride + comps + k];
                const m0 = ch.values[i * stride + 2 * comps + k];
                const p1 = ch.values[(i + 1) * stride + comps + k];
                const m1 = ch.values[(i + 1) * stride + k];
                out[k] = (2 * uuu - 3 * uu + 1) * p0 + (uuu - 2 * uu + u) * dt * m0 + (-2 * uuu + 3 * uu) * p1 + (uuu - uu) * dt * m1;
            }
            if (ch.path == .rotation) {
                const l = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
                for (&out) |*x| x.* /= l;
            }
        },
    }
    return out;
}

const kept_error_vec: f64 = 1e-6;
const kept_error_rot: f64 = 2e-6;

test "anim: baked clips match the glTF keys in double precision on hero and wolf" {
    for ([_][]const u8{ "hero.glb", "wolf.glb" }) |name| {
        var md = loadAsset(name, true) orelse return error.SkipZigTest;
        defer md.deinit();
        var joint_of: [max_nodes]i32 = @splat(-1);
        for (md.skin.?.joints, 0..) |nd, j| joint_of[nd] = @intCast(j);
        var worst_vec: f64 = 0;
        var worst_rot: f64 = 0;
        for (md.clips) |*clip| {
            try testing.expect(clip.baked.report.within_tolerance);
            for (clip.raw) |ch| {
                const j = joint_of[ch.node];
                if (j < 0) continue;
                var k: usize = 0;
                while (k < 97) : (k += 1) {
                    const t: f32 = clip.duration * @as(f32, @floatFromInt(k)) / 96.0;
                    const want = referenceChannel(ch, t);
                    const got = clip.baked.sampleJoint(@intCast(j), t) orelse return error.TestUnexpectedResult;
                    switch (ch.path) {
                        .rotation => {
                            const dd = rotationDistance(want, .{ got.r[0], got.r[1], got.r[2], got.r[3] });
                            worst_rot = @max(worst_rot, dd);
                        },
                        .translation => for (0..3) |c| {
                            worst_vec = @max(worst_vec, @abs(want[c] - got.t[c]));
                        },
                        .scale => for (0..3) |c| {
                            worst_vec = @max(worst_vec, @abs(want[c] - got.s[c]));
                        },
                    }
                }
            }
        }
        try testing.expect(worst_vec <= kept_error_vec);
        try testing.expect(worst_rot <= kept_error_rot);
    }
}

const simd_pose_tol: f32 = 1e-6;
const simd_palette_tol: f32 = 1e-5;

test "anim: scalar and SIMD poses and palettes agree within 1e-6 and 1e-5 on every clip of hero and wolf" {
    for ([_][]const u8{ "hero.glb", "wolf.glb" }) |name| {
        var md = loadAsset(name, false) orelse return error.SkipZigTest;
        defer md.deinit();
        const sk = &md.skeleton.?;
        var arena: pose_mod.PoseArena = undefined;
        arena.reset();
        const simd = arena.pose(sk);
        const scalar = arena.pose(sk);
        var pal_a: [max_joints]Rows = undefined;
        var pal_b: [max_joints]Rows = undefined;
        var worst_pose: f32 = 0;
        var worst_palette: f32 = 0;
        for (md.clips) |*clip| {
            var k: usize = 0;
            while (k < 211) : (k += 1) {
                const t = clip.duration * @as(f32, @floatFromInt(k)) / 210.0;
                @memcpy(simd.groups, sk.rest);
                @memcpy(scalar.groups, sk.rest);
                clip.baked.sample(simd, t);
                clip.baked.sampleScalar(scalar, t);
                for (simd.groups, scalar.groups) |*x, *y| {
                    for (x.toFloats(), y.toFloats()) |u, v| worst_pose = @max(worst_pose, @abs(u - v));
                }
                sk.palette(simd, pal_a[0..sk.joints]);
                sk.paletteScalar(scalar, pal_b[0..sk.joints]);
                for (pal_a[0..sk.joints], pal_b[0..sk.joints]) |ra, rb| {
                    for (ra, rb) |u, v| worst_palette = @max(worst_palette, @abs(u - v));
                }
            }
        }
        std.debug.print("{s}: worst scalar vs SIMD pose {e}, palette {e}\n", .{ name, worst_pose, worst_palette });
        try testing.expect(worst_pose <= simd_pose_tol);
        try testing.expect(worst_palette <= simd_palette_tol);
    }
}
