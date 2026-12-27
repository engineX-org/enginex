//! What the editor knows of the 3D entities of a document: whether a scene is 3D, where an entity is,
//! the box its model fills, its collider shape. Read from the live world through the registry, so any
//! game that registers the engine's 3D components works. No ImGui.
const assets = @import("../render3d/assets.zig");
const camera3d = @import("../camera3d.zig");
const components = @import("../render3d/components.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fields = @import("fields.zig");
const lights = @import("../render3d/lights.zig");
const m3 = @import("../math3d.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Doc = doc_mod.Doc;
const Entity = ecs.Entity;

/// Half the side of the box a point-like entity (a light, a camera, an empty) counts as.
pub const point_extent: f32 = 0.5;

/// The Scene view is 3D when the entities of the open file carry `Transform3D` and none carries
/// `Transform2D`; an empty file follows the components a new entity starts with.
pub fn is3d(doc: *Doc, items: []const Doc.Item) bool {
    const e3 = doc.reg.indexOf(tr.Transform3D) orelse return false;
    const e2 = doc.reg.indexOf(tr.Transform2D);
    const w = doc.world();
    var any3 = false;
    for (items) |it| {
        if (w.hasId(it.e, doc.reg.ids[e3])) any3 = true;
        if (e2) |idx2| if (w.hasId(it.e, doc.reg.ids[idx2])) return false;
    }
    if (any3) return true;
    for (doc.opts.new_entity_components) |name| {
        if (doc.entryIndex(name)) |idx| if (idx == e3) return true;
    }
    return false;
}

pub fn worldMatrix(w: *ecs.World, e: Entity) ?Mat4 {
    const g = tr.computeWorld3D(w, e) orelse return null;
    return g.matrix();
}

/// Where `e` sits in the world, from the local transforms up the chain.
pub fn worldOf(w: *ecs.World, e: Entity) ?tr.GlobalTransform3D {
    return tr.computeWorld3D(w, e);
}

/// The world transform of the parent of `e`, or the identity for a root.
pub fn parentWorld(w: *ecs.World, e: Entity) tr.GlobalTransform3D {
    const c = w.get(tr.ChildOf, e) orelse return .{};
    if (c.parent.isNull() or !w.isAlive(c.parent)) return .{};
    return tr.computeWorld3D(w, c.parent) orelse .{};
}

/// The model of `e` as the renderer holds it, once it is loaded.
pub fn modelOf(w: *ecs.World, e: Entity) ?*const assets.Asset {
    const mr = w.get(components.Mesh3D, e) orelse return null;
    if (mr.rt.asset == assets.invalid) return null;
    return (RunAssets.of(w) orelse return null).models.get(mr.rt.asset);
}

/// Some model of the scene is still to be loaded by the renderer, so boxes around it are not final.
pub fn modelsPending(doc: *Doc, items: []const Doc.Item) bool {
    const w = doc.world();
    for (items) |it| {
        const mr = w.get(components.Mesh3D, it.e) orelse continue;
        if (mr.mesh.len > 0 and !mr.rt.failed and mr.rt.asset == assets.invalid) return true;
    }
    return false;
}

/// A model's box in its own space and the matrix that places it.
pub const Boxed = struct { local: Aabb, world: Mat4 };

pub fn boxOf(w: *ecs.World, e: Entity) ?Boxed {
    const a = modelOf(w, e) orelse return null;
    if (a.model.bounds.isEmpty()) return null;
    const wm = worldMatrix(w, e) orelse return null;
    return .{ .local = a.model.bounds, .world = wm };
}

pub const Kind = enum { mesh, directional, point, spot, camera, collider, trigger, empty };

pub fn lightKind(w: *ecs.World, e: Entity) ?Kind {
    if (w.has(lights.DirectionalLight3D, e)) return .directional;
    if (w.has(lights.PointLight3D, e)) return .point;
    if (w.has(lights.SpotLight3D, e)) return .spot;
    return null;
}

/// A collider as the editor draws and picks it, in world space (collider sizes ignore the scale).
pub const Collider = struct {
    shape: Shape,
    /// Position and rotation of the shape.
    pos: Vec3,
    rot: Quat,
    trigger: bool,

    pub const Shape = union(enum) {
        box: Vec3,
        sphere: f32,
        capsule: struct { half_height: f32, radius: f32 },
        cylinder: struct { half_height: f32, radius: f32 },
        /// A hull or mesh collider: drawn by the model's box.
        model,
    };
};

pub fn isPoint(doc: *Doc, e: Entity) bool {
    const w = doc.world();
    return modelOf(w, e) == null and colliderOf(doc, e) == null and lightKind(w, e) == null and !w.has(camera3d.Camera3D, e);
}

/// Reads `Collider3D` of `e` through the registry, so the game's layer enum does not matter.
pub fn colliderOf(doc: *Doc, e: Entity) ?Collider {
    const entry = doc.entryIndex("Collider3D") orelse return null;
    const bytes = doc.world().componentBytes(e, doc.reg.ids[entry]) orelse return null;
    const root = &doc.reg.entries[entry].fields;
    const shape_loc = fields.locate(root, "shape") orelse return null;
    const sf = shape_loc.field;
    if (sf.kind != .@"union") return null;
    const sbytes = bytes[shape_loc.offset..][0..sf.size];
    const idx = fields.unionIndex(sf, sbytes);
    const name = sf.names[idx];
    const pf = &sf.fields[idx];
    var payload_buf: [64]u8 align(16) = undefined;
    const live = fields.unionPayload(sf, @constCast(sbytes));
    @memcpy(payload_buf[0..live.len], live);
    const pb = payload_buf[0..live.len];
    var shape: Collider.Shape = .model;
    if (std.mem.eql(u8, name, "box")) {
        shape = .{ .box = readVec3(pb) };
    } else if (std.mem.eql(u8, name, "sphere")) {
        shape = .{ .sphere = std.mem.bytesToValue(f32, pb[0..4]) };
    } else if (std.mem.eql(u8, name, "capsule") or std.mem.eql(u8, name, "cylinder")) {
        const hh = fieldFloat(pf, pb, "half_height") orelse return null;
        const r = fieldFloat(pf, pb, "radius") orelse return null;
        shape = if (name[1] == 'a') .{ .capsule = .{ .half_height = hh, .radius = r } } else .{ .cylinder = .{ .half_height = hh, .radius = r } };
    }
    var offset = Vec3.zero;
    if (fields.locate(root, "offset")) |ol| offset = readVec3(bytes[ol.offset..][0..12]);
    var trigger = false;
    if (fields.locate(root, "is_trigger")) |tl| trigger = bytes[tl.offset] != 0;
    const g = tr.computeWorld3D(doc.world(), e) orelse return null;
    return .{ .shape = shape, .pos = g.pos.add(g.rot.rotate(offset)), .rot = g.rot, .trigger = trigger };
}

fn readVec3(b: []const u8) Vec3 {
    return std.mem.bytesToValue(Vec3, b[0..12]);
}

fn fieldFloat(f: *const scene.Field, bytes: []const u8, name: []const u8) ?f32 {
    const loc = fields.locate(f, name) orelse return null;
    return std.mem.bytesToValue(f32, bytes[loc.offset..][0..4]);
}

/// The box of everything of `e` that has an extent: its model, else its collider, else a small box
/// around its position. Null when it has no `Transform3D`.
pub fn ownBounds(doc: *Doc, e: Entity) ?Aabb {
    const w = doc.world();
    if (boxOf(w, e)) |b| return b.local.transformed(b.world);
    const g = worldOf(w, e) orelse return null;
    if (colliderOf(doc, e)) |c| {
        const half: Vec3 = switch (c.shape) {
            .box => |h| h,
            .sphere => |r| Vec3.v(r, r, r),
            .capsule => |cp| Vec3.v(cp.radius, cp.half_height + cp.radius, cp.radius),
            .cylinder => |cy| Vec3.v(cy.radius, cy.half_height, cy.radius),
            .model => Vec3.v(point_extent, point_extent, point_extent),
        };
        return (Aabb{ .min = half.neg(), .max = half }).transformed(Mat4.compose(c.pos, c.rot, Vec3.one));
    }
    const h = Vec3.v(point_extent, point_extent, point_extent);
    return .{ .min = g.pos.sub(h), .max = g.pos.add(h) };
}

/// What the view frames for entity `sid`: its own box, or when it only is a point (a prefab root
/// without a model) the boxes of the entities below it.
pub fn boundsOf(doc: *Doc, items: []const Doc.Item, sid: u32) ?Aabb {
    const e = doc.entity(sid) orelse return null;
    const w = doc.world();
    var out: ?Aabb = null;
    const own = ownBounds(doc, e);
    const has_extent = boxOf(w, e) != null or colliderOf(doc, e) != null or lightKind(w, e) != null or w.has(camera3d.Camera3D, e);
    if (has_extent) return own;
    for (items) |it| {
        if (it.e.eql(e) or !tr.isDescendantOf(w, it.e, e)) continue;
        const b = boxOf(w, it.e) orelse continue;
        const wb = b.local.transformed(b.world);
        if (out) |*o| {
            o.grow(wb.min);
            o.grow(wb.max);
        } else out = wb;
    }
    return out orelse own;
}

/// The box around the whole scene, for the first view.
pub fn sceneBounds(doc: *Doc, items: []const Doc.Item) ?Aabb {
    var out: ?Aabb = null;
    for (items) |it| {
        const b = ownBounds(doc, it.e) orelse continue;
        if (out) |*o| {
            o.grow(b.min);
            o.grow(b.max);
        } else out = b;
    }
    return out;
}
