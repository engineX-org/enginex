//! Collision and trigger events of one tick.
const std = @import("std");
const cfg = @import("../ecs/config.zig");
const script = @import("../ecs/script.zig");

pub const Entity = cfg.Entity;
pub const EventKind = script.EventKind;

/// One event between two entities. For `trigger_*` events `a` is the trigger and `b` the entity that
/// entered or left it; for `collision_*` events the pair is ordered by entity bits.
pub const Event = struct {
    kind: EventKind,
    a: Entity,
    b: Entity,

    pub fn lessThan(_: void, x: Event, y: Event) bool {
        if (x.kind != y.kind) return @backingInt(x.kind) < @backingInt(y.kind);
        if (x.a.toBits() != y.a.toBits()) return x.a.toBits() < y.a.toBits();
        return x.b.toBits() < y.b.toBits();
    }
};

/// Resource with the events of the last tick, in a fixed order: by kind (collision enter, collision
/// exit, trigger enter, trigger exit), then by entity bits. It is rebuilt every tick in
/// `.post_update`, after the physics step, so systems in the set `.react`
/// (`addSystemIn(.post_update, .react, "name", f)`) and everything in `.render_extract` see this tick's events,
/// whatever order the systems were added in; systems that run earlier see the previous tick's.
///
/// What produces events:
///   - collisions between a dynamic body and anything else (Box2D contact begin and end events),
///   - collisions between a character body and a static or kinematic body (raised by the physics
///     layer from move_and_slide: the character rests against it, within a 1.5 pixel skin),
///   - triggers: a trigger enter and exit for every body that is not static (dynamic, kinematic,
///     character) and every other trigger it overlaps, as far as the layer matrix lets the two
///     layers meet.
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
