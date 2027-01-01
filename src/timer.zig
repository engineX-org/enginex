//! Timers: wait a time, then send an event, once or again and again.
//!
//!     timer.install(world);                                       // once per world; `installDefaults` calls it
//!     const timers = world.resource(timer.Timers).?;              // in `Game.tick`, or a system's `ecs.ResMut(timer.Timers)`
//!     const id = timers.after(.{ .seconds = 1.2, .tag = @intFromEnum(Action.respawn) });
//!     _ = timers.after(.{ .seconds = 0.5, .times = 0, .clock = .unscaled, .tag = blink });  // every 0.5 s of real time
//!     timers.cancel(id);
//!
//!     fn react(in: ecs.EventReader(timer.Fired)) void { for (in.read()) |f| ... }
//!
//! A timer is a `Timer` component. `Timers.after` spawns it on an entity of its own, which goes when the timer
//! ends; a `Timer` that a scene puts on another entity ends by removing only the component. Scenes save timers,
//! so a reloaded scene fires them on the same tick.
//!
//! Time. The step runs once per tick in `.update`, in the set `.time`, before `.game`. A `.scaled` timer advances
//! by the world's scaled `dt`, so `time_scale` slows it and a paused world (`World.pause`) stops it. An
//! `.unscaled` timer advances by `ecs.Time.real_dt` and keeps running through both. A timer of `seconds` made during
//! tick N fires on the tick where the time it has seen reaches `seconds` (to within a thousandth of a tick),
//! whether the game made it before the update, or a system made it before or after the step: 0.5 s at 60 Hz
//! fires on tick N + 29. A repeating timer keeps the time past each firing, so it does not drift, and fires
//! as many times in one tick as the tick has room for.
//!
//! Events. `install` adds the queue `ecs.Events(Fired)`; the step sends one `Fired` per firing, in the order
//! the timers were made. A `.game` system reads it in the tick it is sent.
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const std = @import("std");

const Entity = ecs.Entity;
const gpa = fileio.uncounted;

pub const Clock = enum {
    /// The game's time: slowed by `time_scale`, stopped while the world is paused.
    scaled,
    /// The time of the tick before `time_scale` and pause.
    unscaled,
};

/// Waits `seconds`, then sends `Fired`, `times` times in all (0: until cancelled).
pub const Timer = struct {
    pub const scene_group = "Time";
    pub const scene_needs = .{ .install = @import("timer.zig"), .call = "timer.install" };
    pub const scene_name = "Timer";
    pub const scene_skip = .{"born"};

    /// Seconds from the start, and between two firings. 0 fires on every tick that has time to step.
    seconds: f32 = 0,
    /// How many times it fires before it ends. 0 fires until it is cancelled.
    times: u32 = 1,
    clock: Clock = .scaled,
    /// A number of the game's, handed back in `Fired`.
    tag: u32 = 0,
    /// False keeps the firings out of `ecs.Events(Fired)`: the code that made the timer asks `Timers.firedCount`.
    /// The timers of the `behaviour.OnTimer` rules are made so, and a game's readers never see them.
    send: bool = true,
    /// What `Timers.cancel` takes. `Timers.after` sets it. A timer from a scene without one gets the next free id,
    /// in the order the timers were made, when the step first sees it; read it back from the component.
    id: u32 = 0,
    /// Seconds seen since the start or the last firing.
    elapsed: f64 = 0,
    /// How many times it has fired.
    fired: u32 = 0,
    /// The timer is its own entity, made by `Timers.after`: the entity goes when the timer ends.
    own_entity: bool = false,
    born: u32 = 0,
};

/// One firing of a timer.
pub const Fired = struct {
    entity: Entity,
    id: u32,
    tag: u32,
    /// 1 on the first firing, 2 on the second, ...
    count: u32,
    /// The timer ends with this firing.
    last: bool,
};

const Cancel = struct { id: u32, tries: u8 = 0 };
const Item = struct {
    e: Entity,
    t: *Timer,
    ended: bool = false,

    fn order(id: u32, item: Item) std.math.Order {
        return std.math.order(id, item.t.id);
    }
};

/// The resource `install` adds: it makes and cancels timers.
pub const Timers = struct {
    world: *ecs.World,
    next_id: u32 = 1,
    steps: u32 = 0,
    stepped: bool = false,
    prev_dt: f32 = 0,
    prev_real: f32 = 0,
    step_dt: f32 = 0,
    step_real: f32 = 0,
    cancels: std.ArrayList(Cancel) = .empty,
    items: std.ArrayList(Item) = .empty,

    pub fn deinit(t: *Timers) void {
        t.cancels.deinit(gpa);
        t.items.deinit(gpa);
    }

    /// Makes a timer on an entity of its own, which exists after the next sync point. Its time counts from the
    /// tick it was made in. The result is what `cancel` takes.
    pub fn after(t: *Timers, o: struct { seconds: f32, tag: u32 = 0, times: u32 = 1, clock: Clock = .scaled, send: bool = true }) u32 {
        const id = t.next_id;
        t.next_id += 1;
        var cmd = t.world.commands();
        _ = cmd.spawn(.{Timer{ .seconds = o.seconds, .times = o.times, .clock = o.clock, .tag = o.tag, .send = o.send, .id = id, .own_entity = true, .born = t.steps - @intFromBool(t.stepped) + 1 }});
        return id;
    }

    /// How many times the timer `id` has fired, the firings of this tick's step among them. Null before the
    /// step of the tick has run, for a timer the step has not seen yet and for one that ended in an earlier tick.
    pub fn firedCount(t: *const Timers, id: u32) ?u32 {
        if (!t.stepped) return null;
        const at = std.sort.binarySearch(Item, t.items.items, id, Item.order) orelse return null;
        return t.items.items[at].t.fired;
    }

    /// Ends the timer `id` (what `after` returned, or the `id` of a `Timer`) when the step next runs, without a
    /// firing. A timer that has ended already is not affected.
    pub fn cancel(t: *Timers, id: u32) void {
        t.cancels.append(gpa, .{ .id = id }) catch @panic("timer: out of memory");
    }
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{Timer};

/// Adds the `Timers` resource, the queue of `Fired` events and the step (`.update`, set `.time`, before `.game`).
/// Calling it again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Timers{ .world = w });
    w.addEvents(Fired);
    w.configureSet(.update, .time, .{ .before = &.{.game} });
    w.addSystemWith(.update, .{ .set = .time, .name = "timer", .timed = true }, step);
    w.addSystemWith(.render_extract, .{ .set = .time, .name = "timer_tick_end", .timed = true }, endTick);
}

fn endTick(timers: ecs.ResMut(Timers)) void {
    timers.get().stepped = false;
}

fn madeBefore(w: *ecs.World, a: Item, b: Item) bool {
    return w.spawnOrder(a.e) < w.spawnOrder(b.e);
}

fn lessId(_: void, a: Item, b: Item) bool {
    if (a.t.id != b.t.id) return a.t.id < b.t.id;
    return a.e.toBits() < b.e.toBits();
}

fn end(w: *ecs.World, it: *Item) void {
    it.ended = true;
    var cmd = w.commands();
    if (it.t.own_entity) cmd.destroy(it.e) else cmd.remove(it.e, Timer);
}

fn step(w: *ecs.World) void {
    const t = w.resource(Timers).?;
    t.stepped = true;
    t.steps += 1;
    t.prev_dt = t.step_dt;
    t.prev_real = t.step_real;
    t.step_dt = w.time().dt;
    t.step_real = w.time().real_dt;
    const events = w.resource(ecs.Events(Fired)).?;

    t.items.clearRetainingCapacity();
    var q = w.query(.{*Timer}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(Timer)) |e, *tm| {
            if (tm.born != 0) {
                if (t.steps > tm.born) tm.elapsed += if (tm.clock == .unscaled) t.prev_real else t.prev_dt;
                tm.born = 0;
            }
            t.items.append(gpa, .{ .e = e, .t = tm }) catch @panic("timer: out of memory");
            if (tm.id >= t.next_id) t.next_id = tm.id + 1;
        }
    }
    const items = t.items.items;
    std.mem.sort(Item, items, w, madeBefore);
    for (items) |*it| {
        if (it.t.id != 0) continue;
        it.t.id = t.next_id;
        t.next_id += 1;
    }
    std.mem.sort(Item, items, {}, lessId);

    var kept: usize = 0;
    for (t.cancels.items) |req| {
        var found = false;
        for (items) |*it| {
            if (it.ended or it.t.id != req.id) continue;
            end(w, it);
            found = true;
        }
        if (!found and req.tries == 0) {
            t.cancels.items[kept] = .{ .id = req.id, .tries = 1 };
            kept += 1;
        }
    }
    t.cancels.shrinkRetainingCapacity(kept);

    const dt: f64 = w.time().dt;
    const real: f64 = w.time().real_dt;
    for (items) |*it| {
        if (it.ended) continue;
        const tm = it.t;
        const step_dt = if (tm.clock == .unscaled) real else dt;
        if (step_dt <= 0) continue;
        const eps = step_dt * 1e-3;
        tm.elapsed += step_dt;
        while (tm.elapsed + eps >= tm.seconds) {
            tm.fired += 1;
            const last = tm.times != 0 and tm.fired >= tm.times;
            if (tm.send) events.send(.{ .entity = it.e, .id = tm.id, .tag = tm.tag, .count = tm.fired, .last = last });
            if (last) {
                end(w, it);
                break;
            }
            if (tm.seconds <= 0) {
                tm.elapsed = 0;
                break;
            }
            tm.elapsed -= tm.seconds;
        }
    }
}
