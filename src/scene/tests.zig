//! Scene tests, all through the public API (`Registry`, `load`, `save`, `instantiate`). Names start
//! with "scene:" so `zig build test-scene` can run just these.
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const scene = @import("scene.zig");
const std = @import("std");
const stm = @import("sokol").time;

const alloc = std.testing.allocator;
const Entity = ecs.Entity;
const Vec2 = m.Vec2;

// ---------------------------------------------------------------------------- test components

const Mode = enum { calm, alert };
const Inner = struct { x: i32 = 1, y: f32 = 2 };
const Shape = union(enum) { none, box: Vec2, circle: f32 };

/// One field of every kind.
const Kitchen = struct {
    flag: bool = false,
    count: u8 = 3,
    big: i64 = -5,
    ratio: f32 = 0.5,
    mode: Mode = .calm,
    pos: Vec2 = .{},
    pos3: m3.Vec3 = .{},
    turn: m3.Quat = .{},
    turn_deg: m3.Vec3 = .{},
    tint: m.Color = .white,
    area: m.Rect = .{},
    arr: [3]u8 = .{ 1, 2, 3 },
    maybe: ?f32 = null,
    inner: Inner = .{},
    label: []const u8 = "",
    words: []const []const u8 = &.{},
    shape: Shape = .none,
    target: Entity = Entity.null_entity,
    friends: []const Entity = &.{},
    steps: scene.BoundedList(Inner, 3) = .{},
    art: []const u8 = "",
    cache: u32 = 7,

    pub const scene_skip = .{"cache"};
    pub const scene_runtime = .{"turn"};
    pub const scene_hints = .{
        .ratio = .{ .min = 0, .max = 1, .step = 0.01 },
        .art = .{ .asset = .texture },
    };

    fn sceneEql(a: Kitchen, b: Kitchen) bool {
        return a.flag == b.flag and a.count == b.count and std.mem.eql(u8, a.label, b.label) and
            a.words.len == b.words.len and a.friends.len == b.friends.len and a.inner.x == b.inner.x;
    }
};

/// A field without a default.
const Needs = struct { id: u32, note: []const u8 = "none" };

const Tag = struct {};

/// Builds `Wheel` and `Axle` when it is loaded.
const Car = struct {
    speed: f32 = 1,
    pub const scene_derives = .{ Wheel, Axle };
};
const Wheel = struct {
    turns: f32 = 1,
    pub const scene_derives = .{Hub};
};
const Axle = struct { len: f32 };
const Hub = struct {
    bolts: u8 = 0,

    pub fn sceneDerive(w: *ecs.World, ents: []const Entity) void {
        for (ents) |e| {
            if (w.get(Hub, e)) |h| h.bolts = 5;
        }
    }
};

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = physics2d.Layers(enum { world, hero }).Collider2D;

fn registry() scene.Registry {
    return scene.Registry.init(.{ physics2d.Transform2D, physics2d.ChildOf, physics2d.Body2D, Collider, Kitchen, Needs, Tag, Car });
}

fn newWorld() !ecs.World {
    return ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
}

fn embedded(comptime files: []const scene.EmbeddedFile) *const scene.EmbeddedSource {
    const S = struct {
        const src: scene.EmbeddedSource = .{ .files = files };
    };
    return &S.src;
}

fn saveToString(world: *ecs.World, prefabs: *scene.Prefabs) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try scene.save(world, prefabs, &out.writer, .{});
    return out.toOwnedSlice();
}

// ---------------------------------------------------------------------------- tests

test "scene: every field kind round trips and the saved text is canonical" {
    const reg = registry();
    // The canonical text: ids ascending, one component per line, only fields that differ from the
    // defaults.
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .name = "a \"quoted\" name",
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 2256, 480.5 }, .rot_deg = 450 },
        \\                .Kitchen = .{ .flag = true, .count = 200, .big = -9000000000, .ratio = 0.25, .mode = .alert, .pos = .{ 1, 2 }, .pos3 = .{ 1, -2.5, 3 }, .turn_deg = .{ 12, -270, 450 }, .tint = "ffb36b", .area = .{ 1, 2, 3, 4 }, .arr = .{ 9, 8, 7 }, .maybe = 1.5, .inner = .{ .x = -4 }, .label = "hi\nthere", .words = .{ "one", "two" }, .shape = .{ .box = .{ 3, 4 } }, .target = 2, .friends = .{ 2, 1 }, .steps = .{ .{ .x = 5, .y = 2 }, .{ .x = 1, .y = 0.5 } }, .art = "art/x.png" },
        \\                .Tag = .{},
        \\            },
        \\        },
        \\        .{
        \\            .id = 2,
        \\            .components = .{
        \\                .Kitchen = .{ .tint = .{ 1.5, 0.5, 0.25 }, .maybe = 0, .shape = .{ .circle = 2 } },
        \\                .Needs = .{ .id = 5 },
        \\            },
        \\        },
        \\        .{
        \\            .id = 7,
        \\            .name = "empty",
        \\            .components = .{},
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.zon", text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    try std.testing.expectEqual(@as(usize, 3), loaded.entities.len);
    try std.testing.expectEqual(@as(u32, 8), loaded.next_id);

    const a = loaded.find(1).?;
    const b = loaded.find(2).?;
    const k = w.get(Kitchen, a).?;
    try std.testing.expect(k.flag and k.count == 200 and k.big == -9000000000 and k.mode == .alert);
    try std.testing.expectEqual(@as(f32, 0.25), k.ratio);
    try std.testing.expectEqual(@as(f32, 480.5), w.get(physics2d.Transform2D, a).?.pos.y);
    try std.testing.expectEqual(@as(f32, 1.5), k.maybe.?);
    try std.testing.expectEqual(@as(i32, -4), k.inner.x);
    try std.testing.expectEqual(@as(f32, 2), k.inner.y); // not in the file: keeps its default
    try std.testing.expectEqualStrings("hi\nthere", k.label);
    try std.testing.expectEqualStrings("two", k.words[1]);
    try std.testing.expectEqual(@as(f32, 4), k.shape.box.y);
    try std.testing.expect(k.target.eql(b));
    try std.testing.expect(k.friends[1].eql(a));
    try std.testing.expectEqual(@as(usize, 2), k.steps.len);
    try std.testing.expectEqual(@as(i32, 5), k.steps.slice()[0].x);
    try std.testing.expectEqual(@as(f32, 2), k.steps.slice()[0].y);
    try std.testing.expectEqual(@as(f32, 0.5), k.steps.slice()[1].y);
    try std.testing.expectEqual(@as(f32, -2.5), k.pos3.y);
    try std.testing.expect(k.turn.approx(m3.Quat.fromEuler(std.math.degreesToRadians(12), std.math.degreesToRadians(-270), std.math.degreesToRadians(450)), 1e-5));
    try std.testing.expectEqual(@as(f32, 255.0 / 255.0), k.tint.a);
    try std.testing.expectEqual(m.Color.hex("ffb36b"), k.tint);
    try std.testing.expectEqual(@as(u32, 7), k.cache); // skipped: default
    try std.testing.expect(w.has(Tag, a));
    try std.testing.expectEqualStrings("a \"quoted\" name", w.get(scene.Name, a).?.str);
    try std.testing.expectEqual(@as(u32, 5), w.get(Needs, b).?.id);
    try std.testing.expectEqualStrings("none", w.get(Needs, b).?.note);

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    // Deterministic: a second save is the same bytes.
    const again = try saveToString(&w, &prefabs);
    defer alloc.free(again);
    try std.testing.expectEqualStrings(saved, again);
}

test "scene: a Vec3 and a Quat load from the named form and save as lists" {
    const reg = registry();
    const text =
        \\.{ .version = 1, .entities = .{
        \\  .{ .id = 1, .components = .{ .Kitchen = .{ .pos3 = .{ .x = 1, .z = 2 }, .turn_deg = .{ .y = 180 } } } },
        \\} }
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&w, &prefabs, "t.zon", text, .{});
    defer loaded.deinit();
    const k = w.get(Kitchen, loaded.find(1).?).?;
    try std.testing.expectEqual(@as(f32, 2), k.pos3.z);
    try std.testing.expectApproxEqAbs(@as(f32, 1), k.turn.y, 1e-6);
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".pos3 = .{ 1, 0, 2 }, .turn_deg = .{ 0, 180, 0 }") != null);
}

test "scene: load, save, load gives the same world" {
    const reg = registry();
    const text =
        \\.{ .version = 1, .entities = .{
        \\  .{ .id = 3, .components = .{ .Kitchen = .{ .label = "x", .target = 4 }, .Car = .{ .speed = 9 } } },
        \\  .{ .id = 4, .name = "n", .components = .{ .Kitchen = .{ .friends = .{ 3, 4 }, .words = .{} } } },
        \\} }
    ;
    var w1 = try newWorld();
    defer w1.deinit();
    var p1 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer p1.deinit();
    var l1 = try scene.loadBytes(&w1, &p1, "a.zon", text, .{});
    defer l1.deinit();
    const s1 = try saveToString(&w1, &p1);
    defer alloc.free(s1);

    var w2 = try newWorld();
    defer w2.deinit();
    var p2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer p2.deinit();
    const s1z = try scene.dupeZ(alloc, s1);
    defer alloc.free(s1z);
    var l2 = try scene.loadBytes(&w2, &p2, "b.zon", s1z, .{});
    defer l2.deinit();
    try std.testing.expectEqual(l1.entities.len, l2.entities.len);
    for (l1.ids, l1.entities, l2.entities) |id, e1, e2| {
        _ = id;
        const k1 = w1.get(Kitchen, e1).?;
        const k2 = w2.get(Kitchen, e2).?;
        try std.testing.expect((k1.*).sceneEql(k2.*));
    }
    const s2 = try saveToString(&w2, &p2);
    defer alloc.free(s2);
    try std.testing.expectEqualStrings(s1, s2);
}

test "scene: fields missing from a file keep their defaults" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "d.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{ .count = 9 }, .physics_none = .{} } } } }"[0..0] ++ ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{ .count = 9 } } } } }", .{});
    defer l.deinit();
    const k = w.get(Kitchen, l.find(1).?).?;
    try std.testing.expectEqual(@as(u8, 9), k.count);
    try std.testing.expectEqual(@as(f32, 0.5), k.ratio);
    try std.testing.expectEqual(@as([3]u8, .{ 1, 2, 3 }), k.arr);
    try std.testing.expect(k.maybe == null);
}

fn firstProblem(prefabs: *scene.Prefabs, name: []const u8, text: [:0]const u8) ![]u8 {
    var w = try newWorld();
    defer w.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, prefabs, name, text, .{ .diag = &diag, .quiet = true }) catch |err| {
        try std.testing.expectEqual(error.InvalidScene, err);
        try std.testing.expectEqual(@as(usize, 0), w.entityCount());
        return alloc.dupe(u8, diag.message());
    };
    defer loaded.deinit();
    if (loaded.problems.len == 0) return error.TestExpectedError;
    return alloc.dupe(u8, loaded.problems[0]);
}

fn expectProblem(prefabs: *scene.Prefabs, name: []const u8, text: [:0]const u8, expected_msg: []const u8) !void {
    const quiet = prefabs.quiet;
    prefabs.quiet = true;
    defer prefabs.quiet = quiet;
    const got = try firstProblem(prefabs, name, text);
    defer alloc.free(got);
    if (std.mem.find(u8, got, expected_msg) == null) {
        log.err("message was:\n{s}\nwanted: {s}\n", .{ got, expected_msg });
        return error.TestUnexpectedMessage;
    }
}

fn expectError(text: [:0]const u8, expected_err: anyerror, expected_msg: []const u8) !void {
    try std.testing.expectEqual(error.InvalidScene, expected_err);
    const reg = registry();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    try expectProblem(&prefabs, "bad.zon", text, expected_msg);
}

test "scene: errors name the file, line and column" {
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Nope = .{} } },
        \\} }
    , error.InvalidScene, "bad.zon:2:35: error: unknown component .Nope");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{
        \\        .Kitchen = .{ .count = 1, .speed = 2 },
        \\    } },
        \\} }
    , error.InvalidScene, "bad.zon:3:36: error: unknown field .speed of Kitchen (fields: .flag, .count");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Kitchen = .{ .count = 300 } } },
        \\} }
    , error.InvalidScene, "bad.zon:2:57: error: integer 300 does not fit u8");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Kitchen = .{ .steps = .{ .{}, .{}, .{}, .{} } } } },
        \\} }
    , error.InvalidScene, "bad.zon:2:57: error: expected at most 3 items, found 4");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Kitchen = .{ .mode = .sleepy } } },
        \\} }
    , error.InvalidScene, "unknown value .sleepy for Mode (expected one of: .calm, .alert)");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Needs = .{ .note = "x" } } },
        \\} }
    , error.InvalidScene, "bad.zon:2:43: error: missing field .id of Needs");
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1 }, .{ .id = 1 },
        \\} }
    , error.InvalidScene, "bad.zon:2:19: error: duplicate entity id 1");
    try expectError(".{ .version = 2, .entities = .{} }", error.InvalidScene, "bad.zon:1:15: error: unsupported version 2");
    try expectError(".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Tag = 5 } } } }", error.InvalidScene, "Tag has no fields");
    try expectError(".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{ .count = } } } } }", error.InvalidScene, "bad.zon:1:");
}

test "scene: an entity reference to a missing id is an error" {
    try expectError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Kitchen = .{ .target = 99 } } },
        \\} }
    , error.InvalidScene, "bad.zon:2:58: error: entity reference 99 does not name any entity of this scene");
}

test "scene: references work across entities and ChildOf builds a hierarchy" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "h.zon",
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 10, .components = .{ .ChildOf = .{ .parent = 11 }, .Transform2D = .{ .pos = .{ 6, -52 } } } },
        \\    .{ .id = 11, .components = .{ .Transform2D = .{ .pos = .{ 100, 200 } } } },
        \\} }
    , .{});
    defer l.deinit();
    const child = l.find(10).?;
    const parent = l.find(11).?;
    try std.testing.expect(w.get(physics2d.ChildOf, child).?.parent.eql(parent));
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".Transform2D = .{ .pos = .{ 6, -52 } }") != null);
    try std.testing.expect(std.mem.find(u8, saved, ".ChildOf = .{ .parent = 11 }") != null);
}

test "scene: saving a reference to an entity without an id fails" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "r.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{} } } } }", .{});
    defer l.deinit();
    const stray = w.spawn(.{Tag{}});
    w.get(Kitchen, l.find(1).?).?.target = stray;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.UnsavedReference, scene.save(&w, &prefabs, &out.writer, .{ .diag = &diag }));
    try std.testing.expect(std.mem.find(u8, diag.message(), "no scene id") != null);
    // A dead entity saves as null.
    w.destroy(stray);
    var out2: std.Io.Writer.Allocating = .init(alloc);
    defer out2.deinit();
    try scene.save(&w, &prefabs, &out2.writer, .{});
    try std.testing.expect(std.mem.find(u8, out2.written(), ".target = null") != null);
}

test "scene: prefab values are the baseline and only overrides are saved" {
    const reg = registry();
    const files = embedded(&.{.{
        .path = "prefabs/rock.scene",
        .bytes =
        \\.{ .version = 1, .components = .{
        \\    .Kitchen = .{ .count = 42, .label = "rock", .words = .{ "a", "b" } },
        \\    .Tag = .{},
        \\    .Transform2D = .{ .scale = .{ 2, 2 } },
        \\} }
        ,
    }});
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .name = "plain",
        \\            .prefab = "prefabs/rock.scene",
        \\            .components = .{},
        \\        },
        \\        .{
        \\            .id = 2,
        \\            .prefab = "prefabs/rock.scene",
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 5, 6 } },
        \\                .Kitchen = .{ .label = "moved" },
        \\                .Needs = .{ .id = 3 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var l = scene.loadBytes(&w, &prefabs, "p.zon", text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer l.deinit();
    const one = l.find(1).?;
    const two = l.find(2).?;
    try std.testing.expectEqual(@as(u8, 42), w.get(Kitchen, one).?.count);
    try std.testing.expectEqualStrings("rock", w.get(Kitchen, one).?.label);
    try std.testing.expectEqual(@as(u8, 42), w.get(Kitchen, two).?.count); // prefab value survives the override
    try std.testing.expectEqualStrings("moved", w.get(Kitchen, two).?.label);
    try std.testing.expectEqual(@as(f32, 2), w.get(physics2d.Transform2D, two).?.scale.x);
    try std.testing.expectEqual(@as(f32, 5), w.get(physics2d.Transform2D, two).?.pos.x);
    try std.testing.expectEqualStrings("prefabs/rock.scene", w.get(scene.PrefabLink, two).?.path);
    // Instances share one parsed copy of the prefab.
    try std.testing.expectEqual(@as(u32, 1), prefabs.map.count());

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    // Changing a field at run time makes it an override on the next save.
    w.get(Kitchen, one).?.count = 1;
    const edited = try saveToString(&w, &prefabs);
    defer alloc.free(edited);
    try std.testing.expect(std.mem.find(u8, edited, ".Kitchen = .{ .count = 1 }") != null);
}

test "scene: instantiate makes a runtime entity from a prefab" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/rock.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 5 }, .Car = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    const e = try scene.instantiate(&w, &prefabs, "prefabs/rock.scene", .{});
    try std.testing.expectEqual(@as(u8, 5), w.get(Kitchen, e).?.count);
    try std.testing.expect(!w.has(scene.SceneId, e)); // runtime entities are not saved
    try std.testing.expect(w.has(Wheel, e)); // derived
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "Kitchen") == null);

    const e2 = try scene.instantiate(&w, &prefabs, "prefabs/rock.scene", .{ .id = 40, .name = "r" });
    try std.testing.expectEqual(@as(u32, 40), w.get(scene.SceneId, e2).?.id);
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.FileNotFound, scene.instantiate(&w, &prefabs, "nope.zon", .{ .diag = &diag }));
    try std.testing.expect(std.mem.find(u8, diag.message(), "nope.zon: error: prefab file not found") != null);
}

test "scene: a prefab that is missing or broken is reported with its own file name" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/bad.scene", .bytes = ".{ .version = 1, .components = .{\n .Kitchen = .{ .count = 1 },\n .Nope = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try expectProblem(&prefabs, "s.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/bad.scene\" } } }", "prefabs/bad.scene:3:3: error: unknown component .Nope");
    try expectProblem(&prefabs, "s.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/none.scene\" } } }", "s.zon:1:");
    try expectProblem(&prefabs, "s.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/none.scene\" } } }", "prefab \"prefabs/none.scene\" not found");
}

test "scene: derived components exist after load and are not saved" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "c.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Car = .{ .speed = 3 } } } } }", .{});
    defer l.deinit();
    const e = l.find(1).?;
    try std.testing.expect(w.has(Wheel, e) and w.has(Axle, e));
    try std.testing.expectEqual(@as(f32, 1), w.get(Wheel, e).?.turns);
    w.get(Wheel, e).?.turns = 99;
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "Wheel") == null and std.mem.find(u8, saved, "Axle") == null);
    try std.testing.expect(std.mem.find(u8, saved, ".Car = .{ .speed = 3 }") != null);
}

fn expectCar(w: *ecs.World, e: Entity) !void {
    try std.testing.expectEqual(Car{ .speed = 3 }, w.get(Car, e).?.*);
    try std.testing.expectEqual(Wheel{}, w.get(Wheel, e).?.*);
    try std.testing.expectEqual(Axle{ .len = 0 }, w.get(Axle, e).?.*);
    try std.testing.expectEqual(Hub{ .bolts = 5 }, w.get(Hub, e).?.*);
}

test "scene: what a component derives through another is added by a load, a spawn, World.add and an add by component id" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "c.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Car = .{ .speed = 3 } } } } }", .{});
    defer l.deinit();
    try expectCar(&w, l.find(1).?);
    try expectCar(&w, w.spawn(.{Car{ .speed = 3 }}));
    const added = w.spawn(.{Tag{}});
    w.add(added, Car{ .speed = 3 });
    try expectCar(&w, added);
    const by_id = w.spawn(.{Tag{}});
    reg.entries[reg.find("Car").?].add(&w, by_id);
    w.get(Car, by_id).?.speed = 3;
    try expectCar(&w, by_id);
}

test "scene: the registry describes fields for an inspector" {
    const reg = registry();
    const i = reg.find("Kitchen").?;
    const f = reg.entries[i].fields;
    try std.testing.expectEqualStrings("Kitchen", f.name);
    try std.testing.expectEqual(scene.Kind.@"struct", f.kind);
    var names: usize = 0;
    for (f.fields) |fld| {
        names += 1;
        try std.testing.expect(!std.mem.eql(u8, fld.name, "cache")); // skipped fields are hidden
        if (std.mem.eql(u8, fld.name, "ratio")) {
            try std.testing.expectEqual(scene.Kind.float, fld.kind);
            try std.testing.expectEqual(@as(f32, 1), fld.hint.max.?);
            try std.testing.expectEqual(@offsetOf(Kitchen, "ratio"), fld.offset);
        }
        if (std.mem.eql(u8, fld.name, "art")) try std.testing.expectEqual(scene.AssetKind.texture, fld.hint.asset.?);
        if (std.mem.eql(u8, fld.name, "mode")) try std.testing.expectEqualStrings("alert", fld.names[1]);
        if (std.mem.eql(u8, fld.name, "target")) try std.testing.expectEqual(scene.Kind.entity, fld.kind);
        if (std.mem.eql(u8, fld.name, "pos3")) try std.testing.expectEqual(scene.Kind.vec3, fld.kind);
        if (std.mem.eql(u8, fld.name, "turn")) try std.testing.expectEqual(scene.Kind.quat, fld.kind);
        if (std.mem.eql(u8, fld.name, "shape")) try std.testing.expectEqual(@as(usize, 3), fld.names.len);
        if (std.mem.eql(u8, fld.name, "steps")) {
            try std.testing.expectEqual(scene.Kind.list, fld.kind);
            try std.testing.expectEqual(@as(u32, 3), fld.len);
        }
    }
    try std.testing.expectEqual(@as(usize, 21), names);
    const n = reg.find("Needs").?;
    try std.testing.expect(reg.entries[n].fields.fields[0].required);
    try std.testing.expect(!reg.entries[n].fields.fields[1].required);
    // Runtime state of the engine's own components is hidden.
    const b = reg.find("Body2D").?;
    for (reg.entries[b].fields.fields) |fld| try std.testing.expect(!std.mem.eql(u8, fld.name, "rt"));
    try std.testing.expect(reg.find("Collider2D") != null);
}

test "scene: a component can be added and removed through its entry" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    const e = w.spawn(.{Tag{}});
    const i = reg.find("Kitchen").?;
    reg.entries[i].add(&w, e);
    try std.testing.expectEqual(@as(u8, 3), w.get(Kitchen, e).?.count);
    reg.entries[i].remove(&w, e);
    try std.testing.expect(!w.has(Kitchen, e) and w.has(Tag, e));
}

test "scene: unload destroys the loaded entities" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "u.zon", ".{ .version = 1, .entities = .{ .{ .id = 1 }, .{ .id = 2 } } }", .{});
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 2), w.entityCount());
    l.unload(&w);
    try std.testing.expectEqual(@as(usize, 0), w.entityCount());
}

// A component with a field the format cannot hold is a compile error that names the field, so it
// has no runtime test. Uncommenting this makes `zig build test` fail with
//   scene: Bad.handle has type *u32, which cannot be saved. Add it to `scene_skip` or change its type
//
//     const Bad = struct { handle: *u32 };
//     const bad_reg = scene.Registry.init(.{Bad});

// ---------------------------------------------------------------------------- prefab trees, variants, removal

fn loadOk(w: *ecs.World, prefabs: *scene.Prefabs, text: [:0]const u8) !scene.LoadResult {
    var diag: scene.Diag = .{};
    return scene.loadBytes(w, prefabs, "s.zon", text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
}

/// A scene load that must fail; returns the message for the caller to check.
fn loadFails(prefabs: *scene.Prefabs, text: [:0]const u8, expected_msg: []const u8) !void {
    try expectProblem(prefabs, "s.zon", text, expected_msg);
}

const tree_prefab =
    \\.{ .version = 1, .entities = .{
    \\    .{ .local = 1, .name = "root", .components = .{ .Transform2D = .{}, .Kitchen = .{ .count = 10 } } },
    \\    .{ .local = 2, .name = "left", .components = .{
    \\        .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ -5, 0 } },
    \\        .Kitchen = .{ .count = 20, .target = 1 },
    \\        .Tag = .{},
    \\    } },
    \\    .{ .local = 3, .name = "right", .components = .{
    \\        .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 5, 0 } },
    \\        .Kitchen = .{ .count = 30 },
    \\        .Car = .{},
    \\    } },
    \\} }
;

test "scene: a prefab tree spawns its root and children with the hierarchy" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/tree.scene", .bytes = tree_prefab }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 5, .prefab = \"prefabs/tree.scene\", .components = .{ .Transform2D = .{ .pos = .{ 100, 200 } } } } } }");
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 3), l.entities.len);
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    // The nodes the file gave no id take fresh ones, in prefab order.
    try std.testing.expectEqualSlices(u32, &.{ 5, 6, 7 }, l.ids);
    try std.testing.expectEqual(@as(u32, 8), l.next_id);
    const root = l.find(5).?;
    const left = l.find(6).?;
    const right = l.find(7).?;
    try std.testing.expectEqual(@as(f32, 100), w.get(physics2d.Transform2D, root).?.pos.x);
    try std.testing.expectEqual(@as(u8, 10), w.get(Kitchen, root).?.count);
    try std.testing.expectEqual(@as(u8, 20), w.get(Kitchen, left).?.count);
    try std.testing.expect(w.get(physics2d.ChildOf, left).?.parent.eql(root));
    try std.testing.expect(w.get(physics2d.ChildOf, right).?.parent.eql(root));
    try std.testing.expectEqual(@as(f32, -5), w.get(physics2d.Transform2D, left).?.pos.x);
    try std.testing.expect(w.get(Kitchen, left).?.target.eql(root)); // an entity field naming a local id
    try std.testing.expect(w.has(Tag, left) and w.has(Wheel, right)); // components and what they derive
    try std.testing.expectEqualStrings("left", w.get(scene.Name, left).?.str);
    try std.testing.expectEqualStrings("root", w.get(scene.Name, root).?.str);
    try std.testing.expectEqual(@as(u32, 2), w.get(scene.PrefabChild, right).?.node);
    try std.testing.expect(w.get(scene.PrefabChild, right).?.root.eql(root));
    try std.testing.expect(!w.has(scene.PrefabChild, root));

    // The nodes the prefab gained are written with the ids they took, and the file then loads to the
    // same ids and saves to the same bytes.
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 5,
        \\            .prefab = "prefabs/tree.scene",
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 100, 200 } },
        \\            },
        \\            .children = .{
        \\                .{ .local = 2, .id = 6 },
        \\                .{ .local = 3, .id = 7 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    , saved);
    try expectRoundTrip(files.source(), saved);
}

/// Loads `text`, saves it, and expects the same bytes back.
fn expectRoundTrip(source: scene.Source, text: []const u8) !void {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = source });
    defer prefabs.deinit();
    const z = try scene.dupeZ(alloc, text);
    defer alloc.free(z);
    var l = try loadOk(&w, &prefabs, z);
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 0), l.warnings.len);
    const again = try saveToString(&w, &prefabs);
    defer alloc.free(again);
    try std.testing.expectEqualStrings(text, again);
}

const variant_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 1, .label = \"base\", .ratio = 0.1 }, .Tag = .{}, .Transform2D = .{ .scale = .{ 2, 2 } } } }" },
    .{ .path = "prefabs/mid.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/base.scene\", .components = .{ .Kitchen = .{ .count = 2, .label = \"mid\" } } }" },
    .{ .path = "prefabs/top.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/mid.scene\", .components = .{ .Kitchen = .{ .label = \"top\" }, .Needs = .{ .id = 8 } } }" },
};

test "scene: a variant chain applies base first and the last layer wins" {
    const reg = registry();
    const files = embedded(&variant_files);
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/top.scene\", .components = .{ .Kitchen = .{ .ratio = 0.9 } } } } }");
    defer l.deinit();
    const e = l.find(1).?;
    const k = w.get(Kitchen, e).?;
    try std.testing.expectEqualStrings("top", k.label); // top over mid over base
    try std.testing.expectEqual(@as(u8, 2), k.count); // mid over base
    try std.testing.expectEqual(@as(f32, 0.9), k.ratio); // the scene over base
    try std.testing.expect(w.has(Tag, e)); // from base
    try std.testing.expectEqual(@as(u32, 8), w.get(Needs, e).?.id); // added by top
    try std.testing.expectEqual(@as(f32, 2), w.get(physics2d.Transform2D, e).?.scale.x);
    // The scene saves only what the whole chain does not already say.
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".Kitchen = .{ .ratio = 0.9 }") != null);
    try std.testing.expect(std.mem.find(u8, saved, "Needs") == null and std.mem.find(u8, saved, "Tag") == null);
    try expectRoundTrip(files.source(), saved);
}

test "scene: a prefab that contains itself is a cycle with a readable path" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/a.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/b.scene\" }" },
        .{ .path = "prefabs/b.scene", .bytes = ".{ .version = 1,\n .components = .{},\n .prefab = \"prefabs/c.scene\" }" },
        .{ .path = "prefabs/c.scene", .bytes = ".{ .version = 1,\n\n    .prefab = \"prefabs/a.scene\" }" },
        .{ .path = "prefabs/self.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/self.scene\" }" },
    });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/a.scene\" } } }", "prefabs/c.scene:3:15: error: prefab cycle: prefabs/a.scene -> prefabs/b.scene -> prefabs/c.scene -> prefabs/a.scene");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/self.scene\" } } }", "prefabs/self.scene:1:28: error: prefab cycle: prefabs/self.scene -> prefabs/self.scene");
}

test "scene: a scene file that instances itself, or a file that instances it, loads a placeholder with the chain as its problem" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "scenes/self.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"scenes/self.scene\" } } }" },
        .{ .path = "scenes/a.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/m.scene\" } } }" },
        .{ .path = "prefabs/m.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .local = 1, .prefab = \"scenes/a.scene\" } } }" },
    });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    prefabs.quiet = true;
    for ([_][2][]const u8{
        .{ "scenes/self.scene", "error: prefab cycle: scenes/self.scene -> scenes/self.scene" },
        .{ "scenes/a.scene", "error: prefab cycle: prefabs/m.scene -> scenes/a.scene -> prefabs/m.scene" },
    }) |case| {
        var w = try newWorld();
        defer w.deinit();
        var loaded = try scene.load(&w, &prefabs, case[0], .{ .quiet = true });
        defer loaded.deinit();
        try std.testing.expectEqual(@as(usize, 1), loaded.problems.len);
        try std.testing.expect(std.mem.endsWith(u8, loaded.problems[0], case[1]));
        try std.testing.expectEqual(@as(usize, 1), w.entityCount());
        try std.testing.expect(w.get(scene.Unread, loaded.entities[0]).?.prefab != null);
    }
}

test "scene: removing a component at the scene and at a variant" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 4 }, .Tag = .{}, .Car = .{} } }" },
        .{ .path = "prefabs/lean.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/base.scene\", .remove = .{ .Tag } }" },
    });
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/base.scene",
        \\            .remove = .{ .Tag, .Car },
        \\            .components = .{},
        \\        },
        \\        .{
        \\            .id = 2,
        \\            .prefab = "prefabs/lean.scene",
        \\            .remove = .{ .Car },
        \\            .components = .{
        \\                .Kitchen = .{ .count = 9 },
        \\            },
        \\        },
        \\        .{
        \\            .id = 3,
        \\            .prefab = "prefabs/lean.scene",
        \\            .components = .{},
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, text);
    defer l.deinit();
    const a = l.find(1).?;
    const b = l.find(2).?;
    const c = l.find(3).?;
    try std.testing.expect(!w.has(Tag, a) and !w.has(Car, a) and !w.has(Wheel, a) and !w.has(Axle, a)); // and what Car derives
    try std.testing.expectEqual(@as(u8, 4), w.get(Kitchen, a).?.count);
    try std.testing.expect(!w.has(Tag, b) and !w.has(Car, b) and w.has(Kitchen, b)); // the variant's removal and the scene's
    try std.testing.expect(!w.has(Tag, c) and w.has(Car, c)); // only the variant's removal
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    // Removing at run time is saved as a removal; adding it back drops the line again.
    reg.entries[reg.find("Car").?].remove(&w, c);
    const edited = try saveToString(&w, &prefabs);
    defer alloc.free(edited);
    try std.testing.expect(std.mem.find(u8, edited, ".remove = .{ .Car },") != null);
}

test "scene: a component a variant removed can be added again by the scene, from defaults" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 4, .label = \"base\" } } }" },
        .{ .path = "prefabs/lean.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/base.scene\", .remove = .{ .Kitchen } }" },
    });
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/lean.scene",
        \\            .components = .{
        \\                .Kitchen = .{ .count = 8 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, text);
    defer l.deinit();
    const k = w.get(Kitchen, l.find(1).?).?;
    try std.testing.expectEqual(@as(u8, 8), k.count);
    try std.testing.expectEqualStrings("", k.label); // not base's: the variant removed that component
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);
    const o = try scene.originOf(&w, &prefabs, l.find(1).?, reg.find("Kitchen").?, "count");
    try std.testing.expectEqual(scene.OriginKind.added, o.kind);
}

test "scene: removing a component the prefab chain does not have is an error" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{} } }" },
        .{ .path = "prefabs/bad.scene", .bytes = ".{ .version = 1,\n .prefab = \"prefabs/base.scene\",\n .remove = .{ .Tag } }" },
    });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/base.scene\", .remove = .{ .Tag } } } }", "s.zon:2:59: error: cannot remove Tag: the prefab chain of this entity does not have it");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/bad.scene\" } } }", "prefabs/bad.scene:3:15: error: cannot remove Tag");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .remove = .{ .Tag } } } }", ".remove takes components from a prefab");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/base.scene\", .remove = .{ .Nope } } } }", "unknown component .Nope");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/base.scene\", .remove = .{ .Kitchen }, .components = .{ .Kitchen = .{} } } } }", "component Kitchen is both removed and given");
}

const lamp_prefab =
    \\.{ .version = 1, .entities = .{
    \\    .{ .local = 1, .components = .{ .Transform2D = .{}, .Kitchen = .{ .count = 1 } } },
    \\    .{ .local = 2, .name = "bulb", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{}, .Kitchen = .{ .count = 2, .label = "bulb" }, .Tag = .{} } },
    \\    .{ .local = 3, .name = "shade", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{}, .Kitchen = .{ .count = 3 } } },
    \\} }
;

test "scene: a scene overrides, removes and adds components of children by local id" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 10,
        \\            .prefab = "prefabs/lamp.scene",
        \\            .components = .{},
        \\            .children = .{
        \\                .{
        \\                    .local = 2,
        \\                    .id = 40,
        \\                    .name = "red bulb",
        \\                    .remove = .{ .Tag },
        \\                    .components = .{
        \\                        .Kitchen = .{ .count = 7 },
        \\                    },
        \\                },
        \\                .{
        \\                    .local = 3,
        \\                    .id = 41,
        \\                    .components = .{
        \\                        .Needs = .{ .id = 1 },
        \\                        .Tag = .{},
        \\                    },
        \\                },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, text);
    defer l.deinit();
    try std.testing.expectEqualSlices(u32, &.{ 10, 40, 41 }, l.ids);
    const root = l.find(10).?;
    const bulb = l.find(40).?;
    const shade = l.find(41).?;
    try std.testing.expectEqual(@as(u8, 7), w.get(Kitchen, bulb).?.count); // overridden
    try std.testing.expectEqualStrings("bulb", w.get(Kitchen, bulb).?.label); // kept from the prefab
    try std.testing.expect(!w.has(Tag, bulb)); // removed
    try std.testing.expectEqualStrings("red bulb", w.get(scene.Name, bulb).?.str);
    try std.testing.expect(w.has(Tag, shade) and w.has(Needs, shade)); // added
    try std.testing.expectEqual(@as(u8, 3), w.get(Kitchen, shade).?.count);
    try std.testing.expect(w.get(physics2d.ChildOf, shade).?.parent.eql(root));
    try std.testing.expectEqualStrings("shade", w.get(scene.Name, shade).?.str);
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);
}

test "scene: child scene ids survive a reordered prefab, new nodes get fresh ids, removed nodes warn" {
    const reg = registry();
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/lamp.scene",
        \\            .components = .{},
        \\            .children = .{
        \\                .{ .local = 2, .id = 40 },
        \\                .{ .local = 3, .id = 30 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    // The same two nodes in the other order: the ids stay with the local ids.
    const reordered =
        \\.{ .version = 1, .entities = .{
        \\    .{ .local = 1, .components = .{ .Transform2D = .{}, .Kitchen = .{ .count = 1 } } },
        \\    .{ .local = 3, .name = "shade", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{}, .Kitchen = .{ .count = 3 } } },
        \\    .{ .local = 2, .name = "bulb", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{}, .Kitchen = .{ .count = 2, .label = "bulb" }, .Tag = .{} } },
        \\} }
    ;
    {
        const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
        try expectRoundTrip(files.source(), text);
    }
    {
        const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = reordered }});
        var w = try newWorld();
        defer w.deinit();
        var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
        defer prefabs.deinit();
        var l = try loadOk(&w, &prefabs, text);
        defer l.deinit();
        try std.testing.expectEqualSlices(u32, &.{ 1, 30, 40 }, l.ids); // spawn order follows the prefab
        try std.testing.expectEqual(@as(u8, 3), w.get(Kitchen, l.find(30).?).?.count);
        try std.testing.expectEqual(@as(u8, 2), w.get(Kitchen, l.find(40).?).?.count);
        const saved = try saveToString(&w, &prefabs);
        defer alloc.free(saved);
        try std.testing.expectEqualStrings(text, saved); // the file does not change when the prefab is reordered
        try std.testing.expectEqual(@as(usize, 0), l.warnings.len);
    }
    {
        // A node the prefab gained: it takes a fresh id above every id of the file.
        const bigger =
            \\.{ .version = 1, .entities = .{
            \\    .{ .local = 1, .components = .{ .Transform2D = .{} } },
            \\    .{ .local = 2, .components = .{ .ChildOf = .{ .parent = 1 } } },
            \\    .{ .local = 3, .components = .{ .ChildOf = .{ .parent = 1 } } },
            \\    .{ .local = 4, .name = "new", .components = .{ .ChildOf = .{ .parent = 1 }, .Tag = .{} } },
            \\} }
        ;
        const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = bigger }});
        var w = try newWorld();
        defer w.deinit();
        var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
        defer prefabs.deinit();
        var l = try loadOk(&w, &prefabs, text);
        defer l.deinit();
        try std.testing.expectEqualSlices(u32, &.{ 1, 40, 30, 41 }, l.ids);
        try std.testing.expectEqualStrings("new", w.get(scene.Name, l.find(41).?).?.str);
        const saved = try saveToString(&w, &prefabs);
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, ".{ .local = 4, .id = 41 },") != null);
        try expectRoundTrip(files.source(), saved);
    }
    {
        // A node the prefab lost: its entry is dropped with a warning that has the line and column.
        const smaller =
            \\.{ .version = 1, .entities = .{
            \\    .{ .local = 1, .components = .{ .Transform2D = .{} } },
            \\    .{ .local = 2, .components = .{ .ChildOf = .{ .parent = 1 } } },
            \\} }
        ;
        const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = smaller }});
        var w = try newWorld();
        defer w.deinit();
        var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
        defer prefabs.deinit();
        var l = try loadOk(&w, &prefabs, text);
        defer l.deinit();
        try std.testing.expectEqual(@as(usize, 2), l.entities.len);
        try std.testing.expectEqual(@as(usize, 1), l.warnings.len);
        try std.testing.expectEqualStrings("s.zon:10:29: warning: prefab \"prefabs/lamp.scene\" has no child 3 any more; its entry is dropped", l.warnings[0]);
        try std.testing.expect(l.find(30) == null);
        const saved = try saveToString(&w, &prefabs);
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, "30") == null);
    }
}

test "scene: errors in children entries name the line and column" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .children = .{ .{ .local = 2, .id = 1 } } } } }", "s.zon:2:");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .children = .{} } } }", ".children changes the nodes of a prefab, so it needs a .prefab");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .children = .{ .{ .id = 4 } } } } }", "child without a .local id");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .children = .{ .{ .local = 2 }, .{ .local = 2 } } } } }", "child 2 is listed twice");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .children = .{ .{ .local = 2, .remove = .{ .Needs } } } } } }", "cannot remove Needs");
}

test "scene: a variant of a tree overrides its nodes and a nested prefab is reached by a path" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
        .{ .path = "prefabs/street.scene", .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .local = 1, .components = .{ .Transform2D = .{} } },
        \\    .{ .local = 7, .name = "lamp a", .prefab = "prefabs/lamp.scene", .components = .{
        \\        .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 10, 0 } },
        \\        .Kitchen = .{ .count = 50 },
        \\    }, .children = .{
        \\        .{ .local = 2, .components = .{ .Kitchen = .{ .count = 51 } }, .remove = .{ .Tag } },
        \\    } },
        \\} }
        },
        .{ .path = "prefabs/street2.scene", .bytes =
        \\.{ .version = 1, .prefab = "prefabs/street.scene", .children = .{
        \\    .{ .local = .{ 7, 3 }, .components = .{ .Kitchen = .{ .label = "deep" } } },
        \\} }
        },
    });
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/street2.scene",
        \\            .components = .{},
        \\            .children = .{
        \\                .{ .local = 7, .id = 2 },
        \\                .{ .local = .{ 7, 2 }, .id = 3 },
        \\                .{
        \\                    .local = .{ 7, 3 },
        \\                    .id = 4,
        \\                    .components = .{
        \\                        .Kitchen = .{ .label = "scene" },
        \\                    },
        \\                },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var l = try loadOk(&w, &prefabs, text);
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 4), l.entities.len);
    const lamp = l.find(2).?;
    const bulb = l.find(3).?;
    const shade = l.find(4).?;
    try std.testing.expectEqual(@as(u8, 50), w.get(Kitchen, lamp).?.count);
    try std.testing.expectEqual(@as(f32, 10), w.get(physics2d.Transform2D, lamp).?.pos.x);
    try std.testing.expect(w.get(physics2d.ChildOf, lamp).?.parent.eql(l.find(1).?));
    try std.testing.expectEqual(@as(u8, 51), w.get(Kitchen, bulb).?.count);
    try std.testing.expect(!w.has(Tag, bulb));
    try std.testing.expect(w.get(physics2d.ChildOf, bulb).?.parent.eql(lamp)); // a node of the nested prefab points at the nested root
    try std.testing.expectEqualStrings("scene", w.get(Kitchen, shade).?.label); // scene over street2 ("deep") over lamp
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    // A missing child in a prefab file is an error (a scene only warns).
    const bad = embedded(&.{
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
        .{ .path = "prefabs/bad.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/lamp.scene\", .children = .{\n    .{ .local = 9 },\n} }" },
    });
    var p2 = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = bad.source() });
    defer p2.deinit();
    try loadFails(&p2, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/bad.scene\" } } }", "prefabs/bad.scene:2:17: error: prefab \"prefabs/lamp.scene\" has no child 9");
}

test "scene: instantiate spawns a tree and gives its nodes ids from next_id" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    const r = try scene.instantiate(&w, &prefabs, "prefabs/lamp.scene", .{});
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    try std.testing.expect(!w.has(scene.SceneId, r));
    var next: u32 = 100;
    const r2 = try scene.instantiate(&w, &prefabs, "prefabs/lamp.scene", .{ .id = 99, .next_id = &next });
    try std.testing.expectEqual(@as(u32, 102), next);
    try std.testing.expectEqual(@as(u32, 99), w.get(scene.SceneId, r2).?.id);
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.InvalidScene, scene.instantiate(&w, &prefabs, "prefabs/lamp.scene", .{ .id = 5, .diag = &diag }));
    try std.testing.expect(std.mem.find(u8, diag.message(), "needs InstanceOptions.next_id") != null);
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".{ .local = 2, .id = 100 },") != null);
    try std.testing.expect(std.mem.find(u8, saved, ".{ .local = 3, .id = 101 },") != null);
}

test "scene: save writes the differences from the whole chain, also for children" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\" } } }");
    defer l.deinit();
    const root = l.find(1).?;
    const bulb = l.find(2).?;
    const shade = l.find(3).?;
    const kitchen = reg.find("Kitchen").?;
    // Reparenting a child is an override of ChildOf.parent; the prefab's own parent link is not.
    const other = w.spawn(.{ scene.SceneId{ .id = 50 }, Tag{} });
    w.get(physics2d.ChildOf, shade).?.parent = other;
    w.get(Kitchen, bulb).?.count = 9;
    w.get(scene.Name, bulb).?.* = .{ .str = "renamed" };
    reg.entries[reg.find("Tag").?].remove(&w, bulb);
    reg.entries[kitchen].remove(&w, root);
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/lamp.scene",
        \\            .remove = .{ .Kitchen },
        \\            .components = .{},
        \\            .children = .{
        \\                .{
        \\                    .local = 2,
        \\                    .id = 2,
        \\                    .name = "renamed",
        \\                    .remove = .{ .Tag },
        \\                    .components = .{
        \\                        .Kitchen = .{ .count = 9 },
        \\                    },
        \\                },
        \\                .{
        \\                    .local = 3,
        \\                    .id = 3,
        \\                    .components = .{
        \\                        .ChildOf = .{ .parent = 50 },
        \\                    },
        \\                },
        \\            },
        \\        },
        \\        .{
        \\            .id = 50,
        \\            .components = .{
        \\                .Tag = .{},
        \\            },
        \\        },
        \\    },
        \\}
        \\
    , saved);
    try expectRoundTrip(files.source(), saved);
}

test "scene: origin metadata tells inherited, overridden, added and removed" {
    const reg = registry();
    const files = embedded(&variant_files);
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/top.scene\", .remove = .{ .Tag }, .components = .{ .Kitchen = .{ .ratio = 0.9 }, .Car = .{} } } } }");
    defer l.deinit();
    const e = l.find(1).?;
    const kitchen = reg.find("Kitchen").?;
    const car = reg.find("Car").?;
    const tag = reg.find("Tag").?;
    const needs = reg.find("Needs").?;
    const xform = reg.find("Transform2D").?;

    const chain = try scene.chainOf(&w, &prefabs, e);
    try std.testing.expectEqual(@as(usize, 3), chain.len);
    try std.testing.expectEqualStrings("prefabs/base.scene", chain[0]);
    try std.testing.expectEqualStrings("prefabs/top.scene", chain[2]);

    // label: set by base, mid, then top. The entity did not touch it.
    var o = try scene.originOf(&w, &prefabs, e, kitchen, "label");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    try std.testing.expectEqualStrings("prefabs/top.scene", o.prefab.?);
    try std.testing.expectEqual(@as(u16, 1), o.depth);
    // count: base 1, mid 2, top left it alone.
    o = try scene.originOf(&w, &prefabs, e, kitchen, "count");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    try std.testing.expectEqualStrings("prefabs/mid.scene", o.prefab.?);
    try std.testing.expectEqual(@as(u16, 2), o.depth);
    // big: nobody changed it, so the component's first layer has it.
    o = try scene.originOf(&w, &prefabs, e, kitchen, "big");
    try std.testing.expectEqualStrings("prefabs/base.scene", o.prefab.?);
    try std.testing.expectEqual(@as(u16, 3), o.depth);
    // ratio: the scene changed it; the value it replaced came from base.
    o = try scene.originOf(&w, &prefabs, e, kitchen, "ratio");
    try std.testing.expectEqual(scene.OriginKind.overridden, o.kind);
    try std.testing.expectEqualStrings("prefabs/base.scene", o.prefab.?);
    // The whole component counts as overridden when any field is.
    o = try scene.originOf(&w, &prefabs, e, kitchen, "");
    try std.testing.expectEqual(scene.OriginKind.overridden, o.kind);
    // Added by top, and by the scene.
    o = try scene.originOf(&w, &prefabs, e, needs, "id");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    try std.testing.expectEqualStrings("prefabs/top.scene", o.prefab.?);
    o = try scene.originOf(&w, &prefabs, e, car, "");
    try std.testing.expectEqual(scene.OriginKind.added, o.kind);
    try std.testing.expect(o.prefab == null and o.depth == 0);
    // Removed here: the chain has Tag, the entity does not.
    o = try scene.originOf(&w, &prefabs, e, tag, "");
    try std.testing.expectEqual(scene.OriginKind.removed, o.kind);
    try std.testing.expectEqualStrings("prefabs/base.scene", o.prefab.?);
    const gone = try scene.removedOf(&w, &prefabs, e);
    try std.testing.expect(gone.has(tag) and !gone.has(kitchen));
    // Changing a field at run time shows up at once.
    w.get(physics2d.Transform2D, e).?.scale = .{ .x = 3, .y = 2 };
    o = try scene.originOf(&w, &prefabs, e, xform, "scale");
    try std.testing.expectEqual(scene.OriginKind.overridden, o.kind);
    o = try scene.originOf(&w, &prefabs, e, xform, "pos");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    // Bad questions.
    try std.testing.expectError(error.UnknownField, scene.originOf(&w, &prefabs, e, kitchen, "nope"));
    try std.testing.expectError(error.NoSuchComponent, scene.originOf(&w, &prefabs, e, reg.find("Collider2D").?, ""));
}

test "scene: origin metadata of a tree child, and of an entity without a prefab" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .children = .{ .{ .local = 2, .id = 9, .components = .{ .Kitchen = .{ .count = 5 } } } } }, .{ .id = 20, .components = .{ .Kitchen = .{} } } } }");
    defer l.deinit();
    const bulb = l.find(9).?;
    const kitchen = reg.find("Kitchen").?;
    var o = try scene.originOf(&w, &prefabs, bulb, kitchen, "count");
    try std.testing.expectEqual(scene.OriginKind.overridden, o.kind);
    try std.testing.expectEqualStrings("prefabs/lamp.scene", o.prefab.?);
    o = try scene.originOf(&w, &prefabs, bulb, kitchen, "label");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    // ChildOf.parent names the root, which only exists per instance: still inherited.
    o = try scene.originOf(&w, &prefabs, bulb, reg.find("ChildOf").?, "parent");
    try std.testing.expectEqual(scene.OriginKind.inherited, o.kind);
    o = try scene.originOf(&w, &prefabs, l.find(20).?, kitchen, "count");
    try std.testing.expectEqual(scene.OriginKind.added, o.kind);
    try std.testing.expectEqual(@as(usize, 0), (try scene.chainOf(&w, &prefabs, l.find(20).?)).len);
}

// ---------------------------------------------------------------------------- performance

fn ms() f64 {
    return stm.ms(stm.now());
}

test "scene: loading 10000 entities, with the time printed" {
    const reg = registry();
    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    const n = 10_000;
    try text.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (1..n + 1) |i| {
        try text.writer.print("    .{{ .id = {d}, .prefab = \"prefabs/p.scene\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, {d}.5 }} }}, .Kitchen = .{{ .count = {d}, .label = \"e{d}\", .target = {d} }} }} }},\n", .{ i, i, i % 100, i % 200, i, if (i > 1) i - 1 else 1 });
    }
    try text.writer.writeAll("} }\n");
    const bytes = try scene.dupeZ(alloc, text.written());
    defer alloc.free(bytes);

    const files = embedded(&.{.{ .path = "prefabs/p.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .words = .{ \"x\" } }, .Car = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    // How much of the load is the ZON parser itself (std.zig.Ast and Zoir), which every .zon reader pays.
    const tp0 = ms();
    {
        var ast = try std.zig.Ast.parse(alloc, bytes, .{ .mode = .zon });
        defer ast.deinit(alloc);
        var zoir = try std.zig.ZonGen.generate(alloc, ast, .{});
        defer zoir.deinit(alloc);
    }
    const tp1 = ms();
    const t0 = ms();
    var l = try scene.loadBytes(&w, &prefabs, "big.zon", bytes, .{});
    const t1 = ms();
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, n), w.entityCount());
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    const t2 = ms();
    try scene.save(&w, &prefabs, &out.writer, .{});
    const t3 = ms();
    log.debug("scene: loaded {d} entities ({d} KiB of text) in {d:.2} ms (ZON parse alone {d:.2} ms), saved in {d:.2} ms ({s})\n", .{ n, bytes.len / 1024, t1 - t0, tp1 - tp0, t3 - t2, @tagName(@import("builtin").mode) });
}

fn lampScene(n: usize) ![:0]u8 {
    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    try text.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (0..n) |k| {
        const id = k * 5 + 1;
        try text.writer.print("    .{{ .id = {d}, .prefab = \"prefabs/lamp_top.scene\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, 7 }} }} }}, .children = .{{ .{{ .local = 2, .id = {d} }}, .{{ .local = 3, .id = {d} }}, .{{ .local = 4, .id = {d} }}, .{{ .local = 5, .id = {d}, .components = .{{ .Kitchen = .{{ .count = 9 }} }} }} }} }},\n", .{ id, k, id + 1, id + 2, id + 3, id + 4 });
    }
    try text.writer.writeAll("} }\n");
    return scene.dupeZ(alloc, text.written());
}

test "scene: loading 2000 instances of a five-entity prefab tree with a two-level variant chain" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/lamp_base.scene", .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .local = 1, .components = .{ .Transform2D = .{}, .Kitchen = .{ .words = .{ "x" } }, .Car = .{} } },
        \\    .{ .local = 2, .name = "a", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 1, 0 } }, .Kitchen = .{ .count = 2, .target = 1 }, .Tag = .{} } },
        \\    .{ .local = 3, .name = "b", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 2, 0 } }, .Kitchen = .{ .count = 3 } } },
        \\    .{ .local = 4, .name = "c", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 3, 0 } }, .Kitchen = .{ .count = 4 } } },
        \\    .{ .local = 5, .name = "d", .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 4, 0 } }, .Kitchen = .{ .count = 5 } } },
        \\} }
        },
        .{ .path = "prefabs/lamp_mid.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/lamp_base.scene\", .components = .{ .Kitchen = .{ .count = 11 } }, .children = .{ .{ .local = 3, .components = .{ .Kitchen = .{ .label = \"mid\" } } } } }" },
        .{ .path = "prefabs/lamp_top.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/lamp_mid.scene\", .children = .{ .{ .local = 4, .remove = .{ .Kitchen } }, .{ .local = 5, .components = .{ .Kitchen = .{ .count = 55 } } } } }" },
    });
    const small = 500;
    const n = 2_000;
    var counts: [2]usize = undefined;
    for ([_]usize{ small, n }, &counts) |k, *count| {
        const sample = try lampScene(k);
        defer alloc.free(sample);
        var counting = std.testing.FailingAllocator.init(alloc, .{});
        var sw = try newWorld();
        defer sw.deinit();
        var sp = scene.Prefabs.init(.{ .gpa = counting.allocator(), .reg = &reg, .source = files.source() });
        defer sp.deinit();
        var sl = try loadOk(&sw, &sp, sample);
        defer sl.deinit();
        count.* = counting.allocations;
    }
    log.debug("scene: {d} allocations for {d} instances, {d} for {d}\n", .{ counts[0], small, counts[1], n });
    try std.testing.expect(counts[1] - counts[0] < small);
    const bytes = try lampScene(n);
    defer alloc.free(bytes);

    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    const t0 = ms();
    var l = try loadOk(&w, &prefabs, bytes);
    const t1 = ms();
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, n * 5), w.entityCount());
    try std.testing.expectEqual(@as(usize, 0), l.warnings.len);
    // Spot checks: the chain's layers, then the file's own override.
    const first = l.find(1).?;
    try std.testing.expectEqual(@as(u8, 11), w.get(Kitchen, first).?.count);
    try std.testing.expectEqualStrings("mid", w.get(Kitchen, l.find(3).?).?.label);
    try std.testing.expect(!w.has(Kitchen, l.find(4).?));
    try std.testing.expectEqual(@as(u8, 9), w.get(Kitchen, l.find(5).?).?.count);
    try std.testing.expect(w.get(Kitchen, l.find(2).?).?.target.eql(first));
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    const t2 = ms();
    try scene.save(&w, &prefabs, &out.writer, .{});
    const t3 = ms();
    // The saved file loads to the same entities and saves to the same bytes.
    try expectRoundTrip(files.source(), out.written());
    log.debug("scene: loaded {d} instances of a 5-entity tree ({d} entities, {d} KiB, 3-file variant chain) in {d:.2} ms, saved in {d:.2} ms ({s})\n", .{ n, n * 5, bytes.len / 1024, t1 - t0, t3 - t2, @tagName(@import("builtin").mode) });
}

// ---------------------------------------------------------------------------- .remove, .removed_children

test "scene: .remove takes enum literals and says so when it gets a string" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{}, .Tag = .{} } }" }});
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/base.scene\", .remove = .{ \"Tag\" } } } }", "s.zon:2:59: error: .remove names components as enum literals: write .Tag instead of \"Tag\"");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/base.scene\", .remove = .{ 3 } } } }", "s.zon:2:59: error: expected a component name like .Collider2D in .remove");
}

const post_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
    .{ .path = "prefabs/post.scene", .bytes =
    \\.{ .version = 1, .entities = .{
    \\    .{ .local = 1, .components = .{ .Transform2D = .{}, .Kitchen = .{ .count = 1 } } },
    \\    .{ .local = 2, .name = "lamp", .prefab = "prefabs/lamp.scene", .components = .{ .ChildOf = .{ .parent = 1 } } },
    \\    .{ .local = 3, .name = "arm", .components = .{ .ChildOf = .{ .parent = 2 }, .Kitchen = .{ .count = 30 } } },
    \\} }
    },
};

test "scene: a scene instance deletes children of its prefab with their descendants" {
    const reg = registry();
    const files = embedded(&post_files);
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    // The post has the nodes 1, 2 (a lamp with the nodes 2.2 and 2.3) and 3 (an arm on the lamp).
    var all = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/post.scene\" } } }");
    try std.testing.expectEqual(@as(usize, 5), w.entityCount());
    all.unload(&w);
    all.deinit();

    // A node of a nested prefab by path, and a plain node by its local id.
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/post.scene\", .removed_children = .{ .{ 2, 2 }, 3 } } } }");
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 3), l.entities.len);
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    var names: [3][]const u8 = undefined;
    for (l.entities, 0..) |e, i| names[i] = if (w.get(scene.Name, e)) |n| n.str else "";
    try std.testing.expectEqualStrings("", names[0]);
    try std.testing.expectEqualStrings("lamp", names[1]);
    try std.testing.expectEqualStrings("shade", names[2]);
    // The lamp's reference to its parent still works; the arm's reference to the lamp is gone with the arm.
    try std.testing.expect(w.get(physics2d.ChildOf, l.entities[1]).?.parent.eql(l.entities[0]));

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "            .removed_children = .{ .{ 2, 2 }, 3 },\n") != null);
    try expectRoundTrip(files.source(), saved);
}

test "scene: removing a node removes what is nested in it and what hangs on it" {
    const reg = registry();
    const files = embedded(&post_files);
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    // Node 2 is the lamp: its nested bulb and shade go, and so does the arm whose parent is the lamp.
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/post.scene\", .removed_children = .{2} } } }");
    defer l.deinit();
    try std.testing.expectEqual(@as(usize, 1), w.entityCount());
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".removed_children = .{ 2 },") != null);
    try std.testing.expect(std.mem.find(u8, saved, ".children") == null);
}

test "scene: destroying a prefab child in the world saves as removed_children" {
    const reg = registry();
    const files = embedded(&.{.{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\" } } }");
    defer l.deinit();
    w.destroy(l.find(2).?); // the bulb
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .prefab = "prefabs/lamp.scene",
        \\            .components = .{},
        \\            .removed_children = .{ 2 },
        \\            .children = .{
        \\                .{ .local = 3, .id = 3 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    , saved);
    try expectRoundTrip(files.source(), saved);
    // Loading it again does not bring the bulb back.
    const z = try scene.dupeZ(alloc, saved);
    defer alloc.free(z);
    var w2 = try newWorld();
    defer w2.deinit();
    var l2 = try loadOk(&w2, &prefabs, z);
    defer l2.deinit();
    try std.testing.expectEqual(@as(usize, 2), w2.entityCount());
    try std.testing.expect(l2.find(2) == null);
}

test "scene: removed_children names a child the prefab has, with line and column" {
    const reg = registry();
    const files = embedded(&post_files);
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .removed_children = .{ 9 } } } }", "s.zon:2:69: error: prefab \"prefabs/lamp.scene\" has no child 9");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/post.scene\", .removed_children = .{ .{ 2, 7 } } } } }", "s.zon:2:69: error: prefab \"prefabs/post.scene\" has no child 2.7");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .removed_children = .{ 2 } } } }", ".removed_children deletes nodes of a prefab, so it needs a .prefab");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .removed_children = .{ 2, 2 } } } }", "child 2 is removed twice");
    try loadFails(&prefabs, ".{ .version = 1, .entities = .{\n .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .removed_children = .{2}, .children = .{ .{ .local = 2, .components = .{ .Tag = .{} } } } } } }", "child 2 is both removed and changed by .children");
}

// ---------------------------------------------------------------------------- saving prefab files

const lamp_canonical =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .local = 1,
    \\            .components = .{
    \\                .Transform2D = .{},
    \\                .Kitchen = .{ .count = 1 },
    \\            },
    \\        },
    \\        .{
    \\            .local = 2,
    \\            .name = "bulb",
    \\            .components = .{
    \\                .Transform2D = .{},
    \\                .ChildOf = .{ .parent = 1 },
    \\                .Kitchen = .{ .count = 2, .label = "bulb" },
    \\                .Tag = .{},
    \\            },
    \\        },
    \\        .{
    \\            .local = 3,
    \\            .name = "shade",
    \\            .components = .{
    \\                .Transform2D = .{},
    \\                .ChildOf = .{ .parent = 1 },
    \\                .Kitchen = .{ .count = 6 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const post_canonical =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .local = 1,
    \\            .components = .{
    \\                .Transform2D = .{},
    \\                .Kitchen = .{ .count = 1 },
    \\            },
    \\        },
    \\        .{
    \\            .local = 2,
    \\            .name = "lamp",
    \\            .prefab = "prefabs/lamp.scene",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 1 },
    \\            },
    \\            .children = .{
    \\                .{
    \\                    .local = 2,
    \\                    .remove = .{ .Tag },
    \\                    .components = .{
    \\                        .Kitchen = .{ .count = 20 },
    \\                    },
    \\                },
    \\            },
    \\        },
    \\        .{
    \\            .local = 3,
    \\            .name = "arm",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 2 },
    \\                .Kitchen = .{ .count = 30 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const lamp_big_canonical =
    \\.{
    \\    .version = 1,
    \\    .prefab = "prefabs/lamp.scene",
    \\    .components = .{
    \\        .Kitchen = .{ .count = 10 },
    \\    },
    \\    .children = .{
    \\        .{
    \\            .local = 2,
    \\            .name = "big bulb",
    \\            .remove = .{ .Tag },
    \\            .components = .{
    \\                .Car = .{},
    \\            },
    \\        },
    \\        .{
    \\            .local = 3,
    \\            .components = .{
    \\                .Kitchen = .{ .label = "shade" },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

fn expectSavedPrefab(prefabs: *scene.Prefabs, path: []const u8, expected: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: scene.Diag = .{};
    scene.savePrefab(prefabs, path, &out.writer, .{ .diag = &diag }) catch |err| {
        log.err("{s}: {s}\n", .{ path, diag.message() });
        return err;
    };
    try std.testing.expectEqualStrings(expected, out.written());
}

test "scene: savePrefab writes canonical text for trees, nested nodes and variants, and load then save is the identity" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_canonical },
        .{ .path = "prefabs/post.scene", .bytes = post_canonical },
        .{ .path = "prefabs/lamp_big.scene", .bytes = lamp_big_canonical },
        .{ .path = "prefabs/plain.scene", .bytes = ".{ .version = 1, .components = .{\n    .Kitchen = .{ .count = 4, .label = \"x\" },\n    .Tag = .{},\n} }\n" },
        .{ .path = "prefabs/empty.scene", .bytes = ".{ .version = 1, .components = .{} }\n" },
        .{ .path = "prefabs/named.scene", .bytes = ".{\n    .version = 1,\n    .name = \"n\",\n    .prefab = \"prefabs/plain.scene\",\n    .remove = .{ .Tag },\n    .components = .{\n        .Kitchen = .{ .count = 5 },\n    },\n}\n" },
    });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    for (files.files) |f| try expectSavedPrefab(&prefabs, f.path, f.bytes);
}

test "scene: a messy prefab file saves to the canonical form" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/plain.scene", .bytes = ".{ .version = 1, .components = .{ .Tag = .{}, .Kitchen = .{ .label = \"x\", .count = 4, .ratio = 0.5 } } }" },
        .{ .path = "prefabs/v.scene", .bytes = ".{ .version = 1, .prefab = \"prefabs/plain.scene\", .components = .{ .Kitchen = .{ .count = 4, .label = \"y\" } } }" },
    });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    // Fields equal to the default and to the base are left out, components are in registration order.
    try expectSavedPrefab(&prefabs, "prefabs/plain.scene", ".{ .version = 1, .components = .{\n    .Kitchen = .{ .count = 4, .label = \"x\" },\n    .Tag = .{},\n} }\n");
    try expectSavedPrefab(&prefabs, "prefabs/v.scene", ".{\n    .version = 1,\n    .prefab = \"prefabs/plain.scene\",\n    .components = .{\n        .Kitchen = .{ .label = \"y\" },\n    },\n}\n");
}

test "scene: applyToPrefab folds what an instance changed into its prefab file" {
    const reg = registry();
    var file_list = [_]scene.EmbeddedFile{
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_canonical },
        .{ .path = "prefabs/lamp_big.scene", .bytes = lamp_big_canonical },
    };
    const src: scene.EmbeddedSource = .{ .files = &file_list };
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = src.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp_big.scene\" } } }");
    defer l.deinit();
    const root = l.find(1).?;
    const bulb = l.find(2).?;
    const shade = l.find(3).?;
    // The instance's root count is the variant's; the bulb and the shade are the variant's too.
    try std.testing.expectEqual(@as(u8, 10), w.get(Kitchen, root).?.count);
    try std.testing.expectEqualStrings("big bulb", w.get(scene.Name, bulb).?.str);

    w.get(Kitchen, root).?.count = 12; // a field the variant already set
    w.get(Kitchen, shade).?.count = 8; // a field the lamp set and the variant did not touch
    w.get(Kitchen, shade).?.label = "shade"; // already the variant's
    reg.entries[reg.find("Car").?].remove(&w, bulb); // takes back what the variant added
    reg.entries[reg.find("Needs").?].add(&w, root); // a new component
    w.get(Needs, root).?.id = 3;

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: scene.Diag = .{};
    scene.applyToPrefab(&w, &prefabs, root, &out.writer, .{ .diag = &diag }) catch |err| {
        log.err("{s}\n", .{diag.message()});
        return err;
    };
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .prefab = "prefabs/lamp.scene",
        \\    .components = .{
        \\        .Kitchen = .{ .count = 12 },
        \\        .Needs = .{ .id = 3 },
        \\    },
        \\    .children = .{
        \\        .{
        \\            .local = 2,
        \\            .name = "big bulb",
        \\            .remove = .{ .Tag },
        \\        },
        \\        .{
        \\            .local = 3,
        \\            .components = .{
        \\                .Kitchen = .{ .count = 8, .label = "shade" },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    , out.written());

    // The file is the new variant: reloading the scene gives the instance's values from the prefab alone.
    file_list[1].bytes = try scene.dupeZ(alloc, out.written());
    defer alloc.free(file_list[1].bytes);
    var diag2: scene.Diag = .{};
    try scene.reload(&w, &prefabs, &l, "s.zon", .{ .diag = &diag2 });
    const root2 = l.find(1).?;
    try std.testing.expectEqual(@as(u8, 12), w.get(Kitchen, root2).?.count);
    try std.testing.expectEqual(@as(u32, 3), w.get(Needs, root2).?.id);
    try std.testing.expectEqual(@as(u8, 8), w.get(Kitchen, l.find(3).?).?.count);
    try std.testing.expect(!w.has(Car, l.find(2).?));
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    // Nothing of it is an override any more.
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".Kitchen") == null);
}

test "scene: applyToPrefab on a tree prefab writes local ids for references and refuses outside ones" {
    const reg = registry();
    var file_list = [_]scene.EmbeddedFile{.{ .path = "prefabs/lamp.scene", .bytes = lamp_canonical }};
    const src: scene.EmbeddedSource = .{ .files = &file_list };
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = src.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\" } } }");
    defer l.deinit();
    const bulb = l.find(2).?;
    const shade = l.find(3).?;
    w.get(Kitchen, bulb).?.target = shade; // an entity field that names another node
    w.get(physics2d.Transform2D, shade).?.pos = .{ .x = 4, .y = 5 };
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.applyToPrefab(&w, &prefabs, l.find(1).?, &out.writer, .{});
    try std.testing.expect(std.mem.find(u8, out.written(), ".Kitchen = .{ .count = 2, .label = \"bulb\", .target = 3 },") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), ".Transform2D = .{ .pos = .{ 4, 5 } },") != null);

    // A reference outside the instance has no local id.
    const outside = w.spawn(.{Tag{}});
    w.get(Kitchen, bulb).?.target = outside;
    out.clearRetainingCapacity();
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.UnsavedReference, scene.applyToPrefab(&w, &prefabs, l.find(1).?, &out.writer, .{ .diag = &diag }));
    // A node that has no entity cannot be written.
    w.get(Kitchen, bulb).?.target = Entity.null_entity;
    w.destroy(shade);
    var diag2: scene.Diag = .{};
    try std.testing.expectError(error.MissingNode, scene.applyToPrefab(&w, &prefabs, l.find(1).?, &out.writer, .{ .diag = &diag2 }));
}

test "scene: reload keeps the edits of the entities and picks up a changed prefab" {
    const reg = registry();
    var file_list = [_]scene.EmbeddedFile{.{ .path = "prefabs/lamp.scene", .bytes = lamp_canonical }};
    const src: scene.EmbeddedSource = .{ .files = &file_list };
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = src.source() });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\", .components = .{ .Kitchen = .{ .label = \"mine\" } } } } }");
    defer l.deinit();
    const before = l.find(1).?;
    w.get(Kitchen, l.find(3).?).?.count = 77; // an override the scene keeps

    // The prefab changes: the shade's name.
    const changed = try std.mem.replaceOwned(u8, alloc, lamp_canonical, "\"shade\"", "\"hood\"");
    defer alloc.free(changed);
    const changed_z = try scene.dupeZ(alloc, changed);
    defer alloc.free(changed_z);
    file_list[0].bytes = changed_z;
    try scene.reload(&w, &prefabs, &l, "s.zon", .{});
    try std.testing.expect(!w.isAlive(before));
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    try std.testing.expectEqualStrings("mine", w.get(Kitchen, l.find(1).?).?.label);
    try std.testing.expectEqual(@as(u8, 77), w.get(Kitchen, l.find(3).?).?.count);
    try std.testing.expectEqualStrings("hood", w.get(scene.Name, l.find(3).?).?.str);

    file_list[0].bytes = ".{ .version = 1, .entities = .{ .{ .local = 1, .nope = 1 } } }";
    var diag: scene.Diag = .{};
    try scene.reload(&w, &prefabs, &l, "s.zon", .{ .diag = &diag, .quiet = true });
    try std.testing.expectEqual(@as(usize, 1), l.problems.len);
    try std.testing.expect(w.get(scene.Unread, l.find(1).?).?.prefab != null);
    file_list[0].bytes = changed_z;
    try scene.reload(&w, &prefabs, &l, "s.zon", .{ .diag = &diag });
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    try std.testing.expectEqualStrings("mine", w.get(Kitchen, l.find(1).?).?.label);
    try std.testing.expectEqual(@as(u8, 77), w.get(Kitchen, l.find(3).?).?.count);
}

// ---------------------------------------------------------------------------- one file kind: any scene is an instance

const inner_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "hub",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 10, 20 } },
    \\                .Kitchen = .{ .count = 5 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .prefab = "prefabs/post.scene",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 1 },
    \\            },
    \\            .removed_children = .{3},
    \\        },
    \\        .{
    \\            .id = 7,
    \\            .name = "extra",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 1 },
    \\                .Kitchen = .{ .count = 8 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const nested_files = post_files ++ [_]scene.EmbeddedFile{.{ .path = "scenes/inner.scene", .bytes = inner_scene }};

test "scene: a multi-entity scene file is an instance inside another scene, with overrides and removed children" {
    const reg = registry();
    const files = embedded(&nested_files);
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    // Alone, inner has the hub, the post (a tree of 4 nodes once its arm is removed) and the extra node.
    var plain = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"scenes/inner.scene\" } } }");
    const plain_count = w.entityCount();
    plain.unload(&w);
    plain.deinit();
    try std.testing.expectEqual(@as(usize, 6), plain_count);

    // Overrides reach the scene's own entities and the nodes of the prefabs nested in it, and an outer
    // scene can remove nodes of the nested prefab by a path through both levels.
    const outer: [:0]const u8 =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 10,
        \\            .prefab = "scenes/inner.scene",
        \\            .components = .{
        \\                .Kitchen = .{ .count = 9 },
        \\            },
        \\            .removed_children = .{ .{ 2, 2 } },
        \\            .children = .{
        \\                .{ .local = 2, .id = 12 },
        \\                .{
        \\                    .local = 7,
        \\                    .id = 11,
        \\                    .components = .{
        \\                        .Kitchen = .{ .count = 77 },
        \\                    },
        \\                },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var l = try loadOk(&w, &prefabs, outer);
    defer l.deinit();
    // The lamp (node 2.2) goes with the nodes nested in it; the hub, the post root and the extra stay.
    try std.testing.expectEqual(@as(usize, 3), w.entityCount());
    try std.testing.expectEqual(@as(u8, 9), w.get(Kitchen, l.find(10).?).?.count);
    try std.testing.expectEqual(@as(u8, 77), w.get(Kitchen, l.find(11).?).?.count);
    try std.testing.expectEqualStrings("extra", w.get(scene.Name, l.find(11).?).?.str);

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(outer, saved);
    try expectRoundTrip(files.source(), saved);
}

test "scene: a scene file used as a prefab saves back with its ids, and removed_children survive" {
    const reg = registry();
    const files = embedded(&nested_files);
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.savePrefab(&prefabs, "scenes/inner.scene", &out.writer, .{});
    // In prefab form the nodes are keyed by .local; the removed child is still listed.
    try std.testing.expect(std.mem.find(u8, out.written(), ".local = 2,") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), ".removed_children = .{ 3 },") != null);
    const kind = scene.fileKind(alloc, inner_scene);
    try std.testing.expect(kind == .scene);
    try std.testing.expect(scene.fileKind(alloc, ".{ .version = 1, .components = .{} }") == .prefab);
    try std.testing.expect(scene.fileKind(alloc, ".{ .version = 1, .entities = .{ .{ .local = 1 } } }") == .prefab);
}

// A prefab file whose bytes a test can change.
const LiveText = struct {
    text: [:0]const u8 = "",

    fn read(ctx: ?*const anyopaque, gpa: std.mem.Allocator, path: []const u8) ?[:0]u8 {
        if (!std.mem.eql(u8, path, "prefabs/live.scene")) return null;
        const live: *const LiveText = @ptrCast(@alignCast(ctx.?));
        return scene.dupeZ(gpa, live.text) catch null;
    }
};

test "scene: applyToPrefab refuses a prefab file that changed on disk after it was read" {
    const reg = registry();
    var live: LiveText = .{};
    const src: scene.Source = .{ .ctx = &live, .readFn = LiveText.read };
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = src });
    defer prefabs.deinit();
    live.text = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 4 } } }";
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/live.scene\" } } }");
    defer l.deinit();
    const root = l.find(1).?;
    w.get(Kitchen, root).?.count = 6;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.applyToPrefab(&w, &prefabs, root, &out.writer, .{});
    try std.testing.expect(std.mem.find(u8, out.written(), ".count = 6") != null);
    try std.testing.expect(!prefabs.isStale("prefabs/live.scene"));

    live.text = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 4 }, .Tag = .{} } }";
    try std.testing.expect(prefabs.isStale("prefabs/live.scene"));
    var diag: scene.Diag = .{};
    var out2: std.Io.Writer.Allocating = .init(alloc);
    defer out2.deinit();
    try std.testing.expectError(error.StalePrefab, scene.applyToPrefab(&w, &prefabs, root, &out2.writer, .{ .diag = &diag }));
    try std.testing.expect(std.mem.find(u8, diag.message(), "changed on disk") != null);
    try std.testing.expectEqual(@as(usize, 0), out2.written().len);
}

// ---------------------------------------------------------------------------- data files

const Look = struct {
    kind: Mode = .calm,
    tint: m.Color = .white,
    art: []const u8 = "",
    gain: f32 = 1,

    pub const scene_hints = .{ .art = .{ .asset = .texture }, .gain = .{ .min = 0, .max = 2 } };
};

test "scene: a data file is read through the source, saved canonically and reloaded in place" {
    const text = ".{\n    .version = 1,\n    .kind = .alert,\n    .tint = \"3a404d\",\n    .art = \"art/x.png\",\n}\n";
    const files = embedded(&.{.{ .path = "styles/a.style", .bytes = text }});
    var store = scene.Store(Look).init(alloc, files.source());
    defer store.deinit();
    var diag: scene.Diag = .{};
    const v = try store.get("styles/a.style", &diag);
    try std.testing.expect(v.kind == .alert);
    try std.testing.expectEqual(@as(f32, 1), v.gain);
    try std.testing.expect(v == try store.get("styles/a.style", &diag));
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.Store(Look).writeText(&out.writer, v);
    try std.testing.expectEqualStrings(text, out.written());

    // An edit is kept in memory (dirty) until it is saved; reload puts the file's value back at the same address.
    const ds = store.dataSet("look", ".style");
    try std.testing.expect(ds.owns("styles/a.style"));
    v.gain = 2;
    ds.setDirty(.{ .path = "styles/a.style", .dirty = true });
    try std.testing.expect(ds.isDirty("styles/a.style"));
    try ds.reload("styles/a.style", &diag);
    try std.testing.expect(!ds.isDirty("styles/a.style"));
    try std.testing.expectEqual(@as(f32, 1), v.gain);

    var bad: scene.Diag = .{};
    try std.testing.expectError(error.InvalidData, store.get("styles/missing.style", &bad) catch |e| if (e == error.FileNotFound) error.InvalidData else e);
}

test "scene: Scenes loads scenes beside each other, unloads one, and changes to another" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
        .{ .path = "scenes/a.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"a1\", .prefab = \"prefabs/lamp.scene\" }, .{ .id = 2, .name = \"a2\", .components = .{ .Transform2D = .{} } } } }" },
        .{ .path = "scenes/b.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"b1\", .components = .{ .Transform2D = .{ .pos = .{ 5, 5 } } } } } }" },
        .{ .path = "scenes/broken.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .nope = .{} } } }" },
    });
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var scenes = scene.Scenes.init(alloc, &w, &prefabs);
    defer scenes.deinit();

    const a = try scenes.load("scenes/a.scene", .{});
    try std.testing.expectEqual(@as(usize, 4), w.entityCount()); // a lamp tree of three nodes, and a2
    try std.testing.expect(a.find(2) != null);
    const b = try scenes.load("scenes/b.scene", .{});
    try std.testing.expectEqual(@as(usize, 5), w.entityCount());
    try std.testing.expectEqual(@as(usize, 2), scenes.count());
    try std.testing.expectEqual(b, try scenes.load("scenes/b.scene", .{}));
    try std.testing.expectEqual(@as(usize, 5), w.entityCount());

    // Unloading one scene takes exactly its entities, trees included.
    try std.testing.expect(scenes.unload("scenes/a.scene"));
    try std.testing.expect(!scenes.unload("scenes/a.scene"));
    try std.testing.expectEqual(@as(usize, 1), w.entityCount());
    try std.testing.expect(w.isAlive(b.find(1).?));

    // A scene that does not load changes nothing.
    var broken: scene.Diag = .{};
    try std.testing.expectError(error.InvalidScene, scenes.change("scenes/broken.scene", .{ .diag = &broken }));
    try std.testing.expect(std.mem.find(u8, broken.message(), "unknown key .nope") != null);
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expect(w.isAlive(b.find(1).?));
    var missing: scene.Diag = .{};
    try std.testing.expectError(error.FileNotFound, scenes.change("scenes/missing.scene", .{ .diag = &missing }));
    try std.testing.expect(std.mem.find(u8, missing.message(), "scene file not found") != null);
    try std.testing.expectEqual(@as(usize, 1), w.entityCount());

    // Change: the new scene is in, every other one is out.
    _ = try scenes.load("scenes/a.scene", .{});
    try std.testing.expectEqual(@as(usize, 5), w.entityCount());
    const only = try scenes.change("scenes/a.scene", .{}); // the same scene again is a reload
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expectEqual(@as(usize, 4), w.entityCount());
    try std.testing.expect(only.find(1) != null);
    _ = try scenes.change("scenes/b.scene", .{});
    try std.testing.expectEqual(@as(usize, 1), w.entityCount());
    try std.testing.expect(scenes.find("scenes/a.scene") == null);
    scenes.unloadAll();
    try std.testing.expectEqual(@as(usize, 0), w.entityCount());
}

test "scene: Scenes.replaceFirst loads a file in the place of the first scene and keeps the others; a file that does not load changes nothing" {
    const reg = registry();
    const files = embedded(&.{
        .{ .path = "scenes/a.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"a1\", .components = .{ .Transform2D = .{} } } } }" },
        .{ .path = "scenes/b.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"b1\", .components = .{ .Transform2D = .{} } } } }" },
        .{ .path = "scenes/c.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"c1\", .components = .{ .Transform2D = .{} } } } }" },
        .{ .path = "scenes/broken.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .nope = .{} } } }" },
    });
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    var scenes = scene.Scenes.init(alloc, &w, &prefabs);
    defer scenes.deinit();

    const c_text = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"c from text\", .components = .{ .Transform2D = .{} } } } }";
    try std.testing.expectEqualStrings("c from text", w.get(scene.Name, (try scenes.replaceFirst("scenes/c.scene", c_text, .{})).find(1).?).?.str);
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expect(scenes.unload("scenes/c.scene"));

    const a = try scenes.load("scenes/a.scene", .{});
    const a1 = a.find(1).?;
    const b = try scenes.load("scenes/b.scene", .{});
    const c = try scenes.replaceFirst("scenes/c.scene", null, .{});
    try std.testing.expectEqual(@as(usize, 2), scenes.count());
    try std.testing.expectEqualStrings("scenes/c.scene", scenes.pathAt(0));
    try std.testing.expectEqualStrings("scenes/b.scene", scenes.pathAt(1));
    try std.testing.expect(!w.isAlive(a1));
    try std.testing.expect(w.isAlive(b.find(1).?));
    try std.testing.expectEqual(@as(usize, 2), w.entityCount());

    try std.testing.expectEqual(c, try scenes.replaceFirst("scenes/c.scene", null, .{}));
    try std.testing.expectEqual(@as(usize, 2), scenes.count());

    try std.testing.expectError(error.InvalidScene, scenes.replaceFirst("scenes/broken.scene", null, .{ .quiet = true }));
    try std.testing.expectEqualStrings("scenes/c.scene", scenes.pathAt(0));
    try std.testing.expectEqual(@as(usize, 2), w.entityCount());
}

test "scene: a load keeps unknown components, unreadable values, unknown .remove names and instances of a missing prefab, and save writes the file back" {
    const reg = registry();
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .name = "walker",
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 4, 5 } },
        \\                .Kitchen = .{ .count = 9, .cuont = 2 },
        \\                .Mover = .{ .speed = 3, .path = .{
        \\                    .{ 1, 2 },
        \\                } },
        \\            },
        \\        },
        \\        .{
        \\            .id = 2,
        \\            .name = "wall",
        \\            .prefab = "prefabs/wall.scene",
        \\            .remove = .{ .Tag },
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 10, 20 } },
        \\                .Kitchen = .{ .count = 3 },
        \\            },
        \\            .removed_children = .{ 4 },
        \\            .children = .{
        \\                .{ .local = 2, .id = 3 },
        \\            },
        \\        },
        \\        .{
        \\            .id = 4,
        \\            .prefab = "prefabs/base.scene",
        \\            .remove = .{ .Tag, .Gone },
        \\            .components = .{
        \\                .Kitchen = .{ .cuont = 1 },
        \\                .Mover = .{},
        \\            },
        \\        },
        \\        .{
        \\            .id = 5,
        \\            .components = .{
        \\                .Transform2D = .{},
        \\                .ChildOf = .{ .parent = 3 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    const files = embedded(&.{
        .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 7 }, .Tag = .{} } }" },
    });
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();

    var diag: scene.Diag = .{};
    log.expectErr(.{ .contains = ": warning: " });
    var loaded = try scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .diag = &diag });
    defer loaded.deinit();
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(u32, 6), log.expectedErrCount());
    try std.testing.expectEqual(@as(usize, 6), loaded.problems.len);
    try std.testing.expect(std.mem.startsWith(u8, loaded.problems[0], "t.scene:9:44: error: unknown field .cuont of Kitchen (fields: "));
    try std.testing.expectEqualStrings("t.scene:10:18: error: unknown component .Mover", loaded.problems[1]);
    try std.testing.expectEqualStrings("t.scene:18:23: error: prefab \"prefabs/wall.scene\" not found", loaded.problems[2]);
    try std.testing.expectEqualStrings("t.scene:32:32: error: unknown component .Gone", loaded.problems[3]);

    const walker = loaded.find(1).?;
    try std.testing.expect(!w.has(Kitchen, walker));
    const blocks = w.get(scene.Unread, walker).?.blocks;
    try std.testing.expectEqual(@as(usize, 2), blocks.len);
    try std.testing.expectEqualStrings(".{ .count = 9, .cuont = 2 }", blocks[0].text);
    try std.testing.expectEqualStrings("Mover", blocks[1].name);
    try std.testing.expectEqualStrings("unknown component .Mover", blocks[1].why);

    const wall = loaded.find(2).?;
    const held = w.get(scene.Unread, wall).?.prefab.?;
    try std.testing.expectEqualStrings("prefabs/wall.scene", held.path);
    try std.testing.expectEqualStrings("prefab \"prefabs/wall.scene\" not found", held.why);
    try std.testing.expectEqual(@as(f32, 20), w.get(physics2d.Transform2D, wall).?.pos.y);
    try std.testing.expect(!w.has(Kitchen, wall));
    try std.testing.expect(w.get(physics2d.ChildOf, loaded.find(5).?).?.parent.eql(loaded.find(3).?));

    const inst = loaded.find(4).?;
    try std.testing.expectEqual(@as(u8, 7), w.get(Kitchen, inst).?.count);
    try std.testing.expect(!w.has(Tag, inst));

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    try scene.reload(&w, &prefabs, &loaded, "t.scene", .{ .diag = &diag, .quiet = true });
    const again = try saveToString(&w, &prefabs);
    defer alloc.free(again);
    try std.testing.expectEqualStrings(text, again);
}

test "scene: a load logs one warning for each thing it keeps unread, with the file, line, column and reason" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    const text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{}, .Mover = .{} } } } }";
    log.expectErr(.{ .contains = "t.scene:1:83: warning: unknown component .Mover; kept as the file has it" });
    var loaded = try scene.loadBytes(&w, &prefabs, "t.scene", text, .{});
    defer loaded.deinit();
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(u32, 1), log.expectedErrCount());
    try std.testing.expect(w.has(physics2d.Transform2D, loaded.find(1).?));
    try std.testing.expectEqual(@as(usize, 1), loaded.problems.len);

    log.expectErr(.{});
    var quiet = try scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .quiet = true, .scope = 2 });
    defer quiet.deinit();
    try std.testing.expect(!log.endExpectedErr());
}

test "scene: a prefab file with unread blocks loads, its instances stay instances, and savePrefab writes the file back or with one block changed" {
    const reg = registry();
    const lamp =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .local = 1,
        \\            .name = "lamp",
        \\            .components = .{
        \\                .Transform2D = .{},
        \\                .Kitchen = .{ .cuont = 2 },
        \\                .Glow = .{ .count = 4 },
        \\            },
        \\        },
        \\        .{
        \\            .local = 2,
        \\            .prefab = "prefabs/base.scene",
        \\            .remove = .{ .Tag, .Gone },
        \\            .components = .{
        \\                .ChildOf = .{ .parent = 1 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    const files = embedded(&.{
        .{ .path = "prefabs/base.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Tag = .{} } }" },
        .{ .path = "prefabs/lamp.scene", .bytes = lamp },
        .{ .path = "prefabs/one.scene", .bytes = ".{ .version = 1, .components = .{\n    .Transform2D = .{},\n    .Glow = .{\n        .count = 4,\n    },\n} }\n" },
    });
    const text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/lamp.scene\" } } }";
    var w = try newWorld();
    defer w.deinit();
    var diag: scene.Diag = .{};
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = files.source() });
    defer prefabs.deinit();
    log.expectErr(.{ .contains = "prefabs/lamp.scene:" });
    var loaded = try scene.loadBytes(&w, &prefabs, "t.scene", text, .{ .diag = &diag });
    defer loaded.deinit();
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(u32, 3), log.expectedErrCount());
    prefabs.quiet = true;
    try std.testing.expectEqual(@as(usize, 3), loaded.problems.len);
    try std.testing.expectEqualStrings("prefabs/lamp.scene:10:18: error: unknown component .Glow", loaded.problems[1]);
    try std.testing.expectEqualStrings("prefabs/lamp.scene:16:32: error: unknown component .Gone", loaded.problems[2]);
    const root = loaded.find(1).?;
    try std.testing.expectEqualStrings("prefabs/lamp.scene", w.get(scene.PrefabLink, root).?.path);
    try std.testing.expect(w.get(scene.Unread, root) == null);
    try std.testing.expect(!w.has(Kitchen, root));
    try std.testing.expectEqual(@as(usize, 2), loaded.entities.len);

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.savePrefab(&prefabs, "prefabs/lamp.scene", &out.writer, .{});
    try std.testing.expectEqualStrings(lamp, out.written());
    out.clearRetainingCapacity();
    try scene.savePrefab(&prefabs, "prefabs/one.scene", &out.writer, .{});
    try std.testing.expectEqualStrings(files.files[2].bytes, out.written());

    const t = try prefabs.get("prefabs/lamp.scene", &diag);
    try std.testing.expectEqual(@as(usize, 2), t.nodes[0].unread.len);
    out.clearRetainingCapacity();
    try scene.saveTemplate(&prefabs, t, &out.writer, .{ .unread = .{ .node = 0, .index = 1, .name = "Car" } });
    try std.testing.expect(std.mem.find(u8, out.written(), ".Glow") == null);
    try std.testing.expect(std.mem.find(u8, out.written(), ".Car = .{ .count = 4 },") != null);
    out.clearRetainingCapacity();
    try scene.saveTemplate(&prefabs, t, &out.writer, .{ .unread = .{ .node = 1, .index = 0, .name = null } });
    try std.testing.expect(std.mem.find(u8, out.written(), ".remove = .{ .Tag },") != null);
}

test "scene: .next_id keeps the ids above it free, and save writes it only when it is above the highest id plus one" {
    const reg = registry();
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var l = try loadOk(&w, &prefabs, ".{ .version = 1, .next_id = 40, .entities = .{ .{ .id = 3, .components = .{} } } }");
    defer l.deinit();
    try std.testing.expectEqual(@as(u32, 40), l.next_id);

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{ .next_id = l.next_id });
    try std.testing.expect(std.mem.find(u8, out.written(), "    .next_id = 40,\n") != null);

    out.clearRetainingCapacity();
    try scene.save(&w, &prefabs, &out.writer, .{ .next_id = 4 });
    try std.testing.expect(std.mem.find(u8, out.written(), "next_id") == null);
}
