//! What the editor knows of the 3D entities of a document: whether a scene is 3D, where an entity is,
//! the box its model fills, its collider shape. Read from the live world through the registry, so any
//! game that registers the engine's 3D components works. No ImGui.
const assets = @import("../render3d/assets.zig");
const camera3d = @import("../camera3d.zig");
const components = @import("../render3d/components.zig");
const decal = @import("../render3d/decal.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fields = @import("fields.zig");
const ig = @import("ig.zig");
const lights = @import("../render3d/lights.zig");
const m3 = @import("../math3d.zig");
const particles = @import("../render3d/particles.zig");
const physics3d = @import("../physics3d/physics3d.zig");
const pick3 = @import("pick3.zig");
const probe = @import("../render3d/probe.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const terrain = @import("../render3d/terrain.zig");
const tr = @import("../transform.zig");
const volfog = @import("../render3d/volfog.zig");
const widgets = @import("widgets.zig");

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
    return camera3d.rigPose(w, e) orelse tr.computeWorld3D(w, e);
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

/// The terrain of `e` with its grid, placed where the local transforms up the chain put it.
pub fn terrainOf(w: *ecs.World, e: Entity) ?terrain.Terrain {
    var t = terrain.Terrain.of(w, e) orelse return null;
    t.at = worldOf(w, e) orelse return null;
    return t;
}

pub const Boxed = struct { local: Aabb, world: Mat4 };

pub fn boxOf(w: *ecs.World, e: Entity) ?Boxed {
    if (terrainOf(w, e)) |t| {
        var lo: f32 = std.math.inf(f32);
        var hi: f32 = -std.math.inf(f32);
        for (t.data.heights) |h| {
            lo = @min(lo, h);
            hi = @max(hi, h);
        }
        const half = Vec3.v(t.terrain.size.x * 0.5, 0, t.terrain.size.y * 0.5);
        return .{ .local = .{ .min = .{ .x = -half.x, .y = lo, .z = -half.z }, .max = .{ .x = half.x, .y = hi, .z = half.z } }, .world = t.at.matrix() };
    }
    const a = modelOf(w, e) orelse return null;
    const shown = a.model.shownBounds(w.get(components.Mesh3D, e).?.hidden_nodes);
    if (shown.isEmpty()) return null;
    const wm = worldMatrix(w, e) orelse return null;
    return .{ .local = shown, .world = wm };
}

pub fn rayHit(w: *ecs.World, e: Entity, ray: pick3.Ray) ?pick3.ModelHit {
    if (terrainOf(w, e)) |t| {
        const hit = t.raycast(.{ .from = ray.o, .dir = ray.d }) orelse return null;
        return .{ .t = hit.t, .normal = hit.normal };
    }
    const model = modelOf(w, e) orelse return null;
    const wm = worldMatrix(w, e) orelse return null;
    return pick3.rayModel(ray, .{ .asset = model, .world = wm, .hidden = w.get(components.Mesh3D, e).?.hidden_nodes });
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

    pub const grips = 6;

    /// The size an unsnapped drag cannot go below, in metres.
    pub const min_size: f32 = 0.01;

    fn axis(c: Collider, grip: usize) Vec3 {
        const unit: Vec3 = switch (grip / 2) {
            0 => .{ .x = 1 },
            1 => .{ .y = 1 },
            else => .{ .z = 1 },
        };
        return c.rot.rotate(unit).scale(if (grip % 2 == 0) 1 else -1);
    }

    /// How far resize handle `grip` sits from the centre, or null for a shape with no handles (`model`).
    /// Handles 0 and 1 are on the collider's +x and -x, 2 and 3 on +y and -y, 4 and 5 on +z and -z.
    pub fn reach(c: Collider, grip: usize) ?f32 {
        const a = grip / 2;
        return switch (c.shape) {
            .box => |h| if (a == 0) h.x else if (a == 1) h.y else h.z,
            .sphere => |r| r,
            .capsule => |cp| if (a == 1) cp.half_height + cp.radius else cp.radius,
            .cylinder => |cy| if (a == 1) cy.half_height else cy.radius,
            .model => null,
        };
    }

    pub fn gripAt(c: Collider, grip: usize) ?Vec3 {
        return c.pos.add(c.axis(grip).scale(c.reach(grip) orelse return null));
    }

    /// How far along the axis of handle `grip`, from the centre, the line of that axis comes closest to
    /// `ray`. Null for a shape with no handles and for a ray along the axis.
    pub fn along(c: Collider, grip: usize, ray: pick3.Ray) ?f32 {
        if (c.reach(grip) == null) return null;
        const d = c.axis(grip);
        const from = c.pos.sub(ray.o);
        const b = d.dot(ray.d);
        const denom = 1 - b * b;
        if (denom < 1e-5) return null;
        return (b * ray.d.dot(from) - d.dot(from)) / denom;
    }

    /// The shape with handle `grip` at `to` metres from the centre. The centre stays: a box changes the
    /// half extent of the handle's axis, a sphere its radius, a capsule or cylinder its half height from
    /// a handle on y and its radius from the others. With `step` above 0 the changed length is a multiple of it.
    pub fn resized(c: Collider, o: struct { grip: usize, to: f32, step: f32 = 0 }) Shape {
        const snapped = if (o.step > 0) @round(o.to / o.step) * o.step else o.to;
        const len = @max(snapped, if (o.step > 0) o.step else min_size);
        const a = o.grip / 2;
        switch (c.shape) {
            .box => |h| return .{ .box = .{ .x = if (a == 0) len else h.x, .y = if (a == 1) len else h.y, .z = if (a == 2) len else h.z } },
            .sphere => return .{ .sphere = len },
            .capsule => |cp| return .{ .capsule = if (a == 1) .{ .half_height = @max(len - cp.radius, 0), .radius = cp.radius } else .{ .half_height = cp.half_height, .radius = len } },
            .cylinder => |cy| return .{ .cylinder = if (a == 1) .{ .half_height = len, .radius = cy.radius } else .{ .half_height = cy.half_height, .radius = len } },
            .model => return .model,
        }
    }
};

/// Sets the `shape` of the `Collider3D` of entity `sid` to a box, sphere, capsule or cylinder (a handle
/// drag; `merge` joins the edit in progress, so a drag is one undo step once `closeEdit` runs).
/// `error.IsDerived` when another component sets the collider, `error.WrongValueSize` for `.model`.
pub fn setColliderShape(doc: *Doc, o: struct { sid: u32, shape: Collider.Shape, merge: bool = false }) doc_mod.Error!void {
    const e = doc.entity(o.sid) orelse return error.NoSuchEntity;
    const entry = doc.entryIndex("Collider3D") orelse return error.NoSuchComponent;
    if (doc.isDerived(e, entry)) return error.IsDerived;
    const live = doc.world().componentBytes(e, doc.reg.ids[entry]) orelse return error.LacksComponent;
    const loc = fields.locate(&doc.reg.entries[entry].fields, "shape") orelse return error.NoSuchField;
    if (loc.field.size != @sizeOf(physics3d.Shape)) return error.WrongValueSize;
    const shape: physics3d.Shape = switch (o.shape) {
        .box => |h| .{ .box = h },
        .sphere => |r| .{ .sphere = r },
        .capsule => |cp| .{ .capsule = .{ .half_height = cp.half_height, .radius = cp.radius } },
        .cylinder => |cy| .{ .cylinder = .{ .half_height = cy.half_height, .radius = cy.radius } },
        .model => return error.WrongValueSize,
    };
    const before = try doc.takeBefore(e, entry);
    defer doc.freeBytes(before);
    @memcpy(live[loc.offset..][0..@sizeOf(physics3d.Shape)], std.mem.asBytes(&shape));
    try doc.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = o.merge, .label = "Resize collider" });
}

pub fn isPoint(doc: *Doc, e: Entity) bool {
    const w = doc.world();
    return modelOf(w, e) == null and !w.has(terrain.Terrain3D, e) and colliderOf(doc, e) == null and lightKind(w, e) == null and !w.has(camera3d.Camera3D, e);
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

/// The box entity `e` fills in the world: its model or terrain, its reflection probe, collider, fog volume or
/// decal, or the space the particles of its emitter reach in a lifetime from their start shape, speed and
/// gravity. Anything else is a box of `point_extent` around it.
pub fn ownBounds(doc: *Doc, e: Entity) ?Aabb {
    const w = doc.world();
    if (boxOf(w, e)) |b| return b.local.transformed(b.world);
    const g = worldOf(w, e) orelse return null;
    if (colliderOf(doc, e) == null) if (w.get(probe.ReflectionProbe3D, e)) |p| {
        return (Aabb{ .min = p.extents.neg(), .max = p.extents }).transformed(Mat4.compose(g.pos, g.rot, g.scale));
    };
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
    const placed = Mat4.compose(g.pos, g.rot, g.scale);
    if (w.get(volfog.FogVolume, e)) |v| return (Aabb{ .min = v.size.scale(-0.5), .max = v.size.scale(0.5) }).transformed(placed);
    if (w.get(decal.Decal, e)) |d| return (Aabb{ .min = d.size.scale(-0.5), .max = d.size.scale(0.5) }).transformed(placed);
    if (w.get(particles.GpuParticles3D, e)) |p| {
        const pr = p.process;
        const radius = pr.emission_extents.x;
        const half: Vec3 = switch (pr.emission_shape) {
            .point => .zero,
            .sphere, .sphere_surface => Vec3.v(radius, radius, radius),
            .box => pr.emission_extents,
            .ring => Vec3.v(radius, pr.emission_extents.y, radius),
        };
        var b = (Aabb{ .min = pr.emission_offset.sub(half), .max = pr.emission_offset.add(half) }).transformed(placed);
        const flown = @max(@abs(pr.initial_velocity_min), @abs(pr.initial_velocity_max)) * p.lifetime + @max(p.size.x, p.size.y) * pr.scale_max * 0.5;
        const fallen = pr.gravity.scale(0.5 * p.lifetime * p.lifetime);
        b.min = b.min.sub(Vec3.v(flown, flown, flown));
        b.max = b.max.add(Vec3.v(flown, flown, flown));
        b.grow(b.min.add(fallen));
        b.grow(b.max.add(fallen));
        return b;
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
    const has_extent = boxOf(w, e) != null or colliderOf(doc, e) != null or lightKind(w, e) != null or w.has(camera3d.Camera3D, e) or w.has(probe.ReflectionProbe3D, e) or w.has(volfog.FogVolume, e) or w.has(decal.Decal, e) or w.has(particles.GpuParticles3D, e);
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

/// What `prefabBounds` found. `box` is null when no model of the prefab is loaded. `waits` is the
/// file of a streamed model that is not loaded yet, a string of the prefab cache: `box` leaves that
/// model out.
pub const PrefabBox = struct { box: ?Aabb = null, waits: ?[]const u8 = null };

/// The box around the models of an instance of the prefab file `path` whose root sits at the origin
/// with the rotation and scale the prefab gives it. Loads a model the renderer has not loaded yet,
/// except a streamed one. Nothing when the prefab does not load or its root has no `Transform3D`.
pub fn prefabBounds(o: struct { doc: *Doc, loaded: *RunAssets, path: []const u8 }) PrefabBox {
    var w = ecs.World.init(.{ .gpa = o.doc.gpa, .threads = 0, .link = null }) catch return .{};
    defer w.deinit();
    const root = scene.instantiate(&w, o.doc.refs().prefabs, o.path, .{}) catch return .{};
    (w.get(tr.Transform3D, root) orelse return .{}).pos = .zero;
    var out: PrefabBox = .{};
    var q = w.query(.{components.Mesh3D}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(components.Mesh3D)) |e, mr| {
            if (mr.mesh.len == 0) continue;
            const model = o.loaded.models.find(mr.mesh) orelse blk: {
                if (o.loaded.streaming.holds(mr.mesh)) {
                    out.waits = mr.mesh;
                    continue;
                }
                break :blk o.loaded.models.load(null, mr.mesh) catch continue;
            };
            const local = o.loaded.models.get(model).model.bounds;
            if (local.isEmpty()) continue;
            const box = local.transformed((worldOf(&w, e) orelse continue).matrix());
            if (out.box) |*held| {
                held.grow(box.min);
                held.grow(box.max);
            } else out.box = box;
        }
    }
    return out;
}

/// A point on the triangles of a model of the scene, with the unit normal of the face there.
pub const Surface = struct {
    pos: Vec3,
    normal: Vec3,

    /// Metres above the snapped point from which a snap looks down for a face.
    pub const lift: f32 = 2;

    /// The nearest face along `ray` among the models and terrains of `items`. The entities of `skip`
    /// and everything below them do not count.
    pub fn along(o: struct { doc: *Doc, items: []const Doc.Item, ray: pick3.Ray, skip: []const Entity = &.{} }) ?Surface {
        const w = o.doc.world();
        var best: ?pick3.ModelHit = null;
        items: for (o.items) |it| {
            for (o.skip) |gone| if (it.e.eql(gone) or tr.isDescendantOf(w, it.e, gone)) continue :items;
            const hit = rayHit(w, it.e, o.ray) orelse continue;
            if (best == null or hit.t < best.?.t) best = hit;
        }
        const hit = best orelse return null;
        return .{ .pos = o.ray.at(hit.t), .normal = hit.normal };
    }

    /// The face straight below world point `at`: the first one under a point `above` over `at`, so a
    /// point a little inside a slope still finds it. When nothing is below that, the topmost face of
    /// the column, which is the hill that rose over `at`. Null over no model.
    pub fn below(o: struct { doc: *Doc, items: []const Doc.Item, at: Vec3, above: f32 = lift, skip: []const Entity = &.{} }) ?Surface {
        const down: Vec3 = .{ .y = -1 };
        if (along(.{ .doc = o.doc, .items = o.items, .ray = .{ .o = o.at.add(.{ .y = o.above }), .d = down }, .skip = o.skip })) |near| return near;
        const top = (sceneBounds(o.doc, o.items) orelse return null).max.y;
        if (top <= o.at.y + o.above) return null;
        return along(.{ .doc = o.doc, .items = o.items, .ray = .{ .o = .{ .x = o.at.x, .y = top + 1, .z = o.at.z }, .d = down }, .skip = o.skip });
    }

    /// `rot` turned the shortest way that points its up axis along the normal, so the heading stays.
    pub fn upright(s: Surface, rot: Quat) Quat {
        const up = rot.rotate(Vec3.up);
        const axis = up.cross(s.normal);
        const cos = std.math.clamp(up.dot(s.normal), -1, 1);
        if (axis.lengthSq() < 1e-12) return if (cos > 0) rot else Quat.axisAngle(rot.rotate(Vec3.right), std.math.pi).mul(rot).normalized();
        return Quat.axisAngle(axis, std.math.acos(cos)).mul(rot).normalized();
    }
};

pub fn probeControls(o: struct { doc: *Doc, e: Entity, entry: usize, marks: *widgets.State }) void {
    if (!std.mem.eql(u8, o.doc.reg.entries[o.entry].name, "ReflectionProbe3D")) return;
    const w = o.doc.world();
    const own = w.get(probe.ReflectionProbe3D, o.e) orelse return;
    if (own.capture == .every_frame) return;
    if (ig.c.igButton("Capture")) for (o.doc.selection.items) |sid| {
        const e = o.doc.entity(sid) orelse continue;
        if (w.get(probe.ReflectionProbe3D, e)) |p| p.requestCapture();
    };
    o.marks.mark("capture", .{});
    if (ig.c.igIsItemHovered(0)) ig.c.igSetTooltip("Capture the scene around the probe again in the next frame.");
}
