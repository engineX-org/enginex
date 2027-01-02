const cfg = @import("../ecs/config.zig");
const profile = @import("../profile.zig");
const script = @import("../ecs/script.zig");

pub const Entity = cfg.Entity;
pub const EventKind = script.EventKind;

/// One event between two entities. For `trigger_*` events `a` is the trigger and `b` the entity that
/// entered or left it; for `collision_*` events the pair is ordered by entity bits.
///
/// `physics2d.install` adds the queue `ecs.Events(Event)` (`ecs/events.zig`). Every tick the physics sends its
/// events there in `.post_update`, after the step, in a fixed order: by kind (collision enter, collision exit,
/// trigger enter, trigger exit), then by entity bits. Systems in the set `.react`
/// (`addSystemIn(.post_update, .react, "name", f)`) and everything in `.render_extract` read this tick's events,
/// whatever order the systems were added in; systems that run earlier read them on the next tick.
///
/// What produces events:
///   - collisions between a dynamic body and anything else (Box2D contact begin and end events),
///   - collisions between a character body and a static or kinematic body (raised by the physics
///     layer from move_and_slide: the character rests against it, within a 1.5 pixel skin),
///   - triggers: a trigger enter and exit for every body that is not static (dynamic, kinematic,
///     character) and every other trigger it overlaps, as far as the layer matrix lets the two
///     layers meet.
/// Not produced: collisions between two kinematic or character bodies, and between a static body and a
/// kinematic one.
///
/// A pair gets one enter when it starts touching and one exit when it stops, however many shapes of it
/// touch (a tile map has many). A body built again (`Body2D.rebuild`, a tile map whose cells changed) keeps
/// its pairs: one that still touches after the step gets no second enter, one that no longer touches gets
/// its exit in that tick. A body that goes with its entity, or with its `Body2D` or `Collider2D`, sends the
/// exits of its pairs after the next step. The queue has them; the hooks run only on the entity that is
/// still alive, with the gone one as the other entity.
pub const Event = PairEvent(.@"2d");

/// The event of the 2D or the 3D physics. Each has its own type, so each has its own queue in a world that has both.
pub fn PairEvent(dims: profile.Dims) type {
    return struct {
        const Self = @This();
        const physics = dims;

        kind: EventKind,
        a: Entity,
        b: Entity,

        pub fn lessThan(_: void, x: Self, y: Self) bool {
            if (x.kind != y.kind) return @backingInt(x.kind) < @backingInt(y.kind);
            if (x.a.toBits() != y.a.toBits()) return x.a.toBits() < y.a.toBits();
            return x.b.toBits() < y.b.toBits();
        }
    };
}
