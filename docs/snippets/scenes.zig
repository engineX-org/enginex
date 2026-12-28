const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const Transform2D = e.transform.Transform2D;
const gpa = std.testing.allocator;

const files = [_]scene.EmbeddedFile{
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
    var prefabs = scene.Prefabs.init(gpa, &registry, source);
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
    var prefabs = scene.Prefabs.init(gpa, &registry, embedded.source());
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    const text =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Enemy = .{ .range = 3 } } },
        \\} }
    ;
    try std.testing.expectError(error.InvalidScene, scene.loadBytes(&world, &prefabs, "scenes/bad.scene", text, .{ .diag = &diag }));
    try std.testing.expectEqualStrings("scenes/bad.scene:2:47: error: unknown field .range of Enemy (fields: .patrol_range)", diag.message());
}

test "scenes: change, load beside and unload" {
    var world = try newWorld();
    defer world.deinit();
    const registry = scene.Registry.init(scene.gameComponents(.{Enemy}));
    var prefabs = scene.Prefabs.init(gpa, &registry, embedded.source());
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
    try std.testing.expectError(error.AlreadyLoaded, scenes.load("scenes/hud.scene", .{}));

    // ANCHOR: unload
    _ = scenes.unload("scenes/hud.scene");
    // ANCHOR_END: unload

    try std.testing.expect(!world.isAlive(bar));
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expectError(error.FileNotFound, scenes.change("scenes/missing.scene", .{ .quiet = true }));
    try std.testing.expect(scenes.find("scenes/level.scene") != null);
}
