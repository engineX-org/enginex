const anim = @import("anim.zig");
const anim_lod = @import("anim_lod.zig");
const Assets = @import("../Assets.zig");
const attach = @import("attach.zig");
const camera3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ik = @import("ik.zig");
const m3 = @import("../math3d.zig");
const p3 = @import("../physics3d/physics3d.zig");
const pose_mod = @import("../anim/pose.zig");
const render = @import("render.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Entity = ecs.Entity;
const Rows = pose_mod.Rows;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world, body };
const L = p3.Layers(Layer);

const Env = struct {
    loaded: *Assets,
    link: ecs.RunLink,

    fn begin() !Env {
        const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
        loaded.files.setRoot("examples/anim3d/assets");
        return .{ .loaded = loaded, .link = .{ .gpa = std.testing.allocator, .assets = loaded } };
    }

    fn end(e: *Env) void {
        e.link.deinit();
        e.loaded.destroy();
    }
};

const Walker = struct { speed: f32 = 0.9, slope: f32 = 0, from_x: f32 = 0 };

fn walkFn(t: *tr.Transform3D, wk: *const Walker) void {
    t.pos.x += wk.speed * dt;
    t.pos.y = if (wk.slope > 0 and t.pos.x > wk.from_x) (t.pos.x - wk.from_x) * @tan(wk.slope) else 0;
}

fn walkSystem(w: *ecs.World) void {
    w.query(.{ *tr.Transform3D, *const Walker }).each(walkFn);
}

fn newWorld(o: struct { w: *ecs.World, workers: u32, physics: bool, link: *ecs.RunLink }) !void {
    o.w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = o.workers, .link = o.link });
    if (o.physics) p3.install(o.w, .{ .layers = L.Matrix.none() });
    tr.install3D(o.w);
    camera3d.install(o.w);
    render.install(o.w);
    ik.install(o.w, L.mask(&.{.world}));
    o.w.addSystem(.update, walkSystem);
}

fn ground(o: struct { w: *ecs.World, x: f32, y: f32, z: f32, hx: f32, hy: f32, hz: f32, rot: Quat }) void {
    _ = o.w.spawn(.{
        p3.Transform3D{ .pos = .{ .x = o.x, .y = o.y, .z = o.z }, .rot = o.rot },
        p3.Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = .{ .x = o.hx, .y = o.hy, .z = o.hz } }, .layer = .world },
    });
}

fn floor(w: *ecs.World) void {
    ground(.{ .w = w, .x = 0, .y = -0.5, .z = 0, .hx = 60, .hy = 0.5, .hz = 60, .rot = Quat.identity });
}

fn ramp(w: *ecs.World, x0: f32, deg: f32, len: f32) void {
    const th = std.math.degreesToRadians(deg);
    const half_t: f32 = 0.1;
    ground(.{ .w = w, .x = x0 + @cos(th) * len / 2 + @sin(th) * half_t, .y = @sin(th) * len / 2 - @cos(th) * half_t, .z = 0, .hx = len / 2, .hy = half_t, .hz = 4, .rot = Quat.axisAngle(.{ .z = 1 }, th) });
}

const legs = [_]ik.Constraint{
    .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
    .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r" },
};

fn spawnChar(w: *ecs.World, pos: Vec3, rot: Quat, clip: []const u8, rig: ?ik.IkRig) Entity {
    const e = w.spawn(.{
        tr.Transform3D{ .pos = pos, .rot = rot },
        tr.PrevTransform3D{},
        comps.Mesh3D{ .mesh = "character.glb", .cast_shadows = false },
        anim.Animator3D{ .clip = clip, .libraries = &.{"character_clips.glb"} },
    });
    if (rig) |r| w.add(e, r);
    return e;
}

fn modelOf(w: *ecs.World, e: Entity) *const @import("model.zig").Model {
    return &Assets.of(w).?.models.get(w.get(comps.Mesh3D, e).?.rt.asset).model;
}

fn jointModel(w: *ecs.World, e: Entity, name: []const u8) Vec3 {
    const md = modelOf(w, e);
    const j = attach.jointIndex(md, name).?;
    const rows = anim.FramePalettes.of(w).current(w.get(anim.Animator3D, e).?).?;
    const bind = attach.invertRows(md.skeleton.?.inverse_bind[j]);
    const m = pose_mod.mulRows(f32, rows[j], bind);
    return Vec3.v(m[3], m[7], m[11]);
}

fn jointWorld(w: *ecs.World, e: Entity, name: []const u8) Vec3 {
    const g = w.get(tr.GlobalTransform3D, e).?.*;
    return g.pos.add(g.rot.rotate(jointModel(w, e, name).mul(g.scale)));
}

fn paletteBytes(w: *ecs.World, e: Entity) []const u8 {
    const rows = anim.FramePalettes.of(w).current(w.get(anim.Animator3D, e).?).?;
    return std.mem.sliceAsBytes(rows);
}

fn groundAt(w: *ecs.World, x: f32, z: f32) f32 {
    const hit = p3.raycast(w, .{ .x = x, .y = 6, .z = z }, .{ .x = x, .y = -6, .z = z }, L.mask(&.{.world}), .{}) orelse return 0;
    return hit.point.y;
}

fn run(w: *ecs.World, n: usize) void {
    for (0..n) |_| w.update(dt);
}

const facing_x = Quat{ .x = 0, .y = 0.70710677, .z = 0, .w = 0.70710677 };

fn reachTarget(w: *ecs.World, e: Entity, hand: []const u8) Vec3 {
    run(w, 5);
    return jointWorld(w, e, hand);
}

fn armRig(target: Entity) ik.IkRig {
    return .{ .constraints = .init(&.{.{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target = target }}) };
}

test "ik: an arm reaches an entity that moves, an attachment on its hand follows the result, and the logic pose stays the clip's" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const probe = spawnChar(&w, .{ .x = 5 }, Quat.identity, "Idle_Loop", null);
    const p0 = reachTarget(&w, probe, "hand_r").sub(Vec3.v(5, 0, 0));
    const target = w.spawn(.{ tr.Transform3D{ .pos = p0.add(Vec3.v(0.1, 0.05, 0.12)) }, tr.PrevTransform3D{} });
    const hero = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", armRig(target));
    const prop = w.spawn(.{ tr.Transform3D{}, attach.JointAttachment{ .target = hero, .joint = "hand_r" }, tr.PrevTransform3D{} });
    var worst: f32 = 0;
    var logic_off: f32 = 0;
    var attach_off: f32 = 0;
    for (0..120) |i| {
        const a = @as(f32, @floatFromInt(i)) * 0.05;
        const goal = p0.add(Vec3.v(0.1 + 0.05 * @cos(a), 0.05 + 0.04 * @sin(a), 0.12));
        w.get(tr.Transform3D, target).?.pos = goal;
        w.update(dt);
        if (i < 4) continue;
        const hand = jointWorld(&w, hero, "hand_r");
        worst = @max(worst, hand.sub(goal).length());
        attach_off = @max(attach_off, w.get(tr.GlobalTransform3D, prop).?.pos.sub(hand).length());
        const logic = attach.jointWorldLogic(&w, hero, "hand_r").?;
        logic_off = @max(logic_off, logic.pos.sub(goal).length());
    }
    try std.testing.expect(worst < 0.01);
    try std.testing.expect(attach_off < 1e-3);
    try std.testing.expect(logic_off > 0.05);
}

fn rigFromStack(w: *ecs.World, hero: Entity, target: Entity) void {
    var gaze = [_][]const u8{ "spine_03", "neck_01", "Head" };
    var cs = [_]ik.Constraint{
        .{ .kind = .look_at, .joints = .init(&gaze), .target = target, .max_angle_deg = 50 },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target = target },
    };
    w.add(hero, ik.IkRig{ .constraints = .init(&cs) });
}

fn clobberStack() u64 {
    var junk: [4096]u64 = undefined;
    for (&junk, 0..) |*x, i| x.* = 0xdead_beef ^ i;
    std.mem.doNotOptimizeAway(&junk);
    return junk[17];
}

test "ik: constraints set from a stack array that is gone are the rig's own: they read back as set and the arm reaches" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const probe = spawnChar(&w, .{ .x = 5 }, Quat.identity, "Idle_Loop", null);
    const goal = reachTarget(&w, probe, "hand_r").sub(Vec3.v(5, 0, 0)).add(Vec3.v(0.1, 0.05, 0.12));
    const target = w.spawn(.{ tr.Transform3D{ .pos = goal }, tr.PrevTransform3D{} });
    const hero = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", null);
    rigFromStack(&w, hero, target);
    _ = clobberStack();
    run(&w, 5);
    _ = clobberStack();
    const rig = w.get(ik.IkRig, hero).?;
    const cs = rig.constraints.slice();
    try std.testing.expectEqual(@as(usize, 2), cs.len);
    try std.testing.expectEqual(ik.Kind.look_at, cs[0].kind);
    try std.testing.expectEqual(@as(usize, 3), cs[0].joints.len);
    try std.testing.expectEqualStrings("neck_01", cs[0].joints.slice()[1]);
    try std.testing.expectEqual(ik.Kind.two_bone, cs[1].kind);
    try std.testing.expectEqualStrings("upperarm_r", cs[1].root);
    try std.testing.expectEqual(target, cs[1].target);
    try std.testing.expect(rig.rt.slots[0].ok and rig.rt.slots[1].ok);
    try std.testing.expect(jointWorld(&w, hero, "hand_r").sub(goal).length() < 0.01);
}

test "ik: a target out of reach leaves the arm at full extension and the Inspector says what is wrong with a bad name" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const far = w.spawn(.{ tr.Transform3D{ .pos = .{ .x = 0.3, .y = 1.2, .z = 5 } }, tr.PrevTransform3D{} });
    const hero = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", armRig(far));
    run(&w, 10);
    const shoulder = jointWorld(&w, hero, "upperarm_r");
    const elbow = jointWorld(&w, hero, "lowerarm_r");
    const hand = jointWorld(&w, hero, "hand_r");
    const reach = elbow.sub(shoulder).length() + hand.sub(elbow).length();
    try std.testing.expectApproxEqAbs(reach, hand.sub(shoulder).length(), 2e-3);
    const to_far = Vec3.v(0.3, 1.2, 5).sub(shoulder).normalized();
    try std.testing.expect(hand.sub(shoulder).normalized().dot(to_far) > 0.999);

    const rig = w.get(ik.IkRig, hero).?;
    const bad = [_]ik.Constraint{.{ .kind = .two_bone, .root = "upperarm_r", .mid = "elbow", .tip = "hand_r" }};
    rig.constraints = .init(&bad);
    run(&w, 3);
    var notes: scene.Notes = .{};
    ik.IkRig.sceneNotes(rig, &w, hero, &notes);
    var found = false;
    for (notes.all()) |n| {
        if (!n.ok and std.mem.find(u8, n.message(), "no joint 'elbow'") != null) found = true;
    }
    try std.testing.expect(found);
    try std.testing.expect(!rig.rt.active);
}

fn clipRun(w: *ecs.World, e: Entity, n: usize, out: *std.ArrayList(Vec3)) !void {
    for (0..n) |_| {
        w.update(dt);
        for ([_][]const u8{ "pelvis", "hand_r", "foot_l", "foot_r", "Head", "hand_l" }) |name| try out.append(std.testing.allocator, jointModel(w, e, name));
    }
}

fn stepSizes(series: []const Vec3, per: usize, out: []f32) void {
    const ticks = series.len / per;
    for (1..ticks) |t| {
        var worst: f32 = 0;
        for (0..per) |j| worst = @max(worst, series[t * per + j].sub(series[(t - 1) * per + j]).length());
        out[t] = worst;
    }
    out[0] = 0;
}

test "ik: weight 0 leaves the palette bit-equal to no IK, and ramping the weight moves joints no faster than the clip plus the reach" {
    var env = try Env.begin();
    defer env.end();
    for ([_]bool{ true, false }) |lod| {
        var w: ecs.World = undefined;
        try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
        defer w.deinit();
        anim_lod.Settings.of(&w).* = if (lod) .{} else anim_lod.off;
        const reach_probe = spawnChar(&w, .{ .x = 9 }, Quat.identity, "Walk_Loop", null);
        const p0 = reachTarget(&w, reach_probe, "hand_r").sub(Vec3.v(9, 0, 0));
        const target = w.spawn(.{ tr.Transform3D{ .pos = p0.add(Vec3.v(0.2, 0.35, 0.3)) }, tr.PrevTransform3D{} });
        const plain = spawnChar(&w, .{ .x = 3 }, Quat.identity, "Walk_Loop", null);
        const rigged = spawnChar(&w, .{}, Quat.identity, "Walk_Loop", armRig(target));
        run(&w, 1);
        const rig = w.get(ik.IkRig, rigged).?;
        const arm_c = [_]ik.Constraint{.{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target = target, .weight = 0 }};
        rig.constraints = .init(&arm_c);
        for (0..30) |_| {
            w.update(dt);
            try std.testing.expectEqualSlices(u8, paletteBytes(&w, plain), paletteBytes(&w, rigged));
        }
        rig.weight = 0;
        rig.constraints = armRig(target).constraints;
        for (0..30) |_| {
            w.update(dt);
            try std.testing.expectEqualSlices(u8, paletteBytes(&w, plain), paletteBytes(&w, rigged));
        }
        rig.weight = 1;
        var base: std.ArrayList(Vec3) = .empty;
        defer base.deinit(std.testing.allocator);
        var ramped: std.ArrayList(Vec3) = .empty;
        defer ramped.deinit(std.testing.allocator);
        const frames = 90;
        for (0..frames) |i| {
            rig.weight = @as(f32, @floatFromInt(i)) / (frames - 1);
            w.update(dt);
            for ([_][]const u8{ "pelvis", "hand_r", "foot_l", "foot_r", "Head", "hand_l" }) |name| {
                try base.append(std.testing.allocator, jointModel(&w, plain, name));
                try ramped.append(std.testing.allocator, jointModel(&w, rigged, name));
            }
        }
        var sb: [frames]f32 = undefined;
        var sr: [frames]f32 = undefined;
        stepSizes(base.items, 6, &sb);
        stepSizes(ramped.items, 6, &sr);
        var moved: f32 = 0;
        for (0..frames * 6) |k| moved = @max(moved, ramped.items[k].sub(base.items[k]).length());
        try std.testing.expect(moved > 0.1);
        var worst_excess: f32 = 0;
        for (1..frames) |t| worst_excess = @max(worst_excess, sr[t] - sb[t]);
        try std.testing.expect(worst_excess < 2.5 * moved / frames + 0.003);
    }
}

const Run = struct { hash: u64 = 0, worst_ik: f32 = 0, worst_plain: f32 = 0, hips_min: f32 = 0 };

fn slopeRun(env: *Env, o: struct { workers: u32, deg: f32, with_ik: bool }) !Run {
    const workers = o.workers;
    const deg = o.deg;
    const with_ik = o.with_ik;
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = workers, .physics = true, .link = &env.link });
    defer w.deinit();
    floor(&w);
    ramp(&w, 0, deg, 8);
    const rig = ik.IkRig{ .hips = "pelvis", .constraints = .init(&legs) };
    const hero = spawnChar(&w, .{ .x = -0.6 }, facing_x, "Walk_Loop", if (with_ik) rig else null);
    w.add(hero, Walker{ .slope = std.math.degreesToRadians(deg) });
    const refc = spawnChar(&w, .{ .x = -0.6, .z = 12 }, facing_x, "Walk_Loop", null);
    const flat = spawnChar(&w, .{ .x = -0.6, .z = 14 }, facing_x, "Walk_Loop", null);
    _ = flat;
    var res: Run = .{};
    var h = std.hash.Wyhash.init(0);
    var ref_pelvis_min: f32 = 100;
    for (0..260) |i| {
        w.update(dt);
        if (i < 10) continue;
        h.update(paletteBytes(&w, hero));
        for ([_][]const u8{ "foot_l", "foot_r" }) |name| {
            const f = jointWorld(&w, hero, name);
            const clearance = f.y - groundAt(&w, f.x, f.z);
            const r = jointWorld(&w, refc, name);
            const flat_clear = r.y - groundAt(&w, r.x, r.z);
            const d = @abs(clearance - flat_clear);
            if (with_ik) res.worst_ik = @max(res.worst_ik, d) else res.worst_plain = @max(res.worst_plain, d);
        }
        ref_pelvis_min = @min(ref_pelvis_min, jointWorld(&w, refc, "pelvis").y);
    }
    res.hash = h.final();
    return res;
}

test "ik: feet stay on a slope while the character walks up it, the same for 0 and 4 workers, and the feet leave it without IK" {
    var env = try Env.begin();
    defer env.end();
    const a = try slopeRun(&env, .{ .workers = 0, .deg = 16, .with_ik = true });
    const b = try slopeRun(&env, .{ .workers = 4, .deg = 16, .with_ik = true });
    const plain = try slopeRun(&env, .{ .workers = 0, .deg = 16, .with_ik = false });
    try std.testing.expectEqual(a.hash, b.hash);
    try std.testing.expect(a.worst_ik < 0.035);
    try std.testing.expect(plain.worst_plain > 0.07);
}

test "ik: the hips drop by what the lower foot needs on a ledge and both feet stand on their own ground" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = true, .link = &env.link });
    defer w.deinit();
    ground(.{ .w = &w, .x = -3, .y = -0.5, .z = 0, .hx = 3, .hy = 0.5, .hz = 20, .rot = Quat.identity });
    ground(.{ .w = &w, .x = 3, .y = -0.7, .z = 0, .hx = 3, .hy = 0.5, .hz = 20, .rot = Quat.identity });
    const rig = ik.IkRig{ .hips = "pelvis", .constraints = .init(&legs) };
    const hero = spawnChar(&w, .{ .z = 0 }, Quat.identity, "Idle_Loop", rig);
    const plain = spawnChar(&w, .{ .z = 8, .x = -2 }, Quat.identity, "Idle_Loop", null);
    run(&w, 40);
    const r = w.get(ik.IkRig, hero).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.2), r.rt.hips_drop, 0.01);
    const pelvis = jointWorld(&w, hero, "pelvis").y - jointWorld(&w, plain, "pelvis").y;
    try std.testing.expectApproxEqAbs(@as(f32, -0.2), pelvis, 0.015);
    for ([_][]const u8{ "foot_l", "foot_r" }) |name| {
        const f = jointWorld(&w, hero, name);
        const clear = f.y - groundAt(&w, f.x, f.z);
        const q = jointWorld(&w, plain, name);
        const flat_clear = q.y - groundAt(&w, q.x, q.z);
        try std.testing.expectApproxEqAbs(flat_clear, clear, 0.02);
    }
}

test "ik: an entity with IK never shares a pose with one without, and two with the same plan do" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const probe = spawnChar(&w, .{ .x = 20 }, Quat.identity, "Idle_Loop", null);
    const p0 = reachTarget(&w, probe, "hand_r").sub(Vec3.v(20, 0, 0));
    const point = [_]ik.Constraint{.{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target_pos = p0.add(Vec3.v(0.1, 0.15, 0.15)) }};
    const rig: ik.IkRig = .{ .constraints = .init(&point) };
    const plain = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", null);
    const plain2 = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", null);
    const with_ik = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", rig);
    const twin = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", rig);
    run(&w, 8);
    try std.testing.expectEqual(@as(u32, 2), anim_lod.State.of(&w).stats.shared);
    try std.testing.expectEqualSlices(u8, paletteBytes(&w, plain), paletteBytes(&w, plain2));
    try std.testing.expectEqualSlices(u8, paletteBytes(&w, with_ik), paletteBytes(&w, twin));
    try std.testing.expect(!std.mem.eql(u8, paletteBytes(&w, plain), paletteBytes(&w, with_ik)));
}

test "ik: a far entity skips IK at its low level of detail and shows the pose of one without" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .fov_deg = 55, .far = 200 } });
    const point = [_]ik.Constraint{.{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target_pos = .{ .x = 0.4, .y = 1.3, .z = -59.4 } }};
    const rig: ik.IkRig = .{ .constraints = .init(&point) };
    const near_plain = spawnChar(&w, .{ .x = 0, .z = -4 }, Quat.identity, "Idle_Loop", null);
    const near_ik = spawnChar(&w, .{ .x = 1, .z = -4 }, Quat.identity, "Idle_Loop", rig);
    const far_plain = spawnChar(&w, .{ .x = 0, .z = -60 }, Quat.identity, "Idle_Loop", null);
    for (0..3) |_| _ = w.spawn(.{tr.Transform3D{}});
    const far_ik = spawnChar(&w, .{ .x = 0.0, .z = -60 }, Quat.identity, "Idle_Loop", rig);
    run(&w, 24);
    try std.testing.expect(w.get(anim.Animator3D, far_ik).?.lod.base_only);
    try std.testing.expect(!w.get(anim.Animator3D, near_ik).?.lod.base_only);
    try std.testing.expectEqualSlices(u8, paletteBytes(&w, far_plain), paletteBytes(&w, far_ik));
    try std.testing.expect(!std.mem.eql(u8, paletteBytes(&w, near_plain), paletteBytes(&w, near_ik)));
}

test "ik: an entity that was hidden gets its IK pose in the frame that draws it again" {
    var env = try Env.begin();
    defer env.end();
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    env.link.gfx = gx;
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const probe = spawnChar(&w, .{ .x = 20, .z = -4 }, Quat.identity, "Idle_Loop", null);
    const p0 = reachTarget(&w, probe, "hand_r").sub(Vec3.v(20, 0, -4));
    const goal = p0.add(Vec3.v(0.12, 0.2, 0.18)).add(Vec3.v(0, 0, -4));
    const target = w.spawn(.{ tr.Transform3D{ .pos = goal }, tr.PrevTransform3D{} });
    const hero = spawnChar(&w, .{ .z = -4 }, Quat.identity, "Idle_Loop", armRig(target));
    const view = camera3d.current(&w);
    for (0..20) |_| {
        w.update(dt);
        render.Render3d.beginFrame(&w, view, 1);
    }
    try std.testing.expect(!w.get(anim.Animator3D, hero).?.lod.stale);
    try std.testing.expect(jointWorld(&w, hero, "hand_r").sub(goal).length() < 0.01);
    w.get(tr.Transform3D, hero).?.pos = .{ .z = 30 };
    w.get(tr.Transform3D, target).?.pos = goal.add(Vec3.v(0, 0, 34));
    for (0..30) |_| {
        w.update(dt);
        render.Render3d.beginFrame(&w, view, 1);
    }
    try std.testing.expect(w.get(anim.Animator3D, hero).?.lod.stale);
    w.get(tr.Transform3D, hero).?.pos = .{ .z = -4 };
    w.get(tr.Transform3D, target).?.pos = goal;
    w.update(dt);
    render.Render3d.beginFrame(&w, view, 1);
    try std.testing.expect(!w.get(anim.Animator3D, hero).?.lod.stale);
    try std.testing.expect(jointWorld(&w, hero, "hand_r").sub(goal).length() < 0.02);
}

fn worldRot(w: *ecs.World, e: Entity, j: usize) Quat {
    const md = modelOf(w, e);
    const rows = anim.FramePalettes.of(w).current(w.get(anim.Animator3D, e).?).?;
    return @import("../anim/ik.zig").rotationOf(pose_mod.mulRows(f32, rows[j], attach.invertRows(md.skeleton.?.inverse_bind[j])));
}

fn localTurn(w: *ecs.World, a: Entity, b: Entity, name: []const u8) f32 {
    const md = modelOf(w, a);
    const j = attach.jointIndex(md, name).?;
    const p: usize = @intCast(md.skeleton.?.parent[j]);
    const la = worldRot(w, a, p).conjugate().mul(worldRot(w, a, j));
    const lb = worldRot(w, b, p).conjugate().mul(worldRot(w, b, j));
    return @import("../anim/ik.zig").angleOf(lb.conjugate().mul(la));
}

test "ik: look-at and chain constraints on a character keep every joint inside its limits" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = false, .link = &env.link });
    defer w.deinit();
    const gaze = w.spawn(.{ tr.Transform3D{ .pos = .{ .x = 1.5, .y = 1.7, .z = 2 } }, tr.PrevTransform3D{} });
    const cs = [_]ik.Constraint{
        .{ .kind = .look_at, .joints = .init(&.{ "spine_03", "neck_01", "Head" }), .target = gaze, .max_angle_deg = 40, .limit_deg = 25 },
        .{ .kind = .chain, .joints = .init(&.{ "clavicle_l", "upperarm_l", "lowerarm_l", "hand_l" }), .target_pos = .{ .x = -0.4, .y = 1.0, .z = 0.5 }, .limit_deg = 30 },
    };
    const hero = spawnChar(&w, .{}, Quat.identity, "Idle_Loop", .{ .constraints = .init(&cs) });
    const plain = spawnChar(&w, .{ .x = 6 }, Quat.identity, "Idle_Loop", null);
    run(&w, 20);
    const md = modelOf(&w, hero);
    const limit: f32 = std.math.degreesToRadians(25);
    var any_turn = false;
    for ([_][]const u8{ "spine_03", "neck_01", "Head" }) |n| {
        const t = localTurn(&w, hero, plain, n);
        try std.testing.expect(t <= limit + 0.01);
        any_turn = any_turn or t > 0.02;
    }
    try std.testing.expect(any_turn);
    const head = attach.jointIndex(md, "Head").?;
    const total = @import("../anim/ik.zig").angleOf(worldRot(&w, plain, head).conjugate().mul(worldRot(&w, hero, head)));
    try std.testing.expect(total <= std.math.degreesToRadians(40) * 1.2);
    for ([_][]const u8{ "clavicle_l", "upperarm_l", "lowerarm_l" }) |n| {
        try std.testing.expect(localTurn(&w, hero, plain, n) <= std.math.degreesToRadians(30) + 0.01);
    }
}

test "ik: probe gives a constraint's chain, target, pole and foot ray in world space and leaves the rig as it was" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(.{ .w = &w, .workers = 0, .physics = true, .link = &env.link });
    defer w.deinit();
    floor(&w);
    const at = Vec3.v(3, 0.1, -2);
    const plain = spawnChar(&w, at.add(Vec3.v(8, 0, 0)), facing_x, "Idle_Loop", null);
    const hand0 = reachTarget(&w, plain, "hand_r").sub(Vec3.v(8, 0, 0));
    const anchor = w.spawn(.{ tr.Transform3D{ .pos = hand0.add(Vec3.v(0.05, 0.1, 0.05)), .rot = facing_x, .scale = .{ .x = 2, .y = 2, .z = 2 } }, tr.PrevTransform3D{} });
    const cs = [_]ik.Constraint{
        .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .soft = 0, .target = anchor, .target_pos = .{ .x = 0.02 }, .use_pole = true, .pole = anchor, .pole_pos = .{ .y = -0.3 } },
        .{ .kind = .look_at, .joints = .init(&.{ "spine_03", "neck_01", "Head" }), .target_pos = .{ .x = 4, .y = 1.6, .z = 3 }, .max_angle_deg = 50, .weight = 0 },
        .{ .kind = .chain, .joints = .init(&.{ "clavicle_l", "upperarm_l", "lowerarm_l", "hand_l" }), .target_pos = .{ .x = 3, .y = 1.2, .z = -2.6 }, .limit_deg = 30 },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "no_such_joint" },
    };
    const hero = spawnChar(&w, at, facing_x, "Idle_Loop", .{ .hips = "pelvis", .constraints = .init(&cs) });
    run(&w, 10);
    const rig = w.get(ik.IkRig, hero).?;
    const plan_before = rig.rt.plan;
    const slots_before = rig.rt.slots;

    const foot = ik.probe(&w, hero, 0, true).?;
    const foot_logic = attach.jointWorldLogic(&w, hero, "foot_l").?.pos;
    try std.testing.expect(foot.ray.?[0].sub(foot_logic.add(Vec3.v(0, 0.4, 0))).length() < 1e-3);
    try std.testing.expect(foot.ray.?[1].sub(foot_logic.sub(Vec3.v(0, 0.8, 0))).length() < 1e-3);
    try std.testing.expect(@abs(foot.hit.?.y) < 1e-3);
    try std.testing.expect(foot.hit.?.sub(Vec3.v(foot_logic.x, 0, foot_logic.z)).length() < 1e-3);
    try std.testing.expect(foot.normal.sub(Vec3.up).length() < 1e-3);
    try std.testing.expect(foot.target.?.y < foot_logic.y - 0.05);
    try std.testing.expect(foot.joints[2].sub(jointWorld(&w, hero, "foot_l")).length() < 2e-3);

    const arm = ik.probe(&w, hero, 1, true).?;
    const g = w.get(tr.GlobalTransform3D, anchor).?.*;
    const want_target = g.pos.add(g.rot.rotate(Vec3.v(0.04, 0, 0)));
    try std.testing.expect(arm.target.?.sub(want_target).length() < 1e-4);
    try std.testing.expect(ik.probe(&w, hero, 1, false).?.target.?.sub(want_target).length() < 1e-4);
    try std.testing.expect(arm.pole.?.sub(g.pos.add(Vec3.v(0, -0.6, 0))).length() < 1e-4);
    try std.testing.expectEqual(@as(u8, 3), arm.n);
    try std.testing.expect(arm.joints[2].sub(want_target).length() < 0.01);
    try std.testing.expect(arm.joints[2].sub(jointWorld(&w, hero, "hand_r")).length() < 2e-3);
    try std.testing.expectEqual(@as(f32, 1), arm.weight);

    const look = ik.probe(&w, hero, 2, false).?;
    try std.testing.expectEqual(@as(f32, 0), look.weight);
    try std.testing.expect(look.target.?.sub(Vec3.v(4, 1.6, 3)).length() < 1e-5);
    try std.testing.expect(look.pole == null);
    const head = attach.jointWorldLogic(&w, hero, "Head").?;
    try std.testing.expect(look.aim.sub(head.rot.rotate(.{ .z = 1 })).length() < 1e-3);
    try std.testing.expect(@abs(look.max_angle - std.math.degreesToRadians(50.0)) < 1e-5);

    const chain = ik.probe(&w, hero, 3, false).?;
    try std.testing.expectEqual(@as(u8, 4), chain.n);
    for (0..3) |i| {
        const bone = chain.joints[i + 1].sub(chain.joints[i]).normalized();
        const turn = std.math.acos(std.math.clamp(bone.dot(chain.limit_axes[i]), -1, 1));
        try std.testing.expect(turn <= chain.limit + 0.01);
    }

    try std.testing.expect(ik.probe(&w, hero, 4, false) == null);
    try std.testing.expect(ik.probe(&w, hero, 5, false) == null);
    try std.testing.expect(ik.probe(&w, plain, 0, false) == null);
    try std.testing.expect(rig.rt.plan.same(&plan_before));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&slots_before), std.mem.asBytes(&rig.rt.slots));
}

fn twistScene(comptime joints: []const u8) [:0]const u8 {
    return ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .IkRig = .{ .constraints = .{ .{ .kind = .twist, .tip = \"hand_l\", .twist_joints = .{ " ++ joints ++ " } } } } } } } }";
}

test "ik: a twist takes at most 7 twist joints, as many as its chain holds beside the source: a scene with 8 keeps the rig unread and names the limit" {
    const reg = scene.Registry.init(scene.builtin_components);
    var w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = std.testing.allocator, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    const seven = "\"a\", \"b\", \"c\", \"d\", \"e\", \"f\", \"g\"";
    var loaded = try scene.loadBytes(&w, &prefabs, "seven.scene", twistScene(seven), .{});
    defer loaded.deinit();
    const c = w.get(ik.IkRig, loaded.find(1).?).?.constraints.slice()[0];
    try std.testing.expectEqual(@as(usize, 7), c.twist_joints.len);
    try std.testing.expectEqualStrings("g", c.twist_joints.slice()[6]);
    var kept = try scene.loadBytes(&w, &prefabs, "eight.scene", twistScene(seven ++ ", \"h\""), .{ .quiet = true, .scope = 2 });
    defer kept.deinit();
    try std.testing.expectEqual(@as(usize, 1), kept.problems.len);
    try std.testing.expect(std.mem.find(u8, kept.problems[0], "expected at most 7 items, found 8") != null);
}
