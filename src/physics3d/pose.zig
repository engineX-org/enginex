//! The only place where 3D physics reads and writes the places of bodies, on the engine's own
//! transform types (`transform.zig`): `Transform3D` is local to the parent (`ChildOf`), the world
//! transform is `GlobalTransform3D`, and `PrevTransform3D` is what the renderer interpolates from.
//! The rules follow the 2D layer:
//!
//!   static, kinematic   follow the parent: Jolt gets the world transform, so a static body under a
//!                       moving platform is moved with it, and a kinematic body moves in the parent's
//!                       space (its velocity is in the parent's frame).
//!   dynamic, character  are simulated in world space. They may hang under a parent that is not
//!                       simulated; the result of the step is written to the global transform and the
//!                       local one is derived from it. A body under another dynamic or character body
//!                       is made a root where it stands (and the log says so).
//!
//! Bodies never scale: Jolt shapes are fixed at creation, `scale` is visual.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const tr = @import("../transform.zig");

pub const Vec3 = tr.Vec3;
pub const Quat = tr.Quat;
pub const Transform3D = tr.Transform3D;
pub const GlobalTransform3D = tr.GlobalTransform3D;
pub const PrevTransform3D = tr.PrevTransform3D;
pub const ChildOf = tr.ChildOf;

/// A world pose: what the physics step needs from and gives to the transform components.
pub const Pose = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
};

/// The world transform of a body entity as of the last propagation (or from the local chain for an
/// entity that has no global yet); null when it has no transform.
pub fn world(w: *ecs.World, e: ecs.Entity) ?GlobalTransform3D {
    if (w.get(GlobalTransform3D, e)) |g| return g.*;
    return tr.computeWorld3D(w, e);
}

/// The world pose of a body entity from its local chain: right after a game write to `Transform3D`
/// (before the next propagation) this is the value that counts.
pub fn read(w: *ecs.World, e: ecs.Entity) ?Pose {
    const g = tr.computeWorld3D(w, e) orelse return null;
    return .{ .pos = g.pos, .rot = g.rot };
}

/// The parent's world transform as the last propagation left it; null for a root.
pub fn parentGlobal(w: *ecs.World, e: ecs.Entity) ?GlobalTransform3D {
    const c = w.get(ChildOf, e) orelse return null;
    if (c.parent.isNull()) return null;
    return (w.get(GlobalTransform3D, c.parent) orelse return null).*;
}

/// Sets the world pose of a simulated body (physics results, teleports): the global directly and the
/// local transform relative to the parent. The scale of the entity stays.
pub fn write(w: *ecs.World, e: ecs.Entity, p: Pose) void {
    const t = w.get(Transform3D, e) orelse return;
    if (w.get(GlobalTransform3D, e)) |g| {
        g.pos = p.pos;
        g.rot = p.rot;
        if (parentGlobal(w, e)) |pg| {
            const loc = g.relativeTo(pg);
            t.pos = loc.pos;
            t.rot = loc.rot;
        } else {
            t.pos = p.pos;
            t.rot = p.rot;
        }
    } else if (w.has(ChildOf, e)) {
        var g = tr.computeWorld3D(w, e) orelse return;
        g.pos = p.pos;
        g.rot = p.rot;
        if (w.get(ChildOf, e).?.parent.isNull()) {
            t.pos = p.pos;
            t.rot = p.rot;
        } else if (tr.computeWorld3D(w, w.get(ChildOf, e).?.parent)) |pg| {
            const loc = g.relativeTo(pg);
            t.pos = loc.pos;
            t.rot = loc.rot;
        }
    } else {
        t.pos = p.pos;
        t.rot = p.rot;
    }
}

/// Like `write`, for a position only (characters keep the rotation game code gave them).
pub fn writePos(w: *ecs.World, e: ecs.Entity, pos: Vec3) void {
    const rot = (world(w, e) orelse return).rot;
    const t = w.get(Transform3D, e) orelse return;
    if (!w.has(ChildOf, e)) {
        t.pos = pos;
        if (w.get(GlobalTransform3D, e)) |g| g.pos = pos;
        return;
    }
    const before = t.rot;
    write(w, e, .{ .pos = pos, .rot = rot });
    t.rot = before;
}

/// True when an ancestor of `e` is a dynamic or character body.
pub fn hasSimulatedAncestor(w: *ecs.World, comptime Body: type, e: ecs.Entity) bool {
    var cur = e;
    var n: u32 = 0;
    while (n < tr.max_depth) : (n += 1) {
        const c = w.get(ChildOf, cur) orelse return false;
        if (c.parent.isNull()) return false;
        cur = c.parent;
        if (w.get(Body, cur)) |b| if (b.kind == .dynamic or b.kind == .character) return true;
    }
    return false;
}
