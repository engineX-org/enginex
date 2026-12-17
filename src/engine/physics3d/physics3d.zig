//! 3D physics on the ECS: Jolt bodies driven by components, collision layers, collision and trigger
//! events, queries, and a character controller. It mirrors the 2D layer (`physics/physics.zig`) so
//! games feel the same on both.
//!
//!     const Layer = enum { world, player, crate, trigger };
//!     const L = physics3d.Layers(Layer);
//!     var m = L.Matrix.none();
//!     m.collide(.player, .world);
//!     m.collide(.crate, .world);
//!     m.collide(.player, .crate);
//!     m.collide(.player, .trigger);
//!     physics3d.install(&world, .{ .layers = m });         // also .gravity, .workers, .camera_layers
//!
//!     _ = world.spawn(.{
//!         Transform3D{ .pos = .{ .y = -0.5 } },
//!         Body3D{ .kind = .static },
//!         L.Collider3D{ .shape = .{ .box = .{ .x = 50, .y = 0.5, .z = 50 } }, .layer = .world },
//!     });
//!     _ = world.spawn(.{                                    // a dynamic box
//!         Transform3D{ .pos = .{ .y = 5 } }, PrevTransform3D{},
//!         Body3D{},
//!         L.Collider3D{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
//!     });
//!     const hero = world.spawn(.{                           // origin = feet
//!         Transform3D{}, PrevTransform3D{},
//!         Body3D{ .kind = .character }, CharacterState3D{ .max_slope_deg = 45 },
//!         L.Collider3D{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.4 } },
//!                       .offset = .{ .y = 0.9 }, .layer = .player },
//!     });
//!     world.update(1.0 / 60.0);                             // physics runs in `.post_update`
//!     const p = world.resource(physics3d.Physics3D).?;
//!     if (p.raycast(.{ .y = 10 }, .{ .y = -10 }, L.mask(&.{.world}), .{})) |hit| _ = hit.point;
//!
//! Per tick: game code and scripts set `Body3D.velocity` in `.update`; in `.post_update` the physics
//! systems move characters (move_and_slide), step Jolt, write the bodies' new places to
//! `Transform3D`, raise events and call the script hooks. The head of `systems.zig` lists the exact
//! order.
//!
//! Units are meters, kilograms, seconds; y is up, right handed, rotations are quaternions. The step
//! is meant to be called at a fixed rate (the app loop's 60 Hz tick).
//!
//! Limits of this step: one collider per entity; bodies are roots (no parent transforms yet); body
//! shapes are fixed at creation (set `Body3D.rebuild` after edits); at most 61 layers; no joints,
//! vehicles, soft bodies or one-way platforms.
//!
//! Characters. `.character` bodies use Jolt's CharacterVirtual: the shape is swept through the world,
//! slides along walls, walks up slopes up to `max_slope_deg`, steps up stairs up to `step_height`
//! and sticks to the ground over `floor_snap`. They push dynamic bodies with `push_strength` and
//! ride moving ground. Like Godot's CharacterBody3D they take no gravity: add it to `velocity` while
//! `!on_floor`. The physics layer writes the slid velocity back to `Body3D.velocity`, so a game that
//! only adds gravity and input to it keeps correct values. Characters are moved one after the other
//! in ECS order for determinism.
//!
//! Merge with transform.zig (the renderer work). `pose.zig` holds placeholders `Transform3D`,
//! `PrevTransform3D`, `GlobalTransform3D`, `Vec3` and `Quat`. At merge:
//!   1. Replace the placeholder structs in `pose.zig` by aliases of the real ones (fields must be
//!      `pos: Vec3`, `rot: Quat (x, y, z, w)`, `scale: Vec3`; `PrevTransform3D` also `valid`).
//!   2. Re-point `Vec3` and `Quat` at the engine's math types (extern structs of f32; same layout).
//!   3. Rewrite `pose.read` and `pose.write` to use `GlobalTransform3D` and the parent, and drop
//!      `pose.savePrev` and the `Transform3D.interpolate` helper if the renderer has its own.
//!   4. In `install`, remove the `savePrev` system if `transform.zig` registers one for 3D.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");

pub const pose = @import("pose.zig");
pub const components = @import("components.zig");
pub const events = @import("events.zig");
pub const systems = @import("systems.zig");
const world_mod = @import("world.zig");
const physics_layers = @import("../physics/layers.zig");

pub const Vec3 = pose.Vec3;
pub const Quat = pose.Quat;
pub const Transform3D = pose.Transform3D;
pub const PrevTransform3D = pose.PrevTransform3D;
pub const GlobalTransform3D = pose.GlobalTransform3D;
pub const Body3D = components.Body3D;
pub const BodyKind = components.BodyKind;
pub const CharacterState3D = components.CharacterState3D;
pub const GroundState = components.GroundState;
pub const Collider3D = components.Collider3D;
pub const Shape = components.Shape;
pub const Capsule3 = components.Capsule3;
pub const Cylinder3 = components.Cylinder3;
pub const MeshId = components.MeshId;

pub const LayerMask = physics_layers.LayerMask;
pub const max_layers = physics_layers.max_layers;

pub const Physics3D = world_mod.Physics3D;
pub const Hit = world_mod.Hit;
pub const QueryOptions = world_mod.QueryOptions;
pub const CollisionEvents3D = events.CollisionEvents3D;
pub const Event = events.Event;
pub const EventKind = events.EventKind;

/// A game's layers: `Layers(enum { world, player })` gives `Matrix`, `mask` and `Collider3D`. The
/// matrix and masks are the same types as in 2D.
pub fn Layers(comptime E: type) type {
    const L2 = physics_layers.Layers(E);
    return struct {
        pub const Layer = E;
        pub const Matrix = L2.Matrix;
        pub const bit = L2.bit;
        pub const mask = L2.mask;
        pub const Collider3D = components.Collider3D(E);
    };
}

/// Creates the physics world as a resource and registers the systems:
///
///     physics3d.install(&world, .{
///         .layers = matrix,                 // required: a `physics3d.Layers(Enum).Matrix`
///         .gravity = .{ .y = -9.81 },       // meters per second squared; the default
///         .workers = null,                  // Jolt threads, the calling one included; null: all
///         .camera_layers = mask,            // what `cameraProbe` hits; default everything but triggers
///         .max_bodies = 32768,
///     });
///
/// Install once, before the first `update`. Jolt runs its jobs on the world's worker threads.
pub fn install(w: *ecs.World, cfg: anytype) void {
    const Cfg = @TypeOf(cfg);
    if (!@hasField(Cfg, "layers")) @compileError("physics3d.install needs .layers = a physics3d.Layers(Enum).Matrix");
    const Matrix = @TypeOf(cfg.layers);
    if (!@hasDecl(Matrix, "Layer")) @compileError("physics3d.install: .layers must be a physics3d.Layers(Enum).Matrix");
    const Layer = Matrix.Layer;

    if (w.resource(Physics3D) != null) @panic("physics3d: install was called twice on one world");
    var pc: world_mod.Config = .{ .masks = cfg.layers.rows };
    inline for (.{ "gravity", "workers", "max_bodies", "max_body_pairs", "max_contacts", "collision_steps", "temp_bytes" }) |name| {
        if (@hasField(Cfg, name)) @field(pc, name) = @field(cfg, name);
    }
    if (@hasField(Cfg, "camera_layers")) pc.camera_mask = cfg.camera_layers;
    w.insertResource(Physics3D.placeholder());
    w.resource(Physics3D).?.init(w.pool, pc);
    w.insertResource(CollisionEvents3D{});

    const P = systems.Pipeline(Layer);
    w.addSystem(.pre_update, pose.savePrev);
    w.addSystem(.post_update, P.syncBodies);
    w.addSystem(.post_update, systems.moveCharacters);
    w.addSystem(.post_update, systems.driveKinematics);
    w.addSystem(.post_update, systems.stepWorld);
    w.addSystem(.post_update, systems.writeBack);
    w.addSystem(.post_update, systems.collectEvents);
}

fn physics(w: *ecs.World) *Physics3D {
    return w.resource(Physics3D) orelse @panic("physics3d: Physics3D is not installed (call physics3d.install)");
}

/// Moves an entity to `pos` (and `rot`) without sweeping: Jolt bodies jump, an interpolated entity is
/// not drawn sliding from its old place, and a character starts its next move from there.
pub fn teleport(w: *ecs.World, e: ecs.Entity, pos: Vec3, rot: ?Quat) void {
    if (w.get(Transform3D, e)) |t| {
        t.pos = pos;
        if (rot) |r| t.rot = r;
        if (w.get(PrevTransform3D, e)) |p| {
            p.pos = t.pos;
            p.rot = t.rot;
        }
    }
    if (w.get(Body3D, e)) |b| b.rt.teleport = true;
}

/// Registers triangle data and returns its id for `Shape.mesh` and `Shape.convex_hull`. `indices` has
/// three entries per triangle, counter-clockwise seen from the outside. The arrays are copied.
pub fn addMesh(w: *ecs.World, vertices: []const Vec3, indices: []const u32) MeshId {
    return physics(w).addMesh(vertices, indices);
}

/// The closest collider the segment `from -> to` crosses, among the layers in `mask`.
pub fn raycast(w: *ecs.World, from: Vec3, to: Vec3, mask: LayerMask, opt: QueryOptions) ?Hit {
    return physics(w).raycast(from, to, mask, opt);
}

/// Sweeps `shape` placed at `pos` and `rot` along `motion`; returns the first thing it hits.
pub fn shapeCast(w: *ecs.World, shape: Shape, pos: Vec3, rot: Quat, motion: Vec3, mask: LayerMask, opt: QueryOptions) ?Hit {
    return physics(w).shapeCast(shape, pos, rot, motion, mask, opt);
}

/// Entities whose colliders overlap `shape`, in order of entity bits; returns how many were written.
pub fn overlap(w: *ecs.World, shape: Shape, pos: Vec3, rot: Quat, mask: LayerMask, opt: QueryOptions, out: []ecs.Entity) usize {
    return physics(w).overlap(shape, pos, rot, mask, opt, out);
}

/// How far a camera can travel from `from` towards `to` before a sphere of `radius` meters touches the
/// world: the distance from `from` to the sphere's center at the first hit, or the whole distance
/// when nothing is in the way. Uses the layers of `.camera_layers`. The renderer's third person
/// camera calls it through a callback, so that orbit cameras do not clip through walls:
///
///     const d = physics3d.cameraProbe(&world, pivot, desired_eye, 0.2);
///     eye = pivot + normalize(desired_eye - pivot) * d;
pub fn cameraProbe(w: *ecs.World, from: Vec3, to: Vec3, radius: f32) f32 {
    const p = physics(w);
    const motion = to.sub(from);
    const dist = motion.length();
    if (dist < 1e-6) return 0;
    const hit = p.shapeCast(.{ .sphere = radius }, from, .identity, motion, p.camera_mask, .{}) orelse return dist;
    return hit.fraction * dist;
}

test {
    _ = @import("tests.zig");
}
