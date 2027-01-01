//! A `Collider2D` as the 2D Scene view draws, picks and resizes it. The shape sits at the entity's world
//! position, turned by its world angle; collider sizes do not follow the scale.
const ecs = @import("../ecs/ecs.zig");
const fields = @import("fields.zig");
const host_mod = @import("host.zig");
const m = @import("../math.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const transform = @import("../transform.zig");

const Vec2 = m.Vec2;

pub const max_grips = 4;

/// The size an unsnapped drag of a box, a circle or a capsule's radius cannot go below, in world units, so a
/// handle never collapses onto the centre.
pub const min_size: f32 = 0.5;

pub const Collider = struct {
    shape: physics2d.Shape,
    offset: Vec2,
    trigger: bool,
    /// The entity's world position and angle in radians.
    pos: Vec2,
    rot: f32,

    /// The `Collider2D` of `e` in `world`, read through the registry so the game's layer enum does not
    /// matter. Null without one, and for an entity with no 2D transform.
    pub fn of(o: struct { reg: *const scene.Registry, world: *ecs.World, e: ecs.Entity }) ?Collider {
        const entry = o.reg.find("Collider2D") orelse return null;
        const bytes = o.world.componentBytes(o.e, o.reg.ids[entry]) orelse return null;
        const root = &o.reg.entries[entry].fields;
        const shape = fields.locate(root, "shape") orelse return null;
        const offset = fields.locate(root, "offset") orelse return null;
        const trigger = fields.locate(root, "is_trigger") orelse return null;
        if (shape.field.size != @sizeOf(physics2d.Shape) or offset.field.size != @sizeOf(Vec2)) return null;
        const at = transform.computeWorld2D(o.world, o.e) orelse return null;
        return .{
            .shape = std.mem.bytesToValue(physics2d.Shape, bytes[shape.offset..][0..@sizeOf(physics2d.Shape)]),
            .offset = std.mem.bytesToValue(Vec2, bytes[offset.offset..][0..@sizeOf(Vec2)]),
            .trigger = bytes[trigger.offset] != 0,
            .pos = at.pos,
            .rot = at.rot,
        };
    }

    fn toWorld(c: Collider, local: Vec2) Vec2 {
        const p = c.offset.add(local);
        const cs = @cos(c.rot);
        const sn = @sin(c.rot);
        return c.pos.add(.{ .x = p.x * cs - p.y * sn, .y = p.x * sn + p.y * cs });
    }

    fn toLocal(c: Collider, world: Vec2) Vec2 {
        const d = world.sub(c.pos);
        const cs = @cos(c.rot);
        const sn = @sin(c.rot);
        return (Vec2{ .x = d.x * cs + d.y * sn, .y = -d.x * sn + d.y * cs }).sub(c.offset);
    }

    /// The outline in world space, at draw order `z`.
    pub fn outline(c: Collider, z: i32) host_mod.Shape {
        const geom: host_mod.Geom = switch (c.shape) {
            .box => |h| .{ .quad = .{
                c.toWorld(.{ .x = -h.x, .y = -h.y }),
                c.toWorld(.{ .x = h.x, .y = -h.y }),
                c.toWorld(h),
                c.toWorld(.{ .x = -h.x, .y = h.y }),
            } },
            .circle => |r| .{ .circle = .{ .c = c.toWorld(.{}), .r = r } },
            .capsule => |cp| .{ .capsule = .{ .a = c.toWorld(cp.a), .b = c.toWorld(cp.b), .r = cp.radius } },
        };
        return .{ .kind = if (c.trigger) .trigger else .collider, .geom = geom, .z = z };
    }

    fn capsuleAxis(cp: physics2d.Capsule) Vec2 {
        const along = cp.b.sub(cp.a);
        return if (along.lengthSq() > 0) along.normalized() else .{ .x = 0, .y = 1 };
    }

    /// The resize handles in world space: the middle of each side of a box, four points of a circle,
    /// and for a capsule the tip of each cap (0 and 1) and the middle of each side (2 and 3).
    pub fn grips(c: Collider) [max_grips]Vec2 {
        switch (c.shape) {
            .box => |h| return .{ c.toWorld(.{ .x = h.x, .y = 0 }), c.toWorld(.{ .x = -h.x, .y = 0 }), c.toWorld(.{ .x = 0, .y = h.y }), c.toWorld(.{ .x = 0, .y = -h.y }) },
            .circle => |r| return .{ c.toWorld(.{ .x = r, .y = 0 }), c.toWorld(.{ .x = -r, .y = 0 }), c.toWorld(.{ .x = 0, .y = r }), c.toWorld(.{ .x = 0, .y = -r }) },
            .capsule => |cp| {
                const u = capsuleAxis(cp);
                const n = Vec2{ .x = -u.y, .y = u.x };
                const mid = cp.a.lerp(cp.b, 0.5);
                return .{ c.toWorld(cp.a.sub(u.scale(cp.radius))), c.toWorld(cp.b.add(u.scale(cp.radius))), c.toWorld(mid.add(n.scale(cp.radius))), c.toWorld(mid.sub(n.scale(cp.radius))) };
            },
        }
    }

    /// The shape after handle `grip` is dragged to world point `to`. The centre stays: a box changes the
    /// half extent of the handle's axis, a circle its radius, a capsule the end of the dragged cap along
    /// its axis or, from a side handle, its radius. With `step` above 0 the changed length is a multiple of it.
    pub fn resized(c: Collider, o: struct { grip: usize, to: Vec2, step: f32 = 0 }) physics2d.Shape {
        const p = c.toLocal(o.to);
        switch (c.shape) {
            .box => |h| return .{ .box = if (o.grip < 2) .{ .x = sized(@abs(p.x), o.step), .y = h.y } else .{ .x = h.x, .y = sized(@abs(p.y), o.step) } },
            .circle => return .{ .circle = sized(p.length(), o.step) },
            .capsule => |cp| {
                const u = capsuleAxis(cp);
                const mid = cp.a.lerp(cp.b, 0.5);
                if (o.grip >= 2) {
                    const n = Vec2{ .x = -u.y, .y = u.x };
                    return .{ .capsule = .{ .a = cp.a, .b = cp.b, .radius = sized(@abs(p.sub(mid).dot(n)), o.step) } };
                }
                const sign: f32 = if (o.grip == 0) -1 else 1;
                const fixed = if (o.grip == 0) cp.b else cp.a;
                const reach = sign * p.sub(fixed).dot(u) - cp.radius;
                const len = if (o.step > 0) @round(@max(reach, 0) / o.step) * o.step else @max(reach, 0);
                const moved = fixed.add(u.scale(sign * len));
                return .{ .capsule = if (o.grip == 0) .{ .a = moved, .b = cp.b, .radius = cp.radius } else .{ .a = cp.a, .b = moved, .radius = cp.radius } };
            },
        }
    }

    fn sized(len: f32, step: f32) f32 {
        const snapped = if (step > 0) @round(len / step) * step else len;
        return @max(snapped, if (step > 0) step else min_size);
    }
};

test "collider2d: the handles of a turned collider with an offset sit on its outline, and a drag reads back as the size in the collider's own axes (the Scene view tests drag unturned colliders only)" {
    const quarter: f32 = std.math.pi / 2.0;
    const box: Collider = .{ .shape = .{ .box = .{ .x = 4, .y = 8 } }, .offset = .{ .x = 10, .y = 0 }, .trigger = false, .pos = .{ .x = 100, .y = 50 }, .rot = quarter };
    const at = box.grips();
    try std.testing.expectApproxEqAbs(@as(f32, 100), at[0].x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 64), at[0].y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 92), at[2].x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 60), at[2].y, 1e-3);
    const wider = box.resized(.{ .grip = 0, .to = .{ .x = 100, .y = 70 } });
    try std.testing.expectApproxEqAbs(@as(f32, 10), wider.box.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 8), wider.box.y, 1e-3);

    const pill: Collider = .{ .shape = .{ .capsule = .{ .a = .{ .x = 0, .y = -6 }, .b = .{ .x = 0, .y = 6 }, .radius = 3 } }, .offset = .{}, .trigger = true, .pos = .{}, .rot = 0 };
    const tips = pill.grips();
    try std.testing.expectApproxEqAbs(@as(f32, -9), tips[0].y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 9), tips[1].y, 1e-3);
    const taller = pill.resized(.{ .grip = 0, .to = .{ .x = 5, .y = -13 } });
    try std.testing.expectApproxEqAbs(@as(f32, -10), taller.capsule.a.y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 6), taller.capsule.b.y, 1e-3);
    const fatter = pill.resized(.{ .grip = 2, .to = .{ .x = -5, .y = 1 }, .step = 2 });
    try std.testing.expectApproxEqAbs(@as(f32, 6), fatter.capsule.radius, 1e-3);
    try std.testing.expectEqual(host_mod.ShapeKind.trigger, pill.outline(0).kind);
}
