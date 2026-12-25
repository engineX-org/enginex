const std = @import("std");
const m3 = @import("../math3d.zig");
const pose_mod = @import("pose.zig");
const ik = @import("ik.zig");

const testing = std.testing;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Pose = pose_mod.Pose;
const Skeleton = pose_mod.Skeleton;
const Rows = pose_mod.Rows;

pub const J = struct {
    pub const hips = 0;
    pub const thigh_l = 1;
    pub const calf_l = 2;
    pub const foot_l = 3;
    pub const thigh_r = 4;
    pub const calf_r = 5;
    pub const foot_r = 6;
    pub const spine = 7;
    pub const chest = 8;
    pub const neck = 9;
    pub const head = 10;
    pub const upper_l = 11;
    pub const lower_l = 12;
    pub const hand_l = 13;
    pub const tail1 = 14;
    pub const tail2 = 15;
    pub const tail3 = 16;
    pub const tail4 = 17;
    pub const count = 18;
};

const parents = [J.count]i16{ -1, 0, 1, 2, 0, 4, 5, 0, 7, 8, 9, 8, 11, 12, 0, 14, 15, 16 };

const offsets = [J.count]Vec3{
    Vec3.v(0, 1, 0),
    Vec3.v(0.1, -0.05, 0),
    Vec3.v(0, -0.45, 0.02),
    Vec3.v(0, -0.45, -0.02),
    Vec3.v(-0.1, -0.05, 0),
    Vec3.v(0, -0.45, 0.02),
    Vec3.v(0, -0.45, -0.02),
    Vec3.v(0, 0.15, 0),
    Vec3.v(0, 0.25, 0),
    Vec3.v(0, 0.2, 0),
    Vec3.v(0, 0.12, 0),
    Vec3.v(0.2, 0.15, 0),
    Vec3.v(0.28, 0, 0.01),
    Vec3.v(0.27, 0, -0.01),
    Vec3.v(0, -0.05, -0.1),
    Vec3.v(0, 0, -0.2),
    Vec3.v(0, 0, -0.2),
    Vec3.v(0, 0, -0.2),
};

pub const Fixture = struct {
    gpa: std.mem.Allocator,
    parent: [J.count]i16 = parents,
    order: [J.count]u16 = undefined,
    base: [J.count]Rows = @splat(pose_mod.identity_rows),
    ibm: [J.count]Rows = undefined,
    groups: [pose_mod.groupsFor(J.count)][12]pose_mod.Vec4 = undefined,
    rest: [pose_mod.groupsFor(J.count)]pose_mod.Group = undefined,
    sk: Skeleton = undefined,

    pub fn create(o: struct { gpa: std.mem.Allocator }) !*Fixture {
        const f = try o.gpa.create(Fixture);
        f.* = .{ .gpa = o.gpa };
        f.parent = parents;
        for (&f.order, 0..) |*slot, i| slot.* = @intCast(i);
        var world: [J.count]Vec3 = undefined;
        for (0..J.count) |i| world[i] = if (parents[i] >= 0) world[@intCast(parents[i])].add(offsets[i]) else offsets[i];
        for (0..J.count) |i| {
            f.ibm[i] = .{ 1, 0, 0, -world[i].x, 0, 1, 0, -world[i].y, 0, 0, 1, -world[i].z };
        }
        @memset(&f.rest, pose_mod.Group.identity);
        const rp: Pose = .{ .groups = &f.rest };
        for (0..J.count) |i| rp.setJoint(i, .{ .r = .{ 0, 0, 0, 1 }, .t = .{ offsets[i].x, offsets[i].y, offsets[i].z }, .s = .{ 1, 1, 1 } });
        for (&f.groups, 0..) |*gr, gi| {
            for (0..12) |k| {
                var v: pose_mod.Vec4 = @splat(0);
                for (0..4) |l| {
                    const j = gi * 4 + l;
                    const x: f32 = if (j < J.count) f.ibm[j][k] else pose_mod.identity_rows[k];
                    pose_mod.kernel.laneSet(&v, l, x);
                }
                gr[k] = v;
            }
        }
        f.sk = .{
            .joints = J.count,
            .parent = &f.parent,
            .order = &f.order,
            .has_base = 0,
            .base = &f.base,
            .inverse_bind = &f.ibm,
            .inverse_bind_groups = &f.groups,
            .rest = &f.rest,
            .root_joint = 0,
        };
        return f;
    }

    pub fn destroy(f: *Fixture) void {
        f.gpa.destroy(f);
    }

    pub fn pose(f: *Fixture, arena: *pose_mod.PoseArena) Pose {
        return arena.pose(&f.sk);
    }
};

fn at(sk: *const Skeleton, p: Pose, j: usize) Vec3 {
    return ik.positionOf(sk.jointWorld(p, j));
}

fn rotAt(sk: *const Skeleton, p: Pose, j: usize) Quat {
    return ik.rotationOf(sk.jointWorld(p, j));
}

const Rng = struct {
    s: u64,

    fn next(r: *Rng) f32 {
        r.s = r.s *% 6364136223846793005 +% 1442695040888963407;
        return @as(f32, @floatFromInt(r.s >> 40)) / @as(f32, 1 << 24);
    }

    fn range(r: *Rng, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * r.next();
    }

    fn dir(r: *Rng) Vec3 {
        while (true) {
            const v = Vec3.v(r.range(-1, 1), r.range(-1, 1), r.range(-1, 1));
            if (v.lengthSq() > 0.05 and v.lengthSq() <= 1) return v.normalized();
        }
    }
};

fn legLength(sk: *const Skeleton, p: Pose) f32 {
    return at(sk, p, J.calf_l).sub(at(sk, p, J.thigh_l)).length() + at(sk, p, J.foot_l).sub(at(sk, p, J.calf_l)).length();
}

fn bitsEqual(a: Pose, b: Pose) bool {
    return std.mem.eql(u8, std.mem.sliceAsBytes(a.groups), std.mem.sliceAsBytes(b.groups));
}

test "ik: a two-bone limb reaches every reachable target, keeps its foot's world rotation and bends the way it did" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const root = at(sk, p, J.thigh_l);
    const reach = legLength(sk, p);
    const foot_rot = rotAt(sk, p, J.foot_l);
    var rng: Rng = .{ .s = 7 };
    var worst: f32 = 0;
    for (0..400) |_| {
        const q = fx.pose(&arena);
        q.copy(p);
        const target = root.add(rng.dir().scale(rng.range(0.15, reach - 0.01)));
        ik.apply(sk, q, &blk: {
            var plan: ik.Plan = .{};
            plan.add(ik.Step.twoBone(.{ J.thigh_l, J.calf_l, J.foot_l }, target, null, 0, 1));
            break :blk plan;
        });
        worst = @max(worst, at(sk, q, J.foot_l).sub(target).length());
        try testing.expect(Quat.approx(foot_rot, rotAt(sk, q, J.foot_l), 2e-3));
        try testing.expectApproxEqAbs(reach, legLength(sk, q), 1e-4);
        arena.used -= p.groups.len;
    }
    try testing.expect(worst < 1e-3);
}

test "ik: an unreachable target leaves the limb at full extension, pointing at it" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const root = at(sk, p, J.thigh_l);
    const reach = legLength(sk, p);
    var rng: Rng = .{ .s = 11 };
    for (0..100) |_| {
        const dir = rng.dir();
        const target = root.add(dir.scale(reach * rng.range(1.05, 3)));
        const q = fx.pose(&arena);
        q.copy(p);
        var plan: ik.Plan = .{};
        plan.add(ik.Step.twoBone(.{ J.thigh_l, J.calf_l, J.foot_l }, target, null, 0, 1));
        ik.apply(sk, q, &plan);
        const foot = at(sk, q, J.foot_l);
        try testing.expectApproxEqAbs(reach, foot.sub(root).length(), 2e-4);
        try testing.expect(foot.sub(root).normalized().dot(dir) > 0.9999);
        arena.used -= p.groups.len;
    }
}

test "ik: the pole picks the side the knee bends to, and the soft limit keeps the knee from locking straight" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const root = at(sk, p, J.thigh_l);
    const reach = legLength(sk, p);
    const target = root.add(Vec3.v(0.05, -0.7, 0.1));
    const poles = [_]Vec3{ Vec3.v(1, 0, 0), Vec3.v(-1, 0, 0), Vec3.v(0, 0, 1), Vec3.v(0, 0, -1) };
    for (poles) |pole_dir| {
        const q = fx.pose(&arena);
        q.copy(p);
        var plan: ik.Plan = .{};
        plan.add(ik.Step.twoBone(.{ J.thigh_l, J.calf_l, J.foot_l }, target, root.add(pole_dir.scale(2)), 0, 1));
        ik.apply(sk, q, &plan);
        const knee = at(sk, q, J.calf_l);
        const along = target.sub(root).normalized();
        const side = knee.sub(root);
        const out = side.sub(along.scale(side.dot(along)));
        try testing.expect(out.normalized().dot(pole_dir.sub(along.scale(pole_dir.dot(along))).normalized()) > 0.999);
        arena.used -= p.groups.len;
    }
    var last_len: f32 = 0;
    var worst_step: f32 = 0;
    var d: f32 = 0.5 * reach;
    while (d < 1.4 * reach) : (d += 0.005) {
        const q = fx.pose(&arena);
        q.copy(p);
        var plan: ik.Plan = .{};
        plan.add(ik.Step.twoBone(.{ J.thigh_l, J.calf_l, J.foot_l }, root.add(Vec3.v(0, -d, 0.0)), Vec3.v(0, -0.3, 2), 0.15, 1));
        ik.apply(sk, q, &plan);
        const len = at(sk, q, J.foot_l).sub(root).length();
        try testing.expect(len < reach - 1e-5);
        try testing.expect(len >= last_len - 1e-5);
        if (last_len > 0) worst_step = @max(worst_step, len - last_len);
        last_len = len;
        arena.used -= p.groups.len;
    }
    try testing.expect(worst_step < 0.006);
}

test "ik: weight 0 leaves the pose bit-equal, weight 1 reaches, and a ramp moves the foot without a jump" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const root = at(sk, p, J.thigh_l);
    const target = root.add(Vec3.v(0.2, -0.6, 0.25));
    const before = at(sk, p, J.foot_l);
    var steps: std.ArrayList(f32) = .empty;
    defer steps.deinit(testing.allocator);
    var prev = before;
    var k: usize = 0;
    while (k <= 40) : (k += 1) {
        const w: f32 = @as(f32, @floatFromInt(k)) / 40;
        const q = fx.pose(&arena);
        q.copy(p);
        var plan: ik.Plan = .{};
        plan.add(ik.Step.twoBone(.{ J.thigh_l, J.calf_l, J.foot_l }, target, null, 0.05, w));
        plan.add(ik.Step.lookAt(&.{ J.neck, J.head }, .{ .z = 1 }, Vec3.v(0.5, 1.8, 2), 1.0, w));
        plan.add(ik.Step.chain(&.{ J.tail1, J.tail2, J.tail3, J.tail4 }, Vec3.v(0.4, 0.8, -0.3), 0.8, 8, w));
        ik.apply(sk, q, &plan);
        if (k == 0) try testing.expect(bitsEqual(p, q));
        const now = at(sk, q, J.foot_l);
        if (k > 0) try testing.expect(now.sub(prev).length() < 1.5 * target.sub(before).length() / 40 + 0.002);
        prev = now;
        if (k == 40) try testing.expect(now.sub(target).length() < 2e-3);
        arena.used -= p.groups.len;
    }
}

test "ik: the chain solver holds every joint limit over random targets and reaches the ones it can" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const joints = [_]u16{ J.tail1, J.tail2, J.tail3, J.tail4 };
    const start = at(sk, p, J.tail1);
    const reach: f32 = 0.6;
    var rng: Rng = .{ .s = 99 };
    var reached: u32 = 0;
    for ([_]f32{ 0.35, 0.7, 3.14 }) |limit| {
        for (0..300) |_| {
            const target = start.add(rng.dir().scale(rng.range(0.1, reach * 1.3)));
            const q = fx.pose(&arena);
            q.copy(p);
            var plan: ik.Plan = .{};
            plan.add(ik.Step.chain(&joints, target, limit, 24, 1));
            ik.apply(sk, q, &plan);
            for (joints[0..3]) |j| {
                const a = ik.angleOf(p_conj(p.joint(j).r, q.joint(j).r));
                try testing.expect(a <= limit + 2e-3);
            }
            const e = at(sk, q, J.tail4);
            const before = at(sk, p, J.tail4).sub(target).length();
            try testing.expect(e.sub(target).length() <= before + 1e-4);
            if (limit > 3 and target.sub(start).length() < reach * 0.9) {
                try testing.expect(e.sub(target).length() < 1e-2);
                reached += 1;
            }
            arena.used -= p.groups.len;
        }
    }
    try testing.expect(reached > 100);
}

fn p_conj(a: [4]f32, b: [4]f32) Quat {
    const qa = Quat{ .x = a[0], .y = a[1], .z = a[2], .w = a[3] };
    const qb = Quat{ .x = b[0], .y = b[1], .z = b[2], .w = b[3] };
    const d = qa.conjugate().mul(qb);
    return if (d.w < 0) .{ .x = -d.x, .y = -d.y, .z = -d.z, .w = -d.w } else d;
}

test "ik: look-at turns the aim to the target inside its limits and never past them" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const chain = [_]u16{ J.chest, J.neck, J.head };
    const aim0 = rotAt(sk, p, J.head).rotate(Vec3.v(0, 0, 1));
    const eye = at(sk, p, J.head);
    var rng: Rng = .{ .s = 5 };
    var inside: u32 = 0;
    for (0..400) |_| {
        const max_angle: f32 = 0.9;
        const target = eye.add(rng.dir().scale(rng.range(0.5, 4)));
        const q = fx.pose(&arena);
        q.copy(p);
        var plan: ik.Plan = .{};
        plan.add(ik.Step.lookAt(&chain, .{ .z = 1 }, target, max_angle, 1).withLimits(0.5));
        ik.apply(sk, q, &plan);
        const aim = rotAt(sk, q, J.head).rotate(Vec3.v(0, 0, 1));
        const turned = std.math.acos(std.math.clamp(aim.dot(aim0), -1, 1));
        try testing.expect(turned <= max_angle + 3e-3);
        for (chain) |j| try testing.expect(ik.angleOf(p_conj(p.joint(j).r, q.joint(j).r)) <= 0.5 + 2e-3);
        const want = at(sk, q, J.head).sub(eye).length();
        _ = want;
        const to_target = target.sub(at(sk, q, J.head)).normalized();
        const off = std.math.acos(std.math.clamp(aim.dot(to_target), -1, 1));
        const wanted = std.math.acos(std.math.clamp(aim0.dot(to_target), -1, 1));
        if (wanted < 0.4) {
            try testing.expect(off < 0.02);
            inside += 1;
        }
        arena.used -= p.groups.len;
    }
    try testing.expect(inside > 5);
}

test "ik: twist hands the twist of a joint to the twist joints in shares, and weight 0 changes nothing" {
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    const sk = &fx.sk;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    var t = p.joint(J.hand_l);
    const q = Quat.axisAngle(.{ .x = 1 }, 1.2);
    t.r = .{ q.x, q.y, q.z, q.w };
    p.setJoint(J.hand_l, t);
    const out = fx.pose(&arena);
    out.copy(p);
    var plan: ik.Plan = .{};
    plan.add(ik.Step.twist(J.hand_l, &.{ J.upper_l, J.lower_l }, .{ .x = 1 }, 1));
    ik.apply(sk, out, &plan);
    const a = ik.angleOf(p_conj(p.joint(J.upper_l).r, out.joint(J.upper_l).r));
    const b = ik.angleOf(p_conj(p.joint(J.lower_l).r, out.joint(J.lower_l).r));
    try testing.expectApproxEqAbs(@as(f32, 0.6), a, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 1.2), b, 1e-3);
    const zero = fx.pose(&arena);
    zero.copy(p);
    plan.steps[0].weight = 0;
    ik.apply(sk, zero, &plan);
    try testing.expect(bitsEqual(p, zero));
}

test "ik: plans compare and hash by their steps, and an offset moves a joint by the vector" {
    var a: ik.Plan = .{};
    var b: ik.Plan = .{};
    a.add(ik.Step.offset(0, Vec3.v(0, -0.1, 0), 1));
    b.add(ik.Step.offset(0, Vec3.v(0, -0.1, 0), 1));
    try testing.expect(a.same(&b) and a.hash() == b.hash());
    b.steps[0].target[1] = -0.2;
    try testing.expect(!a.same(&b) and a.hash() != b.hash());
    const fx = try Fixture.create(.{ .gpa = std.testing.allocator });
    defer fx.destroy();
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = fx.pose(&arena);
    const h0 = at(&fx.sk, p, J.foot_l);
    ik.apply(&fx.sk, p, &a);
    const h1 = at(&fx.sk, p, J.foot_l);
    try testing.expect(h1.sub(h0).approx(Vec3.v(0, -0.1, 0), 1e-5));
}
