//! 2D physics on the ECS: Box2D bodies driven by components, collision layers, collision and trigger
//! events, queries, and parent/child transforms. Character bodies move with the slide algorithm of `mover.zig`.
//!
//!     const Layer = enum { world, player, enemy, hazard, trigger };
//!     const L = physics2d.Layers(Layer);
//!     var m = L.Matrix.none();
//!     m.collide(.player, .world);
//!     m.collide(.enemy, .world);
//!     m.collide(.player, .hazard);
//!     m.collide(.player, .trigger);
//!     physics2d.install(&world, .{ .layers = m });          // also .gravity, .units_per_meter, .substeps
//!
//!     _ = world.spawn(.{
//!         Transform2D{ .pos = .{ .x = 0, .y = 100 } },
//!         Body2D{ .kind = .static },
//!         L.Collider2D{ .shape = .{ .box = .{ .x = 400, .y = 10 } }, .layer = .world },
//!     });
//!     const hero = world.spawn(.{
//!         Transform2D{ .pos = .{ .x = 0, .y = 0 } }, PrevTransform2D{},
//!         Body2D{ .kind = .character }, CharacterState2D{},
//!         L.Collider2D{ .shape = .{ .capsule = .{ .a = .{ .y = -10 }, .b = .{ .y = 10 }, .radius = 8 } },
//!                      .offset = .{ .y = -18 }, .layer = .player },
//!         Hero{},                                          // a script: onTriggerEnter(self, go, other)
//!     });
//!     world.update(1.0 / 60.0);                            // physics runs in `.post_update`
//!
//! Per tick: game code and scripts set `Body2D.velocity` in `.update`; in `.post_update` the physics
//! systems move characters (move_and_slide), step Box2D, write the bodies' new places to
//! `Transform2D`, raise events and call the script hooks, and update the world transforms. The head of `systems.zig` lists the exact order.
//!
//! Units are pixels, y grows down. Box2D works in meters; `units_per_meter` (default 48) is passed to
//! `b2SetLengthUnitsPerMeter`, which is global to the process, so every physics world in a process
//! shares one value. The step is meant to be called at a fixed rate (the app loop's 60 Hz tick).
//!
//! Limits of this step: one collider per entity; dynamic bodies treat one-way colliders as solids;
//! characters are not pushed by moving platforms and do not push dynamic bodies (dynamic bodies are
//! walls to them); body shapes are fixed at creation (set `Body2D.rebuild` after edits); at most
//! 61 layers. There are no joints.
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const std = @import("std");

pub const layers = @import("layers.zig");

pub const events = @import("events.zig");

pub const transform = @import("../transform.zig");

pub const systems = @import("systems.zig");

const comps = @import("components.zig");
const world_mod = @import("world.zig");

pub const Transform2D = comps.Transform2D;
pub const PrevTransform2D = comps.PrevTransform2D;
pub const GlobalTransform2D = comps.GlobalTransform2D;
pub const ChildOf = comps.ChildOf;
pub const Body2D = comps.Body2D;
pub const BodyKind = comps.BodyKind;
pub const CharacterState2D = comps.CharacterState2D;
pub const Collider2D = comps.Collider2D;
pub const Shape = comps.Shape;
pub const Capsule = comps.Capsule;

/// The components a scene file can hold; `Collider2D` is made by the game's `Layers`, so it is the game's.
pub const components = .{ Body2D, CharacterState2D };

pub const Layers = layers.Layers;
pub const LayerMask = layers.LayerMask;
pub const max_layers = layers.max_layers;

pub const Physics2D = world_mod.Physics2D;
pub const Hit = world_mod.Hit;
pub const QueryOptions = world_mod.QueryOptions;
pub const CollisionEvents = events.CollisionEvents;
pub const Event = events.Event;
pub const EventKind = events.EventKind;

/// Creates the physics world as a resource and registers the systems:
///
///     physics2d.install(&world, .{
///         .layers = matrix,                 // required: a `physics2d.Layers(Enum).Matrix`
///         .gravity = .{ .x = 0, .y = 470 }, // pixels per second squared; default 9.81 m/s^2
///         .units_per_meter = 48,            // pixels per meter, default 48
///         .substeps = 4,                    // Box2D sub-steps per tick
///     });
///
/// Installs `transform.install2D` too. Calling it again does nothing. The step runs in the set `.physics`, after
/// `.transform` and before `.camera`, whatever order the modules are installed in. Box2D uses the world's worker
/// threads when it has any.
pub fn install(w: *ecs.World, cfg: anytype) void {
    const Cfg = @TypeOf(cfg);
    if (!@hasField(Cfg, "layers")) @compileError("physics2d.install needs .layers = a physics2d.Layers(Enum).Matrix");
    const Matrix = @TypeOf(cfg.layers);
    if (!@hasDecl(Matrix, "Layer")) @compileError("physics2d.install: .layers must be a physics2d.Layers(Enum).Matrix");
    const Layer = Matrix.Layer;

    if (!w.firstInstall(@This())) return;
    const units: f32 = if (@hasField(Cfg, "units_per_meter")) cfg.units_per_meter else 48;
    var pc: world_mod.Config = .{
        .gravity = if (@hasField(Cfg, "gravity")) @as(m.Vec2, cfg.gravity) else .{ .x = 0, .y = 9.81 * units },
        .units_per_meter = units,
        .masks = cfg.layers.rows,
    };
    if (@hasField(Cfg, "substeps")) pc.substeps = cfg.substeps;
    if (@hasField(Cfg, "workers")) pc.workers = cfg.workers;
    w.insertResource(Physics2D.create(w.pool, pc));
    w.insertResource(CollisionEvents{});

    const P = systems.Pipeline(Layer);
    transform.install2D(w);
    inline for (.{ ecs.Phase.pre_update, ecs.Phase.post_update }) |phase| {
        w.configureSet(phase, .physics, .{ .after = &.{ .transform, .assets } });
        w.configureSet(phase, .camera, .{ .after = &.{.physics} });
    }
    w.configureSet(.post_update, .react, .{ .after = &.{.physics}, .before = &.{.camera} });
    // Game code in `.update` sees world transforms of this tick's start, not of the loaded files' defaults.
    w.addSystemIn(.pre_update, .physics, "physics2d.propagateBefore", systems.propagateBefore);
    // The world transforms are brought up to date before the bodies read them, and again after the
    // step, so what draws and what follows (children, cameras) sees where the bodies ended up.
    w.addSystemIn(.post_update, .physics, "physics2d.propagateBefore", systems.propagateBefore);
    w.addSystemIn(.post_update, .physics, "physics2d.syncBodies", P.syncBodies);
    w.addSystemIn(.post_update, .physics, "physics2d.moveCharacters", systems.moveCharacters);
    w.addSystemIn(.post_update, .physics, "physics2d.driveKinematics", systems.driveKinematics);
    w.addSystemIn(.post_update, .physics, "physics2d.stepWorld", systems.stepWorld);
    w.addSystemIn(.post_update, .physics, "physics2d.writeBack", systems.writeBack);
    w.addSystemIn(.post_update, .physics, "physics2d.collectEvents", systems.collectEvents);
    w.addSystemIn(.post_update, .physics, "physics2d.propagateAfter", systems.propagateAfter);
}

/// The closest collider the segment `from -> to` crosses, among the layers in `mask`. A ray that
/// starts inside a collider ignores it. `Hit` is the 3D one with `Vec2` for `point` and `normal`.
pub fn raycast(w: *ecs.World, from: m.Vec2, to: m.Vec2, mask: LayerMask, opt: QueryOptions) ?Hit {
    return w.resource(Physics2D).?.raycast(from, to, mask, opt);
}

/// Entities whose colliders overlap `shape` placed at `pos` and turned by `rot` radians, in order of
/// entity bits; returns how many were written.
pub fn overlap(o: struct { w: *ecs.World, shape: Shape, pos: m.Vec2, rot: f32, mask: LayerMask, ignore: ?ecs.Entity = null, out: []ecs.Entity }) usize {
    return o.w.resource(Physics2D).?.overlap(.{ .shape = o.shape, .pos = o.pos, .rot = o.rot, .mask = o.mask, .ignore = o.ignore, .out = o.out });
}

/// Moves an entity to `pos` without sweeping: Box2D bodies jump, an interpolated entity is not drawn
/// sliding from its old place, and a character starts its next move from there.
pub fn teleport(w: *ecs.World, e: ecs.Entity, pos: m.Vec2) void {
    if (w.get(Transform2D, e)) |t| {
        // `pos` is a world position; an entity under a parent gets the local transform that puts it there.
        var parent_global: ?GlobalTransform2D = null;
        if (w.get(ChildOf, e)) |c| {
            if (!c.parent.isNull()) parent_global = transform.computeWorld2D(w, c.parent);
        }
        if (w.get(GlobalTransform2D, e)) |g| {
            g.pos = pos;
            t.pos = if (parent_global) |pg| g.relativeTo(pg).pos else pos;
        } else {
            t.pos = if (parent_global) |pg| (GlobalTransform2D{ .pos = pos, .rot = t.rot, .scale = t.scale }).relativeTo(pg).pos else pos;
        }
    }
    if (w.get(PrevTransform2D, e)) |p| p.pos = pos;
    if (w.get(Body2D, e)) |b| b.rt.teleport = true;
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
