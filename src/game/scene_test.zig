//! Courier's scene file through the public scene API: it loads, every prefab it uses loads, and
//! load then save gives the same bytes. Names start with "scene:" like the engine's scene tests.
const std = @import("std");
const e = @import("engine");
const scene = e.scene;
const ecs = e.ecs;
const types = @import("scene_types.zig");
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;

const alloc = std.testing.allocator;
const text = @embedFile("scenes/chapter1.zon");

fn newWorld() !ecs.World {
    e.sokol.time.setup();
    return ecs.World.init(alloc, .{ .threads = 0 });
}

fn count(w: *ecs.World, comptime T: type) usize {
    return w.query(.{T}).count();
}

test "scene: Courier's chapter loads with the objects the old level tables had" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var l = scene.loadBytes(&w, &prefabs, types.scene_path, text, .{ .diag = &diag }) catch |err| {
        std.debug.print("{s}\n", .{diag.message()});
        return err;
    };
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 145), l.entities.len);
    try std.testing.expectEqual(@as(usize, 26), count(&w, comps.Terrain));
    try std.testing.expectEqual(@as(usize, 28), count(&w, comps.Solid)); // + the bridge and the cracked wall
    try std.testing.expectEqual(@as(usize, 2), count(&w, comps.Hazard));
    try std.testing.expectEqual(@as(usize, 8), count(&w, comps.Ring));
    try std.testing.expectEqual(@as(usize, 5), count(&w, comps.Checkpoint));
    try std.testing.expectEqual(@as(usize, 10), count(&w, Enemy));
    try std.testing.expectEqual(@as(usize, 4), count(&w, comps.Npc));
    try std.testing.expectEqual(@as(usize, 8), count(&w, comps.Zone));
    try std.testing.expectEqual(@as(usize, 3), count(&w, comps.CameraRegion));
    try std.testing.expectEqual(@as(usize, 6), count(&w, comps.SpawnPoint));
    // A solid starts from its prefab: the region and one-way flag come from the prefab file.
    const plank = l.find(6).?;
    try std.testing.expect(w.get(comps.Solid, plank).?.one_way);
    try std.testing.expect(w.get(comps.Terrain, plank).?.region == .plank);
    // The checkpoint finds its lantern light through the stored id.
    const cp = w.get(comps.Checkpoint, l.find(33).?).?;
    try std.testing.expect(w.has(comps.Light, cp.light));
}

test "scene: Courier's chapter saves back to the same bytes" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, types.scene_path, text, .{});
    defer l.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(text, out.written());

    // And the saved text loads into a world that saves the same bytes again.
    const again_text = try scene.loader_dupeZ(alloc, out.written());
    defer alloc.free(again_text);
    var w2 = try newWorld();
    defer w2.deinit();
    var l2 = try scene.loadBytes(&w2, &prefabs, "again.zon", again_text, .{});
    defer l2.deinit();
    var out2: std.Io.Writer.Allocating = .init(alloc);
    defer out2.deinit();
    try scene.save(&w2, &prefabs, &out2.writer, .{});
    try std.testing.expectEqualStrings(out.written(), out2.written());
}

test "scene: every prefab file of the game parses and instantiates" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var n: usize = 0;
    for (types.file_names) |path| {
        if (!std.mem.startsWith(u8, path, "prefabs/")) continue;
        var diag: scene.Diag = .{};
        _ = scene.instantiate(&w, &prefabs, path, .{ .diag = &diag }) catch |err| {
            std.debug.print("{s}: {s}\n", .{ path, diag.message() });
            return err;
        };
        n += 1;
    }
    try std.testing.expect(n >= 20);
}
