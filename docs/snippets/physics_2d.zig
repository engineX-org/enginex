const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const physics2d = e.physics2d;
const Transform2D = physics2d.Transform2D;
const Body2D = physics2d.Body2D;
const CharacterState2D = physics2d.CharacterState2D;

// ANCHOR: layers
const Layer = enum { world, player, enemy, hazard, trigger };
const L = physics2d.Layers(Layer);

fn installPhysics(world: *e.ecs.World) void {
    var m = L.Matrix.none();
    m.collide(.player, .world);
    m.collide(.player, .trigger);
    physics2d.install(world, .{ .layers = m });
}
// ANCHOR_END: layers

// ANCHOR: script
const Hero = struct {
    coins: u32 = 0,

    pub fn onTriggerEnter(self: *Hero, go: e.ecs.GameObject, other: e.ecs.GameObject) void {
        _ = go;
        _ = other;
        self.coins += 1;
    }
};
// ANCHOR_END: script

// ANCHOR: spawn
fn spawnLevel(world: *e.ecs.World) e.ecs.Entity {
    _ = world.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 100 } },
        Body2D{ .kind = .static },
        L.Collider2D{ .shape = .{ .box = .{ .x = 400, .y = 10 } }, .layer = .world },
    });
    _ = world.spawn(.{
        Transform2D{ .pos = .{ .x = 60, .y = 70 } },
        Body2D{ .kind = .static },
        L.Collider2D{ .shape = .{ .circle = 10 }, .layer = .trigger, .is_trigger = true },
    });
    return world.spawn(.{
        Transform2D{},
        Body2D{ .kind = .character },
        CharacterState2D{},
        L.Collider2D{ .shape = .{ .capsule = .{ .a = .{ .y = -10 }, .b = .{ .y = 10 }, .radius = 8 } }, .offset = .{ .y = -18 }, .layer = .player },
        Hero{},
    });
}
// ANCHOR_END: spawn

// ANCHOR: queries
fn groundBelow(world: *e.ecs.World, hero: e.ecs.Entity, from: e.math.Vec2) ?physics2d.Hit {
    return physics2d.raycast(world, from, from.add(.{ .y = 500 }), L.mask(&.{.world}), .{ .ignore = hero });
}

fn touching(world: *e.ecs.World, at: e.math.Vec2, out: []e.ecs.Entity) usize {
    return physics2d.overlap(.{ .w = world, .shape = .{ .circle = 12 }, .pos = at, .rot = 0, .mask = L.mask(&.{.trigger}).withTriggers(), .out = out });
}
// ANCHOR_END: queries

// ANCHOR: box2d
fn keepAwake(world: *e.ecs.World) void {
    const phys = world.resource(physics2d.Physics2D).?;
    e.b2.b2World_EnableSleeping(phys.id, false);
}

fn boxCount(world: *e.ecs.World) i32 {
    return e.b2.b2World_GetCounters(world.resource(physics2d.Physics2D).?.id).bodyCount;
}
// ANCHOR_END: box2d

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        installPhysics(ctx.world);
    }
};

const empty_scene = ".{ .version = 1, .entities = .{} }";

test "2d physics: a character lands on the floor, walks into a trigger and the queries find both" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "physics-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnLevel(w);
    for (0..60) |_| {
        w.get(Body2D, hero).?.velocity = .{ .y = 300 };
        h.tick(1);
    }
    try std.testing.expect(w.get(CharacterState2D, hero).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 90), w.get(Transform2D, hero).?.pos.y, 2);
    try std.testing.expectEqual(@as(u32, 0), w.get(Hero, hero).?.coins);

    const hit = groundBelow(w, hero, .{ .y = 0 }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 90), hit.point.y, 0.5);

    for (0..30) |_| {
        w.get(Body2D, hero).?.velocity = .{ .x = 120, .y = 300 };
        h.tick(1);
    }
    try std.testing.expectEqual(@as(u32, 1), w.get(Hero, hero).?.coins);
    var out: [4]e.ecs.Entity = undefined;
    try std.testing.expectEqual(@as(usize, 1), touching(w, .{ .x = 60, .y = 70 }, &out));
}

test "2d physics: the Box2D world of the resource takes calls of the C API and holds a body for each Body2D" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "physics-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    keepAwake(w);
    try std.testing.expect(!e.b2.b2World_IsSleepingEnabled(w.resource(physics2d.Physics2D).?.id));
    _ = spawnLevel(w);
    h.tick(1);
    try std.testing.expectEqual(@as(i32, 3), boxCount(w));
}
