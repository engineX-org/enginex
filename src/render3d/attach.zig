//! Entities that follow a joint of a skinned model: a sword in a hand, a hat on a head, a light on a lantern.
//!
//!     world.add(sword, render3d.JointAttachment{ .target = hero, .joint = "ArmRLo", .offset = .{ .pos = .{ .y = 0.3 } } });
//!
//! The entity is placed at `target`'s world transform times the joint's matrix times `offset`. The joint is named
//! by its glTF node name and resolved when the target's model is loaded, again when the model or the name changes;
//! a name the model lacks is reported once to the world's `report.Reports`, leaves the entity at the target's
//! origin and shows in the Inspector. The entity needs a `Transform3D` (so it has a `GlobalTransform3D`). Its own
//! `Transform3D` and `ChildOf` are ignored while the attachment resolves; its children follow it through the hierarchy.
//!
//! What it follows is the pose the skin is drawn with: the palette of the frame, so rate LOD interpolation, held and
//! shared poses and the catch-up of a mesh that was hidden are all in it. A target that is skipped as hidden keeps its last
//! joint matrix and gets its pose first when its bounds reach the view. The transform is written three times:
//! after every `transform.propagate3D` (and in `.pre_update`, to undo the next point) from the tick's palette and
//! world transform, which gameplay and physics read; and by `Render3d.beginFrame` and `Render3d.prepareView` from the
//! interpolated world transform of the target and the palette the draw uses, so the entity is in the frame's draw
//! lists at the place the skin is, in the same frame. The last also writes `PrevTransform3D` to the same value,
//! so the entity is not interpolated a second time.
//!
//! The pose is presentation and deterministic on one machine only (see `Animator3D`). Gameplay that needs a joint where
//! the logic puts it, for 0 and N workers alike and whatever the level of detail does, reads `jointWorldLogic`.
const anim = @import("anim.zig");
const anim_graph = @import("anim_graph.zig");
const anim_lod = @import("anim_lod.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const m3 = @import("../math3d.zig");
const Mesh3D = @import("components.zig").Mesh3D;
const model_mod = @import("model.zig");
const pose_mod = @import("../anim/pose.zig");
const report = @import("../report.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Rows = pose_mod.Rows;
const Entity = ecs.Entity;
const Transform3D = tr.Transform3D;
const GlobalTransform3D = tr.GlobalTransform3D;
const PrevTransform3D = tr.PrevTransform3D;
const Model = model_mod.Model;

pub const State = enum(u8) {
    unresolved,
    ok,
    no_target,
    no_mesh,
    pending,
    not_skinned,
    unknown_joint,
};

/// Places the entity on a joint of the skinned `Mesh3D` of another entity, such as a sword in a hand.
pub const JointAttachment = struct {
    pub const scene_group = "Animation";
    pub const scene_dims = .@"3d";

    /// The entity with the skinned `Mesh3D`.
    target: Entity = Entity.null_entity,
    /// The glTF node name of the joint.
    joint: []const u8 = "",
    /// The transform of the entity relative to the joint, in the joint's space.
    offset: Transform3D = .{},

    rt: Rt = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .target = .{ .pick = .{ .entity_with = .{ .component = Mesh3D } }, .reported = true },
        .joint = .{ .pick = .{ .joint = .{ .model_of = "target" } }, .reported = true },
    };

    pub const Rt = struct {
        key: u64 = 0,
        state: State = .unresolved,
        joint: u32 = 0,
        bind: Rows = pose_mod.identity_rows,
        last: Rows = pose_mod.identity_rows,
        has_last: bool = false,
        pass: u32 = 0,
    };

    pub fn sceneNotes(a: *const JointAttachment, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        _ = e;
        const mesh: []const u8 = if (w.get(Mesh3D, a.target)) |mr| mr.mesh else "";
        switch (a.rt.state) {
            .unresolved => out.info("not resolved yet", .{}),
            .ok => out.info("follows joint {d} of {s}", .{ a.rt.joint, mesh }),
            .no_target => out.problem("no target: the entity stays where its own transform puts it", .{}),
            .no_mesh => out.problem("the target has no Mesh3D", .{}),
            .pending => out.info("waiting for the model of the target to load", .{}),
            .not_skinned => out.problem("{s} has no joints", .{mesh}),
            .unknown_joint => out.problem("{s} has no joint '{s}': the entity stays at the origin of the target", .{ mesh, a.joint }),
        }
    }
};

fn listJoints(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const md = modelOf(req.world, req.entityOf(req.pick.joint.model_of)) orelse return .unknown;
    const skin = md.skin orelse return .listed;
    for (skin.joints) |nd| out.name(md.nodes[nd].name);
    return .listed;
}

fn modelOf(w: *ecs.World, target: Entity) ?*const Model {
    if (target.isNull() or !w.isAlive(target)) return null;
    const mr = w.get(Mesh3D, target) orelse return null;
    if (mr.rt.asset == assets.invalid) return null;
    return &(Assets.of(w) orelse return null).models.get(mr.rt.asset).model;
}

pub fn jointIndex(md: *const Model, name: []const u8) ?usize {
    const skin = md.skin orelse return null;
    for (skin.joints, 0..) |nd, j| if (std.mem.eql(u8, md.nodes[nd].name, name)) return j;
    return null;
}

pub fn invertRows(m: Rows) Rows {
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
    if (@abs(det) < 1e-20) return pose_mod.identity_rows;
    const k = 1 / det;
    const r = [9]f32{
        co0 * k, (c * h - b * i) * k, (b * f - c * e) * k,
        co1 * k, (a * i - c * g) * k, (c * d - a * f) * k,
        co2 * k, (b * g - a * h) * k, (a * e - b * d) * k,
    };
    return .{
        r[0], r[1], r[2], -(r[0] * m[3] + r[1] * m[7] + r[2] * m[11]),
        r[3], r[4], r[5], -(r[3] * m[3] + r[4] * m[7] + r[5] * m[11]),
        r[6], r[7], r[8], -(r[6] * m[3] + r[7] * m[7] + r[8] * m[11]),
    };
}

/// The position and rotation of a 3x4 matrix (its scale and shear are dropped).
pub fn transformOf(m: Rows) Transform3D {
    const x = Vec3.v(m[0], m[4], m[8]);
    const y = Vec3.v(m[1], m[5], m[9]);
    var rot: Quat = .{};
    if (x.lengthSq() > 1e-16 and y.lengthSq() > 1e-16) {
        const xh = x.normalized();
        const zc = xh.cross(y);
        if (zc.lengthSq() > 1e-16) {
            const zh = zc.normalized();
            rot = Quat.fromBasis(xh, zh.cross(xh), zh);
        }
    }
    return .{ .pos = Vec3.v(m[3], m[7], m[11]), .rot = rot };
}

fn resolve(w: *ecs.World, models: *const assets.Models, e: Entity, att: *JointAttachment, mr: *const Mesh3D) void {
    const rt = &att.rt;
    if (mr.rt.asset == assets.invalid) {
        rt.state = .pending;
        rt.key = 0;
        return;
    }
    const md = &models.get(mr.rt.asset).model;
    var h = std.hash.Wyhash.init(mr.rt.asset);
    h.update(md.path);
    h.update(att.joint);
    if (md.skin) |s| h.update(std.mem.asBytes(&@intFromPtr(s.joints.ptr)));
    const key = h.final();
    if (key == rt.key and rt.state != .unresolved and rt.state != .pending) return;
    rt.key = key;
    rt.has_last = false;
    const sk = if (md.skeleton) |*s| s else {
        rt.state = .not_skinned;
        return;
    };
    const j = jointIndex(md, att.joint) orelse {
        rt.state = .unknown_joint;
        report.add(w, "render3d: JointAttachment of entity {d}: '{s}' has no joint '{s}'", .{ e.index, mr.mesh, att.joint });
        return;
    };
    rt.joint = @intCast(j);
    rt.bind = invertRows(sk.inverse_bind[j]);
    rt.state = .ok;
}

fn displayed(w: *ecs.World, e: Entity, alpha: f32) Transform3D {
    const g = w.get(GlobalTransform3D, e) orelse return if (w.get(Transform3D, e)) |t| t.* else .{};
    if (alpha >= 1) return g.local();
    const p = w.get(PrevTransform3D, e) orelse return g.local();
    return GlobalTransform3D.interpolate(p.*, g.*, alpha);
}

fn boundsReach(w: *ecs.World, target: Entity, md: *const Model, t: Transform3D, fr: m3.Frustum) bool {
    _ = w;
    _ = target;
    const wm = m3.Mat4.compose(t.pos, t.rot, t.scale);
    var b = md.bounds.transformed(wm);
    const ex = b.extents().scale(0.3);
    b.min = b.min.sub(ex);
    b.max = b.max.add(ex);
    const ab = anim_lod.animBox(md);
    if (!ab.isEmpty()) {
        const tb = ab.transformed(wm);
        b.min = b.min.min(tb.min);
        b.max = b.max.max(tb.max);
    }
    return fr.intersectsAabb(b);
}

fn jointFrame(o: struct { w: *ecs.World, att: *JointAttachment, target: Entity, md: *const Model, tw: Transform3D, fr: ?*const m3.Frustum }) Rows {
    const rt = &o.att.rt;
    const an = o.w.get(anim.Animator3D, o.target);
    if (an) |a| if (a.lod.stale) if (o.fr) |f| {
        if (boundsReach(o.w, o.target, o.md, o.tw, f.*)) anim_lod.State.of(o.w).wake(o.w, o.target);
    };
    if (an) |a| if (anim.FramePalettes.of(o.w).current(a)) |rows| if (rt.joint < rows.len) {
        rt.last = pose_mod.mulRows(f32, rows[rt.joint], rt.bind);
        rt.has_last = true;
        return rt.last;
    };
    return if (rt.has_last) rt.last else rt.bind;
}

fn blocked(w: *ecs.World, e: Entity, target: Entity, pass: u32) bool {
    var cur = target;
    var depth: u32 = 0;
    while (depth < tr.max_depth and !cur.isNull() and w.isAlive(cur)) : (depth += 1) {
        if (!cur.eql(e)) if (w.get(JointAttachment, cur)) |o| if (o.rt.pass != pass) return true;
        cur = (w.get(tr.ChildOf, cur) orelse break).parent;
    }
    return false;
}

fn place(o: struct { w: *ecs.World, models: *const assets.Models, e: Entity, att: *JointAttachment, alpha: f32, fr: ?*const m3.Frustum }) bool {
    const w = o.w;
    const e = o.e;
    const att = o.att;
    const alpha = o.alpha;
    const fr = o.fr;
    const target = att.target;
    if (target.isNull() or target.eql(e) or !w.isAlive(target)) {
        att.rt.state = .no_target;
        return false;
    }
    const g = w.get(GlobalTransform3D, e) orelse return false;
    const mr = w.get(Mesh3D, target) orelse {
        att.rt.state = .no_mesh;
        return false;
    };
    resolve(w, o.models, e, att, mr);
    if (att.rt.state == .pending or att.rt.state == .not_skinned) return false;
    const tw = displayed(w, target, alpha);
    var joint: Transform3D = .{};
    if (att.rt.state == .ok) {
        const md = &o.models.get(mr.rt.asset).model;
        joint = transformOf(jointFrame(.{ .w = w, .att = att, .target = target, .md = md, .tw = tw, .fr = fr }));
    }
    const jw = joint.under(GlobalTransform3D.of(tw));
    g.* = att.offset.under(jw);
    if (w.get(PrevTransform3D, e)) |p| p.* = PrevTransform3D.ofGlobal(g.*);
    return true;
}

fn entityKey(e: Entity) u64 {
    return (@as(u64, e.generation) << 32) | e.index;
}

const Placed = struct {
    list: std.ArrayList(Entity) = .empty,
    set: std.AutoHashMapUnmanaged(u64, void) = .empty,
    pass_no: u32 = 0,

    fn of(w: *ecs.World) *Placed {
        if (w.resource(Placed)) |p| return p;
        w.insertResource(Placed{});
        return w.resource(Placed).?;
    }

    pub fn deinit(self: *Placed) void {
        self.list.deinit(fileio.alloc);
        self.set.deinit(fileio.alloc);
    }
};

const Sub = struct {
    level: u32,
    grew: bool = false,
    w: *ecs.World,
    placed: *std.AutoHashMapUnmanaged(u64, void),
};

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn subtreeFn(s: *Sub, e: Entity, c: tr.ChildOf, t: Transform3D, g: *GlobalTransform3D, p: ?*PrevTransform3D) void {
    if (c.rt.depth != s.level) return;
    if (!s.placed.contains(entityKey(c.parent)) or s.placed.contains(entityKey(e))) return;
    const pg = s.w.get(GlobalTransform3D, c.parent) orelse return;
    g.* = t.under(pg.*);
    if (p) |pp| pp.* = PrevTransform3D.ofGlobal(g.*);
    s.placed.put(fileio.alloc, entityKey(e), {}) catch @panic("oom (attach)");
    s.grew = true;
}

fn propagateSubtrees(w: *ecs.World, placed: *std.AutoHashMapUnmanaged(u64, void)) void {
    if (w.query(.{tr.ChildOf}).count() == 0) return;
    const q = w.query(.{ tr.ChildOf, Transform3D, *GlobalTransform3D, ?*PrevTransform3D });
    var level: u32 = 1;
    while (level <= tr.max_depth) : (level += 1) {
        var s: Sub = .{ .level = level, .w = w, .placed = placed };
        q.eachCtx(&s, subtreeFn);
        if (!s.grew) break;
    }
}

/// Places every `JointAttachment` and the descendants of the entities it placed. `alpha` is the fraction of the tick
/// that has passed (1 for the tick's own state); `view` (the frustum of the frame being built) lets a target that was
/// skipped as hidden and reaches it get its pose first. Safe to call any number of times.
pub fn apply(w: *ecs.World, alpha: f32, view: ?*const m3.Frustum) void {
    if (w.query(.{JointAttachment}).count() == 0) return;
    const models = &(Assets.of(w) orelse return).models;
    const st = Placed.of(w);
    const list = &st.list;
    const placed = &st.set;
    list.clearRetainingCapacity();
    placed.clearRetainingCapacity();
    var it = w.query(.{JointAttachment}).chunks();
    while (it.next()) |ch| for (ch.entities()) |e| list.append(fileio.alloc, e) catch @panic("oom (attach)");
    st.pass_no +%= 1;
    const pass_no = st.pass_no;
    var left = list.items.len;
    var round: u32 = 0;
    while (left > 0 and round < 4) : (round += 1) {
        var progressed = false;
        for (list.items) |e| {
            const att = w.get(JointAttachment, e) orelse continue;
            if (att.rt.pass == pass_no) continue;
            if (blocked(w, e, att.target, pass_no)) continue;
            att.rt.pass = pass_no;
            left -= 1;
            progressed = true;
            if (place(.{ .w = w, .models = models, .e = e, .att = att, .alpha = alpha, .fr = view })) placed.put(fileio.alloc, entityKey(e), {}) catch @panic("oom (attach)");
        }
        if (placed.count() > 0) propagateSubtrees(w, placed);
        if (!progressed) break;
    }
}

fn afterPropagate(w: *ecs.World) void {
    apply(w, 1, null);
}

fn preUpdate(w: *ecs.World) void {
    apply(w, 1, null);
}

/// Hooks the placement into the tick: after every `propagate3D`, and at the start of a tick (`.pre_update`), which
/// takes back what a frame wrote.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    const picks = scene.pick.Table.of(w);
    picks.register(.joint, "", listJoints);
    anim.registerPicks(picks);
    w.insertResource(tr.AfterPropagate3D{ .f = afterPropagate });
    w.addSystemIn(.pre_update, .assets, "render3d.attach", preUpdate);
}

/// Where joint `joint` of `target`'s model is in the world as the logic state of the animator (or graph) puts it: the
/// target's `GlobalTransform3D` times `anim.jointWorldLogic`, without the joint's scale. Same for 0 and N workers and for
/// every level of detail setting; same-machine only like every pose. Null when the target has no animated skinned
/// model loaded or no such joint.
pub fn jointWorldLogic(w: *ecs.World, target: Entity, joint: []const u8) ?GlobalTransform3D {
    const md = modelOf(w, target) orelse return null;
    const j = jointIndex(md, joint) orelse return null;
    const rows: Rows = blk: {
        if (w.get(anim_graph.graph.AnimGraph, target)) |g| if (anim_graph.jointWorldLogic(g, md, j)) |r| break :blk r;
        const a = w.get(anim.Animator3D, target) orelse return null;
        break :blk anim.jointWorldLogic(a, md, j) orelse return null;
    };
    const tw = if (w.get(GlobalTransform3D, target)) |g| g.* else GlobalTransform3D.of((w.get(Transform3D, target) orelse return null).*);
    return transformOf(rows).under(tw);
}

/// Where the joint of attachment `e` is in the world right now, as the skin shows it, without the attachment's offset. Null
/// until the joint resolves. For code that draws or reads the joint itself (the editor's Scene view).
pub fn jointWorld(w: *ecs.World, e: Entity) ?GlobalTransform3D {
    const att = w.get(JointAttachment, e) orelse return null;
    const target = att.target;
    if (target.isNull() or !w.isAlive(target)) return null;
    const mr = w.get(Mesh3D, target) orelse return null;
    const models = &(Assets.of(w) orelse return null).models;
    resolve(w, models, e, att, mr);
    if (att.rt.state != .ok) return null;
    const tw = displayed(w, target, 1);
    const md = &models.get(mr.rt.asset).model;
    return transformOf(jointFrame(.{ .w = w, .att = att, .target = target, .md = md, .tw = tw, .fr = null })).under(GlobalTransform3D.of(tw));
}
