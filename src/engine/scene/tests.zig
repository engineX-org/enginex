//! Scene tests, all through the public API (`Registry`, `load`, `save`, `instantiate`). Names start
//! with "scene:" so `zig build test-scene` can run just these.
const std = @import("std");
const stm = @import("sokol").time;
const m = @import("../math.zig");
const ecs = @import("../ecs/ecs.zig");
const physics = @import("../physics/physics.zig");
const scene = @import("scene.zig");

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
    art: []const u8 = "",
    cache: u32 = 7,

    pub const scene_skip = .{"cache"};
    pub const scene_hints = .{
        .ratio = .{ .min = 0, .max = 1, .step = 0.01 },
        .art = .{ .asset = .texture },
    };
};

/// A field without a default.
const Needs = struct { id: u32, note: []const u8 = "none" };

const Tag = struct {};

/// Builds `Wheel` and `Axle` when it is loaded.
const Car = struct {
    speed: f32 = 1,
    pub const scene_derives = .{ Wheel, Axle };
};
const Wheel = struct { turns: f32 = 1 };
const Axle = struct { len: f32 };

const Collider = physics.Layers(enum { world, hero }).Collider2D;

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

/// Registry ids are assigned at run time, so the registry is built once, on first use.
fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(.{ physics.Transform2D, physics.ChildOf, physics.Body2D, Collider, Kitchen, Needs, Tag, Car });
        reg_ready = true;
    }
    return &reg_storage;
}

var clock_ready = false;

fn newWorld() !ecs.World {
    if (!clock_ready) {
        stm.setup();
        clock_ready = true;
    }
    return ecs.World.init(alloc, .{ .threads = 0 });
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
        \\                .Transform2D = .{ .pos = .{ 2256, 480.5 }, .rot = 0.25 },
        \\                .Kitchen = .{ .flag = true, .count = 200, .big = -9000000000, .ratio = 0.25, .mode = .alert, .pos = .{ 1, 2 }, .tint = "ffb36b", .area = .{ 1, 2, 3, 4 }, .arr = .{ 9, 8, 7 }, .maybe = 1.5, .inner = .{ .x = -4 }, .label = "hi\nthere", .words = .{ "one", "two" }, .shape = .{ .box = .{ 3, 4 } }, .target = 2, .friends = .{ 2, 1 }, .art = "art/x.png" },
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
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "t.zon", text, .{ .diag = &diag }) catch |e| {
        std.debug.print("{s}\n", .{diag.message()});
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
    try std.testing.expectEqual(@as(f32, 480.5), w.get(physics.Transform2D, a).?.pos.y);
    try std.testing.expectEqual(@as(f32, 1.5), k.maybe.?);
    try std.testing.expectEqual(@as(i32, -4), k.inner.x);
    try std.testing.expectEqual(@as(f32, 2), k.inner.y); // not in the file: keeps its default
    try std.testing.expectEqualStrings("hi\nthere", k.label);
    try std.testing.expectEqualStrings("two", k.words[1]);
    try std.testing.expectEqual(@as(f32, 4), k.shape.box.y);
    try std.testing.expect(k.target.eql(b));
    try std.testing.expect(k.friends[1].eql(a));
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

test "scene: load, save, load gives the same world" {
    const text =
        \\.{ .version = 1, .entities = .{
        \\  .{ .id = 3, .components = .{ .Kitchen = .{ .label = "x", .target = 4 }, .Car = .{ .speed = 9 } } },
        \\  .{ .id = 4, .name = "n", .components = .{ .Kitchen = .{ .friends = .{ 3, 4 }, .words = .{} } } },
        \\} }
    ;
    var w1 = try newWorld();
    defer w1.deinit();
    var p1 = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer p1.deinit();
    var l1 = try scene.loadBytes(&w1, &p1, "a.zon", text, .{});
    defer l1.deinit();
    const s1 = try saveToString(&w1, &p1);
    defer alloc.free(s1);

    var w2 = try newWorld();
    defer w2.deinit();
    var p2 = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer p2.deinit();
    const s1z = try scene.loader_dupeZ(alloc, s1);
    defer alloc.free(s1z);
    var l2 = try scene.loadBytes(&w2, &p2, "b.zon", s1z, .{});
    defer l2.deinit();
    try std.testing.expectEqual(l1.entities.len, l2.entities.len);
    for (l1.ids, l1.entities, l2.entities) |id, e1, e2| {
        _ = id;
        const k1 = w1.get(Kitchen, e1).?;
        const k2 = w2.get(Kitchen, e2).?;
        try std.testing.expect(scene_eql(k1.*, k2.*));
    }
    const s2 = try saveToString(&w2, &p2);
    defer alloc.free(s2);
    try std.testing.expectEqualStrings(s1, s2);
}

fn scene_eql(a: Kitchen, b: Kitchen) bool {
    return a.flag == b.flag and a.count == b.count and std.mem.eql(u8, a.label, b.label) and
        a.words.len == b.words.len and a.friends.len == b.friends.len and a.inner.x == b.inner.x;
}

test "scene: fields missing from a file keep their defaults" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "d.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{ .count = 9 }, .physics_none = .{} } } } }"[0..0] ++ ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{ .count = 9 } } } } }", .{});
    defer l.deinit();
    const k = w.get(Kitchen, l.find(1).?).?;
    try std.testing.expectEqual(@as(u8, 9), k.count);
    try std.testing.expectEqual(@as(f32, 0.5), k.ratio);
    try std.testing.expectEqual(@as([3]u8, .{ 1, 2, 3 }), k.arr);
    try std.testing.expect(k.maybe == null);
}

fn expectError(text: [:0]const u8, expected_err: anyerror, expected_msg: []const u8) !void {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    const r = scene.loadBytes(&w, &prefabs, "bad.zon", text, .{ .diag = &diag });
    if (r) |*ok| {
        var o = ok.*;
        o.deinit();
        return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(expected_err, err);
    if (std.mem.indexOf(u8, diag.message(), expected_msg) == null) {
        std.debug.print("message was:\n{s}\nwanted: {s}\n", .{ diag.message(), expected_msg });
        return error.TestUnexpectedMessage;
    }
    // A failed load leaves no entity behind.
    try std.testing.expectEqual(@as(usize, 0), w.entityCount());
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
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "h.zon",
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 10, .components = .{ .ChildOf = .{ .parent = 11, .offset = .{ 6, -52 } }, .Transform2D = .{} } },
        \\    .{ .id = 11, .components = .{ .Transform2D = .{ .pos = .{ 100, 200 } } } },
        \\} }
    , .{});
    defer l.deinit();
    const child = l.find(10).?;
    const parent = l.find(11).?;
    try std.testing.expect(w.get(physics.ChildOf, child).?.parent.eql(parent));
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, ".ChildOf = .{ .parent = 11, .offset = .{ 6, -52 } }") != null);
}

test "scene: saving a reference to an entity without an id fails" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "r.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Kitchen = .{} } } } }", .{});
    defer l.deinit();
    const stray = w.spawn(.{Tag{}});
    w.get(Kitchen, l.find(1).?).?.target = stray;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.UnsavedReference, scene.save(&w, &prefabs, &out.writer, .{ .diag = &diag }));
    try std.testing.expect(std.mem.indexOf(u8, diag.message(), "no scene id") != null);
    // A dead entity saves as null.
    w.destroy(stray);
    var out2: std.Io.Writer.Allocating = .init(alloc);
    defer out2.deinit();
    try scene.save(&w, &prefabs, &out2.writer, .{});
    try std.testing.expect(std.mem.indexOf(u8, out2.written(), ".target = null") != null);
}

test "scene: prefab values are the baseline and only overrides are saved" {
    const files = embedded(&.{.{
        .path = "prefabs/rock.zon",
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
        \\            .prefab = "prefabs/rock.zon",
        \\            .components = .{},
        \\        },
        \\        .{
        \\            .id = 2,
        \\            .prefab = "prefabs/rock.zon",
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
    var prefabs = scene.Prefabs.init(alloc, registry(), files.source());
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var l = scene.loadBytes(&w, &prefabs, "p.zon", text, .{ .diag = &diag }) catch |e| {
        std.debug.print("{s}\n", .{diag.message()});
        return e;
    };
    defer l.deinit();
    const one = l.find(1).?;
    const two = l.find(2).?;
    try std.testing.expectEqual(@as(u8, 42), w.get(Kitchen, one).?.count);
    try std.testing.expectEqualStrings("rock", w.get(Kitchen, one).?.label);
    try std.testing.expectEqual(@as(u8, 42), w.get(Kitchen, two).?.count); // prefab value survives the override
    try std.testing.expectEqualStrings("moved", w.get(Kitchen, two).?.label);
    try std.testing.expectEqual(@as(f32, 2), w.get(physics.Transform2D, two).?.scale.x);
    try std.testing.expectEqual(@as(f32, 5), w.get(physics.Transform2D, two).?.pos.x);
    try std.testing.expectEqualStrings("prefabs/rock.zon", w.get(scene.PrefabLink, two).?.path);
    // Instances share one parsed copy of the prefab.
    try std.testing.expectEqual(@as(u32, 1), prefabs.map.count());

    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(text, saved);

    // Changing a field at run time makes it an override on the next save.
    w.get(Kitchen, one).?.count = 1;
    const edited = try saveToString(&w, &prefabs);
    defer alloc.free(edited);
    try std.testing.expect(std.mem.indexOf(u8, edited, ".Kitchen = .{ .count = 1 }") != null);
}

test "scene: instantiate makes a runtime entity from a prefab" {
    const files = embedded(&.{.{ .path = "prefabs/rock.zon", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .count = 5 }, .Car = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), files.source());
    defer prefabs.deinit();
    const e = try scene.instantiate(&w, &prefabs, "prefabs/rock.zon", .{});
    try std.testing.expectEqual(@as(u8, 5), w.get(Kitchen, e).?.count);
    try std.testing.expect(!w.has(scene.SceneId, e)); // runtime entities are not saved
    try std.testing.expect(w.has(Wheel, e)); // derived
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, "Kitchen") == null);

    const e2 = try scene.instantiate(&w, &prefabs, "prefabs/rock.zon", .{ .id = 40, .name = "r" });
    try std.testing.expectEqual(@as(u32, 40), w.get(scene.SceneId, e2).?.id);
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.FileNotFound, scene.instantiate(&w, &prefabs, "nope.zon", .{ .diag = &diag }));
    try std.testing.expect(std.mem.indexOf(u8, diag.message(), "nope.zon: error: prefab file not found") != null);
}

test "scene: a prefab that is missing or broken is reported with its own file name" {
    const files = embedded(&.{.{ .path = "prefabs/bad.zon", .bytes = ".{ .version = 1, .components = .{\n .Kitchen = .{ .count = 1 },\n .Nope = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), files.source());
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    try std.testing.expectError(error.InvalidScene, scene.loadBytes(&w, &prefabs, "s.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/bad.zon\" } } }", .{ .diag = &diag }));
    try std.testing.expect(std.mem.indexOf(u8, diag.message(), "prefabs/bad.zon:3:3: error: unknown component .Nope") != null);
    var diag2: scene.Diag = .{};
    try std.testing.expectError(error.InvalidScene, scene.loadBytes(&w, &prefabs, "s.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .prefab = \"prefabs/none.zon\" } } }", .{ .diag = &diag2 }));
    try std.testing.expect(std.mem.indexOf(u8, diag2.message(), "s.zon:1:") != null);
    try std.testing.expect(std.mem.indexOf(u8, diag2.message(), "prefab \"prefabs/none.zon\" not found") != null);
}

test "scene: derived components exist after load and are not saved" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
    defer prefabs.deinit();
    var l = try scene.loadBytes(&w, &prefabs, "c.zon", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Car = .{ .speed = 3 } } } } }", .{});
    defer l.deinit();
    const e = l.find(1).?;
    try std.testing.expect(w.has(Wheel, e) and w.has(Axle, e));
    try std.testing.expectEqual(@as(f32, 1), w.get(Wheel, e).?.turns);
    w.get(Wheel, e).?.turns = 99;
    const saved = try saveToString(&w, &prefabs);
    defer alloc.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, "Wheel") == null and std.mem.indexOf(u8, saved, "Axle") == null);
    try std.testing.expect(std.mem.indexOf(u8, saved, ".Car = .{ .speed = 3 }") != null);
}

test "scene: the registry describes fields for an inspector" {
    const i = registry().find("Kitchen").?;
    const f = registry().entries[i].fields;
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
        if (std.mem.eql(u8, fld.name, "shape")) try std.testing.expectEqual(@as(usize, 3), fld.names.len);
    }
    try std.testing.expectEqual(@as(usize, 17), names);
    const n = registry().find("Needs").?;
    try std.testing.expect(registry().entries[n].fields.fields[0].required);
    try std.testing.expect(!registry().entries[n].fields.fields[1].required);
    // Runtime state of the engine's own components is hidden.
    const b = registry().find("Body2D").?;
    for (registry().entries[b].fields.fields) |fld| try std.testing.expect(!std.mem.eql(u8, fld.name, "rt"));
    try std.testing.expect(registry().find("Collider2D") != null);
}

test "scene: a component can be added and removed through its entry" {
    var w = try newWorld();
    defer w.deinit();
    const e = w.spawn(.{Tag{}});
    const i = registry().find("Kitchen").?;
    registry().entries[i].add(&w, e);
    try std.testing.expectEqual(@as(u8, 3), w.get(Kitchen, e).?.count);
    registry().entries[i].remove(&w, e);
    try std.testing.expect(!w.has(Kitchen, e) and w.has(Tag, e));
}

test "scene: unload destroys the loaded entities" {
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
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

// ---------------------------------------------------------------------------- performance

fn ms() f64 {
    return stm.ms(stm.now());
}

test "scene: loading 10000 entities takes milliseconds" {
    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    const n = 10_000;
    try text.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (1..n + 1) |i| {
        try text.writer.print("    .{{ .id = {d}, .prefab = \"prefabs/p.zon\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, {d}.5 }} }}, .Kitchen = .{{ .count = {d}, .label = \"e{d}\", .target = {d} }} }} }},\n", .{ i, i, i % 100, i % 200, i, if (i > 1) i - 1 else 1 });
    }
    try text.writer.writeAll("} }\n");
    const bytes = try scene.loader_dupeZ(alloc, text.written());
    defer alloc.free(bytes);

    const files = embedded(&.{.{ .path = "prefabs/p.zon", .bytes = ".{ .version = 1, .components = .{ .Kitchen = .{ .words = .{ \"x\" } }, .Car = .{} } }" }});
    var w = try newWorld();
    defer w.deinit();
    var prefabs = scene.Prefabs.init(alloc, registry(), files.source());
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
    std.debug.print("scene: loaded {d} entities ({d} KiB of text) in {d:.2} ms (ZON parse alone {d:.2} ms), saved in {d:.2} ms ({s})\n", .{ n, bytes.len / 1024, t1 - t0, tp1 - tp0, t3 - t2, @tagName(@import("builtin").mode) });
    // Generous: a debug build is 10 to 20 times slower than ReleaseFast.
    try std.testing.expect(t1 - t0 < 2000);
}
