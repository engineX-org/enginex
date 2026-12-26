//! Collision and trigger events of one tick. The event type is the one of the 2D layer, so scripts get
//! the same hooks (`onCollisionEnter`, `onTriggerEnter`, ...) for 3D bodies.
const events2d = @import("../physics2d/events.zig");
const std = @import("std");

pub const Entity = events2d.Entity;
pub const EventKind = events2d.EventKind;
pub const Event = events2d.Event;

/// Resource with the events of the last tick, in a fixed order: by kind (collision enter, collision
/// exit, trigger enter, trigger exit), then by entity bits. It is rebuilt every tick in
/// `.post_update`, after the physics step, so systems in the set `.react`
/// (`addSystemIn(.post_update, .react, "name", f)`) and everything in `.render_extract` see this tick's events,
/// whatever order the systems were added in; systems that run earlier see the previous tick's.
///
/// What produces events (one enter when a pair starts touching, one exit when it stops, however many
/// shapes of the pair touch):
///   - collisions between a dynamic body and anything else,
///   - collisions between a character body and a static or kinematic body,
///   - triggers: a trigger enter and exit for every body that is not static (dynamic, kinematic,
///     character) that overlaps a trigger, as far as the layer matrix lets the two layers meet. In
///     a trigger event `a` is the trigger.
/// Not produced: collisions between two kinematic or character bodies, between a static body and a
/// kinematic one, and any event for a pair of which one entity was destroyed.
pub const CollisionEvents = struct {
    list: std.ArrayList(Event) = .empty,

    pub fn all(self: *const CollisionEvents) []const Event {
        return self.list.items;
    }

    pub fn deinit(self: *CollisionEvents) void {
        self.list.deinit(std.heap.c_allocator);
    }
};
