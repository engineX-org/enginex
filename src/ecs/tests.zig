//! ECS tests, all through the public API. Names start with "ecs:" so `zig build test-ecs` runs just these.
const ecs = @import("ecs.zig");
const ecs_script = @import("script.zig");
const std = @import("std");
const stm = @import("sokol").time;
const transform = @import("../transform.zig");

const World = ecs.World;
const Entity = ecs.Entity;
const Query = ecs.Query;
const Commands = ecs.Commands;
const GameObject = ecs.GameObject;
const Res = ecs.Res;
const alloc = std.testing.allocator;

const Position = struct { v: [3]f32 };
const Velocity = struct { v: [3]f32 };
const Health = struct { hp: i32 };
const Counter = struct { n: u32 };
const Marker = struct { v: u32 };
const Enemy = struct {};
const Dead = struct {};

fn newWorld(threads: u32) !World {
    return World.init(.{ .gpa = alloc, .threads = threads, .link = null });
}

// ---------------------------------------------------------------------------------- entities

test "ecs: spawn, destroy and recycle with generations" {
    var w = try newWorld(0);
    defer w.deinit();
    const a = w.spawn(.{Position{ .v = .{ 1, 2, 3 } }});
    const b = w.spawn(.{Position{ .v = .{ 4, 5, 6 } }});
    try std.testing.expect(w.isAlive(a) and w.isAlive(b));
    try std.testing.expectEqual(@as(usize, 2), w.entityCount());
    w.destroy(a);
    try std.testing.expect(!w.isAlive(a));
    try std.testing.expect(w.get(Position, a) == null);
    try std.testing.expect(!w.has(Position, a));
    // b moved into a's row; it must still resolve to its own data.
    try std.testing.expectEqual(@as(f32, 4), w.get(Position, b).?.v[0]);
    const c = w.spawn(.{Position{ .v = .{ 7, 8, 9 } }});
    try std.testing.expectEqual(a.index, c.index);
    try std.testing.expect(a.generation != c.generation);
    try std.testing.expect(!w.isAlive(a));
    try std.testing.expect(w.isAlive(c));
    try std.testing.expect(!w.isAlive(Entity.null_entity));
    w.destroy(a); // a stale handle is ignored and must not kill the new occupant
    try std.testing.expect(w.isAlive(c));
    try std.testing.expectEqual(@as(f32, 7), w.get(Position, c).?.v[0]);
}

test "ecs: archetype moves keep other components intact" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = w.spawn(.{ Position{ .v = .{ 1, 2, 3 } }, Velocity{ .v = .{ 4, 5, 6 } } });
    w.add(e, Health{ .hp = 3 });
    try std.testing.expectEqual(@as(i32, 3), w.get(Health, e).?.hp);
    try std.testing.expectEqual(@as(f32, 5), w.get(Velocity, e).?.v[1]);
    w.remove(e, Velocity);
    try std.testing.expect(!w.has(Velocity, e));
    try std.testing.expect(w.get(Velocity, e) == null);
    try std.testing.expectEqual(@as(f32, 3), w.get(Position, e).?.v[2]);
    try std.testing.expectEqual(@as(i32, 3), w.get(Health, e).?.hp);
    // Adding what is there overwrites in place.
    w.add(e, Health{ .hp = 9 });
    try std.testing.expectEqual(@as(i32, 9), w.get(Health, e).?.hp);
    // Removing what is not there does nothing.
    w.remove(e, Velocity);
    try std.testing.expect(w.isAlive(e));
}

test "ecs: removing a row patches the location of the entity that moves in" {
    var w = try newWorld(0);
    defer w.deinit();
    var es: [2000]Entity = undefined; // several chunks
    for (&es, 0..) |*e, i| e.* = w.spawn(.{Counter{ .n = @intCast(i) }});
    // Destroy every third entity, then check everyone else kept its value.
    var i: usize = 0;
    while (i < es.len) : (i += 3) w.destroy(es[i]);
    for (es, 0..) |e, k| {
        if (k % 3 == 0) {
            try std.testing.expect(!w.isAlive(e));
        } else {
            try std.testing.expectEqual(@as(u32, @intCast(k)), w.get(Counter, e).?.n);
        }
    }
    // Move half of the survivors to another archetype and check again.
    for (es, 0..) |e, k| {
        if (k % 3 != 0 and k % 2 == 0) w.add(e, Marker{ .v = @intCast(k + 1) });
    }
    for (es, 0..) |e, k| {
        if (k % 3 == 0) continue;
        try std.testing.expectEqual(@as(u32, @intCast(k)), w.get(Counter, e).?.n);
        if (k % 2 == 0) try std.testing.expectEqual(@as(u32, @intCast(k + 1)), w.get(Marker, e).?.v) else try std.testing.expect(!w.has(Marker, e));
    }
}

test "ecs: tag components take no column and still filter" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = w.spawn(.{ Position{ .v = .{ 1, 1, 1 } }, Enemy{} });
    const f = w.spawn(.{Position{ .v = .{ 2, 2, 2 } }});
    try std.testing.expect(w.has(Enemy, e) and !w.has(Enemy, f));
    try std.testing.expect(w.get(Enemy, e) != null);
    w.add(f, Dead{});
    try std.testing.expect(w.has(Dead, f));
    w.remove(f, Dead);
    try std.testing.expect(!w.has(Dead, f));
    try std.testing.expectEqual(@as(f32, 2), w.get(Position, f).?.v[0]);
    var n: usize = 0;
    const q = w.query(.{ Position, ecs.With(Enemy) });
    var it = q.chunks();
    while (it.next()) |ch| n += ch.len();
    try std.testing.expectEqual(@as(usize, 1), n);
}

const Droppy = struct {
    id: u32,
    drops: *u32,
    pub fn deinit(self: *Droppy) void {
        self.drops.* += 1;
    }
};

test "ecs: component deinit runs on destroy, remove and world teardown" {
    var drops: u32 = 0;
    {
        var w = try newWorld(0);
        defer w.deinit();
        const a = w.spawn(.{Droppy{ .id = 1, .drops = &drops }});
        const b = w.spawn(.{ Droppy{ .id = 2, .drops = &drops }, Health{ .hp = 1 } });
        _ = w.spawn(.{Droppy{ .id = 3, .drops = &drops }});
        w.destroy(a);
        try std.testing.expectEqual(@as(u32, 1), drops);
        w.remove(b, Droppy);
        try std.testing.expectEqual(@as(u32, 2), drops);
    }
    try std.testing.expectEqual(@as(u32, 3), drops);
}

// ---------------------------------------------------------------------------------- queries

test "ecs: query access modes and filters" {
    var w = try newWorld(0);
    defer w.deinit();
    const a = w.spawn(.{ Position{ .v = .{ 0, 0, 0 } }, Velocity{ .v = .{ 1, 0, 0 } } });
    const b = w.spawn(.{ Position{ .v = .{ 0, 0, 0 } }, Velocity{ .v = .{ 2, 0, 0 } }, Health{ .hp = 5 }, Enemy{} });
    const c = w.spawn(.{ Position{ .v = .{ 0, 0, 0 } }, Velocity{ .v = .{ 3, 0, 0 } }, Enemy{}, Dead{} });
    const d = w.spawn(.{Position{ .v = .{ 9, 9, 9 } }});

    const q = w.query(.{ *Position, Velocity, ?*Health, ecs.With(Enemy), ecs.Without(Dead) });
    const Visit = struct {
        seen: u32 = 0,
        with_health: u32 = 0,
        fn f(visit: *@This(), e: Entity, p: *Position, v: Velocity, h: ?*Health) void {
            _ = e;
            visit.seen += 1;
            p.v[0] += v.v[0];
            if (h) |hh| {
                visit.with_health += 1;
                hh.hp -= 1;
            }
        }
    };
    var visit: Visit = .{};
    q.eachCtx(&visit, Visit.f);
    try std.testing.expectEqual(@as(u32, 1), visit.seen); // only b
    try std.testing.expectEqual(@as(u32, 1), visit.with_health);
    try std.testing.expectEqual(@as(f32, 2), w.get(Position, b).?.v[0]);
    try std.testing.expectEqual(@as(i32, 4), w.get(Health, b).?.hp);
    try std.testing.expectEqual(@as(f32, 0), w.get(Position, a).?.v[0]);
    try std.testing.expectEqual(@as(f32, 0), w.get(Position, c).?.v[0]);
    try std.testing.expectEqual(@as(f32, 9), w.get(Position, d).?.v[0]);

    // Without the Enemy filter, optional Health is absent for most.
    const q2 = w.query(.{ Position, Velocity, ?*Health });
    var total: usize = 0;
    var it = q2.chunks();
    while (it.next()) |ch| {
        total += ch.len();
        try std.testing.expectEqual(ch.len(), ch.slice(Velocity).len);
        const hs = ch.slice(Health);
        try std.testing.expect(hs.len == 0 or hs.len == ch.len());
    }
    try std.testing.expectEqual(@as(usize, 3), total);
    try std.testing.expectEqual(@as(usize, 3), q2.count());
}

test "ecs: a query picks up archetypes created after it was built" {
    var w = try newWorld(0);
    defer w.deinit();
    const q = w.query(.{Counter});
    try std.testing.expectEqual(@as(usize, 0), q.count());
    _ = w.spawn(.{Counter{ .n = 1 }});
    try std.testing.expectEqual(@as(usize, 1), q.count());
    const e = w.spawn(.{ Counter{ .n = 2 }, Health{ .hp = 1 } });
    try std.testing.expectEqual(@as(usize, 2), q.count());
    w.add(e, Marker{ .v = 1 }); // brand-new archetype
    try std.testing.expectEqual(@as(usize, 2), q.count());
    w.destroy(e);
    try std.testing.expectEqual(@as(usize, 1), q.count());
}

test "ecs: chunks give columns for manual loops" {
    var w = try newWorld(0);
    defer w.deinit();
    const n = ecs.config.chunk_size / 16; // more rows than one chunk holds
    for (0..n) |i| _ = w.spawn(.{ Position{ .v = .{ 0, 0, 0 } }, Velocity{ .v = .{ @floatFromInt(i), 1, 0 } } });
    const q = w.query(.{ *Position, Velocity });
    var it = q.chunks();
    var chunks: usize = 0;
    var rows: usize = 0;
    while (it.next()) |ch| {
        chunks += 1;
        const ps = ch.slice(Position);
        const vs = ch.slice(Velocity);
        for (ps, vs, ch.entities()) |*p, v, e| {
            p.v[0] += v.v[0] * 2;
            try std.testing.expect(w.isAlive(e));
        }
        rows += ps.len;
    }
    try std.testing.expect(chunks > 1);
    try std.testing.expectEqual(n, rows);
    const Check = struct {
        fn f(bad: *u32, p: *Position, v: Velocity) void {
            if (p.v[0] != v.v[0] * 2) bad.* += 1;
        }
    };
    var bad: u32 = 0;
    q.eachCtx(&bad, Check.f);
    try std.testing.expectEqual(@as(u32, 0), bad);
}

test "ecs: eachCtx and parEachCtx hand the caller's data to every row" {
    inline for (.{ 0, 4 }) |threads| {
        var w = try newWorld(threads);
        defer w.deinit();
        const n = 20000;
        for (0..n) |_| _ = w.spawn(.{Counter{ .n = 0 }});
        const Params = struct { add: u32 };
        const params = Params{ .add = 3 };
        const q = w.query(.{*Counter});
        q.parEachCtx(&params, struct {
            fn f(p: *const Params, c: *Counter) void {
                c.n += p.add;
            }
        }.f);
        q.eachCtx(&params, struct {
            fn f(p: *const Params, c: *Counter) void {
                c.n += p.add * 10;
            }
        }.f);
        var bad: usize = 0;
        var it = q.chunks();
        while (it.next()) |ch| for (ch.slice(Counter)) |c| {
            bad += @intFromBool(c.n != 33);
        };
        try std.testing.expectEqual(@as(usize, 0), bad);
    }
}

test "ecs: parEach visits every matching entity exactly once" {
    inline for (.{ 0, 1, 4 }) |threads| {
        var w = try newWorld(threads);
        defer w.deinit();
        const n = 20000;
        for (0..n) |i| {
            const e = w.spawn(.{Counter{ .n = 0 }});
            if (i % 3 == 0) w.add(e, Marker{ .v = 0 });
        }
        const q = w.query(.{*Counter});
        q.parEach(struct {
            fn f(c: *Counter) void {
                c.n += 1;
            }
        }.f);
        const Count = struct {
            bad: usize = 0,
            total: usize = 0,
            fn f(count: *@This(), c: *Counter) void {
                count.bad += @intFromBool(c.n != 1);
                count.total += 1;
            }
        };
        var count: Count = .{};
        q.eachCtx(&count, Count.f);
        try std.testing.expectEqual(@as(usize, 0), count.bad);
        try std.testing.expectEqual(@as(usize, n), count.total);
    }
}

// ---------------------------------------------------------------------------------- commands

fn hashWorld(w: *World) u64 {
    var h = std.hash.Wyhash.init(0);
    for (w.slots.items, 0..) |_, i| {
        const e: Entity = .{ .index = @intCast(i), .generation = w.slots.items[i].gen };
        if (!w.isAlive(e)) {
            h.update("x");
            continue;
        }
        h.update(std.mem.asBytes(&e.toBits()));
        if (w.get(Counter, e)) |c| h.update(std.mem.asBytes(&c.n));
        if (w.get(Marker, e)) |m| h.update(std.mem.asBytes(&m.v));
        if (w.get(transform.ChildOf, e)) |c| h.update(std.mem.asBytes(&c.parent.toBits()));
    }
    return h.final();
}

fn churn(q: Query(.{*Counter})) void {
    q.parEach(struct {
        fn f(e: Entity, c: *Counter, cmd: *Commands) void {
            c.n = c.n *% 2654435761 +% e.index +% 1;
            if (c.n % 7 == 0) cmd.destroy(e);
            if (c.n % 5 == 0) {
                const parent = cmd.spawn(.{Counter{ .n = c.n ^ 0xABCD }});
                if (c.n % 3 == 0) {
                    const child = parent.spawnChild(.{Counter{ .n = c.n ^ 0x1234 }});
                    child.add(Marker{ .v = c.n });
                    parent.add(Marker{ .v = c.n +% 1 });
                }
            }
            if (c.n % 11 == 0) cmd.add(e, Marker{ .v = c.n });
            if (c.n % 13 == 0) cmd.remove(e, Marker);
        }
    }.f);
}

fn markerPass(q: Query(.{ Marker, *Counter }), cmd: *Commands) void {
    q.each(struct {
        fn f(e: Entity, m: Marker, c: *Counter, cmd2: *Commands) void {
            c.n +%= m.v;
            if (m.v % 3 == 0) cmd2.destroy(e);
        }
    }.f);
    _ = cmd;
}

fn runChurn(threads: u32) !u64 {
    var w = try newWorld(threads);
    defer w.deinit();
    for (0..6000) |i| _ = w.spawn(.{Counter{ .n = @intCast(i * 17) }});
    w.addSystem(.update, churn);
    w.addSystem(.post_update, markerPass);
    var acc = std.hash.Wyhash.init(1);
    for (0..8) |_| {
        w.update(1.0 / 60.0);
        const hv = hashWorld(&w);
        acc.update(std.mem.asBytes(&hv));
    }
    return acc.final();
}

test "ecs: command buffers give the same world for 0, 1 and many workers, with parents and children spawned in parallel" {
    const a = try runChurn(0);
    const b = try runChurn(1);
    const c = try runChurn(5);
    try std.testing.expectEqual(a, b);
    try std.testing.expectEqual(a, c);
    try std.testing.expectEqual(a, try runChurn(0)); // and it is repeatable
}

fn family(q: Query(.{Health}), cmd: *Commands) void {
    const parent = cmd.spawn(.{Counter{ .n = 1 }});
    var it = q.chunks();
    while (it.next()) |ch| for (ch.entities()) |e| parent.adopt(e);
    parent.add(Marker{ .v = 7 });
    const child = parent.spawnChild(.{Counter{ .n = 2 }});
    _ = child.spawnChild(.{Counter{ .n = 3 }});
    child.add(Marker{ .v = 8 });
    const gone = cmd.spawn(.{ Counter{ .n = 4 }, Marker{ .v = 9 } });
    gone.remove(Marker);
}

fn counterEntity(w: *World, n: u32) ?Entity {
    var it = w.query(.{Counter}).chunks();
    while (it.next()) |ch| for (ch.entities(), ch.slice(Counter)) |e, c| {
        if (c.n == n) return e;
    };
    return null;
}

test "ecs: a system spawns a parent, its child and a grandchild in one run, adopts an entity that exists, and each ChildOf names its parent" {
    for ([_]u32{ 0, 3 }) |threads| {
        var w = try newWorld(threads);
        defer w.deinit();
        _ = w.spawn(.{Health{ .hp = 1 }});
        w.addSystem(.update, family);
        w.update(1.0 / 60.0);
        const parent = counterEntity(&w, 1).?;
        const child = counterEntity(&w, 2).?;
        const grandchild = counterEntity(&w, 3).?;
        try std.testing.expect(w.get(transform.ChildOf, parent) == null);
        try std.testing.expect(w.get(transform.ChildOf, child).?.parent.eql(parent));
        try std.testing.expect(w.get(transform.ChildOf, grandchild).?.parent.eql(child));
        try std.testing.expectEqual(@as(u32, 7), w.get(Marker, parent).?.v);
        try std.testing.expectEqual(@as(u32, 8), w.get(Marker, child).?.v);
        try std.testing.expect(!w.has(Marker, counterEntity(&w, 4).?));
        var hit = w.query(.{ Health, transform.ChildOf }).chunks();
        try std.testing.expect(hit.next().?.slice(transform.ChildOf)[0].parent.eql(parent));
    }
}

const Built = struct { made: Entity = Entity.null_entity, moved: bool = false, queried: usize = 0 };

fn builder(w: *World) void {
    const b = w.resource(Built).?;
    if (!b.made.isNull()) return;
    b.made = w.spawn(.{Counter{ .n = 10 }});
    w.add(b.made, Marker{ .v = 1 });
    w.remove(b.made, Counter);
    const temp = w.spawn(.{Dead{}});
    w.destroy(temp);
    b.moved = !w.isAlive(temp) and w.has(Marker, b.made) and !w.has(Counter, b.made);
}

fn afterBuilder(q: Query(.{Marker}), b: ecs.ResMut(Built)) void {
    b.get().queried = q.count();
}

test "ecs: an exclusive system spawns, adds, removes and destroys directly, and a later system of the phase sees the new entity" {
    for ([_]u32{ 0, 3 }) |threads| {
        var w = try newWorld(threads);
        defer w.deinit();
        w.insertResource(Built{});
        w.addSystem(.update, afterBuilder);
        w.addSystem(.update, builder);
        w.addSystem(.update, afterBuilder);
        w.update(1.0 / 60.0);
        const b = w.resource(Built).?;
        try std.testing.expect(b.moved);
        try std.testing.expect(w.isAlive(b.made));
        try std.testing.expectEqual(@as(usize, 1), b.queried);
    }
}

// ---------------------------------------------------------------------------------- scheduler

const Probe = struct {
    running: std.atomic.Value(u32) = .init(0),
    max_running: std.atomic.Value(u32) = .init(0),
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    overlapped: std.atomic.Value(bool) = .init(false),

    fn enter(p: *const Probe) u32 {
        const now = @constCast(&p.running).fetchAdd(1, .seq_cst) + 1;
        var m = p.max_running.load(.monotonic);
        while (now > m) m = @constCast(&p.max_running).cmpxchgWeak(m, now, .seq_cst, .monotonic) orelse break;
        return now;
    }
    fn leave(p: *const Probe) void {
        _ = @constCast(&p.running).fetchSub(1, .seq_cst);
    }
    fn busy(p: *const Probe) void {
        _ = p.enter();
        for (0..3000) |_| std.atomic.spinLoopHint();
        p.leave();
    }
    fn rendezvous(p: *const Probe) void {
        _ = p.enter();
        const overlapped = @constCast(&p.overlapped);
        while (!overlapped.load(.seq_cst)) {
            // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
            if (p.running.load(.seq_cst) >= 2) overlapped.store(true, .seq_cst);
            std.Thread.yield() catch |err| @panic(@errorName(err));
        }
        p.leave();
    }
};

fn writerA(q: Query(.{*Counter}), p: Res(Probe)) void {
    _ = q;
    p.get().busy();
}
fn writerB(q: Query(.{*Counter}), p: Res(Probe)) void {
    _ = q;
    p.get().busy();
}
fn readerOfCounter(q: Query(.{Counter}), p: Res(Probe)) void {
    _ = q;
    p.get().busy();
}
fn wPos(q: Query(.{*Position}), p: Res(Probe)) void {
    _ = q;
    p.get().rendezvous();
}
fn wVel(q: Query(.{*Velocity}), p: Res(Probe)) void {
    _ = q;
    p.get().rendezvous();
}

test "ecs: systems that write the same component never overlap" {
    var w = try newWorld(4);
    defer w.deinit();
    w.insertResource(Probe{});
    w.addSystem(.update, writerA);
    w.addSystem(.update, writerB);
    w.addSystem(.update, readerOfCounter); // read vs write also conflicts
    for (0..200) |_| w.runPhase(.update, 0.01);
    try std.testing.expectEqual(@as(u32, 1), w.resource(Probe).?.max_running.load(.seq_cst));
}

test "ecs: systems without conflicts run in parallel when there are workers" {
    var w = try newWorld(3);
    defer w.deinit();
    w.insertResource(Probe{});
    w.addSystem(.update, wPos);
    w.addSystem(.update, wVel);
    w.runPhase(.update, 0.01);
    try std.testing.expect(w.resource(Probe).?.overlapped.load(.seq_cst));
}

test "ecs: with no workers everything runs on the calling thread in registration order" {
    var w = try newWorld(0);
    defer w.deinit();
    w.insertResource(Probe{});
    w.addSystem(.update, writerA);
    w.addSystem(.update, readerOfCounter);
    for (0..20) |_| w.runPhase(.update, 0.01);
    try std.testing.expectEqual(@as(u32, 1), w.resource(Probe).?.max_running.load(.seq_cst));
}

fn exclusiveSys(w: *World, p: Res(Probe)) void {
    _ = w;
    p.get().busy();
}
fn otherPos(q: Query(.{*Position}), p: Res(Probe)) void {
    _ = q;
    p.get().busy();
}
fn lookupWritesCounter(l: ecs.Lookup(.{*Counter}), p: Res(Probe)) void {
    _ = l;
    p.get().busy();
}

test "ecs: an exclusive system never overlaps another system" {
    var w = try newWorld(4);
    defer w.deinit();
    w.insertResource(Probe{});
    w.addSystem(.update, otherPos);
    w.addSystem(.update, wVel);
    w.addSystem(.update, exclusiveSys);
    w.addSystem(.update, otherPos);
    try std.testing.expect(w.systemLevel(.update, 2) > w.systemLevel(.update, 0));
    try std.testing.expect(w.systemLevel(.update, 3) > w.systemLevel(.update, 2));
    var w2 = try newWorld(4);
    defer w2.deinit();
    w2.insertResource(Probe{});
    w2.addSystem(.update, otherPos);
    w2.addSystem(.update, exclusiveSys);
    for (0..300) |_| w2.runPhase(.update, 0.01);
    try std.testing.expectEqual(@as(u32, 1), w2.resource(Probe).?.max_running.load(.seq_cst));
}

test "ecs: a Lookup write conflicts with a query read of the same component" {
    var w = try newWorld(2);
    defer w.deinit();
    w.insertResource(Probe{});
    w.addSystem(.update, readerOfCounter);
    w.addSystem(.update, lookupWritesCounter);
    w.addSystem(.update, wPos);
    try std.testing.expect(w.systemLevel(.update, 1) > w.systemLevel(.update, 0));
    try std.testing.expectEqual(w.systemLevel(.update, 2), w.systemLevel(.update, 0));
    var w2 = try newWorld(4);
    defer w2.deinit();
    w2.insertResource(Probe{});
    w2.addSystem(.update, readerOfCounter);
    w2.addSystem(.update, lookupWritesCounter);
    for (0..300) |_| w2.runPhase(.update, 0.01);
    try std.testing.expectEqual(@as(u32, 1), w2.resource(Probe).?.max_running.load(.seq_cst));
}

const LookupTap = struct {
    target: Entity,
    n: u32 = 0,
    alive: bool = false,

    fn run(l: ecs.Lookup(.{ *Health, *Position }), q: Query(.{*Counter}), tap: ecs.ResMut(LookupTap), cmd: *Commands) void {
        _ = cmd;
        const probe = tap.get();
        q.eachCtx(probe, struct {
            fn f(p: *LookupTap, e: Entity, c: *Counter) void {
                p.n = c.n + @as(u32, @intFromBool(e.isNull()));
            }
        }.f);
        const target = probe.target;
        if (l.get(Health, target)) |h| h.hp += 10;
        if (l.get(Position, target)) |p| p.v[0] = 42;
        probe.alive = l.isAlive(target) and l.has(Health, target);
    }
};

test "ecs: Lookup gives declared random access inside a system" {
    var w = try newWorld(2);
    defer w.deinit();
    _ = w.spawn(.{Counter{ .n = 5 }});
    const e = w.spawn(.{ Health{ .hp = 1 }, Position{ .v = .{ 0, 0, 0 } } });
    w.insertResource(LookupTap{ .target = e });
    w.addSystem(.update, LookupTap.run);
    w.runPhase(.update, 0.1);
    try std.testing.expect(w.resource(LookupTap).?.alive);
    try std.testing.expectEqual(@as(i32, 11), w.get(Health, e).?.hp);
    try std.testing.expectEqual(@as(f32, 42), w.get(Position, e).?.v[0]);
}

const Time = struct { dt: f32, total: f32 = 0 };
const Seen = struct { n: u32 };

fn moveSys(q: Query(.{ *Position, Velocity }), t: Res(Time), seen: ecs.ResMut(Seen)) void {
    q.each(struct {
        fn f(p: *Position, v: Velocity) void {
            p.v[0] += v.v[0] * 0.5;
        }
    }.f);
    seen.get().n += 1;
    _ = t.get().dt;
}

fn tickTime(t: ecs.ResMut(Time)) void {
    t.get().total += 1;
}

test "ecs: systems receive queries, resources and run per phase" {
    var w = try newWorld(2);
    defer w.deinit();
    w.insertResource(Time{ .dt = 0.5 });
    w.insertResource(Seen{ .n = 0 });
    const e = w.spawn(.{ Position{ .v = .{ 0, 0, 0 } }, Velocity{ .v = .{ 2, 0, 0 } } });
    w.addSystem(.pre_update, tickTime);
    w.addSystem(.update, moveSys);
    w.update(0.1);
    w.update(0.1);
    try std.testing.expectEqual(@as(f32, 2), w.get(Position, e).?.v[0]);
    try std.testing.expectEqual(@as(u32, 2), w.resource(Seen).?.n);
    try std.testing.expectEqual(@as(f32, 2), w.resource(Time).?.total);
}

test "ecs: direct structural changes are refused while systems run" {
    var w = try newWorld(0);
    defer w.deinit();
    try std.testing.expect(w.structuralChangeAllowed());
    w.sys_running = true;
    try std.testing.expect(!w.structuralChangeAllowed());
    w.sys_running = false;
    const q = w.query(.{Counter});
    _ = w.spawn(.{Counter{ .n = 1 }});
    const Flag = struct {
        fn f(hit: *bool, c: Counter) void {
            _ = c;
            hit.* = true;
        }
    };
    var hit = false;
    q.eachCtx(&hit, Flag.f);
    try std.testing.expect(hit);
    w.lockIteration();
    try std.testing.expect(!w.structuralChangeAllowed());
    w.unlockIteration();
}

const Stepped = struct { from: Entity, x: f32 };

const Stepper = struct {
    pub fn update(_: *Stepper, go: GameObject) void {
        const at = go.pos2D();
        go.setPos2D(.{ .x = at.x + 1, .y = at.y });
        go.sendEvent(Stepped, .{ .from = go.entity(), .x = at.x + 1 });
        if (at.x + 1 != 2) return;
        const tree = go.spawn(.{Counter{ .n = 20 }});
        _ = tree.spawnChild(.{Counter{ .n = 21 }});
    }
};

const Climber = struct {
    pub fn update(_: *Climber, go: GameObject) void {
        const at = go.pos3D();
        go.setPos3D(.{ .x = at.x, .y = at.y + 0.5, .z = at.z });
    }
};

test "ecs: a script reads and writes its position in 2D and 3D, sends an event and spawns a tree through its GameObject" {
    var w = try newWorld(0);
    defer w.deinit();
    w.addEvents(Stepped);
    const flat = w.spawn(.{ transform.Transform2D{}, Stepper{} });
    const tall = w.spawn(.{ transform.Transform3D{}, Climber{} });
    var cursor: ecs.Events(Stepped).Cursor = .{};
    w.update(1.0 / 60.0);
    const first = w.resource(ecs.Events(Stepped)).?.read(&cursor);
    try std.testing.expectEqual(@as(usize, 1), first.len);
    try std.testing.expect(first[0].from.eql(flat));
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 2), w.get(transform.Transform2D, flat).?.pos.x);
    try std.testing.expectEqual(@as(f32, 1), w.get(transform.Transform3D, tall).?.pos.y);
    try std.testing.expectEqual(@as(f32, 2), w.resource(ecs.Events(Stepped)).?.read(&cursor)[0].x);
    const root = counterEntity(&w, 20).?;
    try std.testing.expect(w.get(transform.ChildOf, counterEntity(&w, 21).?).?.parent.eql(root));
}

// ---------------------------------------------------------------------------------- scripts

const SpinnerTally = struct { starts: u32 = 0, updates: u32 = 0, destroyed: u32 = 0 };

const Spinner = struct {
    speed: f32,
    angle: f32 = 0,

    pub fn start(self: *Spinner, go: GameObject) void {
        _ = self;
        go.world().resource(SpinnerTally).?.starts += 1;
    }
    pub fn update(self: *Spinner, go: GameObject) void {
        self.angle += self.speed * go.dt();
        go.world().resource(SpinnerTally).?.updates += 1;
        if (go.get(Health)) |h| h.hp += 1;
    }
    pub fn onDestroy(self: *Spinner, go: GameObject) void {
        _ = self;
        go.world().resource(SpinnerTally).?.destroyed += 1;
    }
};

const Burner = struct {
    pub fn update(self: *Burner, go: GameObject) void {
        _ = self;
        go.add(Marker{ .v = 77 });
        go.destroy();
    }
};

test "ecs: scripts start once, update every frame and run onDestroy" {
    var w = try newWorld(2);
    defer w.deinit();
    w.insertResource(SpinnerTally{});
    const tally = w.resource(SpinnerTally).?;
    const a = w.spawn(.{ Spinner{ .speed = 2 }, Health{ .hp = 0 } });
    const b = w.spawn(.{Spinner{ .speed = 4 }});
    try std.testing.expectEqual(@as(u32, 0), tally.starts);
    w.runPhase(.update, 0.5);
    try std.testing.expectEqual(@as(u32, 2), tally.starts);
    try std.testing.expectEqual(@as(u32, 2), tally.updates);
    w.runPhase(.update, 0.5);
    try std.testing.expectEqual(@as(u32, 2), tally.starts);
    try std.testing.expectEqual(@as(u32, 4), tally.updates);
    try std.testing.expectEqual(@as(f32, 2), w.get(Spinner, a).?.angle);
    try std.testing.expectEqual(@as(f32, 4), w.get(Spinner, b).?.angle);
    try std.testing.expectEqual(@as(i32, 2), w.get(Health, a).?.hp);
    // A spawn in the middle starts at the next update only.
    const c = w.spawn(.{Spinner{ .speed = 1 }});
    w.runPhase(.update, 1);
    try std.testing.expectEqual(@as(u32, 3), tally.starts);
    try std.testing.expectEqual(@as(f32, 1), w.get(Spinner, c).?.angle);
    w.destroy(b);
    try std.testing.expectEqual(@as(u32, 1), tally.destroyed);
    try std.testing.expect(!w.isAlive(b));
    w.destroy(a);
    try std.testing.expectEqual(@as(u32, 2), tally.destroyed);
}

test "ecs: GameObject add and destroy are deferred to the sync" {
    var w = try newWorld(0);
    defer w.deinit();
    w.registerScript(Burner);
    const e = w.spawn(.{ Burner{}, Counter{ .n = 1 } });
    const f = w.spawn(.{Counter{ .n = 2 }});
    w.runPhase(.update, 0.1);
    try std.testing.expect(!w.isAlive(e));
    try std.testing.expect(w.isAlive(f));
    try std.testing.expectEqual(@as(usize, 1), w.entityCount());
}

test "ecs: an entity handle survives a round trip through its bits" {
    var w = try newWorld(0);
    defer w.deinit();
    const e = w.spawn(.{Counter{ .n = 5 }});
    try std.testing.expectEqual(@sizeOf(Entity), @sizeOf(@TypeOf(e.toBits())));
    try std.testing.expect(Entity.fromBits(e.toBits()).eql(e));
}

test "ecs: a component with an update method of another signature is not a script" {
    const Ticker = struct {
        n: u32 = 0,
        pub fn update(self: *@This(), dt: f32) void {
            _ = dt;
            self.n += 1;
        }
    };
    const Spin = struct {
        n: u32 = 0,
        pub fn update(self: *@This()) void {
            self.n += 1;
        }
    };
    try std.testing.expect(!ecs_script.hasHooks(Ticker));
    try std.testing.expect(ecs_script.hasHooks(Spin));
    var w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer w.deinit();
    const a = w.spawn(.{Ticker{}});
    const b = w.spawn(.{Spin{}});
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(u32, 0), w.get(Ticker, a).?.n);
    try std.testing.expectEqual(@as(u32, 1), w.get(Spin, b).?.n);
}

test "ecs: making a world does not send the clock back" {
    var a = try newWorld(0);
    defer a.deinit();
    const before = stm.now();
    var b = try newWorld(0);
    defer b.deinit();
    try std.testing.expect(stm.now() >= before);
}

test "ecs: a world takes the default worker count unless the game sets one" {
    var auto = try World.init(.{ .gpa = alloc, .link = null });
    defer auto.deinit();
    const cpus: u32 = @intCast(try std.Thread.getCpuCount());
    try std.testing.expectEqual(ecs.defaultWorkers(), auto.workerCount());
    try std.testing.expect(auto.workerCount() < cpus or cpus == 1);
    var fixed = try newWorld(2);
    defer fixed.deinit();
    try std.testing.expectEqual(@as(u32, 2), fixed.workerCount());
}

const HookLog = struct {
    text: [8]u8 = undefined,
    n: usize = 0,
    alpha: f32 = -1,
};

const HookTap = struct {
    log: *HookLog,

    fn a(w: *World, alpha: f32) void {
        const log = w.resource(HookTap).?.log;
        log.text[log.n] = 'a';
        log.n += 1;
        log.alpha = alpha;
    }

    fn b(w: *World, _: f32) void {
        const log = w.resource(HookTap).?.log;
        log.text[log.n] = 'b';
        log.n += 1;
    }
};

test "ecs: render hooks run once each, in registration order, with the alpha, and stop with their world" {
    var hooks: HookLog = .{};
    var list: ecs.RunLink = .{ .gpa = alloc };
    defer list.deinit();
    var w = try World.init(.{ .gpa = alloc, .threads = 0, .link = &list });
    w.insertResource(HookTap{ .log = &hooks });
    list.run(0.25);
    try std.testing.expectEqual(@as(usize, 0), hooks.n);
    w.addRenderHook(.draw, HookTap.b);
    w.addRenderHook(.draw, HookTap.a);
    w.addRenderHook(.draw, HookTap.b);
    list.run(0.25);
    try std.testing.expectEqualStrings("ba", hooks.text[0..hooks.n]);
    try std.testing.expectEqual(@as(f32, 0.25), hooks.alpha);
    w.deinit();
    list.run(1);
    try std.testing.expectEqual(@as(usize, 2), hooks.n);
}

test "ecs: a render list draws the worlds that named it, in the order of their first hook, and no others" {
    var hooks: HookLog = .{};
    var list: ecs.RunLink = .{ .gpa = alloc };
    defer list.deinit();
    var first = try World.init(.{ .gpa = alloc, .threads = 0, .link = &list });
    defer first.deinit();
    var second = try World.init(.{ .gpa = alloc, .threads = 0, .link = &list });
    defer second.deinit();
    var undrawn = try newWorld(0);
    defer undrawn.deinit();
    first.insertResource(HookTap{ .log = &hooks });
    second.insertResource(HookTap{ .log = &hooks });
    undrawn.insertResource(HookTap{ .log = &hooks });
    second.addRenderHook(.draw, HookTap.b);
    undrawn.addRenderHook(.draw, HookTap.b);
    first.addRenderHook(.draw, HookTap.a);
    list.run(0);
    try std.testing.expectEqualStrings("ba", hooks.text[0..hooks.n]);
    undrawn.runRenderHooks(0);
    try std.testing.expectEqualStrings("bab", hooks.text[0..hooks.n]);
}

test "ecs: a world that has render hooks reports being moved" {
    var w = try newWorld(0);
    w.addRenderHook(.draw, HookTap.b);
    try w.checkRenderHooksAddress();
    const copy = w;
    try std.testing.expectError(error.WorldMoved, copy.checkRenderHooksAddress());
    try w.checkRenderHooksAddress();
    w.deinit();
}

const RunLog = struct {
    items: [16]u8 = undefined,
    n: usize = 0,

    fn push(l: *RunLog, c: u8) void {
        l.items[l.n] = c;
        l.n += 1;
    }

    fn text(l: *const RunLog) []const u8 {
        return l.items[0..l.n];
    }
};

fn logP(w: *World) void {
    w.resource(RunLog).?.push('p');
}
fn logG(w: *World) void {
    w.resource(RunLog).?.push('g');
}
fn logC(w: *World) void {
    w.resource(RunLog).?.push('c');
}
fn logV(w: *World) void {
    w.resource(RunLog).?.push('v');
}

fn declareOrder(w: *World) void {
    w.configureSet(.update, .camera, .{ .after = &.{ .physics, .game }, .before = &.{.view} });
}

test "ecs: system sets run in the declared order whatever order the systems were added in" {
    const adds = [_][4]u8{ "pgcv".*, "vcgp".*, "cvpg".*, "gcpv".* };
    for (adds) |order| {
        var w = try newWorld(0);
        defer w.deinit();
        w.insertResource(RunLog{});
        for (order) |c| switch (c) {
            'p' => w.addSystemIn(.update, .physics, "test.physics", logP),
            'g' => w.addSystem(.update, logG),
            'c' => {
                declareOrder(&w);
                w.addSystemIn(.update, .camera, "test.camera", logC);
            },
            'v' => w.addSystemIn(.update, .view, "test.view", logV),
            else => unreachable,
        };
        w.runPhase(.update, 0.01);
        const text = w.resource(RunLog).?.text();
        try std.testing.expect(std.mem.findScalar(u8, text, 'c').? > std.mem.findScalar(u8, text, 'p').?);
        try std.testing.expect(std.mem.findScalar(u8, text, 'c').? > std.mem.findScalar(u8, text, 'g').?);
        try std.testing.expect(std.mem.findScalar(u8, text, 'v').? > std.mem.findScalar(u8, text, 'c').?);
    }
}

test "ecs: systems of sets with no declared order keep the order they were added in" {
    var w = try newWorld(0);
    defer w.deinit();
    w.insertResource(RunLog{});
    w.addSystemIn(.update, .view, "test.view", logV);
    w.addSystem(.update, logG);
    w.addSystemIn(.update, .physics, "test.physics", logP);
    w.runPhase(.update, 0.01);
    try std.testing.expectEqualStrings("vgp", w.resource(RunLog).?.text());
}

test "ecs: render hooks run by stage, and in the order they were added within a stage" {
    var hooks: HookLog = .{};
    var w = try newWorld(0);
    w.insertResource(HookTap{ .log = &hooks });
    w.addRenderHook(.draw, HookTap.b);
    w.addRenderHook(.views, HookTap.a);
    w.runRenderHooks(0);
    try std.testing.expectEqualStrings("ab", hooks.text[0..hooks.n]);
    w.deinit();
}

const Placed = struct {
    pub const CreateArgs = struct { value: u32 };

    self_addr: usize,
    value: u32,

    pub fn create(o: struct { slot: *Placed, args: CreateArgs }) void {
        o.slot.* = .{ .self_addr = @intFromPtr(o.slot), .value = o.args.value };
    }
};

test "ecs: insertCreate builds a resource where the world keeps it" {
    var w = try newWorld(1);
    defer w.deinit();
    w.insertCreate(Placed, .{ .value = 7 });
    const first = w.resource(Placed).?;
    try std.testing.expectEqual(@intFromPtr(first), first.self_addr);
    try std.testing.expectEqual(@as(u32, 7), first.value);
    w.insertCreate(Placed, .{ .value = 9 });
    const again = w.resource(Placed).?;
    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(@intFromPtr(again), again.self_addr);
    try std.testing.expectEqual(@as(u32, 9), again.value);
}

const Runs = struct { edit: u32 = 0, game: u32 = 0, dt_in_edit: f32 = -1, edit_mode_seen: bool = false };

fn editCounted(runs: ecs.ResMut(Runs), time: Res(ecs.Time), mode: Res(ecs.EditMode)) void {
    runs.ptr.edit += 1;
    if (mode.ptr.on) {
        runs.ptr.dt_in_edit = time.ptr.dt;
        runs.ptr.edit_mode_seen = true;
    }
}

fn gameCounted(runs: ecs.ResMut(Runs)) void {
    runs.ptr.game += 1;
}

test "ecs: updateEdit runs only the systems added with edit, with a dt of 0 and EditMode on, and update runs them all with EditMode off" {
    var w = try newWorld(0);
    defer w.deinit();
    w.insertResource(Runs{});
    w.addSystemWith(.update, .{ .name = "edit", .edit = true }, editCounted);
    w.addSystem(.update, gameCounted);
    w.pause(&.{.game});

    w.updateEdit(0.25);
    w.updateEdit(0.25);
    const runs = w.resource(Runs).?;
    try std.testing.expectEqual(@as(u32, 2), runs.edit);
    try std.testing.expectEqual(@as(u32, 0), runs.game);
    try std.testing.expect(runs.edit_mode_seen);
    try std.testing.expectEqual(@as(f32, 0), runs.dt_in_edit);
    try std.testing.expectEqual(@as(f64, 0), w.time().elapsed);
    try std.testing.expectEqual(@as(f64, 0.5), w.time().real_elapsed);

    w.unpause();
    w.update(0.5);
    try std.testing.expectEqual(@as(u32, 3), runs.edit);
    try std.testing.expectEqual(@as(u32, 1), runs.game);
    try std.testing.expect(!w.resource(ecs.EditMode).?.on);
}

test "ecs: World.editing is true in the edit update and in an update of a world whose run is being edited, where EditMode stays off, and false once the run is not edited" {
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .editing = true };
    defer link.deinit();
    var w = try World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = &link });
    defer w.deinit();
    try std.testing.expect(w.editing());

    w.update(0.5);
    try std.testing.expect(w.editing());
    try std.testing.expect(!w.resource(ecs.EditMode).?.on);

    link.editing = false;
    try std.testing.expect(!w.editing());
    w.updateEdit(0.5);
    try std.testing.expect(w.editing());
    w.update(0.5);
    try std.testing.expect(!w.editing());

    var alone = try newWorld(0);
    defer alone.deinit();
    try std.testing.expect(!alone.editing());
}
