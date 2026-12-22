const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const tr = @import("../transform.zig");
const p3 = @import("../physics3d/physics3d.zig");
const det = @import("../math.zig").det;

const Vec3 = m3.Vec3;
const Quat = m3.Quat;

/// Triangles with counter-clockwise winding seen from outside, as `physics3d.addMesh` takes them: a
/// floor is walkable when seen from above. Round shapes are approximated with a few segments.
pub const Geometry = struct {
    gpa: std.mem.Allocator,
    verts: std.ArrayList(f32) = .empty,
    tris: std.ArrayList(i32) = .empty,

    pub const Error = error{OutOfMemory};

    pub const segments = 16;

    pub fn init(gpa: std.mem.Allocator) Geometry {
        return .{ .gpa = gpa };
    }

    pub fn deinit(g: *Geometry) void {
        g.verts.deinit(g.gpa);
        g.tris.deinit(g.gpa);
    }

    pub fn triangleCount(g: *const Geometry) usize {
        return g.tris.items.len / 3;
    }

    pub fn addTriangle(g: *Geometry, a: Vec3, b: Vec3, c: Vec3) Error!void {
        if (b.sub(a).cross(c.sub(a)).lengthSq() < 1e-12) return;
        const base: i32 = @intCast(g.verts.items.len / 3);
        for ([_]Vec3{ a, b, c }) |p| try g.verts.appendSlice(g.gpa, &.{ p.x, p.y, p.z });
        try g.tris.appendSlice(g.gpa, &.{ base, base + 1, base + 2 });
    }

    fn addQuad(g: *Geometry, a: Vec3, b: Vec3, c: Vec3, d: Vec3) Error!void {
        try g.addTriangle(a, b, c);
        try g.addTriangle(a, c, d);
    }

    pub fn addBox(g: *Geometry, pos: Vec3, rot: Quat, half: Vec3) Error!void {
        const h = [3]f32{ half.x, half.y, half.z };
        for (0..3) |axis| {
            const u = (axis + 1) % 3;
            const v = (axis + 2) % 3;
            for ([_]f32{ 1, -1 }) |sign| {
                var corners: [4]Vec3 = undefined;
                const uv = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
                for (uv, 0..) |c, i| {
                    var p = [3]f32{ 0, 0, 0 };
                    p[axis] = sign * h[axis];
                    p[u] = c[0] * h[u];
                    p[v] = c[1] * h[v];
                    const k = if (sign > 0) i else 3 - i;
                    corners[k] = pos.add(rot.rotate(Vec3.v(p[0], p[1], p[2])));
                }
                try g.addQuad(corners[0], corners[1], corners[2], corners[3]);
            }
        }
    }

    fn addRevolved(g: *Geometry, pos: Vec3, rot: Quat, profile: []const [2]f32) Error!void {
        for (0..profile.len - 1) |j| {
            for (0..segments) |k| {
                const a0 = std.math.tau * @as(f32, @floatFromInt(k)) / segments;
                const a1 = std.math.tau * @as(f32, @floatFromInt(k + 1)) / segments;
                const lo = profile[j];
                const hi = profile[j + 1];
                const p00 = pos.add(rot.rotate(Vec3.v(lo[0] * det.cos(a0), lo[1], lo[0] * det.sin(a0))));
                const p01 = pos.add(rot.rotate(Vec3.v(lo[0] * det.cos(a1), lo[1], lo[0] * det.sin(a1))));
                const p11 = pos.add(rot.rotate(Vec3.v(hi[0] * det.cos(a1), hi[1], hi[0] * det.sin(a1))));
                const p10 = pos.add(rot.rotate(Vec3.v(hi[0] * det.cos(a0), hi[1], hi[0] * det.sin(a0))));
                try g.addTriangle(p00, p10, p11);
                try g.addTriangle(p00, p11, p01);
            }
        }
    }

    pub fn addCylinder(g: *Geometry, pos: Vec3, rot: Quat, half_height: f32, radius: f32) Error!void {
        const profile = [_][2]f32{ .{ 0, -half_height }, .{ radius, -half_height }, .{ radius, half_height }, .{ 0, half_height } };
        try g.addRevolved(pos, rot, &profile);
    }

    pub fn addSphere(g: *Geometry, pos: Vec3, radius: f32) Error!void {
        try g.addCapsule(pos, .{}, 0, radius);
    }

    pub fn addCapsule(g: *Geometry, pos: Vec3, rot: Quat, half_height: f32, radius: f32) Error!void {
        const rings = 4;
        var profile: [2 * rings + 2][2]f32 = undefined;
        for (0..rings + 1) |i| {
            const a = std.math.pi / 2.0 * @as(f32, @floatFromInt(i)) / rings;
            profile[i] = .{ radius * det.sin(a), -half_height - radius * det.cos(a) };
            profile[2 * rings + 1 - i] = .{ radius * det.sin(a), half_height + radius * det.cos(a) };
        }
        try g.addRevolved(pos, rot, &profile);
    }

    /// An indexed triangle mesh (counter-clockwise from outside) moved by `rot` and `pos`.
    pub fn addMesh(g: *Geometry, pos: Vec3, rot: Quat, vertices: []const Vec3, indices: []const u32) Error!void {
        var i: usize = 0;
        while (i + 2 < indices.len) : (i += 3) {
            const a = pos.add(rot.rotate(vertices[indices[i]]));
            const b = pos.add(rot.rotate(vertices[indices[i + 1]]));
            const c = pos.add(rot.rotate(vertices[indices[i + 2]]));
            try g.addTriangle(a, b, c);
        }
    }
};

/// Adds the triangles of every static body that has a `Collider3D(Layer)` and is not a trigger:
/// boxes, spheres, capsules, cylinders, and the meshes and hulls (a hull contributes its source
/// triangles, hollows included) that `physics3d.addMesh` registered, which is what a `ModelCollider`
/// makes once the world has updated. Run one `update` after loading a scene, so the model colliders
/// exist. Colliders under a parent use their world transform; scale does not change a shape's size
/// (as in physics) but is already part of a mesh. A game that needs another selection adds the shapes
/// to a `Geometry` itself.
pub fn collectStatic(w: *ecs.World, comptime Layer: type, g: *Geometry) Geometry.Error!void {
    const Collider = p3.Layers(Layer).Collider3D;
    const phys = w.resource(p3.Physics3D);
    var it = w.query(.{ p3.Body3D, Collider }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(p3.Body3D), ch.slice(Collider)) |ent, body, col| {
            if (body.kind != .static or col.is_trigger) continue;
            const gt = tr.computeWorld3(w, ent) orelse continue;
            const pos = gt.pos.add(gt.rot.rotate(col.offset));
            switch (col.shape) {
                .box => |h| try g.addBox(pos, gt.rot, h),
                .sphere => |r| try g.addSphere(pos, r),
                .capsule => |c| try g.addCapsule(pos, gt.rot, c.half_height, c.radius),
                .cylinder => |c| try g.addCylinder(pos, gt.rot, c.half_height, c.radius),
                .convex_hull, .mesh => |id| {
                    const p = phys orelse continue;
                    if (id >= p.meshes.items.len) continue;
                    const mesh = p.meshes.items[id];
                    try g.addMesh(pos, gt.rot, mesh.vertices, mesh.indices);
                },
            }
        }
    }
}
