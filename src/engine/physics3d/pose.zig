//! The only place where 3D physics touches transform components.
//!
//! The renderer work adds `Transform3D` (local to the parent) and `GlobalTransform3D` to
//! `transform.zig`. Until that lands, this file holds placeholders with the same fields, and every
//! read or write of a body's place goes through `read` and `write` below. At merge time the
//! placeholders are replaced by aliases of the real types and `read` and `write` use the global
//! transform and the parent (see the "Merge with transform.zig" list in physics3d.zig).
//!
//! Today `Transform3D` is the world transform: a body is a root. Units are meters, y up, right
//! handed, rotations are unit quaternions.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");

pub const Vec3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub const zero: Vec3 = .{};
    pub const one: Vec3 = .{ .x = 1, .y = 1, .z = 1 };
    pub const up: Vec3 = .{ .y = 1 };

    pub fn init(x: f32, y: f32, z: f32) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }
    pub fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }
    pub fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }
    pub fn scale(a: Vec3, k: f32) Vec3 {
        return .{ .x = a.x * k, .y = a.y * k, .z = a.z * k };
    }
    pub fn dot(a: Vec3, b: Vec3) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }
    pub fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.y * b.z - a.z * b.y, .y = a.z * b.x - a.x * b.z, .z = a.x * b.y - a.y * b.x };
    }
    pub fn length(a: Vec3) f32 {
        return @sqrt(a.dot(a));
    }
    pub fn normalized(a: Vec3) Vec3 {
        const l = a.length();
        return if (l > 1e-12) a.scale(1 / l) else .zero;
    }
    pub fn lerp(a: Vec3, b: Vec3, t: f32) Vec3 {
        return a.add(b.sub(a).scale(t));
    }
};

pub const Quat = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 1,

    pub const identity: Quat = .{};

    /// Rotation of `angle` radians around the unit vector `axis`.
    pub fn fromAxisAngle(axis: Vec3, angle: f32) Quat {
        const s = @sin(angle * 0.5);
        return .{ .x = axis.x * s, .y = axis.y * s, .z = axis.z * s, .w = @cos(angle * 0.5) };
    }
    pub fn mul(a: Quat, b: Quat) Quat {
        return .{
            .w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
            .x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            .y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            .z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        };
    }
    pub fn rotate(q: Quat, v: Vec3) Vec3 {
        const u: Vec3 = .{ .x = q.x, .y = q.y, .z = q.z };
        const t = u.cross(v).scale(2);
        return v.add(t.scale(q.w)).add(u.cross(t));
    }
    pub fn dot(a: Quat, b: Quat) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    }
    pub fn normalized(q: Quat) Quat {
        const l = @sqrt(q.dot(q));
        return if (l > 1e-12) .{ .x = q.x / l, .y = q.y / l, .z = q.z / l, .w = q.w / l } else .identity;
    }
    /// Normalized linear interpolation along the short arc.
    pub fn nlerp(a: Quat, b: Quat, t: f32) Quat {
        const s: f32 = if (a.dot(b) < 0) -1 else 1;
        return (Quat{
            .x = a.x + (b.x * s - a.x) * t,
            .y = a.y + (b.y * s - a.y) * t,
            .z = a.z + (b.z * s - a.z) * t,
            .w = a.w + (b.w * s - a.w) * t,
        }).normalized();
    }
};

/// Placeholder for `transform.Transform3D`. Fields match the renderer's; local to the parent there,
/// the world transform here.
pub const Transform3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    scale: Vec3 = .one,

    /// The transform to draw between two ticks: `Transform3D.interpolate(prev, cur, alpha)` where
    /// `alpha` is the fraction of the tick that has elapsed.
    pub fn interpolate(prev: PrevTransform3D, cur: Transform3D, alpha: f32) Transform3D {
        if (!prev.valid) return cur;
        return .{
            .pos = prev.pos.lerp(cur.pos, alpha),
            .rot = prev.rot.nlerp(cur.rot, alpha),
            .scale = prev.scale.lerp(cur.scale, alpha),
        };
    }
};

/// Placeholder for the world transform component of the renderer work. Not used yet by physics3d.
pub const GlobalTransform3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    scale: Vec3 = .one,
};

/// The transform at the start of the tick, for render interpolation. Add it next to `Transform3D`
/// on bodies that are drawn between ticks. A new `PrevTransform3D{}` is not valid until the next
/// tick fills it.
pub const PrevTransform3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    scale: Vec3 = .one,
    valid: bool = false,

    pub fn of(t: Transform3D) PrevTransform3D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale, .valid = true };
    }
};

/// A world pose: what the physics step needs from and gives to the transform components.
pub const Pose = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
};

pub inline fn poseOf(t: Transform3D) Pose {
    return .{ .pos = t.pos, .rot = t.rot };
}

/// The world pose of a body entity, or null when it has no transform.
pub fn read(w: *ecs.World, e: ecs.Entity) ?Pose {
    const t = w.get(Transform3D, e) orelse return null;
    return poseOf(t.*);
}

/// Sets the world pose of a body entity (physics results, teleports).
pub fn write(w: *ecs.World, e: ecs.Entity, p: Pose) void {
    const t = w.get(Transform3D, e) orelse return;
    t.pos = p.pos;
    t.rot = p.rot;
}

fn copyPrev(p: *PrevTransform3D, t: Transform3D) void {
    p.* = PrevTransform3D.of(t);
}

/// `.pre_update`: remembers where every interpolated body was at the end of the last tick.
pub fn savePrev(w: *ecs.World) void {
    w.query(.{ *PrevTransform3D, Transform3D }).parEach(copyPrev);
}
