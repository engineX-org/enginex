const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const anim = e.anim;
const behaviour = e.behaviour;
const physics2d = e.physics2d;
const Transform2D = e.transform.Transform2D;

// ANCHOR: install
pub const Layer = enum { world, player, pickup };
const Collider2D = physics2d.Layers(Layer).Collider2D;

pub const Input = enum { use, lock };

pub const Player = struct {};
pub const Door = struct { open: bool = false, locked: bool = false };

pub const Game = struct {
    pub const components = .{ Collider2D, Player, Door };

    controls: e.input.ActionMap(Input) = .{},

    pub fn install(ctx: *e.app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = e.math.v2(0, 0) });
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        g.controls.update(ctx.input);
    }
};
// ANCHOR_END: install

// ANCHOR: spawn
fn spawnSeed(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = at },
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        behaviour.OnTouch{ .rules = .init(&.{.{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{.{ .destroy = .{} }}),
        }}) },
    });
}
// ANCHOR_END: spawn

// ANCHOR: plate
fn spawnPlate(world: *e.ecs.World, door: e.ecs.Entity) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{},
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        behaviour.OnTouch{ .rules = .init(&.{.{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{
                .{ .tween = .{ .target = .entity, .entity = door, .path = "Transform2D.pos.y", .to = .of(-64), .seconds = 0.5, .ease = .out_quad } },
                .{ .set = .{ .target = .entity, .entity = door, .path = "Door.open", .to = .of(true) } },
            }),
        }}) },
    });
}
// ANCHOR_END: plate

// ANCHOR: lever
fn spawnLever(world: *e.ecs.World, door: e.ecs.Entity) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{},
        behaviour.OnAction{ .rules = .init(&.{.{
            .action = @tagName(Input.use),
            .actions = .init(&.{.{ .play_timeline = .{ .target = .entity, .entity = door } }}),
        }}) },
    });
}
// ANCHOR_END: lever

// ANCHOR: spawner
fn spawnSpawner(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    const puff: behaviour.Action = .{ .spawn = .{ .prefab = "prefabs/puff.scene" } };
    return world.spawn(.{
        Transform2D{ .pos = at },
        behaviour.OnStart{ .rules = .init(&.{.{ .actions = .init(&.{puff}) }}) },
        behaviour.OnTimer{ .rules = .init(&.{.{ .seconds = 0.5, .times = 0, .clock = .unscaled, .actions = .init(&.{puff}) }}) },
    });
}
// ANCHOR_END: spawner

// ANCHOR: score
pub const Seed = struct { points: u32 = 1 };

pub const Garden = struct {
    pub const components = .{ Collider2D, Player, Seed };

    score: u32 = 0,
    eaten: u32 = 0,
    signals: e.ecs.Events(behaviour.Signal).Cursor = .{},

    pub fn install(ctx: *e.app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = e.math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
        ctx.world.addSystemIn(.post_update, .react, "add_points", addPoints);
    }

    pub fn tick(g: *Garden, ctx: *e.app.Ctx, _: f32) void {
        for (ctx.world.resource(e.ecs.Events(behaviour.Signal)).?.read(&g.signals)) |s| {
            if (std.mem.eql(u8, s.name, "seed_eaten")) g.eaten += 1;
        }
    }

    fn addPoints(in: e.ecs.EventReader(behaviour.Signal), seeds: e.ecs.Lookup(.{Seed}), game: e.ecs.ResMut(Garden)) void {
        for (in.read()) |s| {
            if (!std.mem.eql(u8, s.name, "seed_eaten")) continue;
            game.get().score += seeds.get(Seed, s.entity).?.points;
        }
    }
};
// ANCHOR_END: score

// ANCHOR: send
fn spawnScoringSeed(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = at },
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        Seed{ .points = 2 },
        behaviour.OnTouch{ .rules = .init(&.{.{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{ .{ .send = .{ .name = "seed_eaten" } }, .{ .destroy = .{} } }),
        }}) },
    });
}
// ANCHOR_END: send

// ANCHOR: own_action
pub const AddPoints = struct {
    /// How many points the rule gives.
    points: u32 = 1,

    pub fn run(a: *const AddPoints, r: *behaviour.Run) void {
        if (r.other.isNull()) return r.fail("AddPoints", "the rule has no other entity to give the points to");
        r.w.resource(Arcade).?.score += a.points;
    }
};

pub const Arcade = struct {
    pub const components = .{ Collider2D, Player };
    pub const actions = .{AddPoints};

    score: u32 = 0,

    pub fn install(ctx: *e.app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = e.math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
    }
};
// ANCHOR_END: own_action

// ANCHOR: own_action_code
fn spawnCoin(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = at },
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        behaviour.OnTouch{ .rules = .init(&.{.{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{ .{ .game = .of(AddPoints, .{ .points = 2 }) }, .{ .destroy = .{} } }),
        }}) },
    });
}
// ANCHOR_END: own_action_code

// ANCHOR: own_world
fn update(world: *e.ecs.World, scenes: *e.scene.Scenes, dt: f32) void {
    world.update(dt);
    _ = behaviour.changeScene(world, .{ .scenes = scenes });
}
// ANCHOR_END: own_world

// ANCHOR: own_actions
const OwnWorld = struct {
    world: e.ecs.World,
    controls: e.input.ActionMap(Input) = .{},
    views: [1]e.input.Actions.View = undefined,

    fn lendActions(g: *OwnWorld) void {
        g.views = .{g.controls.view()};
        g.world.insertResource(e.input.Actions{ .maps = &g.views });
    }
};
// ANCHOR_END: own_actions

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\", .actions = .{ .use = .{ .{ .key = .E } }, .lock = .{ .{ .key = .L } } }, .collisions = .{ .player = .{ .world, .pickup } } }" },
    .{ .path = "scenes/main.scene", .bytes = @embedFile("behaviour.scene") },
    .{ .path = "scenes/door.scene", .bytes = @embedFile("behaviour_door.scene") },
    .{ .path = "anim/plate.anim2d", .bytes = @embedFile("behaviour_plate.anim2d") },
    .{ .path = "scenes/goal.scene", .bytes = @embedFile("behaviour_goal.scene") },
    .{ .path = "scenes/triggers.scene", .bytes = @embedFile("behaviour_triggers.scene") },
    .{ .path = "scenes/time.scene", .bytes = @embedFile("behaviour_time.scene") },
    .{ .path = "anim/open.timeline", .bytes = @embedFile("behaviour_open.timeline") },
    .{ .path = "anim/walker.anim2d", .bytes = @embedFile("behaviour_walker.anim2d") },
    .{ .path = "prefabs/puff.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Door = .{ .open = true } } }" },
};

const options: e.app.Options = .{ .name = "seeds", .files = &files, .assets = false, .audio = false };

test "rules: the seed of the page's scene and a seed spawned in code are destroyed when the player touches them, and a seed out of reach stays" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const from_file = h.ctx.scenes.first().?.find(1).?;
    const from_code = spawnSeed(w, e.math.v2(30, 0));
    const far = spawnSeed(w, e.math.v2(900, 0));
    h.tick(3);
    try std.testing.expect(!w.isAlive(from_file) and !w.isAlive(from_code));
    try std.testing.expect(w.isAlive(far) and w.isAlive(h.ctx.scenes.first().?.find(2).?));
}

test "rules: the plate of the page's scene opens the door by a tween and plays its clip, and a plate spawned in code opens a second door and sets its field" {
    var h = try e.app.Harness(Game).initScene(gpa, options, "scenes/door.scene");
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const door = loaded.find(2).?;
    const second = w.spawn(.{ Transform2D{}, Door{} });
    _ = spawnPlate(w, second);
    h.tick(15);
    const y = w.get(Transform2D, door).?.pos.y;
    try std.testing.expect(y < 0 and y > -64);
    try std.testing.expectEqualStrings("pressed", w.get(anim.SpriteAnimator2D, loaded.find(1).?).?.clip);
    try std.testing.expect(w.get(Door, second).?.open and !w.get(Door, door).?.open);
    h.tick(30);
    try std.testing.expectEqual(@as(f32, -64), w.get(Transform2D, door).?.pos.y);
    try std.testing.expectEqual(@as(f32, -64), w.get(Transform2D, second).?.pos.y);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);
}

fn goalWav() [44 + 2 * 64]u8 {
    var b: [44 + 2 * 64]u8 = @splat(0);
    @memcpy(b[0..4], "RIFF");
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], e.audio.default_sample_rate, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], 2 * 64, .little);
    return b;
}

const goal_wav = goalWav();
const goal_handle: u8 = 1;

fn readGoal(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    if (!std.mem.eql(u8, rel, "sfx/coin.wav")) return null;
    return e.fileio.alloc.dupe(u8, &goal_wav) catch null;
}

fn sizeGoal(_: ?*anyopaque, rel: []const u8) ?u64 {
    return if (std.mem.eql(u8, rel, "sfx/coin.wav")) goal_wav.len else null;
}

fn openGoal(_: ?*anyopaque, rel: []const u8) ?*anyopaque {
    return if (std.mem.eql(u8, rel, "sfx/coin.wav")) @constCast(&goal_handle) else null;
}

fn readAtGoal(_: ?*anyopaque, _: *anyopaque, offset: u64, out: []u8) usize {
    return e.fileio.copyAt(&goal_wav, offset, out);
}

test "rules: the coin of the page's scene spawns its prefab above itself and plays its sound, the goal changes the scene after the tick and the prefab goes with the old scene; a game that owns its world changes it with changeScene" {
    var with_sound = options;
    with_sound.asset_io = .{ .read = readGoal, .size = sizeGoal, .open = openGoal, .readAt = readAtGoal };
    var h = try e.app.Harness(Game).initScene(gpa, with_sound, "scenes/goal.scene");
    defer h.deinit();
    const w = h.ctx.world;
    h.ctx.audio.open(.{ .on = true, .device = false });
    h.tick(3);
    try std.testing.expect(!w.isAlive(h.ctx.scenes.first().?.find(1).?));
    try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
    {
        var puffs = w.query(.{ Transform2D, Door }).chunks();
        const chunk = puffs.next().?;
        try std.testing.expectEqual(@as(usize, 1), chunk.entities().len);
        try std.testing.expectEqual(e.math.v2(30, -16), chunk.slice(Transform2D)[0].pos);
        try std.testing.expect(puffs.next() == null);
    }
    try std.testing.expect(h.ctx.scenes.find("scenes/goal.scene") != null);
    var ticks: u32 = 0;
    while (h.ctx.scenes.find("scenes/main.scene") == null and ticks < 90) : (ticks += 1) h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.scenes.count());
    try std.testing.expectEqualStrings("scenes/main.scene", h.ctx.scenes.pathAt(0));
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ Transform2D, Door }).count());
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);

    _ = try h.ctx.scenes.change("scenes/goal.scene", .{});
    for (0..90) |_| update(w, h.ctx.scenes, 1.0 / 60.0);
    try std.testing.expectEqualStrings("scenes/main.scene", h.ctx.scenes.pathAt(0));
}

test "rules: the door of the page's scene opens by its timeline when the player at it presses use, and the timeline's event sets its field; its second rule locks it on another action; the walker's step event spawns its prefab once and its stop event flips its sprite; a lever spawned in code plays the door's timeline again on a press, and a game that owns its world gives it its actions" {
    var h = try e.app.Harness(Game).initScene(gpa, options, "scenes/triggers.scene");
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const door = loaded.find(1).?;
    h.tick(30);
    try std.testing.expectEqual(@as(f32, 0), w.get(Transform2D, door).?.pos.y);
    try std.testing.expect(!w.get(Door, door).?.open);
    try std.testing.expectEqual(@as(usize, 2), w.query(.{ Transform2D, Door }).count());
    try std.testing.expect(w.get(anim.SpriteAnimator2D, loaded.find(2).?).?.flip_x);

    try h.press(.{ .action = .{ .controls = .use } });
    h.tick(40);
    try h.release(.{ .action = .{ .controls = .use } });
    try std.testing.expectEqual(@as(f32, -64), w.get(Transform2D, door).?.pos.y);
    try std.testing.expect(w.get(Door, door).?.open and !w.get(Door, door).?.locked);
    try std.testing.expectEqual(@as(usize, 2), w.query(.{ Transform2D, Door }).count());
    try h.tap(.{ .target = .{ .action = .{ .controls = .lock } } });
    try std.testing.expect(w.get(Door, door).?.locked);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);

    _ = spawnLever(w, door);
    h.tick(2);
    try h.tap(.{ .target = .{ .action = .{ .controls = .use } } });
    h.tick(5);
    const y = w.get(Transform2D, door).?.pos.y;
    try std.testing.expect(y < 0 and y > -64);

    var own: OwnWorld = .{ .world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null }) };
    defer own.world.deinit();
    own.lendActions();
    try std.testing.expectEqual(@as(usize, 0), own.world.resource(e.input.Actions).?.find("use").?.index);
}

fn puffCount(w: *e.ecs.World) usize {
    return w.query(.{ Transform2D, Door }).count();
}

test "rules: the spawner of the page's scene spawns its prefab when the scene starts and every half second, and goes after two seconds with its timers; the pad opens the door while the player touches it and shuts it when the player leaves; a spawner made in code goes on in real time while the world is paused" {
    var h = try e.app.Harness(Game).initScene(gpa, options, "scenes/time.scene");
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const door = w.get(Door, loaded.find(3).?).?;
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), puffCount(w));
    h.tick(2);
    try std.testing.expect(door.open);
    h.tick(26);
    try std.testing.expectEqual(@as(usize, 1), puffCount(w));
    try std.testing.expect(!door.open);
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 2), puffCount(w));
    h.tick(150);
    try std.testing.expect(!w.isAlive(loaded.find(1).?));
    try std.testing.expectEqual(@as(usize, 5), puffCount(w));
    try std.testing.expectEqual(@as(usize, 0), w.query(.{e.timer.Timer}).count());

    w.pause(&.{.game});
    _ = spawnSpawner(w, e.math.v2(0, 200));
    h.tick(60);
    try std.testing.expectEqual(@as(usize, 7), puffCount(w));
    w.unpause();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 8), puffCount(w));
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);
}

const garden_files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/seeds.scene\", .collisions = .{ .player = .{ .world, .pickup } } }" },
    .{ .path = "scenes/seeds.scene", .bytes = @embedFile("behaviour_seeds.scene") },
};

test "rules: the seed of the page's scene sends seed_eaten when the player eats it and the system adds its points though the rule destroys it; the game's tick reads the signal on the next tick; a seed spawned in code scores too" {
    var h = try e.app.Harness(Garden).init(gpa, .{ .name = "garden", .files = &garden_files, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    const seed = h.ctx.scenes.first().?.find(1).?;
    var ticks: u32 = 0;
    while (h.game.score == 0 and ticks < 10) : (ticks += 1) h.tick(1);
    try std.testing.expectEqual(@as(u32, 5), h.game.score);
    try std.testing.expectEqual(@as(u32, 0), h.game.eaten);
    try std.testing.expect(!w.isAlive(seed));
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 1), h.game.eaten);
    _ = spawnScoringSeed(w, e.math.v2(30, 0));
    h.tick(10);
    try std.testing.expectEqual([2]u32{ 7, 2 }, [2]u32{ h.game.score, h.game.eaten });
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);
}

const arcade_files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/points.scene\", .collisions = .{ .player = .{ .world, .pickup } } }" },
    .{ .path = "scenes/points.scene", .bytes = @embedFile("behaviour_points.scene") },
};

test "rules: the coin of the page's scene gives its five points through the game's own action and goes; a coin spawned in code gives two, and a start rule with the action is reported, since it has no other entity" {
    var h = try e.app.Harness(Arcade).init(gpa, .{ .name = "arcade", .files = &arcade_files, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    const coin = h.ctx.scenes.first().?.find(1).?;
    h.tick(10);
    try std.testing.expectEqual(@as(u32, 5), h.game.score);
    try std.testing.expect(!w.isAlive(coin));
    _ = spawnCoin(w, e.math.v2(30, 0));
    h.tick(10);
    try std.testing.expectEqual(@as(u32, 7), h.game.score);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);
    _ = w.spawn(.{behaviour.OnStart{ .rules = .init(&.{.{ .actions = .init(&.{.{ .game = .of(AddPoints, .{}) }}) }}) }});
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 7), h.game.score);
    try std.testing.expect(std.mem.endsWith(u8, h.ctx.lastReport().?, "the AddPoints action does nothing: the rule has no other entity to give the points to"));
}
