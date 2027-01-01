const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const Transform2D = e.transform.Transform2D;
const gpa = std.testing.allocator;

const files = [_]scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/title.scene\" }" },
    .{ .path = "scenes/level.scene", .bytes = @embedFile("project/scenes/level.scene") },
    .{ .path = "scenes/title.scene", .bytes = @embedFile("project/scenes/title.scene") },
    .{ .path = "scenes/hud.scene", .bytes = @embedFile("project/scenes/hud.scene") },
    .{ .path = "prefabs/rebel.scene", .bytes = @embedFile("project/prefabs/rebel.scene") },
};
const embedded: scene.EmbeddedSource = .{ .files = &files };

// ANCHOR: components
pub const Enemy = struct {
    patrol_range: f32 = 96,
    seen_hero: bool = false,

    pub const scene_skip = .{"seen_hero"};
    pub const scene_hints = .{ .patrol_range = .{ .min = 0, .max = 2000, .step = 8 } };
};
// ANCHOR_END: components

fn newWorld() !e.ecs.World {
    return e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
}

test "scenes: load, find, instantiate and save" {
    var world = try newWorld();
    defer world.deinit();
    const source = embedded.source();
    var diag: scene.Diag = .{};
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const writer = &out.writer;

    // ANCHOR: load
    const registry = scene.Registry.init(scene.gameComponents(.{Enemy}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &registry, .source = source });
    defer prefabs.deinit();
    var loaded = try scene.load(&world, &prefabs, "scenes/level.scene", .{ .diag = &diag });
    defer loaded.deinit();
    const rebel = loaded.find(12).?;
    const rock = try scene.instantiate(&world, &prefabs, "prefabs/rebel.scene", .{});
    try scene.save(&world, &prefabs, writer, .{});
    // ANCHOR_END: load

    try std.testing.expectEqual(@as(f32, 144), world.get(Enemy, rebel).?.patrol_range);
    try std.testing.expectEqual(@as(f32, 2256), world.get(Transform2D, rebel).?.pos.x);
    try std.testing.expectEqual(@as(f32, 96), world.get(Enemy, rock).?.patrol_range);
    try std.testing.expect(!world.has(scene.SceneId, rock));
    try std.testing.expectEqualStrings(@embedFile("project/scenes/level.scene"), out.written());
}

test "scenes: a file that does not load says where" {
    var world = try newWorld();
    defer world.deinit();
    const registry = scene.Registry.init(scene.gameComponents(.{Enemy}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &registry, .source = embedded.source() });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    const text =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Enemy = .{ .range = 3 } } },
        \\} }
    ;
    e.log.expectErr(.{ .contains = "scenes/bad.scene:2:47: warning: unknown field .range of Enemy (fields: .patrol_range); kept as the file has it" });
    var kept = try scene.loadBytes(&world, &prefabs, "scenes/bad.scene", text, .{ .diag = &diag });
    defer kept.deinit();
    try std.testing.expect(e.log.endExpectedErr());
    try std.testing.expectEqualStrings("scenes/bad.scene:2:47: error: unknown field .range of Enemy (fields: .patrol_range)", kept.problems[0]);
    try std.testing.expect(world.get(scene.Unread, kept.find(1).?) != null);

    const wrong =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .nmae = "bat" },
        \\} }
    ;
    try std.testing.expectError(error.InvalidScene, scene.loadBytes(&world, &prefabs, "scenes/bad.scene", wrong, .{ .diag = &diag }));
    try std.testing.expectEqualStrings("scenes/bad.scene:2:18: error: unknown key .nmae (expected .id, .name, .prefab, .components, .remove, .children, .removed_children)", diag.message());
}

test "scenes: change, load beside and unload" {
    var world = try newWorld();
    defer world.deinit();
    const registry = scene.Registry.init(scene.gameComponents(.{Enemy}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &registry, .source = embedded.source() });
    defer prefabs.deinit();

    // ANCHOR: scenes
    var scenes = scene.Scenes.init(gpa, &world, &prefabs);
    defer scenes.deinit();
    _ = try scenes.change("scenes/title.scene", .{});
    _ = try scenes.change("scenes/level.scene", .{});
    const hud = try scenes.load("scenes/hud.scene", .{});
    const bar = hud.find(3).?;
    // ANCHOR_END: scenes

    try std.testing.expectEqual(@as(usize, 2), scenes.count());
    try std.testing.expect(scenes.find("scenes/title.scene") == null);
    try std.testing.expectEqual(@as(f32, 20), world.get(Transform2D, bar).?.pos.x);
    try std.testing.expectEqual(hud, try scenes.load("scenes/hud.scene", .{}));
    try std.testing.expectEqual(@as(usize, 2), scenes.count());

    // ANCHOR: unload
    _ = scenes.unload("scenes/hud.scene");
    // ANCHOR_END: unload

    try std.testing.expect(!world.isAlive(bar));
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expectError(error.FileNotFound, scenes.change("scenes/missing.scene", .{ .quiet = true }));
    try std.testing.expect(scenes.find("scenes/level.scene") != null);
}

// ANCHOR: in_scene
fn spawnEnemy(ctx: *e.app.Ctx, at: e.math.Vec2) e.ecs.Entity {
    const level = ctx.scenes.first().?;
    return ctx.world.spawn(.{ Transform2D{ .pos = at }, Enemy{}, scene.InScene{ .scope = level.scope } });
}
// ANCHOR_END: in_scene

// ANCHOR: runner
const Levels = struct {
    pub const components = .{Enemy};
    door_reached: bool = false,

    pub fn tick(g: *Levels, ctx: *e.app.Ctx, _: f32) void {
        if (!g.door_reached) return;
        g.door_reached = false;
        _ = ctx.scenes.change("scenes/level.scene", .{}) catch |err| ctx.report("cannot change the scene: {s}", .{@errorName(err)});
    }
};

const options: e.app.Options = .{ .name = "levels", .files = &files, .assets = false, .audio = false };
// ANCHOR_END: runner

test "scenes: a runner game changes its scene through ctx.scenes, and a reload keeps it" {
    var h = try e.app.Harness(Levels).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.scenes.find("scenes/title.scene") != null);
    h.game.door_reached = true;
    h.tick(1);
    try std.testing.expect(h.ctx.scenes.find("scenes/title.scene") == null);
    try std.testing.expect(h.ctx.scenes.find("scenes/level.scene").?.find(12) != null);
    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.scenes.count());
    try std.testing.expectEqualStrings("scenes/level.scene", h.ctx.scenes.pathAt(0));
}

test "scenes: an entity code spawned into the scene goes when the level changes, and one spawned outside it stays" {
    var h = try e.app.Harness(Levels).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const in_level = spawnEnemy(h.ctx, e.math.v2(10, 0));
    const outside = w.spawn(.{Transform2D{}});
    h.tick(2);
    try std.testing.expect(w.isAlive(in_level) and w.isAlive(outside));
    h.game.door_reached = true;
    h.tick(1);
    try std.testing.expect(h.ctx.scenes.find("scenes/level.scene") != null);
    try std.testing.expect(!w.isAlive(in_level) and w.isAlive(outside));
}

// ANCHOR: find_by_name
const Hunt = struct {
    pub const components = .{Enemy};
    rebel: ?e.ecs.Entity = null,

    pub fn sceneLoaded(g: *Hunt, ctx: *e.app.Ctx) void {
        g.rebel = ctx.world.findByName("rebel_1");
    }
};
// ANCHOR_END: find_by_name

test "scenes: a game finds an entity by the name its scene file gives, again after a reload" {
    var h = try e.app.Harness(Hunt).initScene(gpa, options, "scenes/level.scene");
    defer h.deinit();
    const w = h.ctx.world;
    try std.testing.expectEqual(@as(f32, 2256), w.get(Transform2D, h.game.rebel.?).?.pos.x);
    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqual(@as(f32, 2256), w.get(Transform2D, h.game.rebel.?).?.pos.x);
    try std.testing.expect(w.findByName("nobody") == null);
}
