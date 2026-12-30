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
