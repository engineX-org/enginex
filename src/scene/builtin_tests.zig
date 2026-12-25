const std = @import("std");
const log = @import("../log.zig");
const ecs = @import("../ecs/ecs.zig");
const profile = @import("../profile.zig");
const transform = @import("../transform.zig");
const scene = @import("scene.zig");

const alloc = std.testing.allocator;

var builtin_storage: scene.Registry = undefined;
var builtin_ready = false;

fn builtinRegistry() *const scene.Registry {
    if (!builtin_ready) {
        builtin_storage = scene.Registry.init(scene.builtin_components);
        builtin_ready = true;
    }
    return &builtin_storage;
}

var small_storage: scene.Registry = undefined;
var small_ready = false;

fn smallRegistry() *const scene.Registry {
    if (!small_ready) {
        small_storage = scene.Registry.init(.{transform.Transform2D});
        small_ready = true;
    }
    return &small_storage;
}

fn loadMessage(reg: *const scene.Registry, comptime component: []const u8) ![]const u8 {
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, reg, scene.Source.none);
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    const text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ ." ++ component ++ " = .{} } } } }";
    var r = scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .diag = &diag }) catch |err| {
        try std.testing.expectEqual(error.InvalidScene, err);
        return alloc.dupe(u8, diag.message());
    };
    r.deinit();
    return error.TestExpectedError;
}

test "scene: a scene with one of every built-in component loads with only the built-ins registered" {
    const reg = builtinRegistry();
    try std.testing.expectEqual(scene.builtin_components.len, reg.entries.len);

    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    try text.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (reg.entries, 0..) |en, i| try text.writer.print("    .{{ .id = {d}, .components = .{{ .{s} = .{{}} }} }},\n", .{ i + 1, en.name });
    try text.writer.writeAll("} }\n");
    const z = try scene.dupeZ(alloc, text.written());
    defer alloc.free(z);

    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, reg, scene.Source.none);
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "all.scene", z, .{ .diag = &diag }) catch |err| {
        log.err("{s}\n", .{diag.message()});
        return err;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(reg.entries.len, loaded.entities.len);
    for (loaded.entities, 0..) |ent, i| try std.testing.expect(w.hasId(ent, reg.ids[i]));
}

test "scene: the built-ins of a 2D build are the 2D modules and a 3D build adds the 3D ones" {
    const reg = builtinRegistry();
    for ([_][]const u8{ "Transform2D", "Sprite2D", "PointLight2D", "Tween", "AnimGraph", "Camera2D", "Body2D", "NavAgent2D", "SteerAgent" }) |name| {
        try std.testing.expect(reg.find(name) != null);
    }
    for ([_][]const u8{ "Transform3D", "Mesh3D", "Body3D", "NavAgent3D" }) |name| {
        try std.testing.expectEqual(profile.has3d, reg.find(name) != null);
    }
}

test "scene: a 3D component in a 2D build says which profile the game builds" {
    if (profile.has3d) return error.SkipZigTest;
    const msg = try loadMessage(builtinRegistry(), "Mesh3D");
    defer alloc.free(msg);
    try std.testing.expect(std.mem.indexOf(u8, msg, ".Mesh3D is a 3D component (enginex.render3d.components); this game builds the 2D profile") != null);
}

test "scene: a built-in the registry does not list names its module" {
    const msg = try loadMessage(smallRegistry(), "AnimGraph");
    defer alloc.free(msg);
    try std.testing.expect(std.mem.indexOf(u8, msg, ".AnimGraph is a built-in component (enginex.anim.components)") != null);
}

test "scene: a misspelled component lists the close names" {
    const msg = try loadMessage(builtinRegistry(), "Sprit2D");
    defer alloc.free(msg);
    try std.testing.expect(std.mem.indexOf(u8, msg, "unknown component .Sprit2D; did you mean .Sprite2D") != null);
    const none = try loadMessage(builtinRegistry(), "Nothing");
    defer alloc.free(none);
    try std.testing.expect(std.mem.indexOf(u8, none, "unknown component .Nothing") != null);
    try std.testing.expect(std.mem.indexOf(u8, none, "did you mean") == null);
}

const app = @import("../app.zig");

test "a game that lists only its own component gets every built-in from the runner" {
    const Own = struct { v: f32 = 0 };
    const Game = struct {
        pub const components = .{Own};
    };
    var h = try app.Harness(Game).init(alloc, .{ .name = "builtin-test", .assets = false, .audio = false });
    defer h.deinit();
    const names = .{ "Transform2D", "Camera2D", "Sprite2D", "PointLight2D", "Tween", "TimelinePlayer", "Body2D" };
    inline for (names) |name| try std.testing.expect(h.ctx.registry.find(name) != null);
    if (profile.has3d) for ([_][]const u8{ "Transform3D", "Mesh3D", "AnimGraph", "Body3D" }) |name| {
        try std.testing.expect(h.ctx.registry.find(name) != null);
    };
}
