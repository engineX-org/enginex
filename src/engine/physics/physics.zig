//! 2D physics on the ECS: Box2D bodies driven by components, collision layers, collision and trigger
//! events, queries, and parent/child transforms. It sits beside `physics2d` (the Box2D world and
//! `Mover` that Courier uses directly) and reuses `Mover`'s slide algorithm for character bodies.
//!
//!     const Layer = enum { world, player, enemy, hazard, trigger };
//!     const L = physics.Layers(Layer);
//!     var m = L.Matrix.none();
//!     m.collide(.player, .world);
//!     m.collide(.enemy, .world);
//!     m.collide(.player, .hazard);
//!     m.collide(.player, .trigger);
//!     physics.install(&world, .{ .layers = m });          // also .gravity, .units_per_meter, .substeps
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
//! `Transform2D`, raise events and call the script hooks, and move children. the head of `systems.zig` lists the exact order.
//!
//! Units are pixels, y grows down. Box2D works in meters; `units_per_meter` (default 48) is passed to
//! `b2SetLengthUnitsPerMeter`, which is global to the process, so every physics world in a process
//! shares one value. The step is meant to be called at a fixed rate (the app loop's 60 Hz tick).
//!
//! Limits of this step: one collider per entity; dynamic bodies treat one-way colliders as solids;
//! characters are not pushed by moving platforms and do not push dynamic bodies (dynamic bodies are
//! walls to them); body shapes are fixed at creation (set `Body2D.rebuild` after edits); at most
//! 61 layers. There are no joints.
const std = @import("std");
const m = @import("../math.zig");
const ecs = @import("../ecs/ecs.zig");

pub const components = @import("components.zig");
pub const layers = @import("layers.zig");
pub const events = @import("events.zig");
pub const hierarchy = @import("hierarchy.zig");
pub const systems = @import("systems.zig");
const world_mod = @import("world.zig");

pub const Transform2D = components.Transform2D;
pub const PrevTransform2D = components.PrevTransform2D;
pub const ChildOf = components.ChildOf;
pub const Body2D = components.Body2D;
pub const BodyKind = components.BodyKind;
pub const CharacterState2D = components.CharacterState2D;
pub const Collider2D = components.Collider2D;
pub const Shape = components.Shape;
pub const Capsule = components.Capsule;

pub const Layers = layers.Layers;
pub const LayerMask = layers.LayerMask;
pub const max_layers = layers.max_layers;

pub const Physics2D = world_mod.Physics2D;
pub const Hit = world_mod.Hit;
pub const CollisionEvents = events.CollisionEvents;
pub const Event = events.Event;
pub const EventKind = events.EventKind;

/// Creates the physics world as a resource and registers the systems:
///
///     physics.install(&world, .{
///         .layers = matrix,                 // required: a `physics.Layers(Enum).Matrix`
///         .gravity = .{ .x = 0, .y = 470 }, // pixels per second squared; default 9.81 m/s^2
///         .units_per_meter = 48,            // pixels per meter, default 48
///         .substeps = 4,                    // Box2D sub-steps per tick
///         .hierarchy = true,                // run `ChildOf` propagation
///     });
///
/// Install once, before the first `update`. Box2D uses the world's worker threads when it has any.
pub fn install(w: *ecs.World, cfg: anytype) void {
    const Cfg = @TypeOf(cfg);
    if (!@hasField(Cfg, "layers")) @compileError("physics.install needs .layers = a physics.Layers(Enum).Matrix");
    const Matrix = @TypeOf(cfg.layers);
    if (!@hasDecl(Matrix, "Layer")) @compileError("physics.install: .layers must be a physics.Layers(Enum).Matrix");
    const Layer = Matrix.Layer;

    if (w.resource(Physics2D) != null) @panic("physics: install was called twice on one world");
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
    w.addSystem(.pre_update, systems.savePrev);
    w.addSystem(.post_update, P.syncBodies);
    w.addSystem(.post_update, systems.moveCharacters);
    w.addSystem(.post_update, systems.driveKinematics);
    w.addSystem(.post_update, systems.stepWorld);
    w.addSystem(.post_update, systems.writeBack);
    w.addSystem(.post_update, systems.collectEvents);
    if (!@hasField(Cfg, "hierarchy") or cfg.hierarchy) w.addSystem(.post_update, hierarchy.propagate);
}

/// Moves an entity to `pos` without sweeping: Box2D bodies jump, an interpolated entity is not drawn
/// sliding from its old place, and a character starts its next move from there.
pub fn teleport(w: *ecs.World, e: ecs.Entity, pos: m.Vec2) void {
    if (w.get(Transform2D, e)) |t| t.pos = pos;
    if (w.get(PrevTransform2D, e)) |p| p.pos = pos;
    if (w.get(Body2D, e)) |b| b.rt.teleport = true;
}

test {
    _ = layers;
    _ = @import("tests.zig");
}
