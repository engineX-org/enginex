// zlinter-disable example_embed_file - the test loads the chapter from the binary, with no asset root
//! Courier's scene file through the public scene API: it loads, every prefab it uses loads, and
//! load then save gives the same bytes. Names start with "scene:" like the engine's scene tests.
const e = @import("enginex");
const std = @import("std");
const scene = e.scene;
const ecs = e.ecs;
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;
const types = @import("scene_types.zig");

const alloc = std.testing.allocator;
const text = @embedFile("scenes/chapter1.scene");
const physics2d = e.physics2d;
const transform = e.transform;

/// The entity the scene called `name` (the first one, in load order).
fn byName(w: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = w.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

fn newWorld() !ecs.World {
    return ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
}

fn count(w: *ecs.World, T: type) usize {
    return w.query(.{T}).count();
}

test "scene: Courier's chapter loads with the objects the old level tables had" {
    var w = try newWorld();
    defer w.deinit();
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var l = scene.loadBytes(&w, &prefabs, types.scene_path, text, .{ .diag = &diag }) catch |err| {
        e.log.err("{s}\n", .{diag.message()});
        return err;
    };
    defer l.deinit();
    // Every entity of the hierarchy has a name, and the three files hold the level in groups.
    try std.testing.expectEqual(@as(usize, 170), w.entityCount());
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ comps.Transform2D, ecs.Without(scene.Name) }).count());
    for ([_][]const u8{ "Terrain", "Props", "Lights", "Enemies", "NPCs", "Story" }) |g| try std.testing.expect(byName(&w, g) != null);
    try std.testing.expectEqual(@as(usize, 26), count(&w, comps.Terrain));
    try std.testing.expectEqual(@as(usize, 28), count(&w, comps.Solid)); // + the bridge and the cracked wall
    try std.testing.expectEqual(@as(usize, 2), count(&w, comps.Hazard));
    try std.testing.expectEqual(@as(usize, 8), count(&w, comps.Ring));
    try std.testing.expectEqual(@as(usize, 5), count(&w, comps.Checkpoint));
    try std.testing.expectEqual(@as(usize, 10), count(&w, Enemy));
    try std.testing.expectEqual(@as(usize, 4), count(&w, comps.Npc));
    try std.testing.expectEqual(@as(usize, 8), count(&w, comps.Zone));
    try std.testing.expectEqual(@as(usize, 3), w.get(e.camera2d.CameraConfiner2D, byName(&w, "main camera").?).?.regions.len);
    try std.testing.expectEqual(@as(usize, 5), count(&w, comps.SpawnPoint));
    // A solid starts from its prefab: the style and one-way flag come from the prefab file.
    const plank = byName(&w, "scaffold plank").?;
    try std.testing.expect(w.get(comps.Solid, plank).?.one_way);
    try std.testing.expectEqualStrings("styles/plank.style", w.get(comps.Terrain, plank).?.style);
    // The checkpoint finds its lantern light through the stored id.
    const cp = w.get(comps.Checkpoint, byName(&w, "yard lantern").?).?;
    try std.testing.expect(w.has(e.lights2d.PointLight2D, cp.light));
    try std.testing.expect(w.get(comps.ChildOf, cp.light).?.parent.eql(byName(&w, "yard lantern").?));
}

test "scene: Courier's chapter saves back to the same bytes" {
    var w = try newWorld();
    defer w.deinit();
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, types.scene_path, text, .{});
    defer l.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(text, out.written());

    // And the saved text loads into a world that saves the same bytes again.
    const again_text = try scene.dupeZ(alloc, out.written());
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
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var n: usize = 0;
    for (types.file_names) |path| {
        if (!std.mem.startsWith(u8, path, "prefabs/")) continue;
        var diag: scene.Diag = .{};
        _ = scene.instantiate(&w, &prefabs, path, .{ .diag = &diag }) catch |err| {
            e.log.err("{s}: {s}\n", .{ path, diag.message() });
            return err;
        };
        n += 1;
    }
    try std.testing.expect(n >= 20);
}

test "scene: every prefab file of the game saves back to the same bytes" {
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var n: usize = 0;
    var bad: usize = 0;
    for (types.file_names) |path| {
        if (!std.mem.startsWith(u8, path, "prefabs/")) continue;
        const original = sc.source().read(alloc, path) orelse return error.FileNotFound;
        defer alloc.free(original);
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        var diag: scene.Diag = .{};
        scene.savePrefab(&prefabs, path, &out.writer, .{ .diag = &diag }) catch |err| {
            e.log.err("{s}: {s} {s}\n", .{ path, @errorName(err), diag.message() });
            return err;
        };
        if (!std.mem.eql(u8, original, out.written())) {
            e.log.err("{s} differs; saved:\n{s}\n", .{ path, out.written() });
            bad += 1;
        }
        n += 1;
    }
    try std.testing.expectEqual(@as(usize, 28), n);
    try std.testing.expectEqual(@as(usize, 0), bad);
}

// ---------------------------------------------------------------------------- draw order

const Dummy = struct { x: u8 = 0 };

/// A world with the chapter, three runtime lights (spawn sequences 1 to 3) and, with `shaken`, other
/// archetypes: an entity of a new shape first, a dummy component on every other light and sprite.
fn orderWorld(shaken: bool, l: *?scene.LoadResult, prefabs: *scene.Prefabs) !ecs.World {
    var w = try newWorld();
    errdefer w.deinit();
    if (shaken) {
        _ = w.spawn(.{ comps.Transform2D{}, comps.GlobalTransform2D{}, e.lights2d.PointLight2D{ .intensity = 0 }, Dummy{} });
        _ = w.spawn(.{ comps.Transform2D{}, Dummy{} });
    }
    l.* = try scene.loadBytes(&w, prefabs, types.scene_path, text, .{});
    for (1..4) |k| {
        const x: f32 = @floatFromInt(k * 100);
        const ent = w.spawn(.{ comps.Transform2D{ .pos = .{ .x = x, .y = 5 } }, comps.GlobalTransform2D{ .pos = .{ .x = x, .y = 5 } }, comps.PrevTransform2D{}, e.lights2d.PointLight2D{ .intensity = 1 } });
        if (shaken and k == 2) w.add(ent, Dummy{});
    }
    if (shaken) {
        inline for (.{ e.lights2d.PointLight2D, e.sprite2d.Sprite2D }) |T| {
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

test "draw order: the sorted list of a draw loop does not depend on the archetypes" {
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var la: ?scene.LoadResult = null;
    var wa = try orderWorld(false, &la, &prefabs);
    defer wa.deinit();
    defer la.?.deinit();
    var lb: ?scene.LoadResult = null;
    var wb = try orderWorld(true, &lb, &prefabs);
    defer wb.deinit();
    defer lb.?.deinit();
    var pa: e.sprite2d.DrawList(f32) = .{};
    defer pa.list.deinit(e.fileio.alloc);
    var pb: e.sprite2d.DrawList(f32) = .{};
    defer pb.list.deinit(e.fileio.alloc);
    for ([_]struct { w: *ecs.World, p: *e.sprite2d.DrawList(f32) }{ .{ .w = &wa, .p = &pa }, .{ .w = &wb, .p = &pb } }) |c| {
        var it = c.w.query(.{ comps.Transform2D, e.sprite2d.Sprite2D, ?e.scene.SceneId }).chunks();
        while (it.next()) |ch| {
            const sids = ch.slice(e.scene.SceneId);
            for (ch.entities(), ch.slice(comps.Transform2D), ch.slice(e.sprite2d.Sprite2D), 0..) |ent, t, sp, i| {
                if (sp.texture.len == 0) continue;
                c.p.add(e.sprite2d.orderKey(c.w, ent, if (sids.len > 0) sids[i].id else null), t.pos.x * 1000 + t.pos.y);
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
    var sc = types.Scenes.init();
    var store = scene.Store(terrain.Style).init(alloc, sc.source());
    defer store.deinit();
    var n: usize = 0;
    for (types.file_names) |name| {
        if (!std.mem.endsWith(u8, name, ".style")) continue;
        n += 1;
        var diag: scene.Diag = .{};
        const v = store.get(name, &diag) catch |err| {
            e.log.err("{s}\n", .{diag.message()});
            return err;
        };
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try scene.Store(terrain.Style).writeText(&out.writer, v);
        const file = sc.source().read(alloc, name).?;
        defer alloc.free(file);
        try std.testing.expectEqualStrings(file, out.written());
    }
    try std.testing.expect(n >= 5);
}

test "scene: the hero is a prefab with three child lights, and a teleport moves them all" {
    var w = try newWorld();
    defer w.deinit();
    transform.install2D(&w);
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, types.scene_path, text, .{});
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 1), count(&w, comps.Player));
    const hero = byName(&w, "hero").?;
    try std.testing.expect(w.has(comps.Player, hero));
    try std.testing.expect(w.has(comps.Body2D, hero));
    try std.testing.expectEqual(physics2d.BodyKind.character, w.get(comps.Body2D, hero).?.kind);
    try std.testing.expectEqual(@as(f32, 192), w.get(comps.Transform2D, hero).?.pos.x);
    var lights: usize = 0;
    var it = w.query(.{ comps.ChildOf, e.lights2d.PointLight2D }).chunks();
    while (it.next()) |ch| for (ch.slice(comps.ChildOf)) |c| {
        if (c.parent.eql(hero)) lights += 1;
    };
    try std.testing.expectEqual(@as(usize, 3), lights);
    // The camera follows the hero by entity reference.
    try std.testing.expect(w.get(e.camera2d.CameraFollow2D, byName(&w, "main camera").?).?.target.eql(hero));

    const halo = byName(&w, "halo").?;
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 192), w.get(comps.GlobalTransform2D, halo).?.pos.x);
    try std.testing.expectEqual(@as(f32, 480 - 44), w.get(comps.GlobalTransform2D, halo).?.pos.y);
    // Respawn: the same entity moves, its lights come with it and are not interpolated across the gap.
    physics2d.teleport(&w, hero, e.math.v2(3000, 900));
    transform.settle2D(&w);
    try std.testing.expect(w.isAlive(hero) and w.isAlive(halo));
    try std.testing.expectEqual(@as(f32, 3000), w.get(comps.GlobalTransform2D, halo).?.pos.x);
    try std.testing.expectEqual(@as(f32, 900 - 44), w.get(comps.GlobalTransform2D, halo).?.pos.y);
    try std.testing.expectEqual(@as(f32, 3000), w.get(comps.PrevTransform2D, halo).?.pos.x);
    try std.testing.expectEqual(@as(usize, 1), count(&w, comps.Player));
}

test "scene: the background plates and fog bands are entities of backdrop.scene" {
    var w = try newWorld();
    defer w.deinit();
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, types.scene_path, text, .{});
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 4), count(&w, comps.Plate));
    try std.testing.expectEqual(@as(usize, 4), count(&w, e.sprite2d.Parallax2D));
    try std.testing.expectEqual(@as(usize, 4), count(&w, comps.FogLayer));
    const far = byName(&w, "mine far").?;
    try std.testing.expectEqual(comps.Realm.mine, w.get(comps.Plate, far).?.realm);
    try std.testing.expectEqual(@as(f32, 0.12), w.get(e.sprite2d.Parallax2D, far).?.factor.x);
    try std.testing.expectEqualStrings("art/bg/mine_far.png", w.get(e.sprite2d.Sprite2D, far).?.texture);
    try std.testing.expectEqualStrings("plates", w.get(e.sprite2d.Sprite2D, far).?.layer);
}

test "scene: the inspector shows only the style fields that belong to the style's kind" {
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    const terrain = @import("terrain.zig");
    var sc = types.Scenes.init();
    var store = scene.Store(terrain.Style).init(alloc, sc.source());
    defer store.deinit();
    const set = store.dataSet("style", ".style");
    const fields = e.editor.fields;
    const visible = struct {
        fn of(ds: scene.DataSet, bytes: []const u8, name: []const u8) bool {
            for (ds.fields.fields) |*f| {
                if (std.mem.eql(u8, f.name, name)) return fields.shown(&ds.fields, bytes, f);
            }
            unreachable;
        }
    }.of;
    var diag: scene.Diag = .{};
    const rock = try set.get("styles/rock_mine.style", &diag);
    for ([_][]const u8{ "rock", "lip", "edge", "rock_tint", "lip_tint", "roughness", "shade", "fill", "rim", "ink", "kind" }) |n| try std.testing.expect(visible(set, rock, n));
    for ([_][]const u8{ "walkway", "rope", "girder", "post", "crates", "wood" }) |n| try std.testing.expect(!visible(set, rock, n));
    const plank = try set.get("styles/plank.style", &diag);
    for ([_][]const u8{ "walkway", "rope", "wood", "fill", "rim" }) |n| try std.testing.expect(visible(set, plank, n));
    for ([_][]const u8{ "rock", "lip", "edge", "roughness", "girder", "post", "crates" }) |n| try std.testing.expect(!visible(set, plank, n));
    const beam = try set.get("styles/beam.style", &diag);
    try std.testing.expect(visible(set, beam, "girder") and !visible(set, beam, "walkway") and !visible(set, beam, "rock"));
    const timber = try set.get("styles/timber.style", &diag);
    try std.testing.expect(visible(set, timber, "post") and visible(set, timber, "crates") and visible(set, timber, "walkway") and !visible(set, timber, "rope"));
}

test "scene: Courier's levels load and unload as scenes of their own" {
    var w = try newWorld();
    defer w.deinit();
    var sc = types.Scenes.init();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &sc.registry, .source = sc.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var scenes = scene.Scenes.init(alloc, &w, &prefabs);
    defer scenes.deinit();
    _ = try scenes.load("scenes/outpost.scene", .{});
    const outpost = w.entityCount();
    try std.testing.expect(byName(&w, "yard lantern") != null and byName(&w, "lantern light") != null);
    try std.testing.expect(byName(&w, "mine lantern") == null);
    _ = try scenes.load("scenes/mine.scene", .{});
    try std.testing.expect(w.entityCount() > outpost);
    try std.testing.expect(byName(&w, "mine lantern") != null);
    try std.testing.expect(scenes.unload("scenes/outpost.scene"));
    try std.testing.expect(byName(&w, "yard lantern") == null);
    try std.testing.expect(byName(&w, "mine lantern") != null);
    // The title, then the chapter: change leaves only the new scene.
    _ = try scenes.change("scenes/backdrop.scene", .{});
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expect(byName(&w, "mine lantern") == null and byName(&w, "mine far") != null);
    _ = try scenes.change(types.scene_path, .{});
    try std.testing.expectEqual(@as(usize, 170), w.entityCount());
    scenes.unloadAll();
    try std.testing.expectEqual(@as(usize, 0), w.entityCount());
}

test "scene: the Inspector draws every Courier component with a unique ID per widget" {
    // Headless Dear ImGui: Collider2D.shape = capsule has two Vec2 payload fields, which once shared an ID.
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    var sc = types.Scenes.init();
    const r = try e.editor.id_check.run(alloc, &sc.registry);
    if (r.duplicates > 0) e.log.err("duplicate widget ID: {s}\n", .{r.firstText()});
    try std.testing.expectEqual(@as(u32, 0), r.duplicates);
    try std.testing.expect(r.components > 20);
}
