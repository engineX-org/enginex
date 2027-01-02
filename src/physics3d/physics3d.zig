//! 3D physics on the ECS: Jolt bodies driven by components, collision layers, collision and trigger
//! events, queries, and a character controller. It mirrors the 2D layer (`physics2d/physics2d.zig`) so
//! games feel the same on both.
//!
//!     const Layer = enum { world, player, crate, trigger };
//!     const L = physics3d.Layers(Layer);
//!     var m = L.Matrix.none();
//!     m.collide(.player, .world);
//!     m.collide(.crate, .world);
//!     m.collide(.player, .crate);
//!     m.collide(.player, .trigger);
//!     physics3d.install(&world, .{ .layers = m });
//!
//!     _ = world.spawn(.{
//!         Transform3D{ .pos = .{ .y = -0.5 } },
//!         Body3D{ .kind = .static },
//!         L.Collider3D{ .shape = .{ .box = .{ .x = 50, .y = 0.5, .z = 50 } }, .layer = .world },
//!     });
//!     _ = world.spawn(.{                                    // a dynamic box
//!         Transform3D{ .pos = .{ .y = 5 } },
//!         Body3D{},
//!         L.Collider3D{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
//!     });
//!     const hero = world.spawn(.{                           // origin = feet
//!         Transform3D{},
//!         Body3D{ .kind = .character }, CharacterState3D{ .max_slope_deg = 45 },
//!         L.Collider3D{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.4 } },
//!                       .offset = .{ .y = 0.9 }, .layer = .player },
//!     });
//!     world.update(1.0 / 60.0);                             // physics runs in `.post_update`
//!     const p = world.resource(physics3d.Physics3D).?;
//!     if (p.raycast(.{ .y = 10 }, .{ .y = -10 }, L.mask(&.{.world}), .{})) |hit| _ = hit.point;
//!
//! Per tick: game code and scripts set `Body3D.velocity` or call `Body3D.addForce` and the other pushes
//! in `.update`; in `.post_update` the physics
//! systems move characters (move_and_slide), step Jolt, write the bodies' new places to
//! `Transform3D`, raise events and call the script hooks. The head of `systems.zig` lists the exact
//! order.
//!
//! Units are meters, kilograms, seconds; y is up, right handed, rotations are quaternions. The step
//! is meant to be called at a fixed rate (the app loop's 60 Hz tick).
//!
//! A `Terrain3D` (`render3d.terrain`) whose `collision_layer` names a layer of the game gets a static height field
//! body of its grid, turned and scaled with the entity, built again at the next tick after its heights, world
//! transform, size, layer or friction changed.
//! Contacts and queries name the terrain's entity.
//!
//! Limits of this step: one collider per entity; body shapes are fixed at creation (set `Body3D.rebuild`
//! after edits) and ignore `Transform3D.scale`; at most 61 layers; no joints, vehicles, soft bodies or
//! one-way platforms.
//!
//! Transforms. Bodies use the engine's own `Transform3D` (local to the parent), `GlobalTransform3D`
//! and `PrevTransform3D` (`transform.zig`); `install` registers the 3D propagation (`transform.install3D`)
//! when the game has not, and runs it before the bodies read their places and again after the step.
//! Static and kinematic bodies follow their parent: Jolt gets the world transform (a kinematic body's
//! velocity is in the parent's frame). Dynamic and character bodies are simulated in world space and may
//! hang under a parent that is not simulated; their local transform is derived from the world result.
//! A dynamic or character body under another one is made a root where it stands, and the log says so.
//! Cameras run in the set `.camera`, after `.physics`, so they see where the bodies ended up.
//!
//! Characters. `.character` bodies use Jolt's CharacterVirtual: the shape is swept through the world,
//! slides along walls, walks up slopes up to `max_slope_deg`, steps up stairs up to `step_height`
//! and sticks to the ground over `floor_snap`. They push dynamic bodies with `push_strength` and
//! ride moving ground. They take no gravity: add it to `velocity` while
//! `!on_floor`. The physics layer writes the slid velocity back to `Body3D.velocity`, so a game that
//! only adds gravity and input to it keeps correct values. Characters are moved one after the other
//! in ECS order for determinism.
const camera3d = @import("../camera3d.zig");
const ecs = @import("../ecs/ecs.zig");
const std = @import("std");
const tr = @import("../transform.zig");

pub const events = @import("events.zig");
pub const pose = @import("pose.zig");

pub const systems = @import("systems.zig");

const comps = @import("components.zig");
const physics_layers = @import("../physics2d/layers.zig");
const world_mod = @import("world.zig");

pub const Vec3 = pose.Vec3;
pub const Quat = pose.Quat;
pub const Transform3D = pose.Transform3D;
pub const ChildOf = pose.ChildOf;
pub const PrevTransform3D = pose.PrevTransform3D;
pub const GlobalTransform3D = pose.GlobalTransform3D;
pub const Body3D = comps.Body3D;
pub const AxisLocks = comps.AxisLocks;
pub const BodyKind = comps.BodyKind;
pub const CharacterState3D = comps.CharacterState3D;
pub const GroundState = comps.GroundState;
pub const Collider3D = comps.Collider3D;
pub const Shape = comps.Shape;
pub const Capsule = comps.Capsule;
pub const Cylinder = comps.Cylinder;
pub const MeshId = comps.MeshId;

/// The components a scene file can hold; `Collider3D` is made by the game's `Layers`, so it is the game's.
pub const components = .{ Body3D, CharacterState3D };

pub const LayerMask = physics_layers.LayerMask;
pub const max_layers = physics_layers.max_layers;

pub const Physics3D = world_mod.Physics3D;
pub const Hit = world_mod.Hit;
pub const QueryOptions = world_mod.QueryOptions;
pub const Event = events.Event;
pub const EventKind = events.EventKind;

/// A game's layers: `Layers(enum { world, player })` gives `Matrix`, `mask` and `Collider3D`. The
/// matrix and masks are the same types as in 2D.
pub fn Layers(E: type) type {
    const L2 = physics_layers.Layers(E);
    return struct {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Layer = E;
        pub const Matrix = L2.Matrix;
        pub const bit = L2.bit;
        pub const mask = L2.mask;
        pub const Collider3D = comps.Collider3D(E);
    };
}

/// Creates the physics world as a resource and registers the systems:
///
///     physics3d.install(&world, .{
///         .layers = matrix,                 // required: a `physics3d.Layers(Enum).Matrix`
///         .gravity = .{ .y = -9.81 },       // meters per second squared; the default
///         .workers = null,                  // Jolt threads, the calling one included; null: all
///         .max_bodies = 32768,
///     });
///
/// Installs `transform.install3D` too. Calling it again does nothing. The step runs in the set `.physics`, after
/// `.transform` and before `.camera`, whatever order the modules are installed in. Jolt runs its jobs on the
/// world's worker threads.
pub fn install(w: *ecs.World, cfg: anytype) void {
    const Cfg = @TypeOf(cfg);
    if (!@hasField(Cfg, "layers")) @compileError("physics3d.install needs .layers = a physics3d.Layers(Enum).Matrix");
    const Matrix = @TypeOf(cfg.layers);
    if (!@hasDecl(Matrix, "Layer")) @compileError("physics3d.install: .layers must be a physics3d.Layers(Enum).Matrix");
    const Layer = Matrix.Layer;

    if (!w.firstInstall(@This())) return;
    var pc: world_mod.Config = .{ .masks = cfg.layers.rows };
    inline for (.{ "gravity", "workers", "max_bodies", "max_body_pairs", "max_contacts", "collision_steps", "temp_bytes" }) |name| {
        if (@hasField(Cfg, name)) @field(pc, name) = @field(cfg, name);
    }
    w.insertCreate(Physics3D, .{ .pool = w.pool, .config = pc });
    w.addEvents(Event);

    const P = systems.Pipeline(Layer);
    tr.install3D(w);
    inline for (.{ ecs.Phase.pre_update, ecs.Phase.post_update }) |phase| {
        w.configureSet(phase, .physics, .{ .after = &.{ .transform, .assets } });
        w.configureSet(phase, .camera, .{ .after = &.{.physics} });
    }
    w.configureSet(.post_update, .react, .{ .after = &.{.physics}, .before = &.{.camera} });
    // The world transforms are brought up to date before the bodies read them, and again after the
    // step, so what draws and what follows (children, cameras) sees where the bodies ended up.
    w.addSystemIn(.post_update, .physics, "physics3d.propagateBefore", tr.propagateSystem3D);
    w.addSystemWith(.post_update, .{ .set = .physics, .name = "physics3d.syncBodies", .edit = true }, P.syncBodies);
    w.addSystemWith(.post_update, .{ .set = .physics, .name = "physics3d.syncTerrains", .edit = true }, P.syncTerrains);
    w.addSystemIn(.post_update, .physics, "physics3d.moveCharacters", systems.moveCharacters);
    w.addSystemIn(.post_update, .physics, "physics3d.driveKinematics", systems.driveKinematics);
    w.addSystemIn(.post_update, .physics, "physics3d.stepWorld", systems.stepWorld);
    w.addSystemIn(.post_update, .physics, "physics3d.writeBack", systems.writeBack);
    w.addSystemIn(.post_update, .physics, "physics3d.collectEvents", systems.collectEvents);
    w.addSystemIn(.post_update, .physics, "physics3d.propagateAfter", tr.propagateSystem3D);
}

fn cameraCast(ctx: ?*anyopaque, probe: camera3d.Probe) ?f32 {
    const w: *ecs.World = @ptrCast(@alignCast(ctx.?));
    if (w.resource(Physics3D) == null) return null;
    const dist = probe.to.sub(probe.from).length();
    if (dist < 1e-6) return null;
    const free = cameraProbe(.{ .w = w, .from = probe.from, .to = probe.to, .radius = probe.radius, .mask = .{ .bits = probe.layers }, .target = probe.target });
    return if (free < dist) free / dist else null;
}

/// Makes the third person cameras of the world keep out of walls and props: the orbit rig casts a
/// sphere of `collision_radius` from its pivot towards where it wants to be, against the colliders of
/// its `collision_layers` but not those of its target and the entities below the target, pulls in at
/// once when something is in the way and eases back out at `recover_speed` when the way clears. It
/// installs `camera3d` if the world has not; `w` must not move in memory.
///
///     physics3d.installCameraCollision(&world);
///     world.get(camera3d.ThirdPersonOrbit, cam).?.collision_layers = L.mask(&.{ .world, .water }).bits;
pub fn installCameraCollision(w: *ecs.World) void {
    camera3d.install(w);
    camera3d.brain(w).collision = .{ .ctx = w, .cast = cameraCast };
}

fn physics(w: *ecs.World) *Physics3D {
    return w.resource(Physics3D) orelse @panic("physics3d: Physics3D is not installed (call physics3d.install)");
}

/// Moves an entity to world position `pos` (and world rotation `rot`) without sweeping: Jolt bodies jump,
/// the entity and its children are not drawn sliding from the old place (`transform.teleport3D`), and a
/// character starts its next move from there.
pub fn teleport(w: *ecs.World, e: ecs.Entity, pos: Vec3, rot: ?Quat) void {
    tr.teleport3D(w, e, pos, rot);
    if (w.get(Body3D, e)) |b| b.rt.teleport = true;
}

/// Registers triangle data and returns its id for `Shape.mesh` and `Shape.convex_hull`. `indices` has
/// three entries per triangle, counter-clockwise seen from the outside. The arrays are copied.
pub fn addMesh(w: *ecs.World, vertices: []const Vec3, indices: []const u32) MeshId {
    return physics(w).addMesh(vertices, indices);
}

/// How many bodies the layer could not build: a shape Jolt cannot build (the "cannot build" warning) or
/// a dynamic body that locks every axis (an error). Zero for a healthy world.
pub fn unbuiltShapes(w: *ecs.World) u32 {
    var n: u32 = 0;
    var it = w.query(.{Body3D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Body3D)) |b| n += @intFromBool(b.rt.failed);
    }
    return n;
}

/// The closest collider the segment `from -> to` crosses, among the layers in `mask`.
pub fn raycast(w: *ecs.World, from: Vec3, to: Vec3, mask: LayerMask, opt: QueryOptions) ?Hit {
    return physics(w).raycast(from, to, mask, opt);
}

/// Sweeps `shape` placed at `pos` and `rot` along `motion`; returns the first thing it hits.
pub fn shapeCast(o: struct { w: *ecs.World, shape: Shape, pos: Vec3, rot: Quat, motion: Vec3, mask: LayerMask, ignore: ?ecs.Entity = null }) ?Hit {
    return physics(o.w).shapeCast(.{ .shape = o.shape, .pos = o.pos, .rot = o.rot, .motion = o.motion, .mask = o.mask, .ignore = o.ignore });
}

/// Entities whose colliders overlap `shape`, in order of entity bits; returns how many were written.
pub fn overlap(o: struct { w: *ecs.World, shape: Shape, pos: Vec3, rot: Quat, mask: LayerMask, ignore: ?ecs.Entity = null, out: []ecs.Entity }) usize {
    return physics(o.w).overlap(.{ .shape = o.shape, .pos = o.pos, .rot = o.rot, .mask = o.mask, .ignore = o.ignore, .out = o.out });
}

/// How far a camera can travel from `from` towards `to` before a sphere of `radius` meters touches a
/// collider of `mask`: the distance from `from` to the sphere's center at the first hit, or the whole
/// distance when nothing is in the way. It passes through `target` and the entities below it. The orbit
/// cameras call it through `installCameraCollision`, so that they do not clip through walls:
///
///     const d = physics3d.cameraProbe(.{ .w = &world, .from = pivot, .to = desired_eye, .radius = 0.2, .mask = L.mask(&.{.world}), .target = hero });
///     eye = pivot + normalize(desired_eye - pivot) * d;
pub fn cameraProbe(o: struct { w: *ecs.World, from: Vec3, to: Vec3, radius: f32, mask: LayerMask, target: ecs.Entity = ecs.Entity.null_entity }) f32 {
    const p = physics(o.w);
    const motion = o.to.sub(o.from);
    const dist = motion.length();
    if (dist < 1e-6) return 0;
    const Below = struct {
        w: *ecs.World,
        root: ecs.Entity,
        fn skips(ctx: *const anyopaque, e: ecs.Entity) bool {
            const b: *const @This() = @ptrCast(@alignCast(ctx));
            return tr.isDescendantOf(b.w, e, b.root);
        }
    };
    const below: Below = .{ .w = o.w, .root = o.target };
    const skip: ?world_mod.Skip = if (o.target.isNull()) null else .{ .ctx = &below, .skips = Below.skips };
    const hit = p.shapeCast(.{ .shape = .{ .sphere = o.radius }, .pos = o.from, .rot = .identity, .motion = motion, .mask = o.mask, .skip = skip }) orelse return dist;
    return hit.fraction * dist;
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
