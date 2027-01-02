//! Collision and trigger events. The event has the fields of the 2D one, so scripts get
//! the same hooks (`onCollisionEnter`, `onTriggerEnter`, ...) for 3D bodies.
const events2d = @import("../physics2d/events.zig");

pub const Entity = events2d.Entity;
pub const EventKind = events2d.EventKind;

/// `physics3d.install` adds the queue `ecs.Events(Event)`. The 3D physics sends its events there at the same
/// point of the tick and in the same order as the 2D physics (`physics2d/events.zig`).
///
/// What produces events (one enter when a pair starts touching, one exit when it stops, however many
/// shapes of the pair touch):
///   - collisions between a dynamic body and anything else,
///   - collisions between a character body and a static or kinematic body,
///   - triggers: a trigger enter and exit for every body that is not static (dynamic, kinematic,
///     character) that overlaps a trigger, as far as the layer matrix lets the two layers meet. In
///     a trigger event `a` is the trigger.
/// Not produced: collisions between two kinematic or character bodies, and between a static body and a
/// kinematic one.
///
/// A body built again (`Body3D.rebuild`, a terrain whose heights changed) keeps its pairs: one that still
/// touches after the step gets no second enter, one that no longer touches gets its exit as any pair that
/// stops touching does. A body that goes with its entity, or with its `Body3D` or `Collider3D`, sends the
/// exits of its pairs after the next step. The queue has them; the hooks run only on the entity that is
/// still alive, with the gone one as the other entity.
pub const Event = events2d.PairEvent(.@"3d");
