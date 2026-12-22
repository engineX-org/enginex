//! Inverse kinematics and constraints on a pose: the steps that run after the clips and the graph made a pose and
//! before the palette is built. A `Plan` is a short list of steps in model space, each with a weight from 0 to 1; `apply`
//! changes the local rotations (and the translation of an offset joint) of the pose and nothing else, so a plan with no
//! steps, or steps of weight 0, leaves every bit of the pose as it was.
//!
//!     var plan: ik.Plan = .{};
//!     plan.add(ik.Step.twoBone(.{ thigh, calf, foot }, target, pole, 0.05, 1));
//!     plan.add(ik.Step.lookAt(&.{ spine, neck, head }, .{ .z = 1 }, gaze, 1.2, 1));
//!     ik.apply(skeleton, pose, &plan);
//!     skeleton.palette(pose, palette_rows);
//!
//! Steps:
//!
//!  - `twoBone`: a limb of three joints (root, mid, tip) reaches a target. The mid joint bends in the plane of the
//!    pole when there is one and in the plane the animation had otherwise. A soft limit eases the limb into full
//!    extension so it does not snap straight; a target out of reach leaves the limb at full extension, pointing at it.
//!  - `lookAt`: a chain of joints turns the aim axis of its last joint towards a point. The turn is shared along the
//!    chain, the later joints taking more, and is limited as a whole and per joint.
//!  - `chain`: cyclic coordinate descent moves the last joint of a chain to a target, each joint's rotation within its
//!    limit.
//!  - `twist`: the twist of a source joint about its bone axis is spread over twist joints.
//!  - `offset`: moves a joint (the hips) by a vector in model space.
//!
//! Joints are indices of the skeleton. A chain lists a joint, then a child of it, and so on. Targets and poles are points of
//! the skeleton's model space. Limits are angles in radians from the rotation the animation gave the joint. The arithmetic
//! is deterministic on one machine and binary like the rest of the pose code; the same plan and pose make the same pose.
const std = @import("std");
const m3 = @import("../math3d.zig");
const pose_mod = @import("pose.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Rows = pose_mod.Rows;
const Pose = pose_mod.Pose;
const Skeleton = pose_mod.Skeleton;

pub const max_steps = 8;
pub const max_chain = 8;

pub const Kind = enum(u8) { offset, two_bone, look_at, chain, twist };

/// What a limb's last joint does while the joints above it move.
pub const Tip = enum(u8) {
    /// Keeps its local rotation, so it turns with its parent.
    follow,
    /// Keeps the world rotation the animation gave it.
    keep_world,
    /// Takes `Step.tip_rot`, a rotation in model space.
    target,
};

pub const Step = extern struct {
    kind: Kind = .two_bone,
    tip: Tip = .keep_world,
    n: u8 = 0,
    iterations: u8 = 0,
    joints: [max_chain]u16 = @splat(0),
    weight: f32 = 1,
    /// Two-bone: the share of the limb's length, from full extension back, over which the reach is eased.
    soft: f32 = 0,
    /// Look-at: the largest angle the aim may turn from the animation's, as a whole.
    max_angle: f32 = 0,
    /// Chain: how much of each turn is taken, 0 to 1.
    damping: f32 = 1,
    /// Two-bone and chain: where the tip goes. Offset: the vector.
    target: [3]f32 = .{ 0, 0, 0 },
    pole: [3]f32 = .{ 0, 0, 0 },
    has_pole: u32 = 0,
    /// Look-at: the aim axis in the frame of the last joint. Twist: the bone axis in the frame of the source's parent.
    axis: [3]f32 = .{ 0, 0, 1 },
    tip_rot: [4]f32 = .{ 0, 0, 0, 1 },
    /// The most each joint may turn from the animation's rotation.
    limits: [max_chain]f32 = @splat(std.math.pi),

    pub fn offset(joint: u16, by: Vec3, weight: f32) Step {
        var s: Step = .{ .kind = .offset, .n = 1, .weight = weight, .target = vec(by) };
        s.joints[0] = joint;
        return s;
    }

    /// `joints` are root, mid and tip.
    pub fn twoBone(joints: [3]u16, target: Vec3, pole: ?Vec3, soft: f32, weight: f32) Step {
        var s: Step = .{ .kind = .two_bone, .n = 3, .weight = weight, .soft = soft, .target = vec(target) };
        s.joints[0..3].* = joints;
        if (pole) |p| {
            s.pole = vec(p);
            s.has_pole = 1;
        }
        return s;
    }

    pub fn lookAt(joints: []const u16, aim_axis: Vec3, target: Vec3, max_angle: f32, weight: f32) Step {
        var s: Step = .{ .kind = .look_at, .n = @intCast(@min(joints.len, max_chain)), .weight = weight, .max_angle = max_angle, .target = vec(target), .axis = vec(aim_axis) };
        @memcpy(s.joints[0..s.n], joints[0..s.n]);
        return s;
    }

    /// Moves the last of `joints` to `target`; `limit` is the most each joint but the last turns.
    pub fn chain(joints: []const u16, target: Vec3, limit: f32, iterations: u8, weight: f32) Step {
        var s: Step = .{ .kind = .chain, .n = @intCast(@min(joints.len, max_chain)), .weight = weight, .iterations = iterations, .target = vec(target), .tip = .follow };
        @memcpy(s.joints[0..s.n], joints[0..s.n]);
        s.limits = @splat(limit);
        return s;
    }

    /// `source` is the joint whose twist is spread; `twist_joints` are the joints that take it, from the root of the limb
    /// towards the source, the last one taking all of it.
    pub fn twist(source: u16, twist_joints: []const u16, bone_axis: Vec3, weight: f32) Step {
        var s: Step = .{ .kind = .twist, .n = @intCast(@min(twist_joints.len + 1, max_chain)), .weight = weight, .axis = vec(bone_axis) };
        s.joints[0] = source;
        @memcpy(s.joints[1..s.n], twist_joints[0 .. s.n - 1]);
        return s;
    }

    pub fn withLimits(s: Step, limit: f32) Step {
        var o = s;
        o.limits = @splat(limit);
        return o;
    }

    pub fn withTip(s: Step, tip: Tip, rot: Quat) Step {
        var o = s;
        o.tip = tip;
        o.tip_rot = .{ rot.x, rot.y, rot.z, rot.w };
        return o;
    }
};

comptime {
    std.debug.assert(@sizeOf(Step) == 124);
}

pub const Plan = extern struct {
    n: u32 = 0,
    steps: [max_steps]Step = @splat(.{}),

    pub fn add(p: *Plan, s: Step) void {
        if (p.n >= max_steps) return;
        p.steps[p.n] = s;
        p.n += 1;
    }

    pub fn active(p: *const Plan) bool {
        for (p.steps[0..p.n]) |s| if (s.weight > 0) return true;
        return false;
    }

    pub fn bytes(p: *const Plan) []const u8 {
        return std.mem.asBytes(p)[0 .. @offsetOf(Plan, "steps") + @sizeOf(Step) * p.n];
    }

    pub fn same(a: *const Plan, b: *const Plan) bool {
        return std.mem.eql(u8, a.bytes(), b.bytes());
    }

    pub fn hash(p: *const Plan) u64 {
        return std.hash.Wyhash.hash(0x1c0d, p.bytes());
    }
};

fn vec(v: Vec3) [3]f32 {
    return .{ v.x, v.y, v.z };
}

fn vec3(a: [3]f32) Vec3 {
    return .{ .x = a[0], .y = a[1], .z = a[2] };
}

fn quat(r: [4]f32) Quat {
    return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
}

fn arr(q: Quat) [4]f32 {
    return .{ q.x, q.y, q.z, q.w };
}

/// The rotation of a 3x4 matrix, its scale and shear dropped.
pub fn rotationOf(m: Rows) Quat {
    const x = Vec3.v(m[0], m[4], m[8]);
    const y = Vec3.v(m[1], m[5], m[9]);
    const xh = x.normalized();
    if (xh.lengthSq() < 0.5) return Quat.identity;
    const zc = xh.cross(y);
    if (zc.lengthSq() < 1e-16) return Quat.identity;
    const zh = zc.normalized();
    return Quat.fromBasis(xh, zh.cross(xh), zh);
}

pub fn positionOf(m: Rows) Vec3 {
    return Vec3.v(m[3], m[7], m[11]);
}

pub fn fromTo(a0: Vec3, b0: Vec3) Quat {
    const a = a0.normalized();
    const b = b0.normalized();
    if (a.lengthSq() < 0.5 or b.lengthSq() < 0.5) return Quat.identity;
    const d = a.dot(b);
    if (d > 0.999999) return Quat.identity;
    if (d < -0.999999) {
        var ax = a.cross(Vec3.right);
        if (ax.lengthSq() < 1e-6) ax = a.cross(Vec3.up);
        return .{ .x = ax.normalized().x, .y = ax.normalized().y, .z = ax.normalized().z, .w = 0 };
    }
    const c = a.cross(b);
    return (Quat{ .x = c.x, .y = c.y, .z = c.z, .w = 1 + d }).normalized();
}

/// The angle of rotation `q` in radians, 0 to pi.
pub fn angleOf(q: Quat) f32 {
    const w = @min(@abs(q.w), 1);
    return 2 * std.math.acos(w);
}

fn flip(q: Quat) Quat {
    return if (q.w < 0) .{ .x = -q.x, .y = -q.y, .z = -q.z, .w = -q.w } else q;
}

fn partOf(q: Quat, f: f32) Quat {
    return Quat.identity.slerp(flip(q), f);
}

fn invLinear(m: Rows) [9]f32 {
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
    const det = a * co0 + b * co1 + c * co2;
    if (@abs(det) < 1e-20) return .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const k = 1 / det;
    return .{
        co0 * k, (c * h - b * i) * k, (b * f - c * e) * k,
        co1 * k, (a * i - c * g) * k, (c * d - a * f) * k,
        co2 * k, (b * g - a * h) * k, (a * e - b * d) * k,
    };
}

fn frameOf(sk: *const Skeleton, pose: Pose, j: usize) Rows {
    var w: Rows = pose_mod.identity_rows;
    const p = sk.parent[j];
    if (p >= 0) w = sk.jointWorld(pose, @intCast(p));
    if ((sk.has_base >> @intCast(j)) & 1 != 0) w = pose_mod.mulRows(f32, w, sk.base[j]);
    return w;
}

const Fk = struct {
    sk: *const Skeleton,
    pose: Pose,
    n: usize,
    j: [max_chain]u16,
    trs: [max_chain]Pose.JointTrs,
    orig: [max_chain]Quat,
    frame: [max_chain]Rows,
    world: [max_chain]Rows,
    first_frame: Rows,

    fn load(sk: *const Skeleton, pose: Pose, joints: []const u16) Fk {
        var f: Fk = undefined;
        f.sk = sk;
        f.pose = pose;
        f.n = joints.len;
        f.first_frame = frameOf(sk, pose, joints[0]);
        for (joints, 0..) |jj, i| {
            f.j[i] = jj;
            f.trs[i] = pose.joint(jj);
            f.orig[i] = quat(f.trs[i].r);
        }
        f.recompute(0);
        return f;
    }

    fn local(f: *const Fk, i: usize) Rows {
        return pose_mod.composeRows(f32, f.trs[i].r, f.trs[i].t, f.trs[i].s);
    }

    fn recompute(f: *Fk, from: usize) void {
        for (from..f.n) |i| {
            var fr = if (i == 0) f.first_frame else f.world[i - 1];
            if (i > 0 and (f.sk.has_base >> @intCast(f.j[i])) & 1 != 0) fr = pose_mod.mulRows(f32, fr, f.sk.base[f.j[i]]);
            f.frame[i] = fr;
            f.world[i] = pose_mod.mulRows(f32, fr, f.local(i));
        }
    }

    fn pos(f: *const Fk, i: usize) Vec3 {
        return positionOf(f.world[i]);
    }

    fn worldRot(f: *const Fk, i: usize) Quat {
        return rotationOf(f.world[i]);
    }

    fn frameRot(f: *const Fk, i: usize) Quat {
        return rotationOf(f.frame[i]);
    }

    fn rot(f: *const Fk, i: usize) Quat {
        return quat(f.trs[i].r);
    }

    fn setRot(f: *Fk, i: usize, q: Quat) void {
        f.trs[i].r = arr(q.normalized());
    }

    fn rotateWorld(f: *Fk, i: usize, d: Quat) void {
        const fr = f.frameRot(i);
        const inner = fr.conjugate().mul(d).mul(fr);
        f.setRot(i, inner.mul(f.rot(i)));
    }

    fn clamp(f: *Fk, i: usize, limit: f32) void {
        if (limit >= std.math.pi) return;
        const d = flip(f.orig[i].conjugate().mul(f.rot(i)));
        const a = angleOf(d);
        if (a <= limit) return;
        f.setRot(i, f.orig[i].mul(partOf(d, limit / a)));
    }

    fn setWorldRot(f: *Fk, i: usize, want: Quat) void {
        f.setRot(i, f.frameRot(i).conjugate().mul(want));
    }

    fn store(f: *const Fk, weight: f32) void {
        for (0..f.n) |i| {
            var t = f.pose.joint(f.j[i]);
            const solved = f.rot(i);
            t.r = if (weight >= 1) arr(solved) else arr(f.orig[i].slerp(solved, weight).normalized());
            f.pose.setJoint(f.j[i], t);
        }
    }
};

pub fn apply(sk: *const Skeleton, pose: Pose, plan: *const Plan) void {
    for (plan.steps[0..plan.n]) |*s| {
        if (!(s.weight > 0) or s.n == 0) continue;
        if (!valid(sk, s)) continue;
        switch (s.kind) {
            .offset => offsetStep(sk, pose, s),
            .two_bone => twoBoneStep(sk, pose, s),
            .look_at => lookAtStep(sk, pose, s),
            .chain => chainStep(sk, pose, s),
            .twist => twistStep(sk, pose, s),
        }
    }
}

fn valid(sk: *const Skeleton, s: *const Step) bool {
    for (s.joints[0..s.n]) |j| if (j >= sk.joints) return false;
    switch (s.kind) {
        .offset => return true,
        .twist => return s.n >= 2,
        .two_bone => if (s.n != 3) return false,
        .look_at, .chain => if (s.n < 1 or (s.kind == .chain and s.n < 2)) return false,
    }
    for (1..s.n) |i| if (sk.parent[s.joints[i]] != @as(i16, @intCast(s.joints[i - 1]))) return false;
    return true;
}

fn offsetStep(sk: *const Skeleton, pose: Pose, s: *const Step) void {
    const j = s.joints[0];
    const inv = invLinear(frameOf(sk, pose, j));
    const v = vec3(s.target).scale(@min(s.weight, 1));
    var t = pose.joint(j);
    t.t[0] += inv[0] * v.x + inv[1] * v.y + inv[2] * v.z;
    t.t[1] += inv[3] * v.x + inv[4] * v.y + inv[5] * v.z;
    t.t[2] += inv[6] * v.x + inv[7] * v.y + inv[8] * v.z;
    pose.setJoint(j, t);
}

fn finishTip(f: *Fk, s: *const Step, orig_world: Quat) void {
    const last = f.n - 1;
    switch (s.tip) {
        .follow => {},
        .keep_world => f.setWorldRot(last, orig_world),
        .target => f.setWorldRot(last, quat(s.tip_rot).normalized()),
    }
}

fn twoBoneStep(sk: *const Skeleton, pose: Pose, s: *const Step) void {
    var f = Fk.load(sk, pose, s.joints[0..3]);
    const a = f.pos(0);
    const b = f.pos(1);
    const c = f.pos(2);
    const l1 = b.sub(a).length();
    const l2 = c.sub(b).length();
    if (l1 < 1e-6 or l2 < 1e-6) return;
    const tip_world = f.worldRot(2);
    const to_t = vec3(s.target).sub(a);
    const dist = to_t.length();
    const u = if (dist > 1e-6) to_t.scale(1 / dist) else c.sub(a).normalized();
    const reach = l1 + l2;
    var d = dist;
    const soft = std.math.clamp(s.soft, 0, 0.9);
    if (soft > 0) {
        const start = reach * (1 - soft);
        if (d > start) {
            const span = reach - start;
            d = start + span * (1 - @exp(-(d - start) / span));
        }
    }
    d = std.math.clamp(d, @abs(l1 - l2) + 1e-4, reach);
    const cos_a = std.math.clamp((l1 * l1 + d * d - l2 * l2) / (2 * l1 * d), -1, 1);
    const sin_a = @sqrt(@max(0, 1 - cos_a * cos_a));
    var hint = if (s.has_pole != 0) vec3(s.pole).sub(a) else b.sub(a);
    var perp = hint.sub(u.scale(hint.dot(u)));
    if (perp.lengthSq() < 1e-10) {
        hint = b.sub(a);
        perp = hint.sub(u.scale(hint.dot(u)));
    }
    if (perp.lengthSq() < 1e-10) {
        perp = u.cross(Vec3.right);
        if (perp.lengthSq() < 1e-6) perp = u.cross(Vec3.up);
    }
    perp = perp.normalized();
    const b_new = a.add(u.scale(l1 * cos_a)).add(perp.scale(l1 * sin_a));
    const c_new = a.add(u.scale(d));
    f.rotateWorld(0, fromTo(b.sub(a), b_new.sub(a)));
    f.recompute(0);
    const b1 = f.pos(1);
    f.rotateWorld(1, fromTo(f.pos(2).sub(b1), c_new.sub(b1)));
    f.recompute(1);
    finishTip(&f, s, tip_world);
    f.store(s.weight);
}

fn lookAtStep(sk: *const Skeleton, pose: Pose, s: *const Step) void {
    var f = Fk.load(sk, pose, s.joints[0..s.n]);
    const last = f.n - 1;
    const axis = vec3(s.axis).normalized();
    const aim0 = f.worldRot(last).rotate(axis);
    var want = vec3(s.target).sub(f.pos(last)).normalized();
    if (want.lengthSq() < 0.5) return;
    const ang = std.math.acos(std.math.clamp(aim0.dot(want), -1, 1));
    if (ang > s.max_angle) {
        var ax = aim0.cross(want);
        ax = if (ax.lengthSq() < 1e-10) aim0.cross(Vec3.up) else ax;
        want = Quat.axisAngle(ax, s.max_angle).rotate(aim0).normalized();
    }
    var left: f32 = 0;
    for (0..f.n) |k| left += @floatFromInt(k + 1);
    for (0..f.n) |i| {
        const share = @as(f32, @floatFromInt(i + 1)) / left;
        const cur = f.worldRot(last).rotate(axis);
        f.rotateWorld(i, partOf(fromTo(cur, want), share));
        f.clamp(i, s.limits[i]);
        f.recompute(i);
        left -= @floatFromInt(i + 1);
    }
    f.store(s.weight);
}

fn chainStep(sk: *const Skeleton, pose: Pose, s: *const Step) void {
    var f = Fk.load(sk, pose, s.joints[0..s.n]);
    const last = f.n - 1;
    const tip_world = f.worldRot(last);
    const target = vec3(s.target);
    const iters: usize = if (s.iterations == 0) 10 else s.iterations;
    const damp = std.math.clamp(s.damping, 0, 1);
    var it: usize = 0;
    while (it < iters) : (it += 1) {
        if (f.pos(last).sub(target).lengthSq() < 1e-8) break;
        var k = last;
        while (k > 0) {
            k -= 1;
            const p = f.pos(k);
            f.rotateWorld(k, partOf(fromTo(f.pos(last).sub(p), target.sub(p)), if (damp > 0) damp else 1));
            f.clamp(k, s.limits[k]);
            f.recompute(k);
        }
    }
    finishTip(&f, s, tip_world);
    f.store(s.weight);
}

fn twistStep(sk: *const Skeleton, pose: Pose, s: *const Step) void {
    const src = pose.joint(s.joints[0]);
    const ax = vec3(s.axis).normalized();
    if (ax.lengthSq() < 0.5) return;
    const q = flip(quat(src.r));
    const along = ax.scale(Vec3.v(q.x, q.y, q.z).dot(ax));
    const tw = (Quat{ .x = along.x, .y = along.y, .z = along.z, .w = q.w }).normalized();
    const m = s.n - 1;
    const w = @min(s.weight, 1);
    for (1..s.n) |k| {
        const share = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(m));
        var t = pose.joint(s.joints[k]);
        t.r = arr(quat(t.r).mul(partOf(tw, share * w)).normalized());
        pose.setJoint(s.joints[k], t);
    }
    _ = sk;
}
