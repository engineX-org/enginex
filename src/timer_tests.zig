const ecs = @import("ecs/ecs.zig");
const log = @import("log.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const timer = @import("timer.zig");

const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;
const Entity = ecs.Entity;

const Rig = struct { f: f32 = 0 };

const Fx = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: ?scene.LoadResult = null,
    tick: u32 = 0,
    cursor: ecs.Events(timer.Fired).Cursor = .{},
    last: []const timer.Fired = &.{},

    fn create(o: struct { gpa: std.mem.Allocator, text: ?[:0]const u8 = null }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.reg = scene.Registry.init(.{Rig} ++ timer.components);
        f.* = .{ .reg = f.reg, .world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null }), .prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &f.reg, .source = scene.Source.none }) };
        timer.install(&f.world);
        if (o.text) |t| {
            var diag: scene.Diag = .{};
            f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", t, .{ .diag = &diag }) catch |err| {
                log.err("{s}\n", .{diag.message()});
                return err;
            };
        }
        return f;
    }

    fn destroy(f: *Fx) void {
        if (f.loaded) |*l| l.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        alloc.destroy(f);
    }

    fn timers(f: *Fx) *timer.Timers {
        return f.world.resource(timer.Timers).?;
    }

    fn stepScaled(f: *Fx, scaled: f32) void {
        f.world.updateScaled(scaled, dt);
        f.last = f.world.resource(ecs.Events(timer.Fired)).?.read(&f.cursor);
        f.tick += 1;
    }

    fn step(f: *Fx) void {
        f.stepScaled(dt);
    }

    fn saved(f: *Fx) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        try scene.save(&f.world, &f.prefabs, &out.writer, .{});
        return out.toOwnedSlice();
    }
};

fn firedWith(events: []const timer.Fired, tag: u32) usize {
    var n: usize = 0;
    for (events) |ev| n += @intFromBool(ev.tag == tag);
    return n;
}

test "timer: a timer fires once, on the tick its time ends, with its tag, and its entity goes" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const id = f.timers().after(.{ .seconds = 0.5, .tag = 7 });
    var fired_tick: u32 = 0;
    var fired: usize = 0;
    while (f.tick < 120) {
        f.step();
        for (f.last) |ev| {
            fired += 1;
            fired_tick = f.tick;
            try std.testing.expectEqual(@as(u32, 7), ev.tag);
            try std.testing.expectEqual(id, ev.id);
            try std.testing.expectEqual(@as(u32, 1), ev.count);
            try std.testing.expect(ev.last);
        }
    }
    try std.testing.expectEqual(@as(u32, 30), fired_tick);
    try std.testing.expectEqual(@as(usize, 1), fired);
    try std.testing.expectEqual(@as(usize, 0), f.world.query(.{timer.Timer}).count());
    try std.testing.expectEqual(@as(u32, 0), f.world.alive);
}

test "timer: a repeating timer fires once per interval, the number of times it was given, without drift" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    _ = f.timers().after(.{ .seconds = 0.25, .times = 3, .tag = 1 });
    var ticks: [4]u32 = @splat(0);
    var n: usize = 0;
    while (f.tick < 120) {
        f.step();
        for (f.last) |ev| {
            try std.testing.expectEqual(@as(u32, @intCast(n + 1)), ev.count);
            try std.testing.expectEqual(n == 2, ev.last);
            if (n < ticks.len) ticks[n] = f.tick;
            n += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqualSlices(u32, &.{ 15, 30, 45 }, ticks[0..3]);
}

test "timer: a timer of 0 times fires until it is cancelled, and a tick longer than the interval fires it more than once" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const id = f.timers().after(.{ .seconds = 0.1, .times = 0 });
    var n: usize = 0;
    for (0..60) |_| {
        f.step();
        n += f.last.len;
    }
    try std.testing.expectEqual(@as(usize, 10), n);
    f.stepScaled(0.25);
    try std.testing.expectEqual(@as(usize, 2), f.last.len);
    f.timers().cancel(id);
    for (0..60) |_| {
        f.step();
        try std.testing.expectEqual(@as(usize, 0), f.last.len);
    }
    try std.testing.expectEqual(@as(usize, 0), f.world.query(.{timer.Timer}).count());
}

test "timer: a cancelled timer never fires, and cancelling one that has fired changes nothing" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const slow = f.timers().after(.{ .seconds = 0.5, .tag = 1 });
    const quick = f.timers().after(.{ .seconds = 0.1, .tag = 2 });
    var quick_fired: usize = 0;
    for (0..10) |_| {
        f.step();
        quick_fired += firedWith(f.last, 2);
    }
    f.timers().cancel(slow);
    var slow_fired: usize = 0;
    for (0..120) |_| {
        f.step();
        slow_fired += firedWith(f.last, 1);
    }
    try std.testing.expectEqual(@as(usize, 0), slow_fired);
    try std.testing.expectEqual(@as(usize, 1), quick_fired);
    f.timers().cancel(quick);
    f.step();
    try std.testing.expectEqual(@as(usize, 0), f.last.len);
}

test "timer: a timer cancelled in the tick it was made does not fire" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const id = f.timers().after(.{ .seconds = 0.05 });
    f.timers().cancel(id);
    for (0..60) |_| {
        f.step();
        try std.testing.expectEqual(@as(usize, 0), f.last.len);
    }
}

test "timer: an unscaled timer fires under a time scale of 0 and in a paused world, a scaled one waits" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    _ = f.timers().after(.{ .seconds = 0.25, .tag = 1 });
    _ = f.timers().after(.{ .seconds = 0.25, .tag = 2, .clock = .unscaled });
    _ = f.timers().after(.{ .seconds = 0.5, .tag = 3, .clock = .unscaled });
    var scaled: usize = 0;
    var real: usize = 0;
    for (0..20) |_| {
        f.stepScaled(0);
        scaled += firedWith(f.last, 1);
        real += firedWith(f.last, 2);
    }
    try std.testing.expectEqual(@as(usize, 0), scaled);
    try std.testing.expectEqual(@as(usize, 1), real);
    f.world.pause(&.{});
    var late: usize = 0;
    for (0..20) |_| {
        f.step();
        scaled += firedWith(f.last, 1);
        late += firedWith(f.last, 3);
    }
    try std.testing.expectEqual(@as(usize, 0), scaled);
    try std.testing.expectEqual(@as(usize, 1), late);
    f.world.unpause();
    for (0..15) |_| {
        f.step();
        scaled += firedWith(f.last, 1);
    }
    try std.testing.expectEqual(@as(usize, 1), scaled);
}

test "timer: a timer made by a system before or after the step, or by the game between ticks, fires on the tick its time says" {
    const Maker = struct {
        made: bool = false,

        fn make(timers: ecs.ResMut(timer.Timers), m: ecs.ResMut(@This())) void {
            if (m.get().made) return;
            m.get().made = true;
            _ = timers.get().after(.{ .seconds = 0.5 });
        }
    };
    for ([_]ecs.Set{ .time, .game }) |set| {
        var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
        defer w.deinit();
        w.insertResource(Maker{});
        if (set == .time) w.addSystemIn(.update, .time, "test.make", Maker.make) else w.addSystem(.update, Maker.make);
        timer.install(&w);
        var cursor: ecs.Events(timer.Fired).Cursor = .{};
        var fired: u32 = 0;
        for (1..61) |tick| {
            w.update(dt);
            if (w.resource(ecs.Events(timer.Fired)).?.read(&cursor).len > 0) fired = @intCast(tick);
        }
        try std.testing.expectEqual(@as(u32, 30), fired);
    }

    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    for (0..5) |_| f.step();
    _ = f.timers().after(.{ .seconds = 0.5 });
    const made = f.tick;
    var fired: u32 = 0;
    while (f.tick < made + 60) {
        f.step();
        if (f.last.len > 0) fired = f.tick - made;
    }
    try std.testing.expectEqual(@as(u32, 30), fired);
}

const timer_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .components = .{
    \\                .Timer = .{ .seconds = 0.5, .tag = 9, .id = 3, .elapsed = 0.25, .own_entity = true },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .components = .{
    \\                .Rig = .{},
    \\                .Timer = .{ .seconds = 0.5, .tag = 8 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "timer: a timer in a scene round trips with its state, fires after a load, and a timer on another entity leaves it" {
    var f = try Fx.create(.{ .gpa = alloc, .text = timer_scene });
    defer f.destroy();
    const again = try f.saved();
    defer alloc.free(again);
    try std.testing.expectEqualStrings(timer_scene, again);
    const own = f.loaded.?.find(1).?;
    const rig = f.loaded.?.find(2).?;
    var nine: u32 = 0;
    var eight: u32 = 0;
    while (f.tick < 60) {
        f.step();
        if (firedWith(f.last, 9) > 0) nine = f.tick;
        if (firedWith(f.last, 8) > 0) eight = f.tick;
    }
    try std.testing.expectEqual(@as(u32, 15), nine);
    try std.testing.expectEqual(@as(u32, 30), eight);
    try std.testing.expect(!f.world.isAlive(own));
    try std.testing.expect(f.world.isAlive(rig));
    try std.testing.expect(!f.world.has(timer.Timer, rig));
}

const two_timers_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Timer = .{ .seconds = 0.5, .tag = 1 } } },
    \\        .{ .id = 2, .components = .{ .Timer = .{ .seconds = 0.5, .tag = 2 } } },
    \\    },
    \\}
    \\
;

test "timer: timers loaded from a scene get distinct ids, so one can be cancelled and the other fires" {
    var f = try Fx.create(.{ .gpa = alloc, .text = two_timers_scene });
    defer f.destroy();
    f.step();
    const a = f.world.get(timer.Timer, f.loaded.?.find(1).?).?.id;
    const b = f.world.get(timer.Timer, f.loaded.?.find(2).?).?.id;
    try std.testing.expect(a != 0 and b != 0 and a != b);
    f.timers().cancel(a);
    var tags: [2]u32 = .{ 0, 0 };
    var n: usize = 0;
    for (0..60) |_| {
        f.step();
        for (f.last) |ev| {
            if (n < 2) tags[n] = ev.tag;
            n += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expectEqual(@as(u32, 2), tags[0]);
}

const Watch = struct {
    id: u32 = 0,
    most: u32 = 0,
    ticks: u32 = 0,

    fn look(watch: ecs.ResMut(Watch), timers: ecs.Res(timer.Timers)) void {
        const n = timers.get().firedCount(watch.get().id) orelse return;
        watch.get().most = @max(watch.get().most, n);
        watch.get().ticks += 1;
    }
};

test "timer: a timer made with send off sends no Fired; a system after the step reads how often it fired, on each tick until the one it ends in" {
    var f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    f.world.insertResource(Watch{});
    f.world.addSystemIn(.update, .game, "look", Watch.look);
    f.world.resource(Watch).?.id = f.timers().after(.{ .seconds = 0.25, .times = 2, .tag = 1, .send = false });
    _ = f.timers().after(.{ .seconds = 0.25, .tag = 2 });
    var quiet: usize = 0;
    var loud: usize = 0;
    for (0..60) |_| {
        f.step();
        quiet += firedWith(f.last, 1);
        loud += firedWith(f.last, 2);
    }
    try std.testing.expectEqual(@as(usize, 0), quiet);
    try std.testing.expectEqual(@as(usize, 1), loud);
    try std.testing.expectEqual(@as(u32, 2), f.world.resource(Watch).?.most);
    try std.testing.expectEqual(@as(u32, 30), f.world.resource(Watch).?.ticks);
    try std.testing.expectEqual(@as(usize, 0), f.world.query(.{timer.Timer}).count());
    try std.testing.expectEqual(@as(?u32, null), f.timers().firedCount(f.world.resource(Watch).?.id));
}
