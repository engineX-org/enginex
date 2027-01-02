//! Colliders from models. A prop's physics shape is its own geometry: `ModelCollider` names how
//! (convex hull, triangle mesh or bounding box) and the system made by `install` loads the model, bakes
//! the entity's scale into a physics mesh (`physics3d.addMesh`) and gives the entity a static `Body3D` and
//! a `Collider3D`. Scene files carry the small `ModelCollider`, not a mesh id (ids exist only at run time).
//!
//!     const MC = render3d.collider.ModelCollider(Layer);       // register it in the scene registry
//!     render3d.collider.install(&world, Layer);
//!     // a prop: Transform3D, Mesh3D{ .mesh = "props/boulder.glb" }, MC{ .mode = .hull, .layer = .world }
//!
//! `shapeFor` is the same thing as a function, for code that spawns bodies itself.
const Assets = @import("../Assets.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const p3 = @import("../physics3d/physics3d.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const alloc = fileio.uncounted;

pub const Mode = enum {
    /// The convex hull of all vertices: cheap, fills hollows. Boulders, pillars, crates. On `builtin:sphere`,
    /// `builtin:capsule` and `builtin:cylinder` it is the exact round shape instead: a sphere, a capsule or a cylinder
    /// of the mesh's size, scaled with the entity. A scale that would stretch the round part out of a circle, such as a
    /// sphere scaled more along x than along y, or a capsule scaled shorter than its two caps, gives the hull.
    hull,
    /// The triangles themselves, for static bodies: arches, trees with roots, anything you walk through.
    mesh,
    /// The axis-aligned box of the model (in the model's own axes).
    box,
};

/// Asks for a collider made from a model. The entity needs `Transform3D`; the model is `source`, or the
/// entity's `Mesh3D` when `source` is empty, without its `hidden_nodes`: a change of the mesh or of the hidden nodes
/// makes the collider again. The entity's scale is baked in.
pub fn ModelCollider(Layer: type) type {
    return struct {
        pub const scene_name = "ModelCollider";
        pub const scene_hints = .{ .source = .{ .asset = .model, .ext = .{ ".glb", ".gltf" } } };
        source: []const u8 = "",
        mode: Mode = .hull,
        layer: Layer,
        is_trigger: bool = false,
        friction: f32 = 0.6,
    };
}

/// A hash of the model and the hidden nodes the collider was made from.
const Built = struct { key: u64 };

fn builtKey(source: []const u8, hidden: []const []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(source);
    for (hidden) |name| {
        h.update(name);
        h.update(&.{0});
    }
    return h.final();
}

const Key = struct { source: []const u8, mode: Mode, sx: i32, sy: i32, sz: i32, hidden: u64 };

/// Meshes made so far, so ten boulders of one size share one physics mesh.
pub const Cache = struct {
    keys: std.ArrayList(Key) = .empty,
    ids: std.ArrayList(p3.MeshId) = .empty,

    pub fn deinit(c: *Cache) void {
        for (c.keys.items) |k| alloc.free(k.source);
        c.keys.deinit(alloc);
        c.ids.deinit(alloc);
    }
};

fn q(v: f32) i32 {
    return @intFromFloat(@round(v * 1000));
}

/// The collider shape and offset for the model `source` at `scale`, without the nodes `hidden` names (as
/// `Mesh3D.hidden_nodes`). Registers a physics mesh the first time, but for the round builtin meshes that `Mode.hull`
/// makes exact. Null when the model cannot be loaded.
pub fn shapeFor(w: *ecs.World, o: struct { source: []const u8, mode: Mode, scale: Vec3, hidden: []const []const u8 = &.{} }) ?struct { shape: p3.Shape, offset: Vec3 } {
    const source = o.source;
    const mode = o.mode;
    const scale = o.scale;
    const models = &(Assets.of(w) orelse return null).models;
    const h = models.load(w.pool, source) catch return null;
    const md = &models.get(h).model;
    if (mode == .box) {
        const b = md.shownBounds(o.hidden);
        const c = b.center().mul(scale);
        const e = b.extents().mul(scale);
        return .{ .shape = .{ .box = .{ .x = @abs(e.x), .y = @abs(e.y), .z = @abs(e.z) } }, .offset = c };
    }
    if (mode == .hull and !md.hides(o.hidden, 0)) if (roundShape(source, scale)) |round| return .{ .shape = round, .offset = Vec3.v(0, 0.5 * scale.y, 0) };
    if (w.resource(Cache) == null) w.insertResource(Cache{});
    const cache = w.resource(Cache).?;
    var hash = std.hash.Wyhash.init(0);
    for (md.instances) |inst| hash.update(&.{@intFromBool(md.hides(o.hidden, inst.node))});
    const key: Key = .{ .source = source, .mode = mode, .sx = q(scale.x), .sy = q(scale.y), .sz = q(scale.z), .hidden = hash.final() };
    for (cache.keys.items, cache.ids.items) |k, id| {
        if (k.mode == key.mode and k.sx == key.sx and k.sy == key.sy and k.sz == key.sz and k.hidden == key.hidden and std.mem.eql(u8, k.source, source)) {
            return .{ .shape = if (mode == .hull) .{ .convex_hull = id } else .{ .mesh = id }, .offset = .{} };
        }
    }
    var verts: std.ArrayList(Vec3) = .empty;
    defer verts.deinit(alloc);
    var idx: std.ArrayList(u32) = .empty;
    defer idx.deinit(alloc);
    for (md.instances) |inst| {
        if (md.hides(o.hidden, inst.node)) continue;
        const mesh = md.meshes[inst.mesh];
        const base: u32 = @intCast(verts.items.len);
        for (mesh.vertices) |v| {
            const p = inst.offset.transformPoint(Vec3.v(v.pos[0], v.pos[1], v.pos[2]));
            verts.append(alloc, p.mul(scale)) catch return null;
        }
        // A negative scale flips the winding.
        const neg: u32 = @as(u32, @intFromBool(scale.x < 0)) + @intFromBool(scale.y < 0) + @intFromBool(scale.z < 0);
        const flip = neg % 2 == 1;
        var i: usize = 0;
        while (i + 2 < mesh.indices.len) : (i += 3) {
            const a = base + mesh.indices[i];
            const b = base + mesh.indices[i + 1];
            const c = base + mesh.indices[i + 2];
            idx.appendSlice(alloc, if (flip) &.{ a, c, b } else &.{ a, b, c }) catch return null;
        }
    }
    const id = p3.addMesh(w, verts.items, idx.items);
    cache.keys.append(alloc, .{ .source = alloc.dupe(u8, source) catch return null, .mode = mode, .sx = key.sx, .sy = key.sy, .sz = key.sz, .hidden = key.hidden }) catch return null;
    cache.ids.append(alloc, id) catch return null;
    return .{ .shape = if (mode == .hull) .{ .convex_hull = id } else .{ .mesh = id }, .offset = .{} };
}

fn roundShape(source: []const u8, scale: Vec3) ?p3.Shape {
    if (!std.mem.startsWith(u8, source, "builtin:")) return null;
    const kind = std.meta.stringToEnum(model_mod.Builtin, source["builtin:".len..]) orelse return null;
    const across = @abs(scale.x);
    const tall = @abs(scale.y);
    const round = @abs(across - @abs(scale.z)) <= 1e-4 * across;
    if (!round or across == 0) return null;
    return switch (kind) {
        .sphere => if (@abs(across - tall) <= 1e-4 * across) .{ .sphere = 0.5 * across } else null,
        .cylinder => .{ .cylinder = .{ .half_height = 0.5 * tall, .radius = 0.5 * across } },
        .capsule => if (tall >= 0.5 * across) .{ .capsule = .{ .half_height = 0.5 * tall - 0.25 * across, .radius = 0.25 * across } } else null,
        .cube, .plane, .quad, .ground => null,
    };
}

/// Registers the system that turns `ModelCollider(Layer)` into a static body and collider, in
/// `.pre_update` (the physics step in `.post_update` then sees them). The system runs in the set `.physics`, after
/// `.assets` (what loads the models), whatever order the modules are installed in. Calling it again does nothing.
pub fn install(w: *ecs.World, Layer: type) void {
    const MC = ModelCollider(Layer);
    if (!w.firstInstall(MC)) return;
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const Collider = p3.Layers(Layer).Collider3D;
    const S = struct {
        fn resolve(world: *ecs.World) void {
            var todo: std.ArrayList(ecs.Entity) = .empty;
            defer todo.deinit(alloc);
            var it = world.query(.{MC}).chunks();
            while (it.next()) |ch| {
                for (ch.entities()) |e| todo.append(alloc, e) catch return;
            }
            var cmd = world.commands();
            for (todo.items) |e| {
                const mc = world.get(MC, e).?.*;
                const mesh = world.get(comps.Mesh3D, e);
                const src = if (mc.source.len > 0) mc.source else if (mesh) |mr| mr.mesh else "";
                if (src.len == 0) continue;
                const hidden: []const []const u8 = if (mc.source.len == 0) mesh.?.hidden_nodes else &.{};
                const key = builtKey(src, hidden);
                const built = world.get(Built, e);
                if (built) |b| if (b.key == key) continue;
                // The global of a freshly loaded entity is still the default: use the local chain.
                const scale = (tr.computeWorld3D(world, e) orelse continue).scale;
                const made = shapeFor(world, .{ .source = src, .mode = mc.mode, .scale = scale, .hidden = hidden }) orelse {
                    log.err("render3d: no collider for '{s}'\n", .{src});
                    cmd.remove(e, MC);
                    continue;
                };
                const col: Collider = .{ .shape = made.shape, .offset = made.offset, .layer = mc.layer, .is_trigger = mc.is_trigger, .friction = mc.friction };
                if (world.get(Collider, e)) |old| old.* = col else cmd.add(e, col);
                if (built) |b| b.key = key else cmd.add(e, Built{ .key = key });
                if (world.get(p3.Body3D, e)) |body| {
                    if (built != null) body.rebuild = true;
                } else cmd.add(e, p3.Body3D{ .kind = .static });
            }
        }
    };
    w.configureSet(.pre_update, .physics, .{ .after = &.{ .transform, .assets } });
    w.addSystemIn(.pre_update, .physics, "render3d.collider", S.resolve);
}
