//! Ray tests for picking in the 3D Scene view: boxes, spheres, oriented boxes and the triangles of a
//! model. Everything returns the distance along the ray, or null for a miss. No ImGui.
const assets = @import("../render3d/assets.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;

/// A model with more triangles than this is picked by its box.
pub const triangle_budget: usize = 400_000;

pub const Ray = struct {
    o: Vec3,
    /// Not necessarily unit length: distances are in units of `d`.
    d: Vec3,

    pub fn at(r: Ray, t: f32) Vec3 {
        return r.o.add(r.d.scale(t));
    }

    /// Where the ray meets the plane y = 0 in front of its origin, or null when it does not.
    pub fn onGround(r: Ray) ?Vec3 {
        if (@abs(r.d.y) <= 1e-5) return null;
        const t = -r.o.y / r.d.y;
        return if (t > 0) r.at(t) else null;
    }

    /// The ray as seen from a space that `inv` leads into.
    pub fn transformed(r: Ray, inv: Mat4) Ray {
        return .{ .o = inv.transformPoint(r.o), .d = inv.transformDir(r.d) };
    }
};

/// Slab test: the first distance `t >= 0` at which the ray is inside `b`.
pub fn rayAabb(r: Ray, b: Aabb) ?f32 {
    var t0: f32 = 0;
    var t1: f32 = std.math.inf(f32);
    inline for (.{ "x", "y", "z" }) |ax| {
        const o = @field(r.o, ax);
        const d = @field(r.d, ax);
        const lo = @field(b.min, ax);
        const hi = @field(b.max, ax);
        if (@abs(d) < 1e-12) {
            if (o < lo or o > hi) return null;
        } else {
            var a = (lo - o) / d;
            var c = (hi - o) / d;
            if (a > c) std.mem.swap(f32, &a, &c);
            t0 = @max(t0, a);
            t1 = @min(t1, c);
            if (t0 > t1) return null;
        }
    }
    return t0;
}

pub fn raySphere(r: Ray, c: Vec3, radius: f32) ?f32 {
    const oc = r.o.sub(c);
    const a = r.d.dot(r.d);
    const b = oc.dot(r.d);
    const k = oc.dot(oc) - radius * radius;
    const disc = b * b - a * k;
    if (disc < 0 or a < 1e-20) return null;
    const s = @sqrt(disc);
    const t0 = (-b - s) / a;
    if (t0 >= 0) return t0;
    const t1 = (-b + s) / a;
    return if (t1 >= 0) t1 else null;
}

/// Möller-Trumbore, both faces.
pub fn rayTriangle(r: Ray, a: Vec3, b: Vec3, c: Vec3) ?f32 {
    const e1 = b.sub(a);
    const e2 = c.sub(a);
    const p = r.d.cross(e2);
    const det = e1.dot(p);
    if (@abs(det) < 1e-12) return null;
    const inv = 1 / det;
    const s = r.o.sub(a);
    const u = s.dot(p) * inv;
    if (u < 0 or u > 1) return null;
    const q = s.cross(e1);
    const v = r.d.dot(q) * inv;
    if (v < 0 or u + v > 1) return null;
    const t = e2.dot(q) * inv;
    return if (t >= 0) t else null;
}

/// A box with `half` extents at `world` (a rigid or scaled transform).
pub fn rayObb(r: Ray, world: Mat4, half: Vec3) ?f32 {
    const loc = r.transformed(world.inverseAffine());
    return rayAabb(loc, .{ .min = half.neg(), .max = half });
}

/// Whether the model's triangles are cheap enough to test.
pub fn triangleCount(a: *const assets.Asset) usize {
    var n: usize = 0;
    for (a.model.instances) |inst| n += a.model.meshes[inst.mesh].indices.len / 3;
    return n;
}

/// Where a ray meets a model: the distance along the ray and the unit normal of the face there, in
/// world space, turned against the ray.
pub const ModelHit = struct { t: f32, normal: Vec3 };

/// The nearest hit on the model of `asset` placed at `world`, without the nodes `hidden` names (as
/// `Mesh3D.hidden_nodes`). The box of what shows decides first; the triangles refine it unless the model is
/// too big (`triangle_budget`). A hit on the box alone has the reversed direction of the ray as its normal.
pub fn rayModel(r: Ray, o: struct { asset: *const assets.Asset, world: Mat4, hidden: []const []const u8 = &.{} }) ?ModelHit {
    const a = o.asset;
    const md = &a.model;
    const loc = r.transformed(o.world.inverseAffine());
    const shown = md.shownBounds(o.hidden);
    if (shown.isEmpty()) return null;
    const box_t = rayAabb(loc, shown) orelse return null;
    const boxed: ModelHit = .{ .t = box_t, .normal = r.d.neg().normalized() };
    if (triangleCount(a) > triangle_budget) return boxed;
    var best: ?ModelHit = null;
    for (md.instances) |inst| {
        if (md.hides(o.hidden, inst.node)) continue;
        const mesh = &md.meshes[inst.mesh];
        const in_mesh = loc.transformed(inst.offset.inverseAffine());
        if (!mesh.bounds.isEmpty() and rayAabb(in_mesh, mesh.bounds) == null) continue;
        const to_world = o.world.mul(inst.offset);
        var i: usize = 0;
        while (i + 2 < mesh.indices.len) : (i += 3) {
            var tri: [3]Vec3 = undefined;
            for (&tri, 0..) |*corner, k| {
                const pos = mesh.vertices[mesh.indices[i + k]].pos;
                corner.* = Vec3.v(pos[0], pos[1], pos[2]);
            }
            const t = rayTriangle(in_mesh, tri[0], tri[1], tri[2]) orelse continue;
            if (best != null and t >= best.?.t) continue;
            for (&tri) |*corner| corner.* = to_world.transformPoint(corner.*);
            const face = tri[1].sub(tri[0]).cross(tri[2].sub(tri[0])).normalized();
            best = .{ .t = t, .normal = if (face.dot(r.d) > 0) face.neg() else face };
        }
    }
    // A model without triangles in range of the box (skinned bind pose far from it) still counts by its box.
    return best orelse (if (md.instances.len == 0) boxed else null);
}
