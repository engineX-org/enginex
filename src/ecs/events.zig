//! Events: typed messages from the code that sends them to the systems that read them.
//!
//!     world.addEvents(Scored);                                   // once per world, in `install`
//!     fn score(out: ecs.EventWriter(Scored)) void { out.send(.{ .points = 10 }); }
//!     fn show(in: ecs.EventReader(Scored)) void { for (in.read()) |ev| ... }
//!
//! Each `World.update` ends, after its last phase, by dropping the events that were already there when the
//! update before it ended. So an event lives for the update it is sent in (or the next one, when it is sent
//! between updates) and the update after it. A reader that runs after the sender in one update reads the event
//! in that update; one that runs before the sender reads it in the next. An event sent between updates, as from
//! the game's `tick` before the runner updates the world, is read by every reader in the next update.
//!
//! A reader keeps its own cursor: it reads each event once, and every reader reads every event. A system's
//! cursor lives with the system. Code outside the systems keeps an `Events(T).Cursor` and calls `read` at least
//! once between two updates, or it misses events.
//!
//! The queue belongs to its world. A world made again, as the runner does for `ctx.reloadScene` and an editor
//! rebuild, starts with no events: the events of the old world are gone, and a cursor kept from it reads the new
//! world's queue from its oldest event.
//!
//! Writers of one type run one after another, in the order the scheduler gives them, so the order of the events
//! does not depend on thread timing.
const std = @import("std");

// zlinter-disable-next-line no_global_vars - a queue's serial must differ from every queue of every earlier world, which no world can count alone
var next_serial: std.atomic.Value(u64) = .init(1);

/// The queue of the events of type `T` in a world. `World.addEvents(T)` adds it as a resource.
pub fn Events(T: type) type {
    return struct {
        const Self = @This();
        pub const ecs_event_queue = true;

        /// Where a reader is in a queue. A cursor of another queue, or the zero cursor, reads from the oldest
        /// event the queue holds.
        pub const Cursor = struct {
            serial: u64 = 0,
            next: u64 = 0,
        };

        gpa: std.mem.Allocator,
        serial: u64,
        list: std.ArrayList(T) = .empty,
        first: u64 = 0,
        kept: usize = 0,

        pub fn init(gpa: std.mem.Allocator) Self {
            return .{ .gpa = gpa, .serial = next_serial.fetchAdd(1, .monotonic) };
        }

        pub fn deinit(q: *Self) void {
            q.list.deinit(q.gpa);
        }

        pub fn send(q: *Self, ev: T) void {
            q.list.append(q.gpa, ev) catch @panic("ecs: out of memory (events)");
        }

        /// The events `c` has not read yet, oldest first, and moves `c` past them. The slice is valid until the
        /// next `send` or the end of the update.
        pub fn read(q: *const Self, c: *Cursor) []const T {
            if (c.serial != q.serial or c.next < q.first) c.* = .{ .serial = q.serial, .next = q.first };
            const from: usize = @intCast(c.next - q.first);
            c.next = q.first + q.list.items.len;
            return q.list.items[from..];
        }

        pub fn endUpdate(p: *anyopaque) void {
            const q: *Self = @ptrCast(@alignCast(p));
            q.list.replaceRangeAssumeCapacity(0, q.kept, &.{});
            q.first += q.kept;
            q.kept = q.list.items.len;
        }
    };
}

/// A system parameter that sends events of type `T`.
pub fn EventWriter(T: type) type {
    return struct {
        pub const ecs_events = true;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
        queue: *Events(T),

        pub fn send(w: @This(), ev: T) void {
            w.queue.send(ev);
        }
    };
}

/// A system parameter that reads events of type `T` with the system's own cursor.
pub fn EventReader(T: type) type {
    return struct {
        pub const ecs_events = false;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Type = T;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const State = Events(T).Cursor;
        queue: *const Events(T),
        cursor: *State,

        /// The events this system has not read yet, oldest first. Valid until the next `send`.
        pub fn read(r: @This()) []const T {
            return r.queue.read(r.cursor);
        }
    };
}
