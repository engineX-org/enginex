const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const Entity = e.ecs.Entity;
const Transform2D = e.transform.Transform2D;
const gpa = std.testing.allocator;

const Checkpoint = struct { light: Entity = Entity.null_entity };
const Glow = struct { energy: f32 = 1 };
const Flicker = struct {};

const lantern_text = @embedFile("project/prefabs/lantern.scene");
const yard_text = @embedFile("project/scenes/yard.scene");

const files = [_]scene.EmbeddedFile{
    .{ .path = "scenes/yard.scene", .bytes = yard_text },
    .{ .path = "prefabs/lantern.scene", .bytes = lantern_text },
    .{ .path = "prefabs/lantern_big.scene", .bytes = @embedFile("project/prefabs/lantern_big.scene") },
    .{ .path = "prefabs/lamp_flame.scene", .bytes = @embedFile("project/prefabs/lamp_flame.scene") },
};
const embedded: scene.EmbeddedSource = .{ .files = &files };

const Fixture = struct {
    reg: scene.Registry,
    world: e.ecs.World,
    prefabs: scene.Prefabs,

    fn init(f: *Fixture, source: scene.Source) !void {
        f.reg = scene.Registry.init(scene.gameComponents(.{ Checkpoint, Glow, Flicker }));
        f.world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
        f.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &f.reg, .source = source });
    }

    fn deinit(f: *Fixture) void {
        f.prefabs.deinit();
        f.world.deinit();
    }
};

test "prefabs: a tree, a variant, removed components and removed nodes" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    var loaded = try scene.load(&f.world, &f.prefabs, "scenes/yard.scene", .{});
    defer loaded.deinit();
    const w = &f.world;

    const lantern = loaded.find(31).?;
    const flame = loaded.find(32).?;
    try std.testing.expectEqual(@as(f32, 1.1), w.get(Glow, flame).?.energy);
    try std.testing.expect(!w.has(Flicker, flame));
    try std.testing.expectEqualStrings("yard flame", w.get(scene.Name, flame).?.str);
    try std.testing.expectEqual(lantern, w.get(e.transform.ChildOf, flame).?.parent);
    try std.testing.expectEqual(flame, w.get(Checkpoint, lantern).?.light);
    try std.testing.expectEqual(lantern, w.get(scene.PrefabChild, flame).?.root);

    const big = loaded.find(40).?;
    const big_flame = loaded.find(41).?;
    try std.testing.expect(!w.has(Checkpoint, big));
    try std.testing.expectEqual(@as(f32, 3), w.get(Glow, big_flame).?.energy);
    try std.testing.expectEqual(@as(f32, 1.6), w.get(Transform2D, big).?.scale.x);
    try std.testing.expectEqual(@as(usize, 5), loaded.entities.len);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try scene.save(w, &f.prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(yard_text, out.written());
}

test "prefabs: savePrefab writes every prefab file as it was read" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    for (files[1..]) |file| {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try scene.savePrefab(&f.prefabs, file.path, &out.writer, .{});
        try std.testing.expectEqualStrings(file.bytes, out.written());
    }
}

test "prefabs: applyToPrefab writes an instance's values into its prefab file" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    var loaded = try scene.load(&f.world, &f.prefabs, "scenes/yard.scene", .{});
    defer loaded.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const writer = &out.writer;
    const lantern = loaded.find(31).?;

    // ANCHOR: apply
    try scene.applyToPrefab(&f.world, &f.prefabs, lantern, writer, .{});
    // ANCHOR_END: apply

    try std.testing.expect(std.mem.find(u8, out.written(), ".Glow = .{ .energy = 1.1 }") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), ".pos = .{ 96, 480 }") != null);
}

test "prefabs: where a value comes from" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    var loaded = try scene.load(&f.world, &f.prefabs, "scenes/yard.scene", .{});
    defer loaded.deinit();
    const w = &f.world;
    const glow = f.reg.find("Glow").?;
    const transform = f.reg.find("Transform2D").?;
    const flicker = f.reg.find("Flicker").?;
    const checkpoint = f.reg.find("Checkpoint").?;

    // ANCHOR: origin
    const flame = loaded.find(32).?;
    const energy = try scene.originOf(w, &f.prefabs, flame, glow, "energy");
    const offset = try scene.originOf(w, &f.prefabs, flame, transform, "pos");
    const chain = try scene.chainOf(w, &f.prefabs, flame);
    // ANCHOR_END: origin

    try std.testing.expectEqual(scene.OriginKind.overridden, energy.kind);
    try std.testing.expectEqual(scene.OriginKind.inherited, offset.kind);
    try std.testing.expectEqualStrings("prefabs/lantern.scene", offset.prefab.?);
    try std.testing.expectEqual(@as(usize, 2), chain.len);
    try std.testing.expectEqualStrings("prefabs/lamp_flame.scene", chain[0]);
    try std.testing.expectEqualStrings("prefabs/lantern.scene", chain[1]);
    try std.testing.expectError(error.NoSuchComponent, scene.originOf(w, &f.prefabs, flame, flicker, ""));
    const big = loaded.find(40).?;
    try std.testing.expectEqual(scene.OriginKind.removed, (try scene.originOf(w, &f.prefabs, big, checkpoint, "")).kind);
    try std.testing.expect((try scene.removedOf(w, &f.prefabs, big)).has(checkpoint));
}

test "prefabs: instantiate spawns the whole tree" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    const w = &f.world;

    // ANCHOR: instantiate
    var next_id: u32 = 100;
    const root = try scene.instantiate(w, &f.prefabs, "prefabs/lantern.scene", .{ .id = 99, .next_id = &next_id });
    // ANCHOR_END: instantiate

    try std.testing.expectEqual(@as(u32, 99), w.get(scene.SceneId, root).?.id);
    try std.testing.expectEqual(@as(u32, 102), next_id);
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
}

// ANCHOR: commands
fn placeLantern(cmd: *e.ecs.Commands) void {
    const lantern = cmd.instantiate("prefabs/lantern.scene");
    lantern.add(Transform2D{ .pos = .{ .x = 300, .y = 40 } });
}
// ANCHOR_END: commands

test "prefabs: a system instantiates a prefab through Commands and moves its root" {
    var f: Fixture = undefined;
    try f.init(embedded.source());
    defer f.deinit();
    const w = &f.world;
    w.borrowResource(scene.Prefabs, &f.prefabs);
    w.addSystem(.update, placeLantern);
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    var it = w.query(.{ Transform2D, e.ecs.Without(e.transform.ChildOf) }).chunks();
    const ch = it.next().?;
    try std.testing.expectEqual(@as(f32, 300), ch.slice(Transform2D)[0].pos.x);
}

const Changing = struct {
    lantern: [:0]const u8 = lantern_text,

    fn source(c: *const Changing) scene.Source {
        return .{ .ctx = c, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[:0]u8 {
        const c: *const Changing = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, path, "prefabs/lantern.scene")) return scene.dupeZ(alloc, c.lantern) catch null;
        return embedded.source().read(alloc, path);
    }
};

test "prefabs: reload shows a changed prefab file and keeps the scene's overrides" {
    var changing: Changing = .{};
    var f: Fixture = undefined;
    try f.init(changing.source());
    defer f.deinit();
    var diag: scene.Diag = .{};
    var loaded = try scene.load(&f.world, &f.prefabs, "scenes/yard.scene", .{});
    defer loaded.deinit();
    const prefabs = &f.prefabs;
    const world = &f.world;

    const lower = try std.mem.replaceOwned(u8, gpa, lantern_text, ".pos = .{ 0, -40 }", ".pos = .{ 0, -48 }");
    defer gpa.free(lower);
    const lower_z = try scene.dupeZ(gpa, lower);
    defer gpa.free(lower_z);
    changing.lantern = lower_z;

    // ANCHOR: reload
    try scene.reload(world, prefabs, &loaded, "scenes/yard.scene", .{ .diag = &diag });
    // ANCHOR_END: reload

    try std.testing.expectEqual(@as(f32, -48), world.get(Transform2D, loaded.find(33).?).?.pos.y);
    try std.testing.expectEqual(@as(f32, 1.1), world.get(Glow, loaded.find(32).?).?.energy);
}
