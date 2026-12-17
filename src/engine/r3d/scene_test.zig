//! A 3D scene through the public scene API: every 3D component loads from a `.scene` file, the world
//! gets what the loader derives (`GlobalTransform3D`), and load then save then load then save gives
//! the same text.
const std = @import("std");
const stm = @import("sokol").time;
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const tr = @import("../transform.zig");
const comps = @import("components.zig");
const camera3d = @import("camera3d.zig");
const m3 = @import("../math3d.zig");

const alloc = std.testing.allocator;

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(comps.scene_components ++ .{tr.ChildOf});
        reg_ready = true;
    }
    return &reg_storage;
}

const text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "hero",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 1, 0, -3 }, .rot = .{ 0, 0.7071068, 0, 0.7071068 } },
    \\                .MeshRenderer = .{ .mesh = "art/hero.glb" },
    \\                .Animator = .{ .clip = "Idle-loop", .speed = 1.5 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "lantern",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 0, 1.2, 0 } },
    \\                .ChildOf = .{ .parent = 1 },
    \\                .SpotLight = .{ .intensity = 80, .range = 9, .cast_shadows = true },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .name = "sun",
    \\            .components = .{
    \\                .Transform3D = .{ .rot = .{ -0.5, 0.2, 0, 0.84 } },
    \\                .DirectionalLight = .{ .cascades = 3 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 4,
    \\            .name = "crystal",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 4, 1, 2 } },
    \\                .PointLight = .{ .color = "8fd0ff", .range = 5 },
    \\                .MeshRenderer = .{ .mesh = "art/crystal.glb", .cast_shadows = false },
    \\            },
    \\        },
    \\        .{
    \\            .id = 5,
    \\            .name = "orbit camera",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .Camera3D = .{ .fov_deg = 50, .priority = 1, .blend_in = .{ .ease = .{ .seconds = 0.6 } } },
    \\                .ThirdPersonOrbit = .{ .target = 1, .distance = 5, .pivot_offset = .{ 0, 1.5, 0 } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 6,
    \\            .name = "eye camera",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .Camera3D = .{ .enabled = false },
    \\                .FirstPerson = .{ .target = 1, .eye_offset = .{ 0, 1.7, 0 } },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

fn byName(w: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = w.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

fn saveToString(w: *ecs.World, prefabs: *scene.Prefabs) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try scene.save(w, prefabs, &out.writer, .{});
    return out.toOwnedSlice();
}

test "r3d: a 3D scene file loads every 3D component and round trips" {
    stm.setup();
    var w = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .diag = &diag }) catch |e| {
        std.debug.print("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(@as(usize, 6), w.entityCount());
    const hero = byName(&w, "hero").?;
    const lantern = byName(&w, "lantern").?;
    // The loader gave every transform its world transform.
    try std.testing.expect(w.get(tr.GlobalTransform3D, hero) != null);
    try std.testing.expectEqualStrings("art/hero.glb", w.get(comps.MeshRenderer, hero).?.mesh);
    try std.testing.expectEqual(@as(f32, 1.5), w.get(comps.Animator, hero).?.speed);
    try std.testing.expectEqual(@as(u8, 3), w.get(comps.DirectionalLight, byName(&w, "sun").?).?.cascades);
    try std.testing.expect(w.get(comps.SpotLight, lantern).?.cast_shadows);
    try std.testing.expect(w.get(tr.ChildOf, lantern).?.parent.eql(hero));
    const orbit = w.get(comps.ThirdPersonOrbit, byName(&w, "orbit camera").?).?;
    try std.testing.expect(orbit.target.eql(hero));
    try std.testing.expectEqual(@as(f32, 5), orbit.distance);
    try std.testing.expect(!w.get(comps.Camera3D, byName(&w, "eye camera").?).?.enabled);
    try std.testing.expectEqual(@as(f32, 0.6), w.get(comps.Camera3D, byName(&w, "orbit camera").?).?.blend_in.ease.seconds);

    // The hierarchy works: after a tick the lantern sits above the hero.
    tr.install3D(&w);
    w.update(1.0 / 60.0);
    const lp = tr.world3(&w, lantern).?.pos;
    try std.testing.expect(lp.approx(m3.Vec3.v(1, 1.2, -3), 1e-4));

    // load -> save -> load -> save is a fixed point.
    const first_raw = try saveToString(&w, &prefabs);
    defer alloc.free(first_raw);
    const first = try alloc.dupeSentinel(u8, first_raw, 0);
    defer alloc.free(first);
    var w2 = try ecs.World.init(alloc, .{ .threads = 0 });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs2.deinit();
    var loaded2 = scene.loadBytes(&w2, &prefabs2, "t.scene", first, .{ .diag = &diag }) catch |e| {
        std.debug.print("{s}\n{s}\n", .{ diag.message(), first });
        return e;
    };
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
    // And the values survive.
    try std.testing.expect(std.mem.indexOf(u8, first, "\"art/hero.glb\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, ".FirstPerson") != null);
    // Vec3 and Quat are written like Vec2: lists, not named fields.
    try std.testing.expect(std.mem.indexOf(u8, first, ".pos = .{ 1, 0, -3 }, .rot = .{ 0, 0.7071068, 0, 0.7071068 }") != null);
}
