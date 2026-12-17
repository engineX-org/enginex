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
const text = @embedFile("scenes/chapter1.scene");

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
    // A solid starts from its prefab: the style and one-way flag come from the prefab file.
    const plank = l.find(6).?;
    try std.testing.expect(w.get(comps.Solid, plank).?.one_way);
    try std.testing.expectEqualStrings("styles/plank.style", w.get(comps.Terrain, plank).?.style);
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

test "scene: every prefab file of the game saves back to the same bytes" {
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var n: usize = 0;
    var bad: usize = 0;
    for (types.file_names) |path| {
        if (!std.mem.startsWith(u8, path, "prefabs/")) continue;
        const original = types.source().read(alloc, path) orelse return error.FileNotFound;
        defer alloc.free(original);
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        var diag: scene.Diag = .{};
        scene.savePrefab(&prefabs, path, &out.writer, .{ .diag = &diag }) catch |err| {
            std.debug.print("{s}: {s} {s}\n", .{ path, @errorName(err), diag.message() });
            return err;
        };
        if (!std.mem.eql(u8, original, out.written())) {
            std.debug.print("{s} differs; saved:\n{s}\n", .{ path, out.written() });
            bad += 1;
        }
        n += 1;
    }
    try std.testing.expectEqual(@as(usize, 24), n);
    try std.testing.expectEqual(@as(usize, 0), bad);
}

// ---------------------------------------------------------------------------- draw order

const order = @import("draw_order.zig");
const Dummy = struct { x: u8 = 0 };

/// A world with the chapter, three runtime lights (spawn sequences 1 to 3) and, with `shaken`, other
/// archetypes: an entity of a new shape first, a dummy component on every other light and sprite.
fn orderWorld(shaken: bool, l: *?scene.LoadResult, prefabs: *scene.Prefabs) !ecs.World {
    var w = try newWorld();
    errdefer w.deinit();
    if (shaken) {
        _ = w.spawn(.{ comps.Transform2D{}, comps.Light{ .energy = 0 }, Dummy{} });
        _ = w.spawn(.{ comps.Transform2D{}, Dummy{} });
    }
    l.* = try scene.loadBytes(&w, prefabs, types.scene_path, text, .{});
    for (1..4) |k| {
        const x: f32 = @floatFromInt(k * 100);
        const ent = w.spawn(.{ comps.Transform2D{ .pos = .{ .x = x, .y = 5 } }, comps.PrevTransform2D{}, comps.Light{ .energy = 1 }, comps.Spawned{ .seq = @intCast(k) } });
        if (shaken and k == 2) w.add(ent, Dummy{});
    }
    if (shaken) {
        inline for (.{ comps.Light, comps.Sprite }) |T| {
            var n: usize = 0;
            var it = w.query(.{T}).chunks();
            var picked: [256]ecs.Entity = undefined;
            while (it.next()) |ch| for (ch.entities()) |en| {
                if (n < picked.len) {
                    picked[n] = en;
                    n += 1;
                }
            };
            for (picked[0..n], 0..) |en, i| if (i % 2 == 0) w.add(en, Dummy{});
        }
    }
    return w;
}

/// What the plain query order gives: the ids of the lights as a query visits them.
fn plainLightIds(w: *ecs.World, out: []u32) usize {
    var n: usize = 0;
    var it = w.query(.{ comps.Light, e.scene.SceneId }).chunks();
    while (it.next()) |ch| for (ch.slice(e.scene.SceneId)) |sid| {
        if (n < out.len) {
            out[n] = sid.id;
            n += 1;
        }
    };
    return n;
}

test "draw order: lights are emitted in scene-id order, then spawn order, whatever the archetypes" {
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var la: ?scene.LoadResult = null;
    var wa = try orderWorld(false, &la, &prefabs);
    defer wa.deinit();
    defer la.?.deinit();
    var lb: ?scene.LoadResult = null;
    var wb = try orderWorld(true, &lb, &prefabs);
    defer wb.deinit();
    defer lb.?.deinit();

    // The test is only worth something when the archetype order differs: a query visits the lights of
    // the two worlds in different orders.
    var ia: [256]u32 = undefined;
    var ib: [256]u32 = undefined;
    const na = plainLightIds(&wa, &ia);
    const nb = plainLightIds(&wb, &ib);
    try std.testing.expectEqual(na, nb);
    try std.testing.expect(!std.mem.eql(u32, ia[0..na], ib[0..nb]));

    var out_a: std.ArrayList(e.gfx.Light) = .empty;
    defer out_a.deinit(e.fileio.alloc);
    var out_b: std.ArrayList(e.gfx.Light) = .empty;
    defer out_b.deinit(e.fileio.alloc);
    order.lights(&wa, 1.0, &out_a);
    order.lights(&wb, 1.0, &out_b);
    try std.testing.expect(out_a.items.len >= 5);
    try std.testing.expectEqual(out_a.items.len, out_b.items.len);
    for (out_a.items, out_b.items) |a, b| {
        try std.testing.expectEqual(a.pos.x, b.pos.x);
        try std.testing.expectEqual(a.pos.y, b.pos.y);
        try std.testing.expectEqual(a.energy, b.energy);
    }
    // Runtime lights come after every light of the scene, in the order they were spawned.
    const n = out_a.items.len;
    try std.testing.expectEqual(@as(f32, 100), out_a.items[n - 3].pos.x);
    try std.testing.expectEqual(@as(f32, 200), out_a.items[n - 2].pos.x);
    try std.testing.expectEqual(@as(f32, 300), out_a.items[n - 1].pos.x);
    // Scene lights follow the ids: the positions of the first ones match the file order.
    var last_id: u32 = 0;
    var it = wa.query(.{ comps.Light, e.scene.SceneId }).chunks();
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(alloc);
    while (it.next()) |ch| for (ch.slice(e.scene.SceneId)) |sid| try ids.append(alloc, sid.id);
    std.mem.sort(u32, ids.items, {}, std.sort.asc(u32));
    for (ids.items) |id| {
        try std.testing.expect(id > last_id);
        last_id = id;
    }
}

test "draw order: the sorted list of a draw loop does not depend on the archetypes" {
    var prefabs = scene.Prefabs.init(alloc, types.registry(), types.source());
    defer prefabs.deinit();
    var la: ?scene.LoadResult = null;
    var wa = try orderWorld(false, &la, &prefabs);
    defer wa.deinit();
    defer la.?.deinit();
    var lb: ?scene.LoadResult = null;
    var wb = try orderWorld(true, &lb, &prefabs);
    defer wb.deinit();
    defer lb.?.deinit();
    var pa: order.Ordered(f32) = .{};
    defer pa.list.deinit(e.fileio.alloc);
    var pb: order.Ordered(f32) = .{};
    defer pb.list.deinit(e.fileio.alloc);
    for ([_]struct { w: *ecs.World, p: *order.Ordered(f32) }{ .{ .w = &wa, .p = &pa }, .{ .w = &wb, .p = &pb } }) |c| {
        var it = c.w.query(.{ comps.Transform2D, comps.Sprite, ?e.scene.SceneId, ?comps.Spawned }).chunks();
        while (it.next()) |ch| {
            const sids = ch.slice(e.scene.SceneId);
            const sps = ch.slice(comps.Spawned);
            for (ch.slice(comps.Transform2D), ch.slice(comps.Sprite), 0..) |t, sp, i| {
                if (sp.art.len == 0) continue;
                c.p.add(order.keyAt(sids, sps, i), t.pos.x * 1000 + t.pos.y);
            }
        }
    }
    const sa = pa.sorted();
    const sb = pb.sorted();
    try std.testing.expect(sa.len > 20);
    try std.testing.expectEqual(sa.len, sb.len);
    for (sa, sb) |a, b| {
        try std.testing.expectEqual(a.key, b.key);
        try std.testing.expectEqual(a.p, b.p);
    }
}

test "scene: every style file of the game reads and saves back to the same bytes" {
    const terrain = @import("terrain.zig");
    var store = scene.Store(terrain.Style).init(alloc, types.source());
    defer store.deinit();
    var n: usize = 0;
    for (types.file_names) |name| {
        if (!std.mem.endsWith(u8, name, ".style")) continue;
        n += 1;
        var diag: scene.Diag = .{};
        const v = store.get(name, &diag) catch |err| {
            std.debug.print("{s}\n", .{diag.message()});
            return err;
        };
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try scene.Store(terrain.Style).writeText(&out.writer, v);
        const file = types.source().read(alloc, name).?;
        defer alloc.free(file);
        try std.testing.expectEqualStrings(file, out.written());
    }
    try std.testing.expect(n >= 5);
}
