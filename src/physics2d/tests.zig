//! Tests of the 2D physics layer, through the public API only: components in, `world.update`, components
//! and events out. Names start with "ecs:" so `zig build test-ecs` runs them too.
const b2 = @import("box2d");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const physics2d = @import("physics2d.zig");
const std = @import("std");
const stm = @import("sokol").time;

const World = ecs.World;
const Entity = ecs.Entity;
const GameObject = ecs.GameObject;
const Vec2 = m.Vec2;
const alloc = std.testing.allocator;

const Transform2D = physics2d.Transform2D;
const PrevTransform2D = physics2d.PrevTransform2D;
const Body2D = physics2d.Body2D;
const CharacterState2D = physics2d.CharacterState2D;
const ChildOf = physics2d.ChildOf;
const GlobalTransform2D = physics2d.GlobalTransform2D;

const Layer = enum { world, player, enemy, hazard, trigger };
const L = physics2d.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider2D;

const dt: f32 = 1.0 / 60.0;
const gravity: f32 = 900;

/// Counts every hook, and remembers the other entity of the last one.
const Rec = struct {
    collision_enter: u32 = 0,
    collision_exit: u32 = 0,
    trigger_enter: u32 = 0,
    trigger_exit: u32 = 0,
    last_other: Entity = Entity.null_entity,
    others: [8]Entity = @splat(Entity.null_entity),
    other_count: u32 = 0,

    pub fn onCollisionEnter(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.collision_enter += 1;
        self.note(other.entity());
    }
    pub fn onCollisionExit(self: *Rec, other: GameObject) void {
        self.collision_exit += 1;
        self.last_other = other.entity();
    }
    pub fn onTriggerEnter(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.trigger_enter += 1;
        self.note(other.entity());
    }
    pub fn onTriggerExit(self: *Rec, go: GameObject, other: GameObject) void {
        _ = go;
        self.trigger_exit += 1;
        self.last_other = other.entity();
    }
    fn note(self: *Rec, e: Entity) void {
        self.last_other = e;
        if (self.other_count < self.others.len) self.others[self.other_count] = e;
        self.other_count += 1;
    }
};

fn matrix(o: struct { player_enemy: bool }) L.Matrix {
    var mx = L.Matrix.none();
    mx.collide(.player, .world);
    mx.collide(.enemy, .world);
    mx.collide(.player, .hazard);
    mx.collide(.player, .trigger);
    mx.collide(.enemy, .trigger);
    if (o.player_enemy) mx.collide(.player, .enemy);
    return mx;
}

fn newWorld(threads: u32, mx: L.Matrix) !World {
    var w = try World.init(.{ .gpa = alloc, .threads = threads, .link = null });
    physics2d.install(&w, .{ .layers = mx });
    return w;
}

fn phys(w: *World) *physics2d.Physics2D {
    return w.resource(physics2d.Physics2D).?;
}

fn tick(w: *World, n: usize) void {
    for (0..n) |_| w.update(dt);
}

fn spawnStatic(o: struct { w: *World, x: f32, y: f32, hx: f32, hy: f32, layer: Layer }) Entity {
    return o.w.spawn(.{
        Transform2D{ .pos = .{ .x = o.x, .y = o.y } },
        Body2D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = o.hx, .y = o.hy } }, .layer = o.layer },
    });
}

fn spawnBox(w: *World, x: f32, y: f32, half: f32, layer: Layer) Entity {
    return w.spawn(.{
        Transform2D{ .pos = .{ .x = x, .y = y } },
        Body2D{ .kind = .dynamic },
        Collider{ .shape = .{ .box = .{ .x = half, .y = half } }, .layer = layer },
    });
}

/// A character 36 tall and 16 wide whose origin is the feet.
fn spawnHero(w: *World, x: f32, feet_y: f32, layer: Layer) Entity {
    return w.spawn(.{
        Transform2D{ .pos = .{ .x = x, .y = feet_y } },
        Body2D{ .kind = .character },
        CharacterState2D{},
        Collider{
            .shape = .{ .capsule = .{ .a = .{ .y = -10 }, .b = .{ .y = 10 }, .radius = 8 } },
            .offset = .{ .y = -18 },
            .layer = layer,
        },
    });
}

/// Gravity and a walking speed, as game code would apply them before the tick.
fn drive(w: *World, e: Entity, vx: f32) void {
    const b = w.get(Body2D, e).?;
    b.velocity.x = vx;
    b.velocity.y += gravity * dt;
}

fn pos(w: *World, e: Entity) Vec2 {
    return w.get(Transform2D, e).?.pos;
}

fn state(w: *World, e: Entity) CharacterState2D {
    return w.get(CharacterState2D, e).?.*;
}

// ---------------------------------------------------------------------------------- bodies

test "ecs: physics a dynamic box falls onto a static floor and rests on it" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world }); // top edge at y = 90
    const box = spawnBox(&w, 0, 0, 10, .player);
    tick(&w, 180);
    const p = pos(&w, box);
    try std.testing.expectApproxEqAbs(@as(f32, 80), p.y, 1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.x, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), w.get(Body2D, box).?.velocity.y, 1);
}

fn rawDynamicBox(w: *World, x: f32, user_data: ?*anyopaque) b2.b2BodyId {
    var bd = b2.b2DefaultBodyDef();
    bd.type = b2.b2_dynamicBody;
    bd.position = .{ .x = x, .y = 0 };
    bd.userData = user_data;
    const body = b2.b2CreateBody(phys(w).id, &bd);
    const sd = b2.b2DefaultShapeDef();
    const poly = b2.b2MakeBox(10, 10);
    _ = b2.b2CreatePolygonShape(body, &sd, &poly);
    return body;
}

test "ecs: physics raw Box2D bodies fall beside entity bodies whatever their user data" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    b2.b2World_SetGravity(phys(&w).id, .{ .x = 0, .y = gravity });
    const box = spawnBox(&w, 0, 0, 10, .player);
    const gone = spawnBox(&w, 300, 0, 10, .player);
    tick(&w, 1);
    w.destroy(gone);
    var mine: u32 = 7;
    const raw_null = rawDynamicBox(&w, 100, null);
    const raw_own = rawDynamicBox(&w, 200, &mine);
    const raw_like_entity = rawDynamicBox(&w, 300, @ptrFromInt(@as(usize, @intCast(box.toBits())) + 1));
    tick(&w, 30);
    try std.testing.expect(pos(&w, box).y > 10);
    try std.testing.expectApproxEqAbs(@as(f32, 0), pos(&w, box).x, 1);
    for ([_]b2.b2BodyId{ raw_null, raw_own, raw_like_entity }) |raw| {
        try std.testing.expect(b2.b2Body_GetPosition(raw).y > 10);
    }
    try std.testing.expectEqual(@as(?*anyopaque, &mine), b2.b2Body_GetUserData(raw_own));
    try std.testing.expectEqual(@as(?*anyopaque, null), b2.b2Body_GetUserData(raw_null));
}

test "ecs: physics a dynamic body keeps the rotation it is given and angles stay continuous" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    phys(&w).setGravity(.{});
    const e = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 0 }, .rot = 3.0 },
        Body2D{ .kind = .dynamic, .angular_velocity = 1.5 },
        Collider{ .shape = .{ .circle = 5 }, .layer = .player },
    });
    var prev = w.get(Transform2D, e).?.rot;
    for (0..120) |_| {
        w.update(dt);
        const r = w.get(Transform2D, e).?.rot;
        // Past pi the angle must keep growing instead of wrapping to -pi.
        try std.testing.expect(r > prev);
        prev = r;
    }
    try std.testing.expectApproxEqAbs(@as(f32, 3.0 + 1.5 * 2.0), prev, 0.05);
}

// ---------------------------------------------------------------------------------- characters

test "ecs: physics a character lands, walks into a wall and bumps a ceiling" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world }); // floor, top at y = 90
    _ = spawnStatic(.{ .w = &w, .x = 200, .y = 40, .hx = 10, .hy = 100, .layer = .world }); // wall, left face at x = 190
    _ = spawnStatic(.{ .w = &w, .x = -100, .y = 10, .hx = 40, .hy = 5, .layer = .world }); // ceiling, bottom face at y = 15, x -140..-60
    const hero = spawnHero(&w, 0, 50, .player);

    // Falls 40 px and lands.
    var landed = false;
    for (0..90) |_| {
        drive(&w, hero, 0);
        w.update(dt);
        landed = landed or state(&w, hero).on_floor;
    }
    try std.testing.expect(landed);
    try std.testing.expect(state(&w, hero).on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 90), pos(&w, hero).y, 2);
    try std.testing.expect(!state(&w, hero).on_wall);

    // Walks right until the wall stops it: x = 190 - radius.
    for (0..150) |_| {
        drive(&w, hero, 180);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_wall);
    try std.testing.expect(state(&w, hero).wall_normal.x < -0.7);
    try std.testing.expect(state(&w, hero).on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 182), pos(&w, hero).x, 1.5);
    try std.testing.expect(w.get(Body2D, hero).?.velocity.x == 0);

    // Walks left under the ceiling and jumps into it.
    for (0..220) |_| {
        drive(&w, hero, -180);
        w.update(dt);
        if (pos(&w, hero).x < -100) break;
    }
    var hit_ceiling = false;
    w.get(Body2D, hero).?.velocity.y = -500;
    for (0..30) |_| {
        drive(&w, hero, 0);
        w.update(dt);
        hit_ceiling = hit_ceiling or state(&w, hero).on_ceiling;
    }
    try std.testing.expect(hit_ceiling);
    // Head, 36 above the feet, stopped at the ceiling's bottom face: feet at 15 + 36.
    try std.testing.expect(pos(&w, hero).y >= 15 + 36 - 2);
}

test "ecs: physics a one-way platform lets a character up and holds it from above" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world }); // floor, top at y = 90
    const plat = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 20 } },
        Body2D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 100, .y = 3 } }, .layer = .world, .one_way = true }, // top at y = 17
    });
    _ = plat;
    const hero = spawnHero(&w, 0, 90, .player);
    for (0..10) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_floor);

    // Jump from below: 500 px/s with 900 px/s^2 rises 139 px, past the platform.
    w.get(Body2D, hero).?.velocity.y = -500;
    var min_feet: f32 = 1000;
    for (0..40) |_| {
        drive(&w, hero, 0);
        w.update(dt);
        min_feet = @min(min_feet, pos(&w, hero).y);
    }
    try std.testing.expect(min_feet < 17 - 20); // went through
    // And it comes down on top of it instead of falling back to the floor.
    for (0..80) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 17), pos(&w, hero).y, 2);
}

test "ecs: physics characters of a character body with a box collider move as a capsule" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const hero = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 60 } },
        Body2D{ .kind = .character },
        CharacterState2D{},
        Collider{ .shape = .{ .box = .{ .x = 8, .y = 16 } }, .offset = .{ .y = -16 }, .layer = .player },
    });
    for (0..90) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 90), pos(&w, hero).y, 2);
}

test "ecs: physics a character spawned without CharacterState2D gets one" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const hero = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 80 } },
        Body2D{ .kind = .character },
        Collider{ .shape = .{ .capsule = .{ .a = .{ .y = -10 }, .b = .{ .y = 10 }, .radius = 8 } }, .offset = .{ .y = -18 }, .layer = .player },
    });
    tick(&w, 2);
    try std.testing.expect(w.has(CharacterState2D, hero));
    for (0..30) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_floor);
}

// ---------------------------------------------------------------------------------- layers

fn stackedBoxes(player_enemy: bool) !f32 {
    var w = try newWorld(0, matrix(.{ .player_enemy = player_enemy }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    _ = spawnBox(&w, 0, 80, 10, .enemy);
    const player = spawnBox(&w, 0, 0, 10, .player);
    tick(&w, 200);
    return pos(&w, player).y;
}

test "ecs: physics layers decide whether dynamic bodies meet" {
    // Excluded pair: the player falls through the enemy and rests on the floor beside it.
    try std.testing.expectApproxEqAbs(@as(f32, 80), try stackedBoxes(false), 1.5);
    // Included pair: it rests on top of the enemy.
    try std.testing.expectApproxEqAbs(@as(f32, 60), try stackedBoxes(true), 2.0);
}

fn walkIntoEnemy(player_enemy: bool) !f32 {
    var w = try newWorld(0, matrix(.{ .player_enemy = player_enemy }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    _ = spawnStatic(.{ .w = &w, .x = 100, .y = 60, .hx = 10, .hy = 30, .layer = .enemy }); // spans x 90..110, y 30..90
    const hero = spawnHero(&w, 0, 90, .player);
    for (0..150) |_| {
        drive(&w, hero, 120);
        w.update(dt);
    }
    return pos(&w, hero).x;
}

test "ecs: physics layers decide whether a character is blocked" {
    try std.testing.expectApproxEqAbs(@as(f32, 82), try walkIntoEnemy(true), 1.5);
    try std.testing.expect(try walkIntoEnemy(false) > 200);
}

test "ecs: physics raycasts and overlaps respect the layer mask" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const floor = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const enemy = spawnStatic(.{ .w = &w, .x = 0, .y = 80, .hx = 10, .hy = 10, .layer = .enemy });
    const zone = w.spawn(.{
        Transform2D{ .pos = .{ .x = 50, .y = 80 } },
        Body2D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 10, .y = 10 } }, .layer = .trigger, .is_trigger = true },
    });
    tick(&w, 1);
    const across_from: Vec2 = .{ .x = -300, .y = 80 };
    const across_to: Vec2 = .{ .x = 300, .y = 80 };
    // The enemy only.
    const only_enemy = physics2d.raycast(&w, across_from, across_to, L.mask(&.{.enemy}), .{}).?;
    try std.testing.expect(only_enemy.entity.eql(enemy));
    try std.testing.expectApproxEqAbs(@as(f32, -10), only_enemy.point.x, 0.01);
    try std.testing.expect(only_enemy.normal.x < -0.99);
    // World only: the ray at y = 80 passes above the floor and misses the enemy.
    try std.testing.expect(physics2d.raycast(&w, across_from, across_to, L.mask(&.{.world}), .{}) == null);
    // Triggers are skipped unless asked for.
    try std.testing.expect(physics2d.raycast(&w, .{ .x = 30, .y = 80 }, .{ .x = 300, .y = 80 }, L.mask(&.{.trigger}), .{}) == null);
    const into_zone = physics2d.raycast(&w, .{ .x = 30, .y = 80 }, .{ .x = 300, .y = 80 }, L.mask(&.{.trigger}).withTriggers(), .{}).?;
    try std.testing.expect(into_zone.entity.eql(zone));
    // Straight down onto the floor.
    const down = physics2d.raycast(&w, .{ .x = 200, .y = 0 }, .{ .x = 200, .y = 200 }, L.mask(&.{ .world, .enemy }), .{}).?;
    try std.testing.expect(down.entity.eql(floor));
    try std.testing.expectApproxEqAbs(@as(f32, 90), down.point.y, 0.01);

    var out: [4]Entity = undefined;
    const n = physics2d.overlap(.{ .w = &w, .shape = .{ .box = .{ .x = 15, .y = 15 } }, .pos = .{ .x = 0, .y = 90 }, .rot = 0, .mask = L.mask(&.{ .world, .enemy }), .out = &out });
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expect(out[0].toBits() < out[1].toBits());
    const only_world = physics2d.overlap(.{ .w = &w, .shape = .{ .circle = 5 }, .pos = .{ .x = 0, .y = 90 }, .rot = 0, .mask = L.mask(&.{.world}), .out = &out });
    try std.testing.expectEqual(@as(usize, 1), only_world);
    try std.testing.expect(out[0].eql(floor));
    try std.testing.expectEqual(@as(usize, 0), physics2d.overlap(.{ .w = &w, .shape = .{ .circle = 5 }, .pos = .{ .x = 0, .y = -200 }, .rot = 0, .mask = L.mask(&.{ .world, .enemy }), .out = &out }));
}

fn contains(found: []const Entity, e: Entity) bool {
    for (found) |f| if (f.eql(e)) return true;
    return false;
}

test "ecs: physics overlap takes a rotated box, a capsule, a mask and an ignore" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const diag = spawnStatic(.{ .w = &w, .x = 30, .y = 30, .hx = 3, .hy = 3, .layer = .world });
    const east = spawnStatic(.{ .w = &w, .x = 35, .y = 0, .hx = 3, .hy = 3, .layer = .enemy });
    const side = spawnStatic(.{ .w = &w, .x = 25, .y = 63, .hx = 2, .hy = 2, .layer = .world });
    const far = spawnStatic(.{ .w = &w, .x = 50, .y = 60, .hx = 2, .hy = 2, .layer = .world });
    const down = spawnStatic(.{ .w = &w, .x = 0, .y = 85, .hx = 2, .hy = 2, .layer = .world });
    tick(&w, 1);
    const all = L.mask(&.{ .world, .enemy });
    var out: [8]Entity = undefined;

    const bar: physics2d.Shape = .{ .box = .{ .x = 40, .y = 3 } };
    var n = physics2d.overlap(.{ .w = &w, .shape = bar, .pos = .{}, .rot = 0, .mask = all, .out = &out });
    try std.testing.expect(contains(out[0..n], east) and !contains(out[0..n], diag));

    n = physics2d.overlap(.{ .w = &w, .shape = bar, .pos = .{}, .rot = std.math.pi / 4.0, .mask = all, .out = &out });
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expect(out[0].eql(diag));

    n = physics2d.overlap(.{ .w = &w, .shape = bar, .pos = .{}, .rot = std.math.pi / 4.0, .mask = L.mask(&.{.enemy}), .out = &out });
    try std.testing.expectEqual(@as(usize, 0), n);
    n = physics2d.overlap(.{ .w = &w, .shape = bar, .pos = .{}, .rot = 0, .mask = all, .ignore = east, .out = &out });
    try std.testing.expectEqual(@as(usize, 0), n);

    const cap: physics2d.Shape = .{ .capsule = .{ .a = .{ .x = -30, .y = 0 }, .b = .{ .x = 30, .y = 0 }, .radius = 4 } };
    n = physics2d.overlap(.{ .w = &w, .shape = cap, .pos = .{ .x = 0, .y = 60 }, .rot = 0, .mask = all, .out = &out });
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expect(out[0].eql(side));
    try std.testing.expect(!contains(out[0..n], far));
    n = physics2d.overlap(.{ .w = &w, .shape = .{ .circle = 4 }, .pos = .{ .x = 0, .y = 60 }, .rot = 0, .mask = all, .out = &out });
    try std.testing.expectEqual(@as(usize, 0), n);
    n = physics2d.overlap(.{ .w = &w, .shape = cap, .pos = .{ .x = 0, .y = 60 }, .rot = std.math.pi / 2.0, .mask = all, .out = &out });
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expect(out[0].eql(down));
}

test "ecs: physics raycast takes options that skip an entity" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const near = spawnStatic(.{ .w = &w, .x = 50, .y = 0, .hx = 5, .hy = 5, .layer = .enemy });
    const behind = spawnStatic(.{ .w = &w, .x = 100, .y = 0, .hx = 5, .hy = 5, .layer = .world });
    tick(&w, 1);
    const from: Vec2 = .{ .x = 0, .y = 0 };
    const to: Vec2 = .{ .x = 200, .y = 0 };
    const all = L.mask(&.{ .world, .enemy });
    const first = physics2d.raycast(&w, from, to, all, .{}).?;
    try std.testing.expect(first.entity.eql(near));
    try std.testing.expectApproxEqAbs(@as(f32, 45), first.point.x, 0.01);
    const second = physics2d.raycast(&w, from, to, all, .{ .ignore = near }).?;
    try std.testing.expect(second.entity.eql(behind));
    try std.testing.expectApproxEqAbs(@as(f32, 95), second.point.x, 0.01);
    try std.testing.expect(physics2d.raycast(&w, from, to, L.mask(&.{.world}), .{ .ignore = behind }) == null);
}

// ---------------------------------------------------------------------------------- events

test "ecs: physics a character walking through a trigger raises one enter and one exit" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const zone = w.spawn(.{
        Transform2D{ .pos = .{ .x = 100, .y = 50 } },
        Body2D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 20, .y = 40 } }, .layer = .trigger, .is_trigger = true },
        Rec{},
    });
    const hero = spawnHero(&w, 0, 90, .player);
    w.add(hero, Rec{});

    var enters: u32 = 0;
    var exits: u32 = 0;
    var cursor: ecs.Events(physics2d.Event).Cursor = .{};
    for (0..200) |_| {
        drive(&w, hero, 100);
        w.update(dt);
        for (w.resource(ecs.Events(physics2d.Event)).?.read(&cursor)) |ev| {
            switch (ev.kind) {
                .trigger_enter => {
                    enters += 1;
                    try std.testing.expect(ev.a.eql(zone) and ev.b.eql(hero));
                },
                .trigger_exit => exits += 1,
                else => {},
            }
        }
    }
    try std.testing.expect(pos(&w, hero).x > 160);
    try std.testing.expectEqual(@as(u32, 1), enters);
    try std.testing.expectEqual(@as(u32, 1), exits);

    const zr = w.get(Rec, zone).?;
    try std.testing.expectEqual(@as(u32, 1), zr.trigger_enter);
    try std.testing.expectEqual(@as(u32, 1), zr.trigger_exit);
    try std.testing.expect(zr.last_other.eql(hero));
    const hr = w.get(Rec, hero).?;
    try std.testing.expectEqual(@as(u32, 1), hr.trigger_enter);
    try std.testing.expectEqual(@as(u32, 1), hr.trigger_exit);
    try std.testing.expect(hr.last_other.eql(zone));
}

test "ecs: physics collision enter and exit between two dynamic bodies" {
    var w = try newWorld(0, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const below = spawnBox(&w, 0, 80, 10, .enemy);
    const above = spawnBox(&w, 0, 0, 10, .player);
    w.add(above, Rec{});
    w.add(below, Rec{});

    tick(&w, 120);
    try std.testing.expectApproxEqAbs(@as(f32, 60), pos(&w, above).y, 2);
    var ra = w.get(Rec, above).?;
    try std.testing.expectEqual(@as(u32, 1), ra.collision_enter);
    try std.testing.expectEqual(@as(u32, 0), ra.collision_exit);
    try std.testing.expect(ra.last_other.eql(below));
    // The lower box also touches the floor.
    const rb = w.get(Rec, below).?;
    try std.testing.expectEqual(@as(u32, 2), rb.collision_enter);
    try std.testing.expect(rb.others[0].eql(above) or rb.others[1].eql(above));

    // Kick it off the other box.
    w.get(Body2D, above).?.velocity.y = -250;
    tick(&w, 6);
    ra = w.get(Rec, above).?;
    try std.testing.expectEqual(@as(u32, 1), ra.collision_exit);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, below).?.collision_exit);
}

test "ecs: physics a character raises collision enter and exit when it rests against solids" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const floor = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const wall = spawnStatic(.{ .w = &w, .x = 100, .y = 40, .hx = 10, .hy = 100, .layer = .world }); // left face at x = 90
    const hero = spawnHero(&w, 0, 90, .player);
    w.add(hero, Rec{});
    for (0..120) |_| {
        drive(&w, hero, 150);
        w.update(dt);
    }
    var r = w.get(Rec, hero).?;
    // The floor once, the wall once, however long the hero keeps pushing.
    try std.testing.expectEqual(@as(u32, 2), r.collision_enter);
    try std.testing.expect(r.others[0].eql(floor) or r.others[1].eql(floor));
    try std.testing.expect(r.others[0].eql(wall) or r.others[1].eql(wall));
    // Walk away from the wall.
    for (0..30) |_| {
        drive(&w, hero, -150);
        w.update(dt);
    }
    r = w.get(Rec, hero).?;
    try std.testing.expectEqual(@as(u32, 1), r.collision_exit);
    try std.testing.expect(r.last_other.eql(wall));
}

test "ecs: physics a character on a floor gets no second enter when either is built again, and the floor gets its exit when the character is destroyed" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const floor = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    w.add(floor, Rec{});
    const hero = spawnHero(&w, 0, 90, .player);
    w.add(hero, Rec{});
    for (0..30) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
    w.get(Body2D, floor).?.rebuild = true;
    for (0..10) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    w.get(Body2D, hero).?.rebuild = true;
    for (0..10) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expect(state(&w, hero).on_floor);
    const rf = w.get(Rec, floor).?;
    try std.testing.expectEqual(@as(u32, 1), rf.collision_enter);
    try std.testing.expectEqual(@as(u32, 0), rf.collision_exit);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, hero).?.collision_enter);

    w.destroy(hero);
    w.update(dt);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
    try std.testing.expect(w.get(Rec, floor).?.last_other.eql(hero));
    tick(&w, 5);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
}

test "ecs: physics a character on a floor built again as a kinematic body sends the exit of its contact with the floor, once" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const floor = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    w.add(floor, Rec{});
    const hero = spawnHero(&w, 0, 90, .player);
    w.add(hero, Rec{});
    for (0..30) |_| {
        drive(&w, hero, 0);
        w.update(dt);
    }
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
    const b = w.get(Body2D, hero).?;
    b.kind = .kinematic;
    b.velocity = .{};
    b.rebuild = true;
    w.update(dt);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, hero).?.collision_exit);
    tick(&w, 10);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_exit);
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, floor).?.collision_enter);
}

test "ecs: physics a crate asleep on a floor that is built again gets no exit and no second enter" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const floor = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 400, .hy = 10, .layer = .world });
    const crate = spawnBox(&w, 0, 70, 10, .enemy);
    w.add(crate, Rec{});
    tick(&w, 180);
    try std.testing.expectEqual(@as(usize, 0), phys(&w).awakeBodyCount());
    try std.testing.expectEqual(@as(u32, 1), w.get(Rec, crate).?.collision_enter);
    w.get(Body2D, floor).?.rebuild = true;
    tick(&w, 30);
    const r = w.get(Rec, crate).?;
    try std.testing.expectEqual(@as(u32, 1), r.collision_enter);
    try std.testing.expectEqual(@as(u32, 0), r.collision_exit);
    try std.testing.expectApproxEqAbs(@as(f32, 80), pos(&w, crate).y, 1);
}

// ---------------------------------------------------------------------------------- hierarchy

test "ecs: physics children follow the position and rotation of their parent through chains" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    // The grandchild is created first, so memory order is the reverse of the chain.
    const grand = w.spawn(.{ Transform2D{ .pos = .{ .x = 4, .y = 0 } }, ChildOf{} });
    const parent = w.spawn(.{Transform2D{ .pos = .{ .x = 100, .y = 50 }, .rot = std.math.pi / 2.0 }});
    const child = w.spawn(.{ Transform2D{ .pos = .{ .x = 10, .y = 0 }, .rot = 0.25 }, ChildOf{ .parent = parent } });
    w.get(ChildOf, grand).?.parent = child;
    tick(&w, 1);
    const c = w.get(GlobalTransform2D, child).?.*;
    // The parent turned a quarter, so its +x offset points down (y grows down).
    try std.testing.expectApproxEqAbs(@as(f32, 100), c.pos.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 60), c.pos.y, 1e-3);
    try std.testing.expectApproxEqAbs(std.math.pi / 2.0 + 0.25, c.rot, 1e-5);
    const g = w.get(GlobalTransform2D, grand).?.*;
    const a = std.math.pi / 2.0 + 0.25;
    try std.testing.expectApproxEqAbs(100 + 4 * @cos(a), g.pos.x, 1e-3);
    try std.testing.expectApproxEqAbs(60 + 4 * @sin(a), g.pos.y, 1e-3);
    try std.testing.expectApproxEqAbs(a, g.rot, 1e-5);
    // The locals are what they were written as.
    try std.testing.expectEqual(@as(f32, 10), w.get(Transform2D, child).?.pos.x);

    // They keep following.
    w.get(Transform2D, parent).?.pos = .{ .x = 0, .y = 0 };
    w.get(Transform2D, parent).?.rot = 0;
    tick(&w, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 10), w.get(GlobalTransform2D, child).?.pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), w.get(GlobalTransform2D, child).?.pos.y, 1e-4);
}

test "ecs: physics destroying a parent destroys its children at the end of the next tick" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const parent = w.spawn(.{Transform2D{}});
    const child = w.spawn(.{ Transform2D{}, ChildOf{ .parent = parent } });
    const grand = w.spawn(.{ Transform2D{}, ChildOf{ .parent = child } });
    const orphan = w.spawn(.{ Transform2D{ .pos = .{ .x = 7, .y = 7 } }, ChildOf{} }); // no parent yet
    tick(&w, 2);
    try std.testing.expect(w.isAlive(child) and w.isAlive(grand));
    w.destroy(parent);
    tick(&w, 1);
    try std.testing.expect(!w.isAlive(child));
    try std.testing.expect(!w.isAlive(grand));
    try std.testing.expect(w.isAlive(orphan));
    try std.testing.expectEqual(@as(f32, 7), w.get(Transform2D, orphan).?.pos.x);
    try std.testing.expectEqual(@as(f32, 7), w.get(GlobalTransform2D, orphan).?.pos.x);
}

test "ecs: physics a static body under a parent follows its world transform" {
    var w = try newWorld(0, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    const platform = w.spawn(.{Transform2D{ .pos = .{ .x = 0, .y = 0 } }});
    const floor = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 100 } },
        ChildOf{ .parent = platform },
        Body2D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 200, .y = 10 } }, .layer = .world },
    });
    tick(&w, 2);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 200 }, L.mask(&.{.world}), .{}) != null);
    // Move the parent far to the right: the floor under it goes with it.
    w.get(Transform2D, platform).?.pos = .{ .x = 1000, .y = 0 };
    tick(&w, 2);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 200 }, L.mask(&.{.world}), .{}) == null);
    const hit = physics2d.raycast(&w, .{ .x = 1000, .y = 0 }, .{ .x = 1000, .y = 200 }, L.mask(&.{.world}), .{}).?;
    try std.testing.expectApproxEqAbs(@as(f32, 90), hit.point.y, 1e-2);
    try std.testing.expectEqual(@as(f32, 0), w.get(Transform2D, floor).?.pos.x);
}

test "ecs: physics a dynamic body under a parent is simulated in world space" {
    var w = try newWorld(0, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    const parent = w.spawn(.{Transform2D{ .pos = .{ .x = 300, .y = 40 } }});
    const ball = w.spawn(.{
        Transform2D{ .pos = .{ .x = 5, .y = 0 } },
        ChildOf{ .parent = parent },
        Body2D{ .kind = .dynamic, .gravity_scale = 0, .velocity = .{ .x = 0, .y = 60 } },
        Collider{ .shape = .{ .circle = 6 }, .layer = .world },
    });
    tick(&w, 60);
    try std.testing.expect(w.has(ChildOf, ball));
    const g = w.get(GlobalTransform2D, ball).?.*;
    try std.testing.expectApproxEqAbs(@as(f32, 305), g.pos.x, 1e-2);
    try std.testing.expect(g.pos.y > 90 and g.pos.y < 110);
    // The local transform is the world result seen from the parent.
    try std.testing.expectApproxEqAbs(g.pos.y - 40, w.get(Transform2D, ball).?.pos.y, 1e-2);
    try std.testing.expectApproxEqAbs(@as(f32, 5), w.get(Transform2D, ball).?.pos.x, 1e-2);
}

test "ecs: physics a simulated body under another simulated body becomes a root where it stands" {
    var w = try newWorld(0, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    const parent = w.spawn(.{
        Transform2D{ .pos = .{ .x = 300, .y = 40 } },
        Body2D{ .kind = .dynamic, .gravity_scale = 0 },
        Collider{ .shape = .{ .circle = 6 }, .layer = .world },
    });
    const ball = w.spawn(.{
        Transform2D{ .pos = .{ .x = 50, .y = 0 } },
        ChildOf{ .parent = parent },
        Body2D{ .kind = .dynamic, .gravity_scale = 0 },
        Collider{ .shape = .{ .circle = 6 }, .layer = .world },
    });
    tick(&w, 2);
    try std.testing.expect(!w.has(ChildOf, ball));
    try std.testing.expectApproxEqAbs(@as(f32, 350), w.get(Transform2D, ball).?.pos.x, 1e-3);
}

test "ecs: physics a kinematic body under a parent moves in the parent's space" {
    var w = try newWorld(0, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    const parent = w.spawn(.{Transform2D{ .pos = .{ .x = 500, .y = 0 } }});
    const lift = w.spawn(.{
        Transform2D{},
        ChildOf{ .parent = parent },
        Body2D{ .kind = .kinematic, .velocity = .{ .x = 60, .y = 0 } },
        Collider{ .shape = .{ .box = .{ .x = 10, .y = 10 } }, .layer = .world },
    });
    tick(&w, 60);
    try std.testing.expectApproxEqAbs(@as(f32, 560), w.get(GlobalTransform2D, lift).?.pos.x, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 60), w.get(Transform2D, lift).?.pos.x, 0.5);
    const hit = physics2d.raycast(&w, .{ .x = 560, .y = -100 }, .{ .x = 560, .y = 100 }, L.mask(&.{.world}), .{});
    try std.testing.expect(hit != null);
}

test "ecs: physics PrevTransform2D holds the last tick for interpolation" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const e = w.spawn(.{
        Transform2D{ .pos = .{ .x = 10, .y = 0 } },
        Body2D{ .kind = .kinematic, .velocity = .{ .x = 60, .y = 0 } },
        Collider{ .shape = .{ .circle = 4 }, .layer = .enemy },
    });
    try std.testing.expectApproxEqAbs(@as(f32, 10), Transform2D.interpolate(w.get(PrevTransform2D, e).?.*, w.get(Transform2D, e).?.*, 0.5).pos.x, 1e-4);
    tick(&w, 1);
    var cur = w.get(Transform2D, e).?.*;
    var prev = w.get(PrevTransform2D, e).?.*;
    try std.testing.expectApproxEqAbs(@as(f32, 10), prev.pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 11), cur.pos.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 10.5), Transform2D.interpolate(prev, cur, 0.5).pos.x, 1e-3);
    tick(&w, 1);
    prev = w.get(PrevTransform2D, e).?.*;
    cur = w.get(Transform2D, e).?.*;
    try std.testing.expectApproxEqAbs(@as(f32, 11), prev.pos.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 12), cur.pos.x, 1e-3);
    // Angles take the short way round.
    const r = Transform2D.interpolate(.{ .rot = 3.0, .valid = true }, .{ .rot = -3.0 }, 0.5);
    try std.testing.expect(@abs(@abs(r.rot) - std.math.pi) < 0.2);
}

// ---------------------------------------------------------------------------------- lifetime

test "ecs: physics destroying entities, or removing a component, destroys their Box2D bodies" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    var es: [40]Entity = undefined;
    for (&es, 0..) |*e, i| {
        const x: f32 = @floatFromInt(i * 30);
        e.* = if (i % 2 == 0) spawnStatic(.{ .w = &w, .x = x, .y = 100, .hx = 10, .hy = 10, .layer = .world }) else spawnBox(&w, x, 0, 10, .player);
    }
    tick(&w, 1);
    const p = phys(&w);
    try std.testing.expectEqual(@as(usize, 40), p.bodyCount());
    try std.testing.expectEqual(@as(usize, 40), p.shapeCount());

    for (es[0..10]) |e| w.destroy(e);
    try std.testing.expectEqual(@as(usize, 30), p.bodyCount());
    tick(&w, 1);
    try std.testing.expectEqual(@as(usize, 30), p.bodyCount());

    // Removing the collider drops the body at the next tick; removing the body drops it at once.
    for (es[10..15]) |e| w.remove(e, Collider);
    tick(&w, 1);
    try std.testing.expectEqual(@as(usize, 25), p.bodyCount());
    for (es[15..20]) |e| w.remove(e, Body2D);
    try std.testing.expectEqual(@as(usize, 20), p.bodyCount());
    // Giving the body its collider back makes a new body.
    w.add(es[10], Collider{ .shape = .{ .circle = 3 }, .layer = .world });
    tick(&w, 1);
    try std.testing.expectEqual(@as(usize, 21), p.bodyCount());
    // The world drops the rest on deinit (checked by the leak-free exit of this test).
}

test "ecs: physics writing Transform2D teleports static bodies and Body2D.rebuild applies collider edits" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const wall = spawnStatic(.{ .w = &w, .x = 0, .y = 0, .hx = 10, .hy = 50, .layer = .world });
    tick(&w, 1);
    const p = phys(&w);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = -100, .y = 0 }, .{ .x = 100, .y = 0 }, L.mask(&.{.world}), .{}) != null);
    w.get(Transform2D, wall).?.pos.x = 500;
    tick(&w, 1);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = -100, .y = 0 }, .{ .x = 100, .y = 0 }, L.mask(&.{.world}), .{}) == null);
    const hit = physics2d.raycast(&w, .{ .x = 300, .y = 0 }, .{ .x = 700, .y = 0 }, L.mask(&.{.world}), .{}).?;
    try std.testing.expectApproxEqAbs(@as(f32, 490), hit.point.x, 0.01);
    // Change the layer to one the mask skips.
    w.get(Collider, wall).?.layer = .enemy;
    w.get(Body2D, wall).?.rebuild = true;
    tick(&w, 1);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = 300, .y = 0 }, .{ .x = 700, .y = 0 }, L.mask(&.{.world}), .{}) == null);
    try std.testing.expect(physics2d.raycast(&w, .{ .x = 300, .y = 0 }, .{ .x = 700, .y = 0 }, L.mask(&.{.enemy}), .{}) != null);
    try std.testing.expectEqual(@as(usize, 1), p.bodyCount());
}

test "ecs: physics a kinematic platform moves by its velocity and carries nothing it is not told to" {
    var w = try newWorld(0, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    const plat = w.spawn(.{
        Transform2D{ .pos = .{ .x = 0, .y = 100 } },
        Body2D{ .kind = .kinematic, .velocity = .{ .x = 30, .y = 0 } },
        Collider{ .shape = .{ .box = .{ .x = 40, .y = 5 } }, .layer = .world },
    });
    const crate = spawnBox(&w, 0, 80, 10, .player);
    tick(&w, 60);
    try std.testing.expectApproxEqAbs(@as(f32, 30), pos(&w, plat).x, 0.5);
    // The crate rests on the moving platform and, with friction, is dragged along with it.
    try std.testing.expectApproxEqAbs(@as(f32, 85), pos(&w, crate).y, 2.0 + 5);
    try std.testing.expect(pos(&w, crate).x > 5);
    // The platform is never pushed by the crate.
    try std.testing.expectApproxEqAbs(@as(f32, 100), pos(&w, plat).y, 0.01);
}

// ---------------------------------------------------------------------------------- determinism

fn pileHash(threads: u32) !u64 {
    var w = try newWorld(threads, matrix(.{ .player_enemy = true }));
    defer w.deinit();
    // Box2D really uses the workers the ECS has.
    try std.testing.expectEqual(if (threads == 0) 1 else threads + 1, phys(&w).box2d_workers);
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 400, .hx = 300, .hy = 10, .layer = .world });
    _ = spawnStatic(.{ .w = &w, .x = -300, .y = 250, .hx = 10, .hy = 160, .layer = .world });
    _ = spawnStatic(.{ .w = &w, .x = 300, .y = 250, .hx = 10, .hy = 160, .layer = .world });
    var seed: u32 = 12345;
    for (0..300) |i| {
        seed = seed *% 1664525 +% 1013904223;
        const jitter: f32 = @floatFromInt(seed >> 28);
        const col: f32 = @floatFromInt(i % 20);
        const row: f32 = @floatFromInt(i / 20);
        const half: f32 = 5 + @as(f32, @floatFromInt(i % 3));
        const e = if (i % 4 == 0)
            w.spawn(.{
                Transform2D{ .pos = .{ .x = -250 + col * 26 + jitter * 0.3, .y = 100 - row * 24 } },
                Body2D{ .kind = .dynamic },
                Collider{ .shape = .{ .circle = half }, .layer = .player, .restitution = 0.2 },
            })
        else
            spawnBox(&w, -250 + col * 26 + jitter * 0.3, 100 - row * 24, half, if (i % 2 == 0) .player else .enemy);
        _ = e;
    }
    tick(&w, 240);
    // Hash the world in iteration order: positions, angles and velocities, bit for bit.
    var h = std.hash.Wyhash.init(0);
    const q = w.query(.{ Transform2D, Body2D });
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Body2D)) |t, b| {
            h.update(std.mem.asBytes(&t.pos));
            h.update(std.mem.asBytes(&t.rot));
            h.update(std.mem.asBytes(&b.velocity));
        }
    }
    return h.final();
}

test "ecs: physics the same scene gives bit-identical bodies with 0 and many workers" {
    const serial = try pileHash(0);
    try std.testing.expectEqual(serial, try pileHash(0));
    try std.testing.expectEqual(serial, try pileHash(1));
    try std.testing.expectEqual(serial, try pileHash(3));
}

fn crowdHash(threads: u32) !u64 {
    var w = try newWorld(threads, matrix(.{ .player_enemy = false }));
    defer w.deinit();
    _ = spawnStatic(.{ .w = &w, .x = 0, .y = 100, .hx = 600, .hy = 10, .layer = .world });
    _ = spawnStatic(.{ .w = &w, .x = -300, .y = 40, .hx = 10, .hy = 100, .layer = .world });
    _ = spawnStatic(.{ .w = &w, .x = 300, .y = 40, .hx = 10, .hy = 100, .layer = .world });
    var heroes: [64]Entity = undefined;
    for (&heroes, 0..) |*h, i| {
        const x: f32 = -250 + @as(f32, @floatFromInt(i)) * 8;
        h.* = spawnHero(&w, x, 20 + @as(f32, @floatFromInt(i % 5)) * 10, if (i % 2 == 0) .player else .enemy);
    }
    for (0..300) |step| {
        for (heroes, 0..) |h, i| {
            const dir: f32 = if ((step / 60 + i) % 2 == 0) 90 else -90;
            drive(&w, h, dir);
        }
        w.update(dt);
    }
    var hh = std.hash.Wyhash.init(0);
    for (heroes) |h| {
        const t = w.get(Transform2D, h).?;
        hh.update(std.mem.asBytes(&t.pos));
        hh.update(std.mem.asBytes(&w.get(CharacterState2D, h).?.on_floor));
    }
    return hh.final();
}

test "ecs: physics many characters move the same on 0 and many workers" {
    try std.testing.expectEqual(try crowdHash(0), try crowdHash(3));
}
