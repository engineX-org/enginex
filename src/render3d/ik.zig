//! Inverse kinematics and constraints on a skinned entity: `IkRig` lists the constraints that run on the pose after the clip or
//! the animation graph made it and before the bone palette is built, so the skin, the motion vectors and the joints that
//! `JointAttachment` follows all see the result.
//!
//!     world.add(hero, render3d.IkRig{ .hips = "pelvis", .constraints = .init(&.{
//!         .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
//!         .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r" },
//!         .{ .kind = .look_at, .joints = .init(&.{ "spine_03", "neck_01", "Head" }), .target = camera_entity, .max_angle_deg = 70 },
//!         .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target = rail, .target_pos = .{ .y = 0.1 }, .match_rotation = true },
//!     }) });
//!     render3d.ik.install(&world, mask_of_the_ground_layers);   // foot placement
//!
//! The entity needs a `Mesh3D` with a skinned model and an `Animator3D` (with or without an `AnimGraph`). A constraint
//! has a `kind`, a `weight` from 0 to 1 and the rig has one too; a weight of 0 leaves the pose bit-equal to the entity without IK.
//! Joints are named like those of `JointAttachment` (the glTF node name) and resolve when the model loads and again when a name
//! or the model changes; a name the model lacks, or joints that are not parent and child, show in the Inspector and
//! disable that constraint. The rig holds its constraints, up to `max_constraints`, and each constraint its joint names: up to 8
//! `joints`, and up to 7 `twist_joints`, since the twist's chain also holds the source.
//!
//! Targets and poles. `target` is an entity or null; `target_pos` is a point in that entity's space, or in world space when
//! there is no entity. `pole` and `pole_pos` do the same for the direction the knee or elbow points to. `smooth` is a time in
//! seconds: the target the solver sees follows the real one with that lag (a damped follow), so a target that jumps does not
//! make the limb snap.
//!
//! Kinds (the solvers are in `anim/ik.zig`):
//!
//!  - `two_bone`: `root`, `mid`, `tip` reach the target; `soft` eases the limb into full extension; `match_rotation` turns the tip
//!    to the target entity's rotation.
//!  - `look_at`: `joints` (root of the chain first) turn the `aim_axis` of the last one to the target, at most `max_angle_deg` as a
//!    whole and `limit_deg` for each joint.
//!  - `chain`: cyclic coordinate descent moves the last of `joints` to the target; every joint but the last stays within `limit_deg`
//!    of the animation.
//!  - `twist`: the twist of `tip` about its bone is spread over `twist_joints`, the last of them taking all of it.
//!  - `foot`: a leg (`root`, `mid`, `tip`) is placed on the ground. A ray goes down from the animated foot; where it hits, the
//!    foot is raised or lowered by what the ground is above or below the entity's origin, the foot tilts to the ground's normal
//!    when it is planted, and the rig's `hips` joint drops by the largest drop of its feet (at most `max_drop`) so both feet reach.
//!    The entity's origin is where the animation's floor is, as it is for a character controller. The rays are cast in a serial pass
//!    before the poses are evaluated (`gather`), from the pose the animation made one tick earlier, so no result depends on a thread.
//!
//! In the tick. `render`'s animation system calls `gather` first: it resolves names, reads the targets, casts the rays, smooths and
//! writes the entity's `Plan` of steps in model space into `IkRig.rt`. The evaluation (`anim_lod.tick`, or the plain path)
//! applies that plan to the pose of every entity it evaluates. Entities in a low detail (`Animator3D.lod.base_only`, the rate
//! level of detail of far entities) skip IK. An entity with IK never shares a pose with another that has a different plan: the plan
//! is part of the key shared poses use. A hidden entity is not gathered; when a frame draws it again `catchUp` gathers and evaluates it.
//!
//! `attach.jointWorldLogic` and `anim.jointWorldLogic` stay the pose of the clip or graph without IK: they are the logic side, the same for
//! 0 and N workers and every level of detail, and IK depends on the world (rays) and on the tick history (smoothing).
const anim = @import("anim.zig");
const anim_graph = @import("anim_graph.zig");
const anim_lod = @import("anim_lod.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const attach = @import("attach.zig");
const ecs = @import("../ecs/ecs.zig");
const ikm = @import("../anim/ik.zig");
const m3 = @import("../math3d.zig");
const Mesh3D = @import("components.zig").Mesh3D;
const model_mod = @import("model.zig");
const p3 = @import("../physics3d/physics3d.zig");
const pose_mod = @import("../anim/pose.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Entity = ecs.Entity;
const Model = model_mod.Model;
const Animator3D = anim.Animator3D;
const GlobalTransform3D = tr.GlobalTransform3D;

pub const Plan = ikm.Plan;
pub const max_constraints = 8;

pub const Kind = enum { two_bone, look_at, chain, twist, foot };

pub const Joints = scene.BoundedList([]const u8, ikm.max_chain);
pub const TwistJoints = scene.BoundedList([]const u8, ikm.max_chain - 1);
pub const Constraints = scene.BoundedList(Constraint, max_constraints);

pub const Constraint = struct {
    kind: Kind = .two_bone,
    weight: f32 = 1,
    /// The joints of a limb: `two_bone` and `foot` use `root`, `mid` and `tip`; `twist` uses `tip` as its source.
    root: []const u8 = "",
    mid: []const u8 = "",
    tip: []const u8 = "",
    /// The joints of a `look_at` or `chain`, parent first.
    joints: Joints = .{},
    /// The joints of a `twist` that take the twist of `tip`, from the root of the limb towards `tip`.
    twist_joints: TwistJoints = .{},
    /// The entity whose space `target_pos` is in; null for the world.
    target: Entity = Entity.null_entity,
    target_pos: Vec3 = .{},
    use_pole: bool = false,
    pole: Entity = Entity.null_entity,
    pole_pos: Vec3 = .{},
    /// Turns the tip to the rotation of the target entity.
    match_rotation: bool = false,
    /// Seconds a target takes to catch up with where it is; 0 is no lag.
    smooth: f32 = 0,
    /// Two-bone: the share of the limb's length near full extension over which the reach eases.
    soft: f32 = 0.05,
    /// Look-at: the axis of the last joint that looks at the target, in that joint's frame.
    aim_axis: Vec3 = .{ .z = 1 },
    max_angle_deg: f32 = 70,
    /// Look-at and chain: the most one joint turns from the animation.
    limit_deg: f32 = 45,
    iterations: u8 = 12,
    /// Foot: how far above and below the animated foot the ray goes, in metres.
    ray_up: f32 = 0.4,
    ray_down: f32 = 0.8,
    /// Foot: the most the foot tilts to the ground's normal, and the height above its rest height over which the tilt fades out.
    max_tilt_deg: f32 = 35,
    plant_height: f32 = 0.08,

    pub const scene_hints = .{
        .weight = .{ .min = 0, .max = 1, .step = 0.05 },
        .root = .{ .pick = .{ .joint = .{} }, .reported = true, .when = .{ .kind = .{ .two_bone, .foot } } },
        .mid = .{ .pick = .{ .joint = .{} }, .reported = true, .when = .{ .kind = .{ .two_bone, .foot } } },
        .tip = .{ .pick = .{ .joint = .{} }, .reported = true, .when = .{ .kind = .{ .two_bone, .foot, .twist } } },
        .joints = .{ .pick = .{ .joint = .{} }, .reported = true, .when = .{ .kind = .{ .look_at, .chain } } },
        .twist_joints = .{ .pick = .{ .joint = .{} }, .reported = true, .when = .{ .kind = .{.twist} } },
        .target = .{ .pick = .{ .entity_with = .{ .component = tr.Transform3D } }, .when = .{ .kind = .{ .two_bone, .look_at, .chain } } },
        .target_pos = .{ .when = .{ .kind = .{ .two_bone, .look_at, .chain } } },
        .use_pole = .{ .when = .{ .kind = .{ .two_bone, .chain } } },
        .pole = .{ .pick = .{ .entity_with = .{ .component = tr.Transform3D } }, .when = .{ .kind = .{ .two_bone, .chain } } },
        .pole_pos = .{ .when = .{ .kind = .{ .two_bone, .chain } } },
        .match_rotation = .{ .when = .{ .kind = .{ .two_bone, .chain } } },
        .smooth = .{ .min = 0, .max = 2, .step = 0.01, .when = .{ .kind = .{ .two_bone, .look_at, .chain } } },
        .soft = .{ .min = 0, .max = 0.5, .step = 0.01, .when = .{ .kind = .{ .two_bone, .foot } } },
        .aim_axis = .{ .when = .{ .kind = .{.look_at} } },
        .max_angle_deg = .{ .min = 0, .max = 180, .step = 1, .when = .{ .kind = .{.look_at} } },
        .limit_deg = .{ .min = 0, .max = 180, .step = 1, .when = .{ .kind = .{ .look_at, .chain } } },
        .iterations = .{ .when = .{ .kind = .{.chain} } },
        .ray_up = .{ .when = .{ .kind = .{.foot} } },
        .ray_down = .{ .when = .{ .kind = .{.foot} } },
        .max_tilt_deg = .{ .min = 0, .max = 90, .step = 1, .when = .{ .kind = .{.foot} } },
        .plant_height = .{ .when = .{ .kind = .{.foot} } },
    };
};

/// The inverse kinematics constraints that adjust the pose of the entity's `Animator3D` before the skin is drawn.
pub const IkRig = struct {
    pub const scene_group = "Animation";
    pub const scene_dims = .@"3d";
    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{ .weight = .{ .min = 0, .max = 1, .step = 0.05 }, .hips = .{ .pick = .{ .joint = .{} }, .reported = true } };

    /// Scales the effect of every constraint, 0 to 1. 0 leaves the animated pose unchanged.
    weight: f32 = 1,
    /// The joint that drops so the feet reach the ground (`foot` constraints).
    hips: []const u8 = "",
    /// The most the hips drop, in metres.
    max_drop: f32 = 0.4,
    /// Seconds the ground height and slope under a foot take to settle after they change. 0 follows the ground at once.
    ground_smooth: f32 = 0.06,
    /// The constraints, run in order.
    constraints: Constraints = .{},

    rt: Rt = .{},

    pub const Rt = struct {
        key: u64 = 0,
        state: State = .unresolved,
        hips: u16 = 0,
        hips_ok: bool = false,
        slots: [max_constraints]Slot = @splat(.{}),
        plan: Plan = .{},
        active: bool = false,
        stale: bool = true,
        hips_drop: f32 = 0,
    };

    pub fn sceneNotes(r: *const IkRig, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        const mr = w.get(Mesh3D, e) orelse {
            out.problem("needs a Mesh3D with a skinned model", .{});
            return;
        };
        if (w.get(Animator3D, e) == null) out.problem("needs an Animator3D: IK works on the pose it makes", .{});
        if (mr.rt.asset == assets.invalid) {
            out.info("waiting for the model to load", .{});
            return;
        }
        const md = &(Assets.of(w) orelse return).models.get(mr.rt.asset).model;
        if (md.skeleton == null) {
            out.problem("{s} has no joints", .{mr.mesh});
            return;
        }
        var needs_hips = false;
        for (r.constraints.slice(), 0..) |c, i| {
            needs_hips = needs_hips or c.kind == .foot;
            if (r.rt.state == .ok and r.rt.slots[i].ok) {
                out.info("{d}: {s} ok", .{ i, @tagName(c.kind) });
            } else switch (missingJoint(md, c)) {
                .name => |n| out.problem("{d}: {s} has no joint '{s}'", .{ i, mr.mesh, n }),
                .not_chain => out.problem("{d}: the joints are not parent and child in order", .{i}),
                .none => out.info("{d}: not resolved yet", .{i}),
            }
        }
        if (needs_hips and r.hips.len > 0 and jointIndex(md, r.hips) == null) out.problem("{s} has no joint '{s}' for the hips", .{ mr.mesh, r.hips });
        if (needs_hips and r.hips.len == 0) out.info("no hips joint: feet reach without the body dropping", .{});
        if (needs_hips) {
            if (w.resource(p3.Physics3D) == null) out.problem("foot placement needs physics3d.install: without it no ray hits", .{});
        }
    }

    fn keyOf(rig: *const IkRig, mr: *const Mesh3D, md: *const Model) u64 {
        var h = std.hash.Wyhash.init(mr.rt.asset);
        h.update(md.path);
        h.update(rig.hips);
        if (md.skin) |s| h.update(std.mem.asBytes(&@intFromPtr(s.joints.ptr)));
        for (rig.constraints.slice()) |c| {
            h.update(&.{@backingInt(c.kind)});
            h.update(c.root);
            h.update(c.mid);
            h.update(c.tip);
            for (c.joints.slice()) |j| h.update(j);
            for (c.twist_joints.slice()) |j| h.update(j);
        }
        return h.final();
    }
};

pub const State = enum(u8) { unresolved, ok, no_model, not_skinned };

pub const Slot = struct {
    ok: bool = false,
    n: u8 = 0,
    joints: [ikm.max_chain]u16 = @splat(0),
    source: u16 = 0,
    axis: [3]f32 = .{ 0, 1, 0 },
    rest_height: f32 = 0,
    has_target: bool = false,
    target: [3]f32 = .{ 0, 0, 0 },
    has_pole: bool = false,
    pole: [3]f32 = .{ 0, 0, 0 },
    has_ground: bool = false,
    delta: f32 = 0,
    normal: [3]f32 = .{ 0, 1, 0 },
};

const Ground = struct { mask: p3.LayerMask = .everything };

/// Sets the physics layers the rays of `foot` constraints hit (all of them without this call).
pub fn install(w: *ecs.World, mask: p3.LayerMask) void {
    w.insertResource(Ground{ .mask = mask });
}

pub fn planOf(rig: *const IkRig) ?*const Plan {
    return if (rig.rt.active) &rig.rt.plan else null;
}

pub fn jointIndex(md: *const Model, name: []const u8) ?usize {
    const skin = md.skin orelse return null;
    for (skin.joints, 0..) |nd, j| if (std.mem.eql(u8, md.nodes[nd].name, name)) return j;
    return null;
}

const Missing = union(enum) { none, name: []const u8, not_chain };

fn missingJoint(md: *const Model, c: Constraint) Missing {
    var names: [max_names][]const u8 = undefined;
    const list = namesOf(c, &names);
    var prev: ?usize = null;
    for (list) |n| {
        const j = jointIndex(md, n) orelse return .{ .name = n };
        if (prev) |p| if (needsChain(c.kind) and md.skeleton.?.parent[j] != @as(i16, @intCast(p))) return .not_chain;
        prev = j;
    }
    return .none;
}

const max_names = ikm.max_chain + 3;

fn needsChain(k: Kind) bool {
    return k != .twist;
}

fn namesOf(c: Constraint, buf: *[max_names][]const u8) [][]const u8 {
    var n: usize = 0;
    switch (c.kind) {
        .two_bone, .foot => {
            buf[0] = c.root;
            buf[1] = c.mid;
            buf[2] = c.tip;
            n = 3;
        },
        .look_at, .chain => for (c.joints.slice()) |j| {
            buf[n] = j;
            n += 1;
        },
        .twist => {
            buf[0] = c.tip;
            n = 1;
            for (c.twist_joints.slice()) |j| {
                buf[n] = j;
                n += 1;
            }
        },
    }
    return buf[0..n];
}

fn resolve(rig: *IkRig, mr: *const Mesh3D, md: *const Model) bool {
    const rt = &rig.rt;
    const sk = if (md.skeleton) |*s| s else {
        rt.state = .not_skinned;
        return false;
    };
    const key = (rig).keyOf(mr, md);
    if (key == rt.key and rt.state == .ok) return true;
    rt.key = key;
    rt.stale = true;
    rt.slots = @splat(.{});
    rt.hips_ok = false;
    if (rig.hips.len > 0) if (jointIndex(md, rig.hips)) |h| {
        rt.hips = @intCast(h);
        rt.hips_ok = true;
    };
    var rest_arena: pose_mod.PoseArena = undefined;
    rest_arena.reset();
    const rest = rest_arena.pose(sk);
    for (rig.constraints.slice(), 0..) |c, i| {
        const slot = &rt.slots[i];
        var names: [max_names][]const u8 = undefined;
        const list = namesOf(c, &names);
        if (list.len == 0 or (c.kind == .look_at and list.len < 1) or (c.kind == .chain and list.len < 2)) continue;
        var ok = true;
        var prev: ?usize = null;
        for (list, 0..) |n, k| {
            const j = jointIndex(md, n) orelse {
                ok = false;
                break;
            };
            if (prev) |p| if (needsChain(c.kind) and sk.parent[j] != @as(i16, @intCast(p))) {
                ok = false;
                break;
            };
            prev = j;
            if (c.kind == .twist) {
                if (k == 0) slot.source = @intCast(j) else {
                    slot.joints[k - 1] = @intCast(j);
                }
            } else slot.joints[k] = @intCast(j);
        }
        if (!ok) continue;
        slot.n = @intCast(if (c.kind == .twist) list.len - 1 else list.len);
        if (c.kind == .twist) {
            if (slot.n == 0) continue;
            const t = rest.joint(slot.source).t;
            const v = Vec3.v(t[0], t[1], t[2]).normalized();
            slot.axis = if (v.lengthSq() > 0.5) .{ v.x, v.y, v.z } else .{ 0, 1, 0 };
        }
        if (c.kind == .foot) slot.rest_height = ikm.positionOf(sk.jointWorld(rest, slot.joints[2])).y;
        slot.ok = true;
    }
    rt.state = .ok;
    return true;
}

fn globalOf(w: *ecs.World, e: Entity) ?GlobalTransform3D {
    if (e.isNull() or !w.isAlive(e)) return null;
    if (w.get(GlobalTransform3D, e)) |g| return g.*;
    if (w.get(tr.Transform3D, e)) |t| return GlobalTransform3D.of(t.*);
    return null;
}

fn pointOf(w: *ecs.World, e: Entity, offset: Vec3) ?Vec3 {
    if (e.isNull()) return offset;
    const g = globalOf(w, e) orelse return null;
    return toWorld(g, offset);
}

fn toWorld(g: GlobalTransform3D, p: Vec3) Vec3 {
    return g.pos.add(g.rot.rotate(p.mul(g.scale)));
}

fn div0(a: f32, b: f32) f32 {
    return if (b != 0) a / b else 0;
}

fn toModel(g: GlobalTransform3D, p: Vec3) Vec3 {
    const d = g.rot.conjugate().rotate(p.sub(g.pos));
    return .{ .x = div0(d.x, g.scale.x), .y = div0(d.y, g.scale.y), .z = div0(d.z, g.scale.z) };
}

fn follow(cur: f32, target: f32, dt: f32, tau: f32) f32 {
    if (tau <= 0) return target;
    return cur + (target - cur) * (dt / (tau + dt));
}

fn followVec(cur: [3]f32, target: Vec3, dt: f32, tau: f32) [3]f32 {
    return .{ follow(cur[0], target.x, dt, tau), follow(cur[1], target.y, dt, tau), follow(cur[2], target.z, dt, tau) };
}

fn v3(a: [3]f32) Vec3 {
    return .{ .x = a[0], .y = a[1], .z = a[2] };
}

fn arr3(v: Vec3) [3]f32 {
    return .{ v.x, v.y, v.z };
}

fn rad(deg: f32) f32 {
    return std.math.degreesToRadians(deg);
}

fn animatedPose(w: *ecs.World, e: Entity, an: *const Animator3D, md: *const Model, arena: *pose_mod.PoseArena) ?pose_mod.Pose {
    const sk = if (md.skeleton) |*s| s else return null;
    if (w.get(anim_graph.graph.AnimGraph, e)) |g| if (g.rt.binding) |b| if (g.rt.compiled) |c| {
        return (g).evaluatePoseDetail(.{ .c = c, .b = b, .sk = sk, .dt = 0, .arena = arena, .detail = .full });
    };
    return anim.logicPose(an, md, arena);
}

const Walk = struct {
    w: *ecs.World,
    e: Entity,
    rig: *IkRig,
    gt: GlobalTransform3D,
    dt: f32,
    snap: bool,
    sk: *const pose_mod.Skeleton,
    md: *const Model,
    an: *const Animator3D,
    arena: pose_mod.PoseArena = undefined,
    pose: ?pose_mod.Pose = null,
    pose_tried: bool = false,

    fn animated(s: *Walk) ?pose_mod.Pose {
        if (!s.pose_tried) {
            s.pose_tried = true;
            s.arena.reset();
            s.pose = animatedPose(s.w, s.e, s.an, s.md, &s.arena);
        }
        return s.pose;
    }

    fn footStep(s: *Walk, o: struct { c: Constraint, slot: *Slot, cw: f32, drop: *f32, drop_weight: *f32, feet: *u32, trivial: *bool }) ?ikm.Step {
        const pose = s.animated() orelse return null;
        const sk = s.sk;
        const gt = s.gt;
        const up_m = gt.rot.conjugate().rotate(Vec3.up).normalized();
        const foot_j = o.slot.joints[2];
        const foot_rows = sk.jointWorld(pose, foot_j);
        const foot_m = ikm.positionOf(foot_rows);
        const foot_w = toWorld(gt, foot_m);
        const height = foot_m.dot(up_m);
        var want_delta: f32 = 0;
        var want_normal = Vec3.up;
        if (groundHit(s.w, s.e, footRay(o.c, foot_w))) |hit| {
            want_delta = groundDelta(gt, up_m, hit.point);
            want_normal = hit.normal.normalized();
        }
        const tau = s.rig.ground_smooth;
        if (!o.slot.has_ground or s.snap) {
            o.slot.delta = want_delta;
            o.slot.normal = arr3(want_normal);
        } else {
            o.slot.delta = follow(o.slot.delta, want_delta, s.dt, tau);
            const nn = v3(.{ follow(o.slot.normal[0], want_normal.x, s.dt, tau), follow(o.slot.normal[1], want_normal.y, s.dt, tau), follow(o.slot.normal[2], want_normal.z, s.dt, tau) }).normalized();
            o.slot.normal = arr3(if (nn.lengthSq() > 0.5) nn else Vec3.up);
        }
        o.slot.has_ground = true;
        o.drop.* = @min(o.drop.*, o.slot.delta);
        o.drop_weight.* += o.cw;
        o.feet.* += 1;
        const normal_m = gt.rot.conjugate().rotate(v3(o.slot.normal)).normalized();
        const tilt_full = ikm.fromTo(up_m, normal_m);
        const max_tilt = rad(o.c.max_tilt_deg);
        const tilt_angle = ikm.angleOf(tilt_full);
        const clearance = @max(height - o.slot.rest_height, 0);
        const planted = std.math.clamp(1 - clearance / @max(o.c.plant_height, 1e-4), 0, 1);
        var tilt = Quat.identity;
        if (max_tilt > 0 and tilt_angle > 1e-4) {
            const f = @min(1, max_tilt / tilt_angle) * planted;
            tilt = Quat.identity.slerp(tilt_full, f);
        }
        o.trivial.* = @abs(o.slot.delta) < 1e-5 and ikm.angleOf(tilt) < 1e-4;
        const target = foot_m.add(up_m.scale(o.slot.delta));
        var step = ikm.Step.twoBone(o.slot.joints[0..3].*, target, null, o.c.soft, o.cw);
        if (ikm.angleOf(tilt) > 1e-4) {
            const world_rot = ikm.rotationOf(foot_rows);
            step = step.withTip(.target, tilt.mul(world_rot).normalized());
        }
        return step;
    }
};

fn physicsReady(w: *ecs.World) bool {
    return w.resource(p3.Physics3D) != null;
}

fn footRay(c: Constraint, foot_w: Vec3) [2]Vec3 {
    return .{ foot_w.add(Vec3.up.scale(c.ray_up)), foot_w.sub(Vec3.up.scale(@max(c.ray_down, 0.01))) };
}

fn groundHit(w: *ecs.World, e: Entity, ray: [2]Vec3) ?p3.Hit {
    if (!physicsReady(w)) return null;
    const mask = if (w.resource(Ground)) |g| g.mask else p3.LayerMask.everything;
    const hit = p3.raycast(w, ray[0], ray[1], mask, .{ .ignore = e }) orelse return null;
    return if (hit.fraction > 1e-4) hit else null;
}

fn groundDelta(gt: GlobalTransform3D, up_m: Vec3, point: Vec3) f32 {
    return std.math.clamp(toModel(gt, point).dot(up_m), -0.6, 0.6);
}

/// Fills the plan of every entity that has an `IkRig`, in query order, in one serial pass. Call it once per tick before the poses are
/// evaluated.
pub fn gather(w: *ecs.World, dt: f32) void {
    const models = &(Assets.of(w) orelse return).models;
    var it = w.query(.{ *IkRig, Mesh3D, *const Animator3D }).chunks();
    while (it.next()) |ch| {
        const rigs = ch.slice(IkRig);
        const mrs = ch.slice(Mesh3D);
        const ans = ch.slice(Animator3D);
        for (ch.entities(), 0..) |e, i| {
            const rig = &rigs[i];
            if (ans[i].lod.stale and ans[i].lod.drawn != anim_lod.Frames.of(w).n) {
                rig.rt.stale = true;
                rig.rt.active = false;
                continue;
            }
            gatherOne(.{ .w = w, .models = models, .e = e, .rig = rig, .mr = &mrs[i], .an = &ans[i], .dt = dt });
        }
    }
}

pub fn gatherDrawn(w: *ecs.World, frame: u32) void {
    const models = &(Assets.of(w) orelse return).models;
    var it = w.query(.{ *IkRig, Mesh3D, *const Animator3D }).chunks();
    while (it.next()) |ch| {
        const rigs = ch.slice(IkRig);
        const mrs = ch.slice(Mesh3D);
        const ans = ch.slice(Animator3D);
        for (ch.entities(), 0..) |e, i| {
            if (!ans[i].lod.stale or ans[i].lod.drawn != frame) continue;
            gatherOne(.{ .w = w, .models = models, .e = e, .rig = &rigs[i], .mr = &mrs[i], .an = &ans[i], .dt = 0 });
        }
    }
}

pub fn gatherEntity(w: *ecs.World, e: Entity) void {
    const rig = w.get(IkRig, e) orelse return;
    const mr = w.get(Mesh3D, e) orelse return;
    const an = w.get(Animator3D, e) orelse return;
    gatherOne(.{ .w = w, .models = &(Assets.of(w) orelse return).models, .e = e, .rig = rig, .mr = mr, .an = an, .dt = 0 });
}

fn gatherOne(o: struct { w: *ecs.World, models: *const assets.Models, e: Entity, rig: *IkRig, mr: *const Mesh3D, an: *const Animator3D, dt: f32 }) void {
    const rt = &o.rig.rt;
    rt.active = false;
    rt.plan.n = 0;
    rt.hips_drop = 0;
    if (o.mr.rt.asset == assets.invalid) {
        rt.state = .no_model;
        return;
    }
    const md = &o.models.get(o.mr.rt.asset).model;
    if (!resolve(o.rig, o.mr, md)) return;
    const rw = std.math.clamp(o.rig.weight, 0, 1);
    if (!(rw > 0)) {
        rt.stale = true;
        return;
    }
    var s: Walk = .{
        .w = o.w,
        .e = o.e,
        .rig = o.rig,
        .gt = globalOf(o.w, o.e) orelse GlobalTransform3D.of(.{}),
        .dt = o.dt,
        .snap = rt.stale,
        .sk = &md.skeleton.?,
        .md = md,
        .an = o.an,
    };
    rt.stale = false;
    var steps: [max_constraints]?ikm.Step = @splat(null);
    var trivial: [max_constraints]bool = @splat(false);
    var drop: f32 = 0;
    var drop_weight: f32 = 0;
    var feet: u32 = 0;
    for (o.rig.constraints.slice(), 0..) |c, i| {
        const slot = &rt.slots[i];
        const cw = std.math.clamp(c.weight, 0, 1) * rw;
        if (!slot.ok or !(cw > 0)) {
            slot.has_target = false;
            slot.has_pole = false;
            slot.has_ground = false;
            continue;
        }
        steps[i] = switch (c.kind) {
            .foot => s.footStep(.{ .c = c, .slot = slot, .cw = cw, .drop = &drop, .drop_weight = &drop_weight, .feet = &feet, .trivial = &trivial[i] }),
            .twist => ikm.Step.twist(slot.source, slot.joints[0..slot.n], v3(slot.axis), cw),
            else => aimStep(&s, c, slot, cw),
        };
    }
    if (feet > 0 and rt.hips_ok) {
        const mean_w = drop_weight / @as(f32, @floatFromInt(feet));
        const up_m = s.gt.rot.conjugate().rotate(Vec3.up).normalized();
        const h = std.math.clamp(drop, -@max(o.rig.max_drop, 0), 0);
        if (h != 0) {
            rt.hips_drop = h * mean_w;
            rt.plan.add(ikm.Step.offset(rt.hips, up_m.scale(h), mean_w));
        }
    }
    for (steps, trivial) |st, skip| if (st) |x| {
        if (!skip or rt.hips_drop != 0) rt.plan.add(x);
    };
    rt.active = rt.plan.n > 0 and rt.plan.active();
}

fn aimStep(s: *Walk, c: Constraint, slot: *Slot, cw: f32) ?ikm.Step {
    const world_target = pointOf(s.w, c.target, c.target_pos) orelse {
        slot.has_target = false;
        return null;
    };
    if (!slot.has_target or s.snap) {
        slot.target = arr3(world_target);
    } else slot.target = followVec(slot.target, world_target, s.dt, c.smooth);
    slot.has_target = true;
    const target_m = toModel(s.gt, v3(slot.target));
    var pole_m: ?Vec3 = null;
    if (c.use_pole or !c.pole.isNull()) {
        if (pointOf(s.w, c.pole, c.pole_pos)) |wp| {
            if (!slot.has_pole or s.snap) slot.pole = arr3(wp) else slot.pole = followVec(slot.pole, wp, s.dt, c.smooth);
            slot.has_pole = true;
            pole_m = toModel(s.gt, v3(slot.pole));
        } else slot.has_pole = false;
    } else slot.has_pole = false;
    var step: ikm.Step = switch (c.kind) {
        .two_bone => ikm.Step.twoBone(slot.joints[0..3].*, target_m, pole_m, c.soft, cw),
        .look_at => ikm.Step.lookAt(slot.joints[0..slot.n], c.aim_axis, target_m, rad(c.max_angle_deg), cw).withLimits(rad(c.limit_deg)),
        .chain => blk: {
            var st = ikm.Step.chain(slot.joints[0..slot.n], target_m, rad(c.limit_deg), c.iterations, cw);
            if (pole_m) |p| {
                st.pole = .{ p.x, p.y, p.z };
                st.has_pole = 1;
            }
            break :blk st;
        },
        .twist, .foot => unreachable,
    };
    if (c.match_rotation and !c.target.isNull()) if (globalOf(s.w, c.target)) |tg| {
        step = step.withTip(.target, s.gt.rot.conjugate().mul(tg.rot).normalized());
    };
    return step;
}

/// One constraint of an `IkRig` in world space, for code that draws it.
pub const Probe = struct {
    kind: Kind,
    /// The rig's weight times the constraint's. 0 when the constraint does not run.
    weight: f32,
    n: u8,
    /// The first `n` are the chain where the skin shows it, parent first: the palette of the frame, or the bind pose
    /// before the entity has one. A `twist` lists its twist joints.
    joints: [ikm.max_chain]Vec3 = @splat(.{}),
    /// The point the solver reaches for. A `foot` has one only while its ray hits.
    target: ?Vec3 = null,
    /// `two_bone` and `chain`, when the constraint uses a pole.
    pole: ?Vec3 = null,
    /// `look_at`: the unit direction of the aim axis in the animation's pose. The aim stays within `max_angle` radians of it.
    aim: Vec3 = .{ .z = 1 },
    max_angle: f32 = 0,
    /// `chain`: the unit direction of the bone from joint i to joint i + 1 with joint i as the animation had it. The bone stays
    /// within `limit` radians of it. One entry for each joint but the last.
    limit_axes: [ikm.max_chain]Vec3 = @splat(.{ .y = 1 }),
    limit: f32 = 0,
    /// `foot`: the ends of the ray, and where it hits with the unit normal there.
    ray: ?[2]Vec3 = null,
    hit: ?Vec3 = null,
    normal: Vec3 = Vec3.up,
};

fn chainOf(md: *const Model, sk: *const pose_mod.Skeleton, c: Constraint, buf: *[max_names]u16) ?[]u16 {
    var names: [max_names][]const u8 = undefined;
    const list = namesOf(c, &names);
    if (list.len == 0 or (c.kind == .chain and list.len < 2)) return null;
    var prev: ?usize = null;
    for (list, 0..) |name, k| {
        const j = jointIndex(md, name) orelse return null;
        if (prev) |p| if (needsChain(c.kind) and sk.parent[j] != @as(i16, @intCast(p))) return null;
        prev = j;
        buf[k] = @intCast(j);
    }
    return buf[0..list.len];
}

fn parentRot(sk: *const pose_mod.Skeleton, pose: pose_mod.Pose, joint: u16) Quat {
    const p = sk.parent[joint];
    return if (p < 0) Quat.identity else ikm.rotationOf(sk.jointWorld(pose, @intCast(p)));
}

/// Constraint `index` of the `IkRig` of `e` as it stands now. It casts the foot ray again and writes nothing, so it works
/// on a world that does not tick. `smoothed` gives the target, the pole and the ground height with the lag the last
/// `gather` left them with (`smooth`, `ground_smooth`). Pass it for a world that ticks. Without it they are where they
/// are now. Null when the constraint does not resolve: the entity has no `Animator3D` or no loaded skinned model, or the
/// model lacks a joint or has the joints out of order.
pub fn probe(w: *ecs.World, e: Entity, index: usize, smoothed: bool) ?Probe {
    const rig = w.get(IkRig, e) orelse return null;
    if (index >= rig.constraints.len) return null;
    const c = rig.constraints.slice()[index];
    const mr = w.get(Mesh3D, e) orelse return null;
    const an = w.get(Animator3D, e) orelse return null;
    if (mr.rt.asset == assets.invalid) return null;
    const md = &(Assets.of(w) orelse return null).models.get(mr.rt.asset).model;
    const sk = if (md.skeleton) |*s| s else return null;
    var buf: [max_names]u16 = undefined;
    const all = chainOf(md, sk, c, &buf) orelse return null;
    const chain = if (c.kind == .twist) all[1..] else all;
    if (chain.len == 0) return null;
    const gt = globalOf(w, e) orelse GlobalTransform3D.of(.{});
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const pose = animatedPose(w, e, an, md, &arena) orelse return null;
    const slot: ?*const Slot = if (smoothed and rig.rt.state == .ok and rig.rt.slots[index].ok) &rig.rt.slots[index] else null;
    var out: Probe = .{
        .kind = c.kind,
        .weight = std.math.clamp(c.weight, 0, 1) * std.math.clamp(rig.weight, 0, 1),
        .n = @intCast(chain.len),
        .max_angle = rad(c.max_angle_deg),
        .limit = rad(c.limit_deg),
    };
    const last = chain[chain.len - 1];
    switch (c.kind) {
        .two_bone, .look_at, .chain => {
            out.target = if (slot != null and slot.?.has_target) v3(slot.?.target) else pointOf(w, c.target, c.target_pos);
            if (c.kind != .look_at and (c.use_pole or !c.pole.isNull())) {
                out.pole = if (slot != null and slot.?.has_pole) v3(slot.?.pole) else pointOf(w, c.pole, c.pole_pos);
            }
        },
        .foot => {
            const foot_m = ikm.positionOf(sk.jointWorld(pose, last));
            const up_m = gt.rot.conjugate().rotate(Vec3.up).normalized();
            const ray = footRay(c, toWorld(gt, foot_m));
            out.ray = ray;
            if (groundHit(w, e, ray)) |hit| {
                out.hit = hit.point;
                out.normal = hit.normal.normalized();
                const delta = if (slot != null and slot.?.has_ground) slot.?.delta else groundDelta(gt, up_m, hit.point);
                out.target = toWorld(gt, foot_m.add(up_m.scale(delta)));
            }
        },
        .twist => {},
    }
    if (c.kind == .look_at) {
        const axis = c.aim_axis.normalized();
        out.aim = gt.rot.rotate(ikm.rotationOf(sk.jointWorld(pose, last)).rotate(axis)).normalized();
    }
    var local: [ikm.max_chain]Vec3 = undefined;
    const bones = if (c.kind == .chain) chain.len - 1 else 0;
    for (0..bones) |i| {
        const d = ikm.positionOf(sk.jointWorld(pose, chain[i + 1])).sub(ikm.positionOf(sk.jointWorld(pose, chain[i])));
        local[i] = parentRot(sk, pose, chain[i]).conjugate().rotate(d);
    }
    if (planOf(rig)) |plan| ikm.apply(sk, pose, plan);
    const palette = anim.FramePalettes.of(w).current(an);
    for (chain, 0..) |j, i| {
        const bind = attach.invertRows(sk.inverse_bind[j]);
        const shown = if (palette) |rows| (if (j < rows.len) pose_mod.mulRows(f32, rows[j], bind) else bind) else bind;
        out.joints[i] = toWorld(gt, ikm.positionOf(shown));
    }
    for (0..bones) |i| {
        const d = gt.rot.rotate(parentRot(sk, pose, chain[i]).rotate(local[i])).normalized();
        if (d.lengthSq() > 0.5) out.limit_axes[i] = d;
    }
    return out;
}
