const BakeSettings = @import("mesh.zig").BakeSettings;
const det = @import("../math.zig").det;
const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const model_collider = @import("../render3d/collider.zig");
const p3 = @import("../physics3d/physics3d.zig");
const render3d_comps = @import("../render3d/components.zig");
const std = @import("std");
const terrain = @import("../render3d/terrain.zig");
const tr = @import("../transform.zig");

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
/// makes once the world has updated, and the triangles of each `Terrain3D` whose `collision_layer` is a tag of
/// `Layer`. Run one `update` after loading a scene, so the model colliders exist. Colliders under a parent use their world transform; scale does not change a shape's size
/// (as in physics) but is already part of a mesh. A game that needs another selection adds the shapes
/// to a `Geometry` itself.
pub fn collectStatic(w: *ecs.World, Layer: type, g: *Geometry) Geometry.Error!void {
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const Collider = p3.Layers(Layer).Collider3D;
    const phys = w.resource(p3.Physics3D);
    var it = w.query(.{ p3.Body3D, Collider }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(p3.Body3D), ch.slice(Collider)) |ent, body, col| {
            if (body.kind != .static or col.is_trigger) continue;
            const gt = tr.computeWorld3D(w, ent) orelse continue;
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
    var tit = w.query(.{terrain.Terrain3D}).chunks();
    var terrains: std.ArrayList(ecs.Entity) = .empty;
    defer terrains.deinit(g.gpa);
    while (tit.next()) |ch| try terrains.appendSlice(g.gpa, ch.entities());
    for (terrains.items) |ent| {
        const t = terrainOf(w, Layer, ent) orelse continue;
        const n = t.data.samples;
        for (0..n - 1) |j| for (0..n - 1) |i| {
            const a = t.samplePos(@intCast(i), @intCast(j));
            const b = t.samplePos(@intCast(i + 1), @intCast(j));
            const cc = t.samplePos(@intCast(i), @intCast(j + 1));
            const d = t.samplePos(@intCast(i + 1), @intCast(j + 1));
            try g.addTriangle(a, cc, d);
            try g.addTriangle(a, d, b);
        };
    }
}

fn terrainOf(w: *ecs.World, Layer: type, ent: ecs.Entity) ?terrain.Terrain {
    const t = w.get(terrain.Terrain3D, ent) orelse return null;
    if (std.meta.stringToEnum(Layer, t.collision_layer) == null) return null;
    return terrain.Terrain.of(w, ent);
}

const Fnv = struct {
    h: u64 = 0xcbf29ce484222325,

    fn bytes(f: *Fnv, b: []const u8) void {
        for (b) |x| {
            f.h ^= x;
            f.h *%= 0x100000001b3;
        }
    }

    fn floats(f: *Fnv, v: []const f32) void {
        f.bytes(std.mem.sliceAsBytes(v));
    }

    fn int(f: *Fnv, v: u32) void {
        f.bytes(std.mem.asBytes(&v));
    }

    fn mixed(f: Fnv) u64 {
        var x = f.h;
        x ^= x >> 33;
        x *%= 0xff51afd7ed558ccd;
        x ^= x >> 33;
        return x;
    }
};

/// A number that changes when what a bake of `w` would read changes: the place, turn and shape of a
/// static collider `collectStatic` takes, one added or removed, or a value of `settings`. It does not
/// depend on the order of the entities, and a `ModelCollider(Layer)` counts by what it asks for (its
/// model, mode, place and scale), so the number is the same before and after the collider system built
/// it. Other components (a name, a renderer of an entity with its own collider, a trigger) do not
/// change it; neither does new content in a model file of the same name.
pub fn sourceHash(w: *ecs.World, Layer: type, settings: BakeSettings) u64 {
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const Collider = p3.Layers(Layer).Collider3D;
    const Model = model_collider.ModelCollider(Layer);
    const phys = w.resource(p3.Physics3D);
    var sum: u64 = 0;

    var mit = w.query(.{Model}).chunks();
    while (mit.next()) |ch| {
        for (ch.entities(), ch.slice(Model)) |ent, mc| {
            if (mc.is_trigger) continue;
            if (w.get(p3.Body3D, ent)) |b| {
                if (b.kind != .static) continue;
            }
            const gt = tr.computeWorld3D(w, ent) orelse continue;
            const source = if (mc.source.len > 0) mc.source else if (w.get(render3d_comps.Mesh3D, ent)) |mr| mr.mesh else "";
            var f: Fnv = .{};
            f.int(1);
            f.floats(&.{ gt.pos.x, gt.pos.y, gt.pos.z, gt.rot.x, gt.rot.y, gt.rot.z, gt.rot.w, gt.scale.x, gt.scale.y, gt.scale.z });
            f.int(@backingInt(mc.mode));
            f.bytes(source);
            sum +%= f.mixed();
        }
    }

    var it = w.query(.{ p3.Body3D, Collider, ecs.Without(Model) }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(p3.Body3D), ch.slice(Collider)) |ent, body, col| {
            if (body.kind != .static or col.is_trigger) continue;
            const gt = tr.computeWorld3D(w, ent) orelse continue;
            const pos = gt.pos.add(gt.rot.rotate(col.offset));
            var f: Fnv = .{};
            f.int(2);
            f.floats(&.{ pos.x, pos.y, pos.z, gt.rot.x, gt.rot.y, gt.rot.z, gt.rot.w });
            f.int(@backingInt(std.meta.activeTag(col.shape)));
            switch (col.shape) {
                .box => |h| f.floats(&.{ h.x, h.y, h.z }),
                .sphere => |r| f.floats(&.{r}),
                .capsule => |c| f.floats(&.{ c.half_height, c.radius }),
                .cylinder => |c| f.floats(&.{ c.half_height, c.radius }),
                .convex_hull, .mesh => |id| {
                    const p = phys orelse continue;
                    if (id >= p.meshes.items.len) continue;
                    const mesh = p.meshes.items[id];
                    for (mesh.vertices) |v| f.floats(&.{ v.x, v.y, v.z });
                    f.bytes(std.mem.sliceAsBytes(mesh.indices));
                },
            }
            sum +%= f.mixed();
        }
    }

    var tit = w.query(.{terrain.Terrain3D}).chunks();
    var terrains: std.ArrayList(ecs.Entity) = .empty;
    defer terrains.deinit(std.heap.c_allocator);
    while (tit.next()) |ch| terrains.appendSlice(std.heap.c_allocator, ch.entities()) catch @panic("nav3d: out of memory");
    for (terrains.items) |ent| {
        const t = terrainOf(w, Layer, ent) orelse continue;
        var f: Fnv = .{};
        f.int(3);
        const at = t.at;
        f.floats(&.{ at.pos.x, at.pos.y, at.pos.z, at.rot.x, at.rot.y, at.rot.z, at.rot.w, at.scale.x, at.scale.y, at.scale.z, t.terrain.size.x, t.terrain.size.y });
        f.int(t.data.samples);
        f.floats(t.data.heights);
        sum +%= f.mixed();
    }

    var f: Fnv = .{ .h = sum };
    f.floats(&.{
        settings.cell_size,    settings.cell_height,    settings.agent_radius,       settings.agent_height,
        settings.max_climb,    settings.max_slope_deg,  settings.min_region_size,    settings.merge_region_size,
        settings.edge_max_len, settings.edge_max_error, settings.detail_sample_dist, settings.detail_sample_error,
    });
    return f.mixed();
}
