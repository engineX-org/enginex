const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;

// ANCHOR: world
const Position = struct { x: f32 = 0, y: f32 = 0 };
const Velocity = struct { x: f32 = 0, y: f32 = 0 };
const Frozen = struct {};
const Time = struct { scale: f32 = 1 };

fn move(q: ecs.Query(.{ *Position, Velocity, ecs.Without(Frozen) }), time: ecs.Res(Time)) void {
    q.eachCtx(time.get().scale, struct {
        fn f(k: f32, p: *Position, v: Velocity) void {
            p.x += v.x * k;
            p.y += v.y * k;
        }
    }.f);
}

fn makeWorld(gpa: std.mem.Allocator) !ecs.World {
    var world = try ecs.World.init(.{ .gpa = gpa, .link = null });
    world.insertResource(Time{});
    world.addSystem(.update, move);
    return world;
}
// ANCHOR_END: world

// ANCHOR: commands
const Health = struct { hp: i32 };

fn reap(q: ecs.Query(.{Health})) void {
    q.each(struct {
        fn f(ent: ecs.Entity, h: Health, c: *ecs.Commands) void {
            if (h.hp <= 0) c.destroy(ent);
        }
    }.f);
}
// ANCHOR_END: commands

// ANCHOR: pending
const Turret = struct { range: f32 = 200 };
const Barrel = struct { length: f32 = 12 };
const Wave = struct { turrets: u32 = 2 };

fn buildTurrets(wave: ecs.ResMut(Wave), cmd: *ecs.Commands) void {
    while (wave.get().turrets > 0) : (wave.get().turrets -= 1) {
        const turret = cmd.spawn(.{Turret{}});
        _ = turret.spawnChild(.{Barrel{}});
        if (wave.get().turrets == 1) turret.add(Health{ .hp = 5 });
    }
}
// ANCHOR_END: pending

// ANCHOR: exclusive
const Level = struct { built: bool = false };

fn buildLevel(world: *ecs.World) void {
    const level = world.resource(Level).?;
    if (level.built) return;
    level.built = true;
    const gate = world.spawn(.{Health{ .hp = 20 }});
    world.add(gate, Frozen{});
}
// ANCHOR_END: exclusive

// ANCHOR: script
const Bumped = struct { at: f32 };

const Bouncer = struct {
    speed: f32 = 2,
    wall: f32 = 10,

    pub fn update(b: *Bouncer, go: ecs.GameObject) void {
        const at = go.pos2D();
        go.setPos2D(.{ .x = at.x + b.speed, .y = at.y });
        if (at.x + b.speed < b.wall) return;
        b.speed = -b.speed;
        go.sendEvent(Bumped, .{ .at = at.x });
        const dust = go.spawn(.{e.transform.Transform2D{ .pos = at }});
        dust.add(Frozen{});
    }
};
// ANCHOR_END: script

// ANCHOR: events
const Coin = struct { value: u32 = 5 };
const Picked = struct { value: u32 };
const Wallet = struct { total: u32 = 0 };

fn pickCoins(q: ecs.Query(.{Coin}), out: ecs.EventWriter(Picked), cmd: *ecs.Commands) void {
    var it = q.chunks();
    while (it.next()) |ch| for (ch.entities(), ch.slice(Coin)) |ent, coin| {
        out.send(.{ .value = coin.value });
        cmd.destroy(ent);
    };
}

fn fillWallet(in: ecs.EventReader(Picked), wallet: ecs.ResMut(Wallet)) void {
    for (in.read()) |p| wallet.get().total += p.value;
}

fn installCoins(world: *ecs.World) void {
    world.addEvents(Picked);
    world.insertResource(Wallet{});
    world.addSystem(.update, pickCoins);
    world.addSystem(.update, fillWallet);
}
// ANCHOR_END: events

const Order = struct { seen: [2]u8 = .{ 0, 0 }, n: usize = 0 };

// ANCHOR: sets
fn followCamera(order: ecs.ResMut(Order)) void {
    const o = order.get();
    o.seen[o.n] = 'c';
    o.n += 1;
}

fn physicsStep(order: ecs.ResMut(Order)) void {
    const o = order.get();
    o.seen[o.n] = 'p';
    o.n += 1;
}

fn installMine(world: *ecs.World) void {
    world.addSystemIn(.update, .camera, "mine.camera", followCamera);
    world.addSystemIn(.update, .physics, "mine.physics", physicsStep);
    world.configureSet(.update, .camera, .{ .after = &.{.physics} });
}
// ANCHOR_END: sets

const Rock = struct {};
const Pebble = struct {};

// ANCHOR: edit
fn scatterPebbles(world: *ecs.World) void {
    const rocks = world.query(.{Rock}).count();
    if (world.query(.{Pebble}).count() == rocks * 3) return;
    var cmd = world.commands();
    var old = world.query(.{Pebble}).chunks();
    while (old.next()) |ch| {
        for (ch.entities()) |pebble| cmd.destroy(pebble);
    }
    for (0..rocks * 3) |_| _ = cmd.spawn(.{Pebble{}});
}

fn installPebbles(world: *ecs.World) void {
    world.addSystemWith(.update, .{ .name = "mine.pebbles", .edit = true }, scatterPebbles);
}
// ANCHOR_END: edit

test "ecs: an edit system generates its entities in the editor's edit update, and does not make them twice" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    installPebbles(&world);
    _ = world.spawn(.{Rock{}});
    _ = world.spawn(.{Rock{}});
    world.updateEdit(1.0 / 60.0);
    world.updateEdit(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 6), world.query(.{Pebble}).count());
    try std.testing.expect(world.resource(ecs.EditMode).?.on);
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 6), world.query(.{Pebble}).count());
    try std.testing.expect(!world.resource(ecs.EditMode).?.on);
}

test "ecs: a system moves what matches its query" {
    var world = try makeWorld(std.testing.allocator);
    defer world.deinit();
    const a = world.spawn(.{ Position{}, Velocity{ .x = 1 } });
    const b = world.spawn(.{ Position{}, Velocity{ .x = 1 }, Frozen{} });
    world.resource(Time).?.scale = 2;
    world.update(1.0 / 60.0);
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 4), world.get(Position, a).?.x);
    try std.testing.expectEqual(@as(f32, 0), world.get(Position, b).?.x);
}

test "ecs: commands apply after the phase" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    world.addSystem(.update, reap);
    const dead = world.spawn(.{Health{ .hp = 0 }});
    const alive = world.spawn(.{Health{ .hp = 3 }});
    world.update(1.0 / 60.0);
    try std.testing.expect(!world.isAlive(dead));
    try std.testing.expect(world.isAlive(alive));
}

test "ecs: a system spawns entities and their children through Commands; the children name their parents" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = null });
    defer world.deinit();
    world.insertResource(Wave{});
    world.addSystem(.update, buildTurrets);
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 2), world.query(.{Turret}).count());
    try std.testing.expectEqual(@as(usize, 1), world.query(.{ Turret, Health }).count());
    var it = world.query(.{ Barrel, e.transform.ChildOf }).chunks();
    while (it.next()) |ch| for (ch.slice(e.transform.ChildOf)) |c| {
        try std.testing.expect(world.has(Turret, c.parent));
    };
}

test "ecs: an exclusive system spawns and adds directly" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = null });
    defer world.deinit();
    world.insertResource(Level{});
    world.addSystem(.update, buildLevel);
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 1), world.query(.{ Health, Frozen }).count());
}

test "ecs: a script moves its entity, sends an event and spawns through its GameObject" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    world.addEvents(Bumped);
    var cursor: ecs.Events(Bumped).Cursor = .{};
    const ball = world.spawn(.{ e.transform.Transform2D{}, Bouncer{} });
    for (0..5) |_| world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 10), world.get(e.transform.Transform2D, ball).?.pos.x);
    try std.testing.expectEqual(@as(usize, 1), world.resource(ecs.Events(Bumped)).?.read(&cursor).len);
    try std.testing.expectEqual(@as(usize, 1), world.query(.{Frozen}).count());
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 8), world.get(e.transform.Transform2D, ball).?.pos.x);
}

test "ecs: a system reads the events a system before it sent in the same tick, each once" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    installCoins(&world);
    _ = world.spawn(.{Coin{}});
    _ = world.spawn(.{Coin{ .value = 2 }});
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(u32, 7), world.resource(Wallet).?.total);
    try std.testing.expectEqual(@as(usize, 0), world.query(.{Coin}).count());
    world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(u32, 7), world.resource(Wallet).?.total);
}

test "ecs: sets order systems whatever order they were added in" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    world.insertResource(Order{});
    installMine(&world);
    world.update(1.0 / 60.0);
    try std.testing.expectEqualSlices(u8, "pc", &world.resource(Order).?.seen);
}

test "ecs: an entity handle is 20 bits of index and 12 of generation" {
    try std.testing.expectEqual(@as(usize, 32), @bitSizeOf(ecs.Entity));
    try std.testing.expectEqual(@as(ecs.Entity.Index, 1048574), ecs.Entity.max_index);
    try std.testing.expectEqual(@as(usize, 256 * 1024), ecs.config.chunk_size);
    try std.testing.expectEqual(@as(usize, 16 * 1024), ecs.config.work_unit);
}
