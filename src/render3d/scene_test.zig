//! A 3D scene through the public scene API: every 3D component loads from a `.scene` file, the world
//! gets what the loader derives (`GlobalTransform3D`), and load then save then load then save gives
//! the same text.
const camera3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const stm = @import("sokol").time;
const tr = @import("../transform.zig");

const alloc = std.testing.allocator;

fn registry() scene.Registry {
    return scene.Registry.init(scene.builtin_components);
}

const text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "hero",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 1, 0, -3 }, .rot_deg = .{ 0, 90, 0 } },
    \\                .Mesh3D = .{ .mesh = "art/hero.glb" },
    \\                .Animator3D = .{ .clip = "Idle-loop", .speed = 1.5 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "lantern",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 0, 1.2, 0 } },
    \\                .ChildOf = .{ .parent = 1 },
    \\                .SpotLight3D = .{ .intensity = 80, .range = 9, .cast_shadows = true },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .name = "sun",
    \\            .components = .{
    \\                .Transform3D = .{ .rot_deg = .{ -57.534, 38.954, -21.977 } },
    \\                .DirectionalLight3D = .{ .cascades = 3 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 4,
    \\            .name = "crystal",
    \\            .components = .{
    \\                .Transform3D = .{ .pos = .{ 4, 1, 2 } },
    \\                .PointLight3D = .{ .color = "8fd0ff", .range = 5 },
    \\                .Mesh3D = .{ .mesh = "art/crystal.glb", .cast_shadows = false },
    \\            },
    \\        },
    \\        .{
    \\            .id = 5,
    \\            .name = "orbit camera",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .Camera3D = .{ .fov_deg = 50, .priority = 1, .blend_in = .{ .ease = .{ .seconds = 0.6 } }, .dof = .{ .far = true, .far_distance = 12, .amount = 0.2, .shape = .circle, .quality = .high } },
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

test "render3d: a 3D scene file loads every 3D component and round trips" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(@as(usize, 6), w.entityCount());
    const hero = byName(&w, "hero").?;
    const lantern = byName(&w, "lantern").?;
    // The loader gave every transform its world transform.
    try std.testing.expect(w.get(tr.GlobalTransform3D, hero) != null);
    try std.testing.expectEqualStrings("art/hero.glb", w.get(comps.Mesh3D, hero).?.mesh);
    try std.testing.expectEqual(@as(f32, 1.5), w.get(comps.Animator3D, hero).?.speed);
    try std.testing.expectEqual(@as(u8, 3), w.get(comps.DirectionalLight3D, byName(&w, "sun").?).?.cascades);
    try std.testing.expect(w.get(comps.SpotLight3D, lantern).?.cast_shadows);
    try std.testing.expect(w.get(tr.ChildOf, lantern).?.parent.eql(hero));
    const orbit = w.get(comps.ThirdPersonOrbit, byName(&w, "orbit camera").?).?;
    try std.testing.expect(orbit.target.eql(hero));
    try std.testing.expectEqual(@as(f32, 5), orbit.distance);
    try std.testing.expect(!w.get(comps.Camera3D, byName(&w, "eye camera").?).?.enabled);
    try std.testing.expectEqual(@as(f32, 0.6), w.get(comps.Camera3D, byName(&w, "orbit camera").?).?.blend_in.ease.seconds);
    const dof = w.get(comps.Camera3D, byName(&w, "orbit camera").?).?.dof;
    try std.testing.expect(dof.far and !dof.near and dof.far_distance == 12 and dof.amount == 0.2 and dof.shape == .circle and dof.quality == .high);
    try std.testing.expect(!w.get(comps.Camera3D, byName(&w, "eye camera").?).?.dof.active());

    // The hierarchy works: after a tick the lantern sits above the hero.
    tr.install3D(&w);
    w.update(1.0 / 60.0);
    const lp = tr.world3D(&w, lantern).?.pos;
    try std.testing.expect(lp.approx(m3.Vec3.v(1, 1.2, -3), 1e-4));

    // load -> save -> load -> save is a fixed point.
    const first_raw = try saveToString(&w, &prefabs);
    defer alloc.free(first_raw);
    const first = try alloc.dupeSentinel(u8, first_raw, 0);
    defer alloc.free(first);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = scene.loadBytes(&w2, &prefabs2, "t.scene", first, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n{s}\n", .{ diag.message(), first });
        return e;
    };
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
    // And the values survive.
    try std.testing.expect(std.mem.find(u8, first, "\"art/hero.glb\"") != null);
    try std.testing.expect(std.mem.find(u8, first, ".FirstPerson") != null);
    // Vec3 and Quat are written like Vec2: lists, not named fields.
    try std.testing.expect(std.mem.find(u8, first, ".pos = .{ 1, 0, -3 }, .rot_deg = .{ 0, 90, 0 }") != null);
}

const gi_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "wall", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 2, .name = "crate", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube", .gi_mode = .dynamic } } },
    \\        .{ .id = 3, .name = "prop", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube", .gi_mode = .disabled } } },
    \\        .{ .id = 4, .name = "environment", .components = .{ .Environment = .{ .sdfgi_cascades = 6, .sdfgi_min_cell_size = 0.1, .sdfgi_bounce_feedback = 1.5, .sdfgi_use_occlusion = false } } },
    \\    },
    \\}
    \\
;

test "render3d: gi_mode and the SDFGI settings load, gi_mode defaults to static, and they round trip" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "gi.scene", gi_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(comps.Mesh3D.GiMode.static, w.get(comps.Mesh3D, byName(&w, "wall").?).?.gi_mode);
    try std.testing.expectEqual(comps.Mesh3D.GiMode.dynamic, w.get(comps.Mesh3D, byName(&w, "crate").?).?.gi_mode);
    try std.testing.expectEqual(comps.Mesh3D.GiMode.disabled, w.get(comps.Mesh3D, byName(&w, "prop").?).?.gi_mode);
    const e = w.get(comps.Environment, byName(&w, "environment").?).?;
    try std.testing.expectEqual(@as(u32, 6), e.sdfgi_cascades);
    try std.testing.expectEqual(@as(f32, 0.1), e.sdfgi_min_cell_size);
    try std.testing.expect(!e.sdfgi_use_occlusion);
    // The rest keep their defaults.
    try std.testing.expectEqual(@as(f32, 0.75), e.sdfgi_y_scale);
    try std.testing.expect(e.sdfgi_read_sky_light);

    const first_raw = try saveToString(&w, &prefabs);
    defer alloc.free(first_raw);
    const first = try alloc.dupeSentinel(u8, first_raw, 0);
    defer alloc.free(first);
    // The default is not written, the other two are.
    try std.testing.expect(std.mem.find(u8, first, ".gi_mode = .dynamic") != null);
    try std.testing.expect(std.mem.find(u8, first, ".gi_mode = .disabled") != null);
    try std.testing.expect(std.mem.find(u8, first, ".gi_mode = .static") == null);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = scene.loadBytes(&w2, &prefabs2, "gi.scene", first, .{ .diag = &diag }) catch |err| {
        log.err("{s}\n{s}\n", .{ diag.message(), first });
        return err;
    };
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
    try std.testing.expectEqual(comps.Mesh3D.GiMode.disabled, w2.get(comps.Mesh3D, byName(&w2, "prop").?).?.gi_mode);
}

const decal_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "wall", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube", .layers = 6 } } },
    \\        .{ .id = 2, .name = "plain", .components = .{ .Transform3D = .{}, .Decal = .{} } },
    \\        .{ .id = 3, .name = "oil", .components = .{ .Transform3D = .{ .pos = .{ 1, 0.5, 2 } }, .Decal = .{ .size = .{ 3, 1, 4 }, .texture_albedo = "decals/oil.png", .texture_normal = "decals/oil_n.png", .normal_fade = 0.4, .albedo_mix = 0.8, .distance_fade = true, .mask = 6, .modulate = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 } } } },
    \\    },
    \\}
    \\
;

test "render3d: decals load with their defaults, mesh layers load, and both round trip" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", decal_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(@as(u32, 6), w.get(comps.Mesh3D, byName(&w, "wall").?).?.layers);
    const d = w.get(comps.Decal, byName(&w, "plain").?).?;
    try std.testing.expect(d.enabled and d.size.x == 2 and d.size.y == 2 and d.size.z == 2);
    try std.testing.expect(d.emission_energy == 1 and d.albedo_mix == 1 and d.normal_fade == 0 and d.upper_fade == 0.3 and d.lower_fade == 0.3);
    try std.testing.expect(!d.distance_fade and d.distance_fade_begin == 40 and d.distance_fade_length == 10 and d.mask == 1048575);
    try std.testing.expect(d.modulate.r == 1 and d.modulate.a == 1 and d.texture_albedo.len == 0);
    const oil = w.get(comps.Decal, byName(&w, "oil").?).?;
    try std.testing.expectEqualStrings("decals/oil.png", oil.texture_albedo);
    try std.testing.expect(oil.size.z == 4 and oil.normal_fade == 0.4 and oil.mask == 6 and oil.distance_fade);
    const first = try saveToString(&w, &prefabs);
    defer alloc.free(first);
    try std.testing.expect(std.mem.find(u8, first, "\"decals/oil_n.png\"") != null);
    const first0 = try alloc.dupeSentinel(u8, first, 0);
    defer alloc.free(first0);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = try scene.loadBytes(&w2, &prefabs2, "t.scene", first0, .{ .diag = &diag });
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
}

const look_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "plain", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 2, .name = "reed", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube", .tint = "4a8c2a", .params = .{ 0.5, 2, 0, -1 } } } },
    \\    },
    \\}
    \\
;

test "render3d: a mesh's tint and params load, are white and zeros by default, and round trip" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", look_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    const plain = w.get(comps.Mesh3D, byName(&w, "plain").?).?;
    try std.testing.expect(plain.tint.r == 1 and plain.tint.g == 1 and plain.tint.b == 1 and plain.tint.a == 1);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, plain.params);
    const reed = w.get(comps.Mesh3D, byName(&w, "reed").?).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0x8c) / 255, reed.tint.g, 1e-6);
    try std.testing.expectEqual([4]f32{ 0.5, 2, 0, -1 }, reed.params);
    const first = try saveToString(&w, &prefabs);
    defer alloc.free(first);
    try std.testing.expect(std.mem.find(u8, first, ".params = .{ 0.5, 2, 0, -1 }") != null);
    try std.testing.expect(std.mem.find(u8, first, ".tint") != null);
    const first0 = try alloc.dupeSentinel(u8, first, 0);
    defer alloc.free(first0);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = try scene.loadBytes(&w2, &prefabs2, "t.scene", first0, .{ .diag = &diag });
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
}

const probe_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "plain", .components = .{ .Transform3D = .{}, .ReflectionProbe3D = .{} } },
    \\        .{ .id = 2, .name = "hall", .components = .{ .Transform3D = .{ .pos = .{ 0, 2, -6 } }, .ReflectionProbe3D = .{ .extents = .{ 6, 2, 9 }, .capture = .on_request, .box_projection = true, .blend_distance = 0.5, .interior = true, .ambient = .color, .ambient_color = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 1 }, .ambient_energy = 2, .intensity = 0.8, .resolution = 256, .max_distance = 40, .cull_mask = 3 } } },
    \\    },
    \\}
    \\
;

test "render3d: reflection probes load with their defaults and round trip, without their capture requests" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", probe_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    const p = w.get(comps.ReflectionProbe3D, byName(&w, "plain").?).?;
    try std.testing.expect(p.enabled and p.extents.x == 5 and p.extents.y == 3 and p.extents.z == 5);
    try std.testing.expect(p.capture == .once and !p.box_projection and p.blend_distance == 1 and !p.interior and p.ambient == .environment);
    try std.testing.expect(p.ambient_energy == 1 and p.intensity == 1 and p.resolution == 128 and p.max_distance == 100 and p.cull_mask == 0xfffff);
    const hall = w.get(comps.ReflectionProbe3D, byName(&w, "hall").?).?;
    try std.testing.expect(hall.capture == .on_request and hall.box_projection and hall.interior and hall.ambient == .color);
    try std.testing.expect(hall.extents.z == 9 and hall.ambient_color.g == 0.5 and hall.resolution == 256 and hall.cull_mask == 3);
    hall.requestCapture();
    const first = try saveToString(&w, &prefabs);
    defer alloc.free(first);
    try std.testing.expect(std.mem.find(u8, first, "requests") == null);
    const first0 = try alloc.dupeSentinel(u8, first, 0);
    defer alloc.free(first0);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = try scene.loadBytes(&w2, &prefabs2, "t.scene", first0, .{ .diag = &diag });
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
}

test "render3d: the Environment has no switch of its own for an effect, so a scene that sets one keeps the Environment unread" {
    const reg = registry();
    inline for (.{ "ssr", "ssil", "sdfgi", "glow", "volumetric_fog" }) |field| {
        var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
        defer w.deinit();
        var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
        defer prefabs.deinit();
        const old_scene = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"environment\", .components = .{ .Environment = .{ ." ++ field ++ " = true } } } } }";
        var kept = try scene.loadBytes(&w, &prefabs, "old.scene", old_scene, .{ .quiet = true });
        defer kept.deinit();
        try std.testing.expectEqual(@as(usize, 1), kept.problems.len);
        try std.testing.expect(std.mem.find(u8, kept.problems[0], "unknown field ." ++ field ++ " of Environment") != null);
    }
}

const terrain_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "plain", .components = .{ .Transform3D = .{}, .Terrain3D = .{} } },
    \\        .{ .id = 2, .name = "island", .components = .{ .Transform3D = .{ .pos = .{ 0, -2, 0 } }, .Terrain3D = .{ .heights = "terrain/island.r16", .size = .{ 256, 128 }, .height_min = -4, .height_max = 40, .splat = "terrain/splat.png", .layers = .{ .{ .albedo = "terrain/grass.png", .normal = "terrain/grass_n.png", .color = "e0f0d0", .tile = 3, .roughness = 0.7 }, .{ .albedo = "terrain/rock.png" } }, .lod_distance = 150, .visible = false, .cast_shadows = false, .render_layers = 5, .collision_layer = "world", .friction = 0.9 } } },
    \\    },
    \\}
    \\
;

test "render3d: terrains load with their defaults and round trip with their layers" {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.scene", terrain_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    const p = w.get(comps.Terrain3D, byName(&w, "plain").?).?;
    try std.testing.expect(p.heights.len == 0 and p.resolution == 65 and p.size.x == 64 and p.size.y == 64 and p.height_min == 0 and p.height_max == 10);
    try std.testing.expect(p.splat.len == 0 and p.layers.len == 0 and p.lod_distance == 0 and p.visible and p.cast_shadows and p.render_layers == 1);
    try std.testing.expect(p.collision_layer.len == 0 and p.friction == 0.6);
    const isl = w.get(comps.Terrain3D, byName(&w, "island").?).?;
    try std.testing.expectEqualStrings("terrain/island.r16", isl.heights);
    try std.testing.expect(isl.size.x == 256 and isl.size.y == 128 and isl.height_min == -4 and isl.height_max == 40 and isl.lod_distance == 150);
    try std.testing.expect(!isl.visible and !isl.cast_shadows and isl.render_layers == 5 and isl.friction == 0.9);
    try std.testing.expectEqualStrings("world", isl.collision_layer);
    try std.testing.expectEqual(@as(usize, 2), isl.layers.len);
    try std.testing.expectEqualStrings("terrain/grass_n.png", isl.layers[0].normal);
    try std.testing.expect(isl.layers[0].tile == 3 and isl.layers[0].roughness == 0.7);
    try std.testing.expect(isl.layers[1].tile == 4 and isl.layers[1].roughness == 0.9 and isl.layers[1].normal.len == 0);
    const first = try saveToString(&w, &prefabs);
    defer alloc.free(first);
    const first0 = try alloc.dupeSentinel(u8, first, 0);
    defer alloc.free(first0);
    var w2 = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w2.deinit();
    var prefabs2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs2.deinit();
    var loaded2 = try scene.loadBytes(&w2, &prefabs2, "t.scene", first0, .{ .diag = &diag });
    defer loaded2.deinit();
    const second = try saveToString(&w2, &prefabs2);
    defer alloc.free(second);
    try std.testing.expectEqualStrings(first, second);
}
