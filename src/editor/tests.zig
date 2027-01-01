//! Editor tests without a window or ImGui: they drive the document's command API the way the panels
//! do and assert on the saved scene text and the world. Names start with "editor:".
const anim = @import("../anim/anim.zig");
const audio = @import("../audio.zig");
const behaviour = @import("../behaviour.zig");
const Console = @import("console.zig").Console;
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const mesh2d = @import("../mesh2d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const profile = @import("../profile.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const stm = @import("sokol").time;
const test_scratch = @import("../test_scratch.zig");
const tilemap2d = @import("../tilemap2d.zig");
const ui = @import("../ui/ui.zig");

const context_mod = @import("context.zig");
const doc_mod = @import("doc.zig");
const editor_ids = @import("id_check.zig");
const fields = @import("fields.zig");
const focus = @import("focus.zig");
const gfx = @import("../gfx.zig");
const host_mod = @import("host.zig");
const sprite2d = @import("../sprite2d.zig");

const alloc = std.testing.allocator;
const Entity = ecs.Entity;
const Scratch = test_scratch.Scratch;
const Vec2 = m.Vec2;
const Doc = doc_mod.Doc;

// ---------------------------------------------------------------------------- a small game

const Transform2D = physics2d.Transform2D;
const ChildOf = physics2d.ChildOf;
const LampMode = enum { soft, hard, flicker };

const Lamp = struct {
    color: m.Color = .white,
    energy: f32 = 1,
    label: []const u8 = "",
    boost: ?f32 = null,
    mode: LampMode = .soft,
    offset: Vec2 = .{},
    aim: m3.Vec3 = .{},
    turn: m3.Quat = .{},
    turn_deg: m3.Vec3 = .{},
    runtime: f32 = 0,

    pub const scene_skip = .{"runtime"};
    pub const scene_runtime = .{"turn"};
    pub const scene_hints = .{ .energy = .{ .min = 0, .max = 4, .step = 0.1 } };
};

/// Its position comes from `tiles`: the transform is derived.
const Wall = struct {
    tiles: m.Rect = .{ .size = .{ .x = 1, .y = 1 } },
    rect: m.Rect = .{},

    pub const scene_skip = .{"rect"};
    pub const scene_derives = .{Transform2D};
};

const Switch = struct { lamp: Entity = Entity.null_entity };

const Sparse = enum(u8) { low = 3, mid = 10, high = 200 };
const Shape = union(enum) { none, circle: f32, box: Vec2 };
/// A sparse enum, optionals of a bool and an enum, and a union.
const Gizmo = struct {
    level: Sparse = .mid,
    flag: ?bool = null,
    kind: ?Sparse = null,
    shape: Shape = .none,
};

/// Nested unions, optionals and arrays: the payload widgets of one field must not share an ID.
const Capsule = struct { a: Vec2 = .{}, b: Vec2 = .{}, radius: f32 = 8 };
const Inner = union(enum) { left: Vec2, right: Vec2 };
const Body = union(enum) {
    box: Vec2,
    circle: f32,
    capsule: Capsule,
    pair: struct { x: ?Vec2 = null, y: ?Vec2 = null },
    nested: Inner,
};
const Deep = struct {
    body: Body = .{ .box = .{} },
    extra: ?Body = null,
    twin: ?Capsule = null,
    grid: [3]Vec2 = @splat(.{}),
    bodies: [2]Body = @splat(.{ .circle = 1 }),
    mode: LampMode = .soft,
};

const Kind = enum {
    full,
    plain,
    builtin,

    fn registry(kind: Kind) scene.Registry {
        return switch (kind) {
            .builtin => scene.Registry.init(scene.gameComponents(.{Lamp})),
            .plain => scene.Registry.init(.{ Transform2D, Lamp }),
            .full => scene.Registry.init(.{ Transform2D, ChildOf, Lamp, Wall, Switch, Gizmo, sprite2d.Sprite2D, sprite2d.Parallax2D, mesh2d.Mesh2D, anim.SpriteAnimator2D, anim.TimelinePlayer }),
        };
    }
};

const plain_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "hub",
    \\            .components = .{
    \\                .Transform2D = .{},
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "lamp",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 30, 10 } },
    \\                .Lamp = .{ .energy = 7 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

const torch_prefab: [:0]const u8 =
    \\.{ .version = 1, .components = .{
    \\    .Transform2D = .{},
    \\    .Lamp = .{ .energy = 2, .label = "torch" },
    \\} }
;

/// A data file: a look with a colour, a texture path and a number.
const Look = struct {
    tint: m.Color = .white,
    art: []const u8 = "",
    gain: f32 = 1,

    pub const scene_hints = .{ .art = .{ .asset = .texture }, .gain = .{ .min = 0, .max = 4 } };
};

const floor_style: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .tint = "3a404d",
    \\    .art = "art/rock.png",
    \\}
    \\
;

/// A scene file with two entities, instanced inside another scene.
const cluster_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "hub",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 10, 10 } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 30, 10 } },
    \\                .ChildOf = .{ .parent = 1 },
    \\                .Lamp = .{ .energy = 7 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

/// A tree with a nested prefab (the torch) and a plain node; `rig` nests the desk in its turn.
const desk_prefab: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "desk", .components = .{ .Transform2D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/torch.scene", .components = .{ .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .name = "shelf", .components = .{ .Transform2D = .{ .pos = .{ 4, 4 } }, .ChildOf = .{ .parent = 1 }, .Lamp = .{ .energy = 2, .label = "shelf" } } },
    \\    },
    \\}
    \\
;

const rig_prefab: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "rig", .components = .{ .Transform2D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/desk.scene", .components = .{ .ChildOf = .{ .parent = 1 } } },
    \\    },
    \\}
    \\
;

const walk_sheet: [:0]const u8 =
    \\.{ .version = 1, .fps = 12, .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 1 }, .clips = .{ .{ .name = "walk", .row = 0 } } }
;

const pulse_timeline: [:0]const u8 =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Lamp", .field = "energy", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 1 } } } },
    \\} }
;

const prefab_files = [_]scene.EmbeddedFile{
    .{ .path = "anim/walk.anim2d", .bytes = walk_sheet },
    .{ .path = "anim/pulse.timeline", .bytes = pulse_timeline },
    .{ .path = "prefabs/desk.scene", .bytes = desk_prefab },
    .{ .path = "prefabs/rig.scene", .bytes = rig_prefab },
    .{ .path = "prefabs/torch.scene", .bytes = torch_prefab },
    .{ .path = "scenes/cluster.scene", .bytes = cluster_scene },
    .{ .path = "styles/floor.style", .bytes = floor_style },
};
const prefab_source: scene.EmbeddedSource = .{ .files = &prefab_files };

const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "wall",
    \\            .components = .{
    \\                .Wall = .{ .tiles = .{ 2, 3, 4, 1 } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "lamp",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 100, 50 } },
    \\                .Lamp = .{ .color = "ffb36b", .energy = 1.5, .label = "hall", .boost = 0.5, .mode = .hard },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .prefab = "prefabs/torch.scene",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 300, 40 } },
    \\                .Lamp = .{ .energy = 3 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 4,
    \\            .name = "button",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 10, 10 } },
    \\                .Switch = .{ .lamp = 2 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 5,
    \\            .name = "child",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 1, 1 } },
    \\                .ChildOf = .{ .parent = 2 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

/// A game in miniature: a world, a scene and the methods the editor's host needs.
const Game = struct {
    gpa: std.mem.Allocator,
    world: ecs.World,
    reg: scene.Registry,
    kind: Kind = .full,
    disk: scene.DiskSource = .{ .root = "" },
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    looks: scene.Store(Look),
    data_sets: [1]scene.DataSet = undefined,
    finalized: u32 = 0,
    reloads: u32 = 0,
    played: u32 = 0,
    source: scene.Source = scene.Source.none,
    files: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
    link: ?*ecs.RunLink = null,

    fn load(g: *Game, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = g.source });
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, "scenes/t.scene", z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
        g.derive();
    }

    fn create(o: struct { gpa: std.mem.Allocator, kind: Kind = .full, disk: ?[]const u8 = null, scene_text: ?[]const u8 = null }) !*Game {
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        g.gpa = o.gpa;
        g.disk = .{ .root = o.disk orelse "" };
        g.kind = o.kind;
        g.source = if (o.disk != null) g.disk.source() else prefab_source.source();
        g.looks = scene.Store(Look).init(alloc, g.source);
        g.data_sets = .{g.looks.dataSet("look", ".style")};
        g.reg = o.kind.registry();
        g.files = .{ .first = scene.Source.none, .second = g.source };
        g.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &g.reg, .source = g.files.source() });
        g.prefabs.quiet = true;
        g.finalized = 0;
        g.reloads = 0;
        g.played = 0;
        g.link = null;
        try g.load(o.scene_text orelse if (o.kind != .full) plain_scene else scene_text);
        return g;
    }

    fn deinit(g: *Game) void {
        g.loaded.deinit();
        g.world.deinit();
        g.prefabs.deinit();
        g.looks.deinit();
        g.gpa.destroy(g);
    }

    /// What the game derives from `Wall.tiles`: the transform and the pixel rectangle.
    fn derive(g: *Game) void {
        var q = g.world.query(.{ *Wall, *Transform2D }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(Wall), ch.slice(Transform2D)) |*w, *t| {
                w.rect = .{ .pos = w.tiles.pos.scale(48), .size = w.tiles.size.scale(48) };
                t.pos = w.rect.center();
            }
        }
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        g.loaded.deinit();
        g.world.deinit();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
        g.reloads += 1;
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
    pub fn editorFinalize(g: *Game, e: Entity) host_mod.Rebuild {
        g.finalized += 1;
        if (g.world.has(Wall, e)) return .scene;
        return .none;
    }
    pub fn editorData(g: *Game) []const scene.DataSet {
        return &g.data_sets;
    }
    pub fn editorDataChanged(g: *Game, set: usize, path: []const u8) host_mod.Rebuild {
        _ = g;
        _ = set;
        _ = path;
        return .none;
    }
    pub fn editorShapes(g: *Game, e: Entity, out: *host_mod.ShapeList) void {
        if (g.world.get(Wall, e)) |w| out.add(.{ .kind = .collider, .geom = .{ .rect = w.rect } });
    }
    pub fn editorPlay(g: *Game) void {
        g.played += 1;
    }
    /// Outlines in another world, for the context preview: the same as `editorShapes`.
    pub fn editorShapesIn(g: *Game, w: *ecs.World, e: Entity, out: *host_mod.ShapeList) void {
        _ = g;
        if (w.get(Wall, e)) |wl| out.add(.{ .kind = .collider, .geom = .{ .rect = wl.rect } });
    }
};

const Fixture = struct {
    scratch: *Scratch,
    con: *Console,
    game: *Game,
    doc: Doc,
    dir: []const u8,

    fn init() !Fixture {
        return initWith(.{});
    }

    fn initKind(kind: Kind) !Fixture {
        return initWith(.{ .kind = kind });
    }

    /// The prefab, scene and style files live on disk under the test directory, so a test can change
    /// them behind the editor's back.
    fn initDisk() !Fixture {
        return initWith(.{ .disk = true });
    }

    fn initWith(o: struct { kind: Kind = .full, disk: bool = false, scene_text: ?[]const u8 = null, doc_gpa: std.mem.Allocator = alloc }) !Fixture {
        const scratch = try alloc.create(Scratch);
        errdefer alloc.destroy(scratch);
        scratch.* = try Scratch.init();
        errdefer scratch.deinit();
        if (o.disk) for (prefab_files) |pf| try scratch.write(pf.path, pf.bytes);
        const con = try alloc.create(Console);
        errdefer alloc.destroy(con);
        con.* = .{};
        const game = try Game.create(.{ .gpa = alloc, .kind = o.kind, .disk = if (o.disk) scratch.path() else null, .scene_text = o.scene_text });
        return .{
            .scratch = scratch,
            .con = con,
            .game = game,
            .doc = Doc.init(o.doc_gpa, host_mod.Host.from(Game, game), .{ .scene_path = "scenes/t.scene", .source_dir = scratch.path(), .console = con }),
            .dir = scratch.path(),
        };
    }

    fn deinit(f: *Fixture) void {
        f.doc.deinit();
        f.game.deinit();
        alloc.destroy(f.con);
        f.scratch.deinit();
        alloc.destroy(f.scratch);
    }

    fn text(f: *Fixture) ![]u8 {
        return f.doc.sceneBytes();
    }

    fn expectText(f: *Fixture, want: []const u8) !void {
        const got = try f.text();
        defer alloc.free(got);
        try std.testing.expectEqualStrings(want, got);
    }
};

// ---------------------------------------------------------------------------- tests

test "editor: saving without edits writes the bytes the scene was loaded from" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.expectText(scene_text);
    try f.doc.save();
    const on_disk = try f.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(on_disk);
    try std.testing.expectEqualStrings(scene_text, on_disk);
    try std.testing.expect(!f.doc.dirty);
}

test "editor: set a field, undo and redo give back the scene text" {
    var f = try Fixture.init();
    defer f.deinit();
    f.doc.select(2);
    try f.doc.setField(2, "Lamp", "energy", @as(f32, 4));
    try std.testing.expectEqual(@as(f32, 4), try f.doc.getField(f32, 2, "Lamp", "energy"));
    try std.testing.expect(f.doc.dirty);
    const edited = try f.text();
    defer alloc.free(edited);
    try std.testing.expect(std.mem.find(u8, edited, ".energy = 4,") != null);
    try std.testing.expect(f.game.finalized > 0);

    try f.doc.undo();
    try f.expectText(scene_text);
    try f.doc.redo();
    try f.expectText(edited);
    try f.doc.undo();
    try f.expectText(scene_text);
    // Nothing left to undo: a second undo changes nothing.
    try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: every field kind can be set and read back" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.setField(2, "Lamp", "mode", LampMode.flicker);
    try f.doc.setField(2, "Lamp", "offset", Vec2{ .x = 3, .y = -4 });
    try f.doc.setField(2, "Lamp", "aim", m3.Vec3{ .x = 1, .y = 2, .z = 3 });
    try f.doc.setField(2, "Lamp", "turn", m3.Quat.fromEuler(0.3, 1.2, 0));
    try f.doc.setField(2, "Lamp", "color", m.Color.rgb(1, 0, 0));
    try f.doc.setField(2, "Lamp", "label", "a new label");
    try f.doc.setField(2, "Lamp", "boost", @as(?f32, 2.5));
    try std.testing.expectEqual(LampMode.flicker, try f.doc.getField(LampMode, 2, "Lamp", "mode"));
    try std.testing.expectEqual(@as(f32, -4), (try f.doc.getField(Vec2, 2, "Lamp", "offset")).y);
    try std.testing.expectEqual(@as(f32, 3), (try f.doc.getField(m3.Vec3, 2, "Lamp", "aim")).z);
    // A quaternion is edited as Euler angles and stored as a quaternion.
    const turn = try f.doc.getField(m3.Quat, 2, "Lamp", "turn");
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), turn.toEuler().y, 1e-4);
    try std.testing.expectEqualStrings("a new label", try f.doc.getString(2, "Lamp", "label"));
    try std.testing.expectEqual(@as(?f32, 2.5), try f.doc.getField(?f32, 2, "Lamp", "boost"));
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".label = \"a new label\"") != null);
    try std.testing.expect(std.mem.find(u8, t, ".boost = 2.5") != null);
    try std.testing.expect(std.mem.find(u8, t, ".mode = .flicker") != null);
    // The optional field is addressed the way the inspector does it.
    const entry = f.doc.entryIndex("Lamp").?;
    const loc = fields.locate(&f.doc.reg.entries[entry].fields, "boost").?;
    const bytes = f.doc.world().componentBytes(f.doc.entity(2).?, f.doc.reg.ids[entry]).?;
    try std.testing.expect(fields.optionalPresent(loc.field, bytes[loc.offset..]));
    // Wrong value types are refused.
    try std.testing.expectError(error.WrongValueSize, f.doc.setField(2, "Lamp", "energy", @as(u8, 1)));
    try std.testing.expectError(error.NoSuchField, f.doc.setField(2, "Lamp", "nope", @as(f32, 1)));
    try std.testing.expectError(error.NoSuchComponent, f.doc.setField(2, "Nope", "x", @as(f32, 1)));
    // Seven edits, seven undo steps.
    for (0..7) |_| try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: a drag is one undo step" {
    var f = try Fixture.init();
    defer f.deinit();
    const entry = f.doc.entryIndex("Lamp").?;
    const e = f.doc.entity(2).?;
    const loc = fields.locate(&f.doc.reg.entries[entry].fields, "energy").?;
    const before = try f.doc.takeBefore(e, entry);
    defer f.doc.freeBytes(before);
    const live = f.doc.world().componentBytes(e, f.doc.reg.ids[entry]).?;
    for ([_]f32{ 1.6, 1.7, 1.9, 2.4 }) |v| {
        @memcpy(live[loc.offset..][0..4], std.mem.asBytes(&v));
        try f.doc.commit(.{ .sid = 2, .entry = entry, .before = before, .merge = true, .label = "Edit" });
    }
    try f.doc.closeEdit();
    try std.testing.expectEqual(@as(usize, 1), f.doc.undo_stack.items.len);
    try f.doc.undo();
    try f.expectText(scene_text);
    try f.doc.redo();
    try std.testing.expectEqual(@as(f32, 2.4), try f.doc.getField(f32, 2, "Lamp", "energy"));
}

test "editor: moving an entity edits its transform, and a derived transform refuses" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.setPos(.{ .sid = 2, .pos = .{ .x = 7, .y = 8 } });
    try f.doc.setPos(.{ .sid = 2, .pos = .{ .x = 9, .y = 8 }, .merge = true });
    try f.doc.closeEdit();
    try std.testing.expectEqual(@as(f32, 9), (try f.doc.getField(Vec2, 2, "Transform2D", "pos")).x);
    try std.testing.expectEqual(@as(usize, 1), f.doc.undo_stack.items.len);
    try std.testing.expectError(error.IsDerived, f.doc.setPos(.{ .sid = 1, .pos = .{ .x = 1, .y = 1 } }));
    try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: a field of a prefab instance shows as an override and reverts" {
    var f = try Fixture.init();
    defer f.deinit();
    const e = f.doc.entity(3).?;
    const lamp = f.doc.entryIndex("Lamp").?;
    const prefabs = f.doc.refs().prefabs;
    const w = f.doc.world();
    try std.testing.expectEqual(scene.OriginKind.overridden, (try scene.originOf(w, prefabs, e, lamp, "energy")).kind);
    try std.testing.expectEqual(scene.OriginKind.inherited, (try scene.originOf(w, prefabs, e, lamp, "label")).kind);
    try f.doc.setField(3, "Lamp", "label", "changed");
    try std.testing.expectEqual(scene.OriginKind.overridden, (try scene.originOf(w, prefabs, e, lamp, "label")).kind);
    try f.doc.revert(3, "Lamp", "label");
    try std.testing.expectEqual(scene.OriginKind.inherited, (try scene.originOf(w, prefabs, e, lamp, "label")).kind);
    try std.testing.expectEqualStrings("torch", try f.doc.getString(3, "Lamp", "label"));
    try f.doc.revert(3, "Lamp", "energy");
    try std.testing.expectEqual(@as(f32, 2), try f.doc.getField(f32, 3, "Lamp", "energy"));
    // The scene file shows no override of the lamp any more.
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".Lamp = .{ .energy") == null);
    try std.testing.expectError(error.NothingToRevert, f.doc.revert(2, "Lamp", "energy"));
}

test "editor: add and remove a component, derived components are read-only" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Lamp" });
    try std.testing.expect(f.doc.world().has(Lamp, f.doc.entity(4).?));
    try std.testing.expectError(error.HasComponent, f.doc.addComponent(.{ .ids = &.{4}, .comp = "Lamp" }));
    try f.doc.setField(4, "Lamp", "energy", @as(f32, 9));
    try f.doc.removeComponent(.{ .ids = &.{4}, .comp = "Lamp" });
    try std.testing.expect(!f.doc.world().has(Lamp, f.doc.entity(4).?));
    try std.testing.expectError(error.LacksComponent, f.doc.removeComponent(.{ .ids = &.{4}, .comp = "Lamp" }));
    // Wall derives the transform: it is not the file's, so it cannot be removed on its own.
    const wall = f.doc.entity(1).?;
    try std.testing.expect(f.doc.isDerived(wall, f.doc.entryIndex("Transform2D").?));
    try std.testing.expect(!f.doc.isDerived(wall, f.doc.entryIndex("Wall").?));
    try std.testing.expectError(error.IsDerived, f.doc.removeComponent(.{ .ids = &.{1}, .comp = "Transform2D" }));
    // Undo the lot.
    try f.doc.undo();
    try f.doc.undo();
    try f.doc.undo();
    try f.expectText(scene_text);
    try std.testing.expect(!f.doc.world().has(Lamp, f.doc.entity(4).?));
}

test "editor: removing a prefab component is saved as .remove and restores" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.removeComponent(.{ .ids = &.{3}, .comp = "Lamp" });
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".remove = .{ .Lamp }") != null);
    // Restoring brings back the prefab's values, so the entity's override (energy 3) is gone.
    try f.doc.restoreComponent(3, "Lamp");
    try std.testing.expectEqual(@as(f32, 2), try f.doc.getField(f32, 3, "Lamp", "energy"));
    const t2 = try f.text();
    defer alloc.free(t2);
    try std.testing.expect(std.mem.find(u8, t2, ".remove") == null);
    try std.testing.expect(std.mem.find(u8, t2, ".energy = 3") == null);
    try f.doc.undo();
    try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: create, rename, duplicate and delete take fresh ids and undo" {
    var f = try Fixture.init();
    defer f.deinit();
    const made = try f.doc.createEntity(.{ .name = "marker" });
    try std.testing.expectEqual(@as(u32, 6), made);
    try std.testing.expectEqual(@as(?u32, 6), f.doc.primary());
    try std.testing.expect(f.doc.world().has(Transform2D, f.doc.entity(6).?));
    try f.doc.rename(6, "renamed");
    try std.testing.expectEqualStrings("renamed", f.doc.world().get(scene.Name, f.doc.entity(6).?).?.str);

    // Duplicating a prefab instance appends a new id and keeps the overrides.
    try f.doc.duplicateEntities(.{ .ids = &.{3} });
    const dup = f.doc.primary().?;
    try std.testing.expectEqual(@as(u32, 7), dup);
    try std.testing.expectEqual(@as(f32, 3), try f.doc.getField(f32, 7, "Lamp", "energy"));
    // Duplicating an entity that refers to another keeps the reference.
    try f.doc.duplicateEntities(.{ .ids = &.{4} });
    const dup_button = f.doc.primary().?;
    const target = f.doc.world().get(Switch, f.doc.entity(dup_button).?).?.lamp;
    try std.testing.expectEqual(@as(?u32, 2), f.doc.sidOf(target));
    try std.testing.expectEqualStrings("button copy", f.doc.world().get(scene.Name, f.doc.entity(dup_button).?).?.str);

    // Deleting the lamp takes its ChildOf child with it and nulls the reference of the switch.
    try f.doc.deleteEntities(&.{2});
    try std.testing.expect(f.doc.entity(2) == null);
    try std.testing.expect(f.doc.entity(5) == null);
    try std.testing.expect(f.doc.world().get(Switch, f.doc.entity(4).?).?.lamp.isNull());

    // Undo each step, back to the loaded text.
    try f.doc.undo(); // delete
    try std.testing.expect(f.doc.entity(2) != null and f.doc.entity(5) != null);
    try std.testing.expectEqual(@as(?u32, 2), f.doc.sidOf(f.doc.world().get(Switch, f.doc.entity(4).?).?.lamp));
    try f.doc.undo(); // duplicate button
    try f.doc.undo(); // duplicate torch
    try f.doc.undo(); // rename
    try f.doc.undo(); // create
    try f.expectText(scene_text);
    // And forward again.
    for (0..5) |_| try f.doc.redo();
    try std.testing.expect(f.doc.entity(2) == null);
    try std.testing.expect(f.doc.entity(6) != null and f.doc.entity(7) != null);
}

test "editor: an earlier field edit still undoes after the world was rebuilt" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.setField(2, "Lamp", "label", "kept");
    try f.doc.setField(4, "Switch", "lamp", f.doc.entity(3).?);
    try f.doc.deleteEntities(&.{1});
    try f.doc.undo(); // delete: rebuilds the world, the strings of the old one are gone
    try f.doc.undo(); // the switch points at the lamp again
    try std.testing.expectEqual(@as(?u32, 2), f.doc.sidOf(f.doc.world().get(Switch, f.doc.entity(4).?).?.lamp));
    try f.doc.undo(); // the label
    try f.expectText(scene_text);
}

test "editor: a prefab instance is made with a fresh id at a position" {
    var f = try Fixture.init();
    defer f.deinit();
    const sid = try f.doc.instantiatePrefab("prefabs/torch.scene", .{ .x = 500, .y = 60 });
    try std.testing.expectEqual(@as(u32, 6), sid);
    try std.testing.expectEqual(@as(f32, 500), (try f.doc.getField(Vec2, 6, "Transform2D", "pos")).x);
    try std.testing.expectEqual(@as(f32, 2), try f.doc.getField(f32, 6, "Lamp", "energy"));
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".prefab = \"prefabs/torch.scene\"") != null);
    try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: play runs the scene and stop brings back what was edited" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.setField(2, "Lamp", "energy", @as(f32, 4));
    const edited = try f.text();
    defer alloc.free(edited);
    try f.doc.play();
    try std.testing.expectEqual(doc_mod.Mode.playing, f.doc.mode);
    try std.testing.expectEqual(@as(u32, 1), f.game.played);
    // The game changes the world while it runs.
    f.doc.world().get(Lamp, f.doc.entity(2).?).?.energy = 0.25;
    f.doc.world().get(Transform2D, f.doc.entity(2).?).?.pos = .{ .x = -1, .y = -1 };
    _ = f.doc.world().spawn(.{scene.SceneId{ .id = 99 }});
    // Edits are refused while it runs, and so is saving.
    try std.testing.expectError(error.NotInEditMode, f.doc.setField(2, "Lamp", "energy", @as(f32, 1)));
    try std.testing.expectError(error.NotInEditMode, f.doc.createEntity(.{ .name = "x" }));
    try std.testing.expectError(error.NotInEditMode, f.doc.save());
    try std.testing.expectError(error.NotInEditMode, f.doc.undo());
    f.doc.setPaused(.{ .paused = true });
    try std.testing.expectEqual(doc_mod.Mode.paused, f.doc.mode);
    f.doc.setPaused(.{ .paused = false });
    f.doc.stop();
    try std.testing.expectEqual(doc_mod.Mode.edit, f.doc.mode);
    try f.expectText(edited);
    // The undo history survived: the edit made before Play undoes.
    try f.doc.undo();
    try f.expectText(scene_text);
}

test "editor: editing a wall rebuilds the scene after the edit ends" {
    var f = try Fixture.init();
    defer f.deinit();
    const before_reloads = f.game.reloads;
    try f.doc.setField(1, "Wall", "tiles", m.Rect.r(0, 0, 2, 2));
    try std.testing.expect(f.game.reloads > before_reloads);
    // The derived transform follows the new tiles: the centre of 2x2 tiles of 48 px.
    try std.testing.expectEqual(@as(f32, 48), (try f.doc.getField(Vec2, 1, "Transform2D", "pos")).x);
    try f.doc.undo();
    try f.expectText(scene_text);
    try std.testing.expectEqual(@as(f32, 192), (try f.doc.getField(Vec2, 1, "Transform2D", "pos")).x);
}

test "editor: listing and labels" {
    var f = try Fixture.init();
    defer f.deinit();
    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    try std.testing.expectEqual(@as(usize, 5), items.items.len);
    try std.testing.expectEqual(@as(u32, 1), items.items[0].sid);
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("lamp  #2", f.doc.labelOf(&buf, items.items[1].e));
    try std.testing.expectEqualStrings("torch  #3", f.doc.labelOf(&buf, items.items[2].e));
    try std.testing.expect(f.doc.parentOf(items.items[4].e).?.eql(items.items[1].e));
}

test "editor: sparse enums, optional bools and enums, and unions go through the field accessors" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Gizmo" });
    const entry = f.doc.entryIndex("Gizmo").?;
    const fld = &f.doc.reg.entries[entry].fields;

    // A sparse enum: the names carry their values.
    const level = fields.locate(fld, "level").?.field;
    try std.testing.expectEqual(@as(usize, 3), level.names.len);
    try std.testing.expectEqual(@as(i64, 200), level.values[2]);
    try std.testing.expectEqual(@as(?usize, 2), fields.enumIndex(level, 200));
    try std.testing.expectEqual(@as(?usize, null), fields.enumIndex(level, 4));
    try f.doc.setField(4, "Gizmo", "level", Sparse.high);
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".level = .high") != null);

    // Optionals of a bool and an enum: set, change, clear, with the editor's own calls.
    const e = f.doc.entity(4).?;
    const live = f.doc.world().componentBytes(e, f.doc.reg.ids[entry]).?;
    const flag = fields.locate(fld, "flag").?;
    const kind = fields.locate(fld, "kind").?;
    try std.testing.expect(!fields.optionalPresent(flag.field, live[flag.offset..][0..flag.field.size]));
    var before = try f.doc.takeBefore(e, entry);
    fields.setOptionalPresent(flag.field, live[flag.offset..][0..flag.field.size], true);
    fields.optionalPayload(flag.field, live[flag.offset..][0..flag.field.size])[0] = 1;
    const kp = fields.optionalPayload(kind.field, live[kind.offset..][0..kind.field.size]);
    fields.writeInt(kind.field.elem.?, kp, 3);
    try f.doc.commit(.{ .sid = 4, .entry = entry, .before = before, .merge = false, .label = "Edit Gizmo" });
    f.doc.freeBytes(before);
    try f.doc.closeEdit();
    try std.testing.expectEqual(@as(?bool, true), try f.doc.getField(?bool, 4, "Gizmo", "flag"));
    try std.testing.expectEqual(@as(?Sparse, .low), try f.doc.getField(?Sparse, 4, "Gizmo", "kind"));
    const t2 = try f.text();
    defer alloc.free(t2);
    try std.testing.expect(std.mem.find(u8, t2, ".flag = true") != null);
    try std.testing.expect(std.mem.find(u8, t2, ".kind = .low") != null);
    try f.doc.setField(4, "Gizmo", "flag", @as(?bool, null));
    try std.testing.expectEqual(@as(?bool, null), try f.doc.getField(?bool, 4, "Gizmo", "flag"));

    // A union: pick a variant and edit its payload.
    const shape = fields.locate(fld, "shape").?;
    const sb = live[shape.offset..][0..shape.field.size];
    try std.testing.expectEqual(@as(usize, 0), fields.unionIndex(shape.field, sb));
    before = try f.doc.takeBefore(e, entry);
    fields.setUnionIndex(shape.field, sb, 1);
    const circle = fields.unionPayload(shape.field, sb);
    const r: f32 = 2.5;
    @memcpy(circle[0..4], std.mem.asBytes(&r));
    try f.doc.commit(.{ .sid = 4, .entry = entry, .before = before, .merge = false, .label = "Edit Gizmo" });
    f.doc.freeBytes(before);
    try f.doc.closeEdit();
    try std.testing.expectEqual(Shape{ .circle = 2.5 }, try f.doc.getField(Shape, 4, "Gizmo", "shape"));
    const t3 = try f.text();
    defer alloc.free(t3);
    try std.testing.expect(std.mem.find(u8, t3, ".shape = .{ .circle = 2.5 }") != null);
    try f.doc.setField(4, "Gizmo", "shape", Shape{ .box = .{ .x = 3, .y = 4 } });
    try std.testing.expectEqual(@as(usize, 2), fields.unionIndex(shape.field, live[shape.offset..][0..shape.field.size]));

    // Every edit undoes.
    for (0..6) |_| try f.doc.undo();
    try f.expectText(scene_text);
}

// ---------------------------------------------------------------------------- focus, styles, tabs, prefab files

test "editor: focus pans keeping the zoom, and a fit zooms to the bounds within the zoom range" {
    var f = try Fixture.init();
    defer f.deinit();
    // The lamp has no extent: it is centred on its transform.
    f.doc.select(2);
    const lamp = f.doc.focusOf(2).?;
    try std.testing.expect(lamp.bounds == null);
    var cam: focus.Camera = .{ .center = .{ .x = 0, .y = 0 }, .zoom = 0.8 };
    var mv: focus.Move = .{};
    focus.centerOn(cam, &mv, lamp.center);
    cam.step(&mv, 0.05);
    try std.testing.expect(mv.active() and cam.center.x > 0 and cam.center.x < 100);
    cam.step(&mv, 1);
    try std.testing.expect(!mv.active());
    try std.testing.expectEqual(@as(f32, 100), cam.center.x);
    try std.testing.expectEqual(@as(f32, 50), cam.center.y);
    try std.testing.expectEqual(@as(f32, 0.8), cam.zoom);

    // The wall has bounds (tiles 2,3,4,1 at 48 px): a fit centres on them and zooms so they fill the view with room.
    f.doc.select(1);
    const wall = f.doc.focusOf(1).?;
    try std.testing.expectEqual(@as(f32, 192), wall.bounds.?.size.x);
    focus.fit(cam, &mv, wall.bounds.?, .{ .x = 800, .y = 600 });
    focus.finish(&cam, &mv);
    try std.testing.expectEqual(wall.center.x, cam.center.x);
    try std.testing.expectApproxEqAbs(@as(f32, 800.0 / (192 * focus.margin)), cam.zoom, 1e-4);

    // A tiny box is clamped, a huge one too.
    focus.fit(cam, &mv, .{ .pos = .{ .x = 0, .y = 0 }, .size = .{ .x = 1, .y = 1 } }, .{ .x = 800, .y = 600 });
    focus.finish(&cam, &mv);
    try std.testing.expect(cam.zoom <= focus.max_zoom);
    focus.fit(cam, &mv, .{ .pos = .{ .x = 0, .y = 0 }, .size = .{ .x = 1e6, .y = 1e6 } }, .{ .x = 800, .y = 600 });
    focus.finish(&cam, &mv);
    try std.testing.expectEqual(focus.min_zoom, cam.zoom);
}

test "editor: a style edit shows at once, undoes, and saves canonically" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    const path = "styles/floor.style";
    try std.testing.expectEqual(@as(f32, 1), try f.doc.getDataField(f32, path, "gain"));
    try f.doc.setDataField(path, "gain", @as(f32, 2.5));
    try f.doc.setDataField(path, "art", "art/other.png");
    try f.doc.setDataField(path, "tint", m.Color.hex("ff0000"));
    // The game's own copy is the live one.
    const live = f.game.looks.find(path).?;
    try std.testing.expectEqual(@as(f32, 2.5), live.gain);
    try std.testing.expectEqualStrings("art/other.png", live.art);
    try std.testing.expect(f.doc.isDataDirty(path) and f.doc.anyDataDirty());
    for (0..3) |_| try f.doc.undo();
    try std.testing.expectEqual(@as(f32, 1), live.gain);
    try std.testing.expectEqualStrings("art/rock.png", live.art);
    try std.testing.expect(live.tint.r < 0.5);
    for (0..3) |_| try f.doc.redo();
    try std.testing.expectEqual(@as(f32, 2.5), live.gain);

    // Ctrl+S writes the scene and the style; the file is the canonical text of the live value.
    try f.doc.save();
    try std.testing.expect(!f.doc.isDataDirty(path));
    const on_disk = try f.scratch.read(path);
    defer fileio.alloc.free(on_disk);
    try std.testing.expectEqualStrings(".{\n    .version = 1,\n    .tint = \"ff0000\",\n    .art = \"art/other.png\",\n    .gain = 2.5,\n}\n", on_disk);

    // Reading the saved file again gives the same value (a round trip), and revert drops later edits.
    try f.doc.setDataField(path, "gain", @as(f32, 4));
    try f.doc.revertData(path);
    try std.testing.expectEqual(@as(f32, 2.5), try f.doc.getDataField(f32, path, "gain"));
    try std.testing.expect(!f.doc.isDataDirty(path));
}

test "editor: a prefab opens in its own tab with its own history; saving writes the file and the scene's instances follow" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    f.doc.select(3);
    try f.doc.setField(3, "Lamp", "energy", @as(f32, 4));
    try std.testing.expectEqual(@as(usize, 1), f.doc.tabCount());

    const idx = try f.doc.openTab("prefabs/torch.scene");
    try std.testing.expectEqual(@as(usize, 1), idx);
    try std.testing.expect(f.doc.isPrefabTab());
    try std.testing.expect(!f.doc.canUndo()); // the scene's edit belongs to the scene's tab
    try std.testing.expect(!f.doc.dirty);
    // The world is the prefab: one instance, with the prefab's values.
    try std.testing.expectEqual(@as(usize, 1), f.game.loaded.entities.len);
    try std.testing.expectEqual(@as(f32, 2), try f.doc.getField(f32, 1, "Lamp", "energy"));
    try f.doc.setField(1, "Lamp", "label", "lit");
    try std.testing.expect(f.doc.dirty and f.doc.tabDirty(0));
    try std.testing.expect(f.doc.canUndo());

    // Opening it again switches instead of opening a second tab.
    try std.testing.expectEqual(@as(usize, 1), try f.doc.openTab("prefabs/torch.scene"));
    try std.testing.expectEqual(@as(usize, 2), f.doc.tabCount());

    try f.doc.save();
    try std.testing.expect(!f.doc.dirty);
    const file = try f.scratch.read("prefabs/torch.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, ".label = \"lit\"") != null);

    // Back in the scene: the instance there has the new label, keeps its own energy override and its edit history.
    try f.doc.switchTab(0);
    try std.testing.expect(!f.doc.isPrefabTab());
    try std.testing.expectEqualStrings("lit", try f.doc.getString(3, "Lamp", "label"));
    try std.testing.expectEqual(@as(f32, 4), try f.doc.getField(f32, 3, "Lamp", "energy"));
    try std.testing.expect(f.doc.canUndo());
    try f.doc.undo();
    try std.testing.expectEqual(@as(f32, 3), try f.doc.getField(f32, 3, "Lamp", "energy"));

    try f.doc.closeTab(1);
    try std.testing.expectEqual(@as(usize, 1), f.doc.tabCount());
    try std.testing.expectError(error.NoSuchTab, f.doc.closeTab(0));
    // A scene file opens as a scene, not as an instance.
    _ = try f.doc.openTab("scenes/cluster.scene");
    try std.testing.expect(!f.doc.isPrefabTab());
    try std.testing.expectEqual(@as(usize, 2), f.game.loaded.entities.len);
    try f.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    try f.doc.save();
    const cl = try f.scratch.read("scenes/cluster.scene");
    defer fileio.alloc.free(cl);
    try std.testing.expect(std.mem.find(u8, cl, ".energy = 9") != null);
    try std.testing.expect(std.mem.find(u8, cl, ".id = 2,") != null);
}

test "editor: a saved prefab reads back through the game's editorFiles slot, and the Console says when a game skips the slot" {
    var f = try Fixture.init();
    defer f.deinit();
    f.doc.select(2);
    _ = try f.doc.saveSelectionAsScene(.{ .ids = &.{2}, .path = "prefabs/lamp_set.scene" });
    const served = f.game.prefabs.source.read(alloc, "prefabs/lamp_set.scene") orelse return error.TestUnexpectedResult;
    alloc.free(served);
    var said = false;
    for (0..f.con.len()) |i| said = said or std.mem.find(u8, f.con.at(i).slice(), "editorFiles") != null;
    try std.testing.expect(!said);

    var skips = try Fixture.init();
    defer skips.deinit();
    skips.game.prefabs.source = skips.game.source;
    skips.doc.select(2);
    try std.testing.expect(std.meta.isError(skips.doc.saveSelectionAsScene(.{ .ids = &.{2}, .path = "prefabs/lamp_set.scene" })));
    for (0..skips.con.len()) |i| said = said or std.mem.find(u8, skips.con.at(i).slice(), "editorFiles") != null;
    try std.testing.expect(said);
}

test "editor: dropping a scene file instances all of its entities at the drop position" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    const before = f.game.loaded.entities.len;
    const sid = try f.doc.instantiatePrefab("scenes/cluster.scene", .{ .x = 640, .y = 480 });
    try std.testing.expectEqual(before + 2, f.game.loaded.entities.len);
    try std.testing.expectEqual(@as(f32, 640), (try f.doc.getField(Vec2, sid, "Transform2D", "pos")).x);
    try std.testing.expect(f.doc.entity(sid + 1) != null);
    try std.testing.expectEqual(@as(f32, 7), try f.doc.getField(f32, sid + 1, "Lamp", "energy"));
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, ".prefab = \"scenes/cluster.scene\"") != null);
    try f.doc.undo();
    try std.testing.expectEqual(before, f.game.loaded.entities.len);
}

test "editor: apply to prefab writes the file, revert all drops the overrides" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    try f.doc.setField(3, "Lamp", "label", "porch");
    try f.doc.setField(3, "Lamp", "energy", @as(f32, 6));
    try f.doc.applyInstance(3);
    const file = try f.scratch.read("prefabs/torch.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, ".label = \"porch\"") != null);
    try std.testing.expect(std.mem.find(u8, file, ".energy = 6") != null);
    // The instance equals its prefab now: the scene text no longer lists those overrides.
    const t = try f.text();
    defer alloc.free(t);
    try std.testing.expect(std.mem.find(u8, t, "porch") == null);
    try std.testing.expect(std.mem.find(u8, t, ".energy = 6") == null);

    // Revert all: the position stays, every other override goes, and it is one undo step.
    try f.doc.setField(3, "Lamp", "energy", @as(f32, 1));
    try f.doc.setField(3, "Lamp", "label", "x");
    try f.doc.setField(3, "Transform2D", "pos", Vec2{ .x = 1, .y = 2 });
    try f.doc.revertInstance(3);
    try std.testing.expectEqual(@as(f32, 6), try f.doc.getField(f32, 3, "Lamp", "energy"));
    try std.testing.expectEqualStrings("porch", try f.doc.getString(3, "Lamp", "label"));
    try std.testing.expectEqual(@as(f32, 1), (try f.doc.getField(Vec2, 3, "Transform2D", "pos")).x);
    try f.doc.undo();
    try std.testing.expectEqual(@as(f32, 1), try f.doc.getField(f32, 3, "Lamp", "energy"));
    try std.testing.expectError(error.NotAnInstance, f.doc.applyInstance(2));
}

test "editor: apply and revert refuse a prefab file that changed on disk, until the files are read again" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    try f.doc.setField(3, "Lamp", "label", "mine");
    try f.scratch.write("prefabs/torch.scene", ".{ .version = 1, .components = .{ .Transform2D = .{}, .Lamp = .{ .energy = 5, .label = \"theirs\" } } }");
    try std.testing.expectError(error.StalePrefab, f.doc.applyInstance(3));
    try std.testing.expectError(error.StalePrefab, f.doc.revertInstance(3));
    const file = try f.scratch.read("prefabs/torch.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, "theirs") != null); // nothing was written over it
    try std.testing.expectEqualStrings("mine", try f.doc.getString(3, "Lamp", "label"));
    // Reading the files again brings the new prefab in; the scene's own override stays.
    try f.doc.reloadFiles();
    try std.testing.expectEqualStrings("mine", try f.doc.getString(3, "Lamp", "label"));
    try std.testing.expectEqual(@as(f32, 3), try f.doc.getField(f32, 3, "Lamp", "energy"));
    try f.doc.applyInstance(3);
}

// ---------------------------------------------------------------------------- hidden fields

const Mode = enum { solid, ghost, off };
/// Any game can hide a field behind a sibling's value: `.when = .{ .mode = .{ .solid, .ghost } }`.
const Door = struct {
    mode: Mode = .solid,
    locked: bool = false,
    hinge: f32 = 0,
    opacity: f32 = 1,
    key: []const u8 = "",
    pub const scene_hints = .{
        .hinge = .{ .when = .{ .mode = .{.solid} } },
        .opacity = .{ .min = 0, .max = 1, .when = .{ .mode = .{ .ghost, .off } } },
        .key = .{ .when = .{ .locked = .{true} } },
    };
};

test "editor: a field with a when hint is shown only while its sibling has one of the listed values" {
    const reg = scene.Registry.init(.{Door});
    const f = reg.entries[reg.find("Door").?].fields;
    var door: Door = .{};
    const bytes = std.mem.asBytes(&door);
    const vis = struct {
        fn of(fd: scene.Field, b: []const u8, name: []const u8) bool {
            for (fd.fields) |*x| if (std.mem.eql(u8, x.name, name)) return fields.shown(&fd, b, x);
            unreachable;
        }
    }.of;
    try std.testing.expect(vis(f, bytes, "mode")); // no hint: always shown
    try std.testing.expect(vis(f, bytes, "hinge"));
    try std.testing.expect(!vis(f, bytes, "opacity"));
    try std.testing.expect(!vis(f, bytes, "key"));
    door.mode = .ghost;
    door.locked = true;
    try std.testing.expect(!vis(f, bytes, "hinge"));
    try std.testing.expect(vis(f, bytes, "opacity"));
    try std.testing.expect(vis(f, bytes, "key"));
    door.mode = .off;
    try std.testing.expect(!vis(f, bytes, "hinge") and vis(f, bytes, "opacity"));
}

const Gauge = struct {
    label: []const u8 = "",
    scale: f32 = 1,
    ticks: u32 = 0,
    pub const scene_hints = .{ .ticks = .{ .hidden = true } };
};

fn visibleNames(fd: scene.Field, bytes: []const u8, out: *std.ArrayList([]const u8)) !void {
    for (fd.fields) |*x| if (fields.shown(&fd, bytes, x)) try out.append(alloc, x.name);
}

test "editor: a hidden field is not listed in the Inspector and still round-trips through save" {
    const reg = scene.Registry.init(.{ Gauge, anim.AnimGraph });
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(alloc);

    const g = reg.entries[reg.find("Gauge").?].fields;
    var gauge: Gauge = .{};
    try visibleNames(g, std.mem.asBytes(&gauge), &names);
    try std.testing.expectEqual(@as(usize, 2), names.items.len);
    try std.testing.expectEqualStrings("label", names.items[0]);
    try std.testing.expectEqualStrings("scale", names.items[1]);

    names.clearRetainingCapacity();
    const ag = reg.entries[reg.find("AnimGraph").?].fields;
    var graph: anim.AnimGraph = .{};
    try visibleNames(ag, std.mem.asBytes(&graph), &names);
    try std.testing.expectEqual(@as(usize, 3), names.items.len);
    try std.testing.expectEqualStrings("asset", names.items[0]);
    try std.testing.expectEqualStrings("speed", names.items[1]);
    try std.testing.expectEqualStrings("paused", names.items[2]);

    const text: [:0]const u8 =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .name = "dial",
        \\            .components = .{
        \\                .Gauge = .{ .label = "fuel", .ticks = 42 },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&w, &prefabs, "gauge.scene", text, .{ .diag = &diag });
    defer loaded.deinit();
    var q = w.query(.{Gauge}).chunks();
    try std.testing.expectEqual(@as(u32, 42), q.next().?.slice(Gauge)[0].ticks);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{ .diag = &diag });
    try std.testing.expectEqualStrings(text, out.written());
}

// ---------------------------------------------------------------------------- hierarchy, new scene, save as

const transform = @import("../transform.zig");

fn worldPosOf(f: *Fixture, sid: u32) Vec2 {
    return transform.computeWorld2D(&f.game.world, f.doc.entity(sid).?).?.pos;
}

test "editor: reparenting keeps the world position, or the local one, and one undo undoes it" {
    var f = try Fixture.init();
    defer f.deinit();
    // The button (10, 10) goes under the lamp (100, 50).
    try f.doc.reparent(.{ .ids = &.{4}, .parent = 2 });
    try std.testing.expect(f.doc.parentOf(f.doc.entity(4).?).?.eql(f.doc.entity(2).?));
    try std.testing.expectEqual(@as(f32, 10), worldPosOf(&f, 4).x);
    try std.testing.expectEqual(@as(f32, -90), (try f.doc.getField(Vec2, 4, "Transform2D", "pos")).x);
    try std.testing.expect(f.doc.dirty);
    try f.doc.undo();
    try f.expectText(scene_text);
    try std.testing.expect(f.doc.parentOf(f.doc.entity(4).?) == null);

    // Keep local: the numbers stay, the entity moves with its new parent.
    try f.doc.reparent(.{ .ids = &.{4}, .parent = 2, .keep = .local });
    try std.testing.expectEqual(@as(f32, 10), (try f.doc.getField(Vec2, 4, "Transform2D", "pos")).x);
    try std.testing.expectEqual(@as(f32, 110), worldPosOf(&f, 4).x);
    try std.testing.expectEqual(@as(f32, 60), worldPosOf(&f, 4).y);
    // Back to the top level, still where it is in the world.
    try f.doc.reparent(.{ .ids = &.{4}, .parent = null });
    try std.testing.expect(f.doc.parentOf(f.doc.entity(4).?) == null);
    try std.testing.expectEqual(@as(f32, 110), (try f.doc.getField(Vec2, 4, "Transform2D", "pos")).x);
    try f.doc.undo();
    try f.doc.undo();
    try f.expectText(scene_text);
    // A parent that is the entity's own child is a cycle.
    try std.testing.expectError(error.Cycle, f.doc.reparent(.{ .ids = &.{2}, .parent = 5 }));
    try std.testing.expectError(error.NoSuchEntity, f.doc.reparent(.{ .ids = &.{2}, .parent = 99 }));
    try f.expectText(scene_text);
}

test "editor: moving a parent moves its children in the world" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.setPos(.{ .sid = 2, .pos = .{ .x = 200, .y = 80 } });
    transform.propagate2D(f.doc.world());
    // The child is at (1, 1) under the lamp.
    const g = f.game.world.get(transform.GlobalTransform2D, f.doc.entity(5).?).?;
    try std.testing.expectEqual(@as(f32, 201), g.pos.x);
    try std.testing.expectEqual(@as(f32, 81), g.pos.y);
}

test "editor: a new scene opens in its own tab and Save as writes it under a name" {
    var f = try Fixture.init();
    defer f.deinit();
    const tab = try f.doc.newScene();
    try std.testing.expectEqual(@as(usize, 1), tab);
    try std.testing.expectEqualStrings("scenes/new_scene.scene", f.doc.activePath());
    try std.testing.expect(f.doc.dirty);
    try f.expectText(Doc.empty_scene);
    const id = try f.doc.createEntity(.{ .name = "hall" });
    try std.testing.expectEqual(@as(u32, 1), id);
    try std.testing.expectError(error.BadPath, f.doc.saveAs("scenes/hall.txt"));
    try std.testing.expectError(error.BadPath, f.doc.saveAs("../hall.scene"));
    try f.doc.saveAs("scenes/hall.scene");
    try std.testing.expectEqualStrings("scenes/hall.scene", f.doc.activePath());
    try std.testing.expect(!f.doc.dirty);
    const on_disk = try f.scratch.read("scenes/hall.scene");
    defer fileio.alloc.free(on_disk);
    try std.testing.expect(std.mem.find(u8, on_disk, ".name = \"hall\"") != null);
    // A second new scene does not reuse a name that is open.
    const second = try f.doc.newScene();
    try std.testing.expectEqual(@as(usize, 2), second);
    try std.testing.expectEqualStrings("scenes/new_scene.scene", f.doc.activePath());
    // The first scene is still there, with its own history.
    try f.doc.switchTab(0);
    try f.expectText(scene_text);
}

test "editor: Save as takes an absolute path below the source folder as its name there, and refuses one outside" {
    var f = try Fixture.init();
    defer f.deinit();
    var abs_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const abs_dir = fileio.absolute(&abs_buf, f.dir) orelse return error.TestUnexpectedResult;
    f.doc.opts.source_dir = abs_dir;
    _ = try f.doc.newScene();
    var pb: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const typed = try std.mem.print(&pb, "{s}/scenes/typed.scene", .{abs_dir});
    try f.doc.saveAs(typed);
    try std.testing.expectEqualStrings("scenes/typed.scene", f.doc.activePath());
    const on_disk = try f.scratch.read("scenes/typed.scene");
    fileio.alloc.free(on_disk);
    const outside = try std.mem.print(&pb, "{s}_elsewhere/scenes/typed.scene", .{abs_dir});
    try std.testing.expectError(error.BadPath, f.doc.saveAs(outside));
}

test "editor: saving a selection as a scene replaces it with an instance, and undo brings it back" {
    var f = try Fixture.init();
    defer f.deinit();
    // The lamp (2) has a child (5); the button (4) points at the lamp.
    f.doc.select(2);
    const sid = try f.doc.saveSelectionAsScene(.{ .ids = &.{2}, .path = "prefabs/lamp_set.scene" });
    try std.testing.expectEqual(@as(u32, 2), sid);
    const text = try f.text();
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".prefab = \"prefabs/lamp_set.scene\"") != null);
    // The instance has the lamp's id, name, place and values, and its child is a node of the instance.
    const lamp = f.doc.entity(2).?;
    try std.testing.expect(f.game.world.has(scene.PrefabLink, lamp));
    try std.testing.expectEqual(@as(f32, 100), (try f.doc.getField(Vec2, 2, "Transform2D", "pos")).x);
    try std.testing.expectEqual(@as(f32, 1.5), try f.doc.getField(f32, 2, "Lamp", "energy"));
    try std.testing.expectEqualStrings("lamp", f.game.world.get(scene.Name, lamp).?.str);
    try std.testing.expect(f.game.world.get(Switch, f.doc.entity(4).?).?.lamp.eql(lamp));
    var nodes: usize = 0;
    var it = f.game.world.query(.{scene.PrefabChild}).chunks();
    while (it.next()) |ch| for (ch.slice(scene.PrefabChild)) |pc| {
        if (pc.root.eql(lamp)) nodes += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), nodes);
    transform.propagate2D(f.doc.world());
    // The file: the lamp first, at the origin, and its child.
    const file = try f.scratch.read("prefabs/lamp_set.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, ".id = 1,") != null and std.mem.find(u8, file, ".id = 2,") != null);
    try std.testing.expect(std.mem.find(u8, file, "100, 50") == null);
    try std.testing.expect(f.doc.dirty);

    try f.doc.undo();
    try f.expectText(scene_text);
    try f.doc.redo();
    try std.testing.expect(f.game.world.has(scene.PrefabLink, f.doc.entity(2).?));
}

test "editor: a selection that points across its edge is not saved as a scene" {
    var f = try Fixture.init();
    defer f.deinit();
    // The button points at the lamp, which would stay behind.
    try std.testing.expectError(error.ReferencesOutside, f.doc.saveSelectionAsScene(.{ .ids = &.{4}, .path = "prefabs/button.scene" }));
    try f.expectText(scene_text);
    try std.testing.expectError(error.BadPath, f.doc.saveSelectionAsScene(.{ .ids = &.{2}, .path = "prefabs/lamp" }));
    try std.testing.expectError(error.NoSuchEntity, f.doc.saveSelectionAsScene(.{ .ids = &.{77}, .path = "prefabs/x.scene" }));
}

test "editor: no two widgets of the Inspector share an ID" {
    // The registry of the tests above plus nested unions, optionals and arrays: a union's payload
    // with two Vec2 fields (a capsule) used to give both one ID.
    const reg = scene.Registry.init(.{ Transform2D, ChildOf, Lamp, Wall, Switch, Gizmo, Deep });
    const r = try editor_ids.run(alloc, &reg);
    if (r.duplicates > 0) log.err("duplicate widget ID: {s}\n", .{r.firstText()});
    try std.testing.expectEqual(@as(u32, 0), r.duplicates);
    try std.testing.expectEqual(reg.count(), r.components);
    try std.testing.expectEqual(@as(usize, 8), reg.count());
    try std.testing.expect(reg.indexOf(scene.EditorLock) != null);
    try std.testing.expect(r.frames > r.components);
}

/// The scene id of the entity called `name` (the first), 0 when there is none.
fn sidNamed(f: *Fixture, name: []const u8) u32 {
    var q = f.game.world.query(.{ scene.Name, scene.SceneId }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(scene.SceneId)) |n, sid| if (std.mem.eql(u8, n.str, name)) return sid.id;
    }
    return 0;
}

fn expectFiles(f: *Fixture, sid: u32, want: []const []const u8) !void {
    const files = try f.doc.sceneFilesOf(sid);
    try std.testing.expectEqual(want.len, files.len);
    for (want, files.slice()) |w, g| try std.testing.expectEqualStrings(w, g);
}

fn nodeSid(f: *Fixture, root: u32, node: u32) u32 {
    var q = f.game.world.query(.{ scene.PrefabChild, scene.SceneId }).chunks();
    const re = f.doc.entity(root).?;
    while (q.next()) |ch| {
        for (ch.slice(scene.PrefabChild), ch.slice(scene.SceneId)) |pc, sid| if (pc.root.eql(re) and pc.node == node) return sid.id;
    }
    return 0;
}

test "editor: every row names the scene files behind it and Open scene opens each in a tab" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    const rig = try f.doc.instantiatePrefab("prefabs/rig.scene", .{ .x = 0, .y = 0 });
    // rig tree: node 0 rig, 1 desk (nested prefab), 2 its torch, 3 its shelf
    const desk = nodeSid(&f, rig, 1);
    const torch = nodeSid(&f, rig, 2);
    const shelf = nodeSid(&f, rig, 3);
    try std.testing.expect(desk != 0 and torch != 0 and shelf != 0);

    // Row tags: an instance, a nested instance by its file name, nodes inside keep "node".
    try std.testing.expectEqualStrings("instance", f.doc.rowTag(f.doc.entity(rig).?).?);
    try std.testing.expectEqualStrings("desk.scene", f.doc.rowTag(f.doc.entity(desk).?).?);
    try std.testing.expectEqualStrings("node", f.doc.rowTag(f.doc.entity(torch).?).?);
    try std.testing.expectEqualStrings("node", f.doc.rowTag(f.doc.entity(shelf).?).?);
    try std.testing.expect(f.doc.rowTag(f.doc.entity(2).?) == null); // a plain entity

    // The files behind a row: the file that defines the node, what holds it, then the tab.
    try expectFiles(&f, 2, &.{"scenes/t.scene"});
    try expectFiles(&f, rig, &.{ "prefabs/rig.scene", "scenes/t.scene" });
    try expectFiles(&f, desk, &.{ "prefabs/desk.scene", "prefabs/rig.scene", "scenes/t.scene" });
    try expectFiles(&f, shelf, &.{ "prefabs/desk.scene", "prefabs/rig.scene", "scenes/t.scene" });
    try expectFiles(&f, 3, &.{ "prefabs/torch.scene", "scenes/t.scene" });

    // The deepest node of the rig lives in torch.scene: Open scene on it opens that file in a tab.
    const idx = try f.doc.openSceneOf(torch, 0);
    try std.testing.expectEqual(@as(usize, 1), idx);
    try std.testing.expectEqualStrings("prefabs/torch.scene", f.doc.activePath());
    // Another file of the same row opens another tab; opening one again switches to it.
    try f.doc.switchTab(0);
    try std.testing.expectEqual(@as(usize, 2), try f.doc.openSceneOf(torch, 1));
    try std.testing.expectEqualStrings("prefabs/desk.scene", f.doc.activePath());
    try f.doc.switchTab(0);
    try std.testing.expectEqual(@as(usize, 1), try f.doc.openSceneOf(torch, 0));
    try std.testing.expectEqual(@as(usize, 3), f.doc.tabCount());
    try f.doc.switchTab(0);
    try std.testing.expectError(error.NoSuchTab, f.doc.openSceneOf(torch, 9));
}

test "editor: saving a scene opened from the Hierarchy updates its instances except overridden fields" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    const rig = try f.doc.instantiatePrefab("prefabs/rig.scene", .{ .x = 0, .y = 0 });
    const shelf = nodeSid(&f, rig, 3);
    // The rig instance overrides the shelf's label and nothing else.
    try f.doc.setField(shelf, "Lamp", "label", "mine");
    try f.doc.closeEdit();

    // Open scene > the desk (the file that defines the shelf), edit the shelf there, save.
    _ = try f.doc.openSceneOf(shelf, 0);
    try std.testing.expectEqualStrings("prefabs/desk.scene", f.doc.activePath());
    const in_tab = nodeSid(&f, prefab_root, 2);
    try std.testing.expect(in_tab != 0);
    try f.doc.setField(in_tab, "Lamp", "energy", @as(f32, 5));
    try f.doc.setField(in_tab, "Lamp", "label", "desk edit");
    try f.doc.save();
    const file = try f.scratch.read("prefabs/desk.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, ".energy = 5") != null);

    // Back in the scene the instance follows the file, except the field it overrides.
    try f.doc.switchTab(0);
    const shelf2 = nodeSid(&f, rig, 3);
    try std.testing.expectEqual(@as(f32, 5), try f.doc.getField(f32, shelf2, "Lamp", "energy"));
    try std.testing.expectEqualStrings("mine", try f.doc.getString(shelf2, "Lamp", "label"));
}

const prefab_root = doc_mod.prefab_root_id;

test "editor: a sub-scene's tab shows its parent scene as a context the editor builds and draws, never in the document" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    // The scene instances cluster.scene, at (640, 480); the file is on disk for the search.
    _ = try f.doc.instantiatePrefab("scenes/cluster.scene", .{ .x = 640, .y = 480 });
    try f.doc.save();
    const parent_text = try f.text();
    defer alloc.free(parent_text);
    try std.testing.expect(f.doc.context == null);

    _ = try f.doc.openTab("scenes/cluster.scene");
    try std.testing.expectEqualStrings("scenes/t.scene", f.doc.tabContext().?);
    const cx = f.doc.context.?;
    // Built by the editor for a game that has no context code: the parent's own entities, without the
    // instance of the edited file.
    try std.testing.expectEqualStrings("scenes/t.scene", cx.path);
    try std.testing.expectEqual(@as(usize, 5), cx.world.entityCount());
    try std.testing.expectEqual(@as(f32, 630), cx.offset.x);
    // The tab is exactly its file: two entities, the context's are in no list of the document.
    try std.testing.expectEqual(@as(usize, 2), f.game.loaded.entities.len);
    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    try std.testing.expectEqual(@as(usize, 2), items.items.len);

    // Drawn with what the editor knows of any game (the outlines the game gives, else a marker): the
    // commands are the Scene view's alone, behind the scene's, and the canvas is left as it was.
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
        cv.fx_params.deinit(fileio.alloc);
    }
    cv.z = 4;
    const loaded = try RunAssets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    cx.draw(loaded, host_mod.Host.from(Game, f.game), &cv);
    try std.testing.expect(cv.cmds.items.len > 0);
    for (cv.cmds.items) |cmd| {
        try std.testing.expect(cmd.context);
        try std.testing.expect(cmd.z <= context_mod.z_back + 4);
    }
    try std.testing.expect(!cv.context and cv.z == 4 and cv.z_bias == 0);

    // The switch turns it off and on; the main scene has none, a prefab tab has its instancing scene.
    f.doc.setContextOn(.{ .on = false });
    try std.testing.expect(f.doc.context == null);
    f.doc.setContextOn(.{ .on = true });
    try std.testing.expect(f.doc.context != null);
    try f.doc.switchTab(0);
    try std.testing.expect(f.doc.context == null);
    _ = try f.doc.openTab("prefabs/torch.scene");
    try std.testing.expect(f.doc.context != null);
    try f.doc.switchTab(1);
    try std.testing.expect(f.doc.context != null);
    try f.doc.setTabContext(null);
    try std.testing.expect(f.doc.context == null);
    try std.testing.expectError(error.NoSuchTab, f.doc.setTabContext("scenes/nowhere.scene"));
    try f.doc.setTabContext("scenes/t.scene");
    try std.testing.expect(f.doc.context != null);

    // Saving the tab writes that file and no byte of the context.
    try f.doc.setField(2, "Lamp", "energy", @as(f32, 8));
    try f.doc.save();
    const after = try f.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(after);
    try std.testing.expectEqualStrings(parent_text, after);
}

test "editor: a Sprite2D has its fields in the inspector and the context preview draws its region of the texture" {
    var f = try Fixture.init();
    defer f.deinit();
    const entry = f.doc.reg.indexOf(sprite2d.Sprite2D).?;
    const flds = &f.doc.reg.entries[entry].fields;
    try std.testing.expectEqualStrings("Sprite2D", f.doc.reg.entries[entry].name);
    for ([_][]const u8{ "texture", "region", "pivot", "flip_x", "flip_y", "modulate", "z", "layer", "normal_texture", "light_layers", "lit", "filter" }) |name| {
        try std.testing.expect(fields.locate(flds, name) != null);
    }
    try std.testing.expectEqual(@as(?scene.AssetKind, .texture), fields.locate(flds, "texture").?.field.hint.asset);
    try std.testing.expectEqual(@as(?scene.AssetKind, .texture), fields.locate(flds, "normal_texture").?.field.hint.asset);

    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", "test/sheet.png");
    try f.doc.setField(4, "Sprite2D", "region", m.Rect.r(16, 0, 16, 16));
    try f.doc.setField(4, "Sprite2D", "flip_x", true);
    const text = try f.text();
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".Sprite2D = .{ .texture = \"test/sheet.png\", .region = .{ 16, 0, 16, 16 }, .flip_x = true }") != null);

    const loaded = try RunAssets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    loaded.registerTexture("test/sheet.png", .{ .w = 64, .h = 32 });
    const cx = try context_mod.Context.create(alloc, host_mod.Host.from(Game, f.game), .{ .bytes = text, .hide = "scenes/none.scene", .path = "scenes/t.scene", .console = f.con });
    defer cx.destroy(host_mod.Host.from(Game, f.game));
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
        cv.items.deinit(fileio.alloc);
        cv.fx_params.deinit(fileio.alloc);
    }
    cx.draw(loaded, host_mod.Host.from(Game, f.game), &cv);

    var sprites: usize = 0;
    for (cv.cmds.items) |cmd| {
        if (cmd.repeat != .clamp_nearest) continue;
        sprites += 1;
        try std.testing.expect(cmd.context and cmd.z <= context_mod.z_back);
        try std.testing.expectEqual(@as(u32, 6), cmd.count);
        const v = cv.verts.items[cmd.first..][0..4];
        try std.testing.expectEqual(@as([2]f32, .{ 2, 2 }), .{ v[0].x, v[0].y });
        try std.testing.expectEqual(@as([2]f32, .{ 18, 2 }), .{ v[1].x, v[1].y });
        try std.testing.expectEqual(@as([2]f32, .{ 0.5, 0 }), .{ v[0].u, v[0].v });
        try std.testing.expectEqual(@as([2]f32, .{ 0.25, 0 }), .{ v[1].u, v[1].v });
        try std.testing.expectEqual(@as([2]f32, .{ 0.25, 0.5 }), .{ v[2].u, v[2].v });
    }
    try std.testing.expectEqual(@as(usize, 1), sprites);
}

test "editor: the context preview draws the frame of an animated sprite, not its whole sheet" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", "test/sheet.png");
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "SpriteAnimator2D" });
    try f.doc.setField(4, "SpriteAnimator2D", "sheet", "anim/walk.anim2d");
    try f.doc.setField(4, "SpriteAnimator2D", "clip", "walk");
    const text = try f.text();
    defer alloc.free(text);

    const loaded = try RunAssets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    loaded.registerTexture("test/sheet.png", .{ .w = 64, .h = 16 });
    const cx = try context_mod.Context.create(alloc, host_mod.Host.from(Game, f.game), .{ .bytes = text, .hide = "scenes/none.scene", .path = "scenes/t.scene", .console = f.con });
    defer cx.destroy(host_mod.Host.from(Game, f.game));
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
        cv.items.deinit(fileio.alloc);
        cv.fx_params.deinit(fileio.alloc);
    }
    cx.draw(loaded, host_mod.Host.from(Game, f.game), &cv);

    var sprites: usize = 0;
    for (cv.cmds.items) |cmd| {
        if (cmd.repeat != .clamp_nearest) continue;
        sprites += 1;
        const v = cv.verts.items[cmd.first..][0..4];
        try std.testing.expectEqual(@as(f32, 16), v[1].x - v[0].x);
        try std.testing.expectEqual(@as(f32, 16), v[2].y - v[1].y);
        try std.testing.expectEqual(@as([2]f32, .{ 0, 0 }), .{ v[0].u, v[0].v });
        try std.testing.expectEqual(@as([2]f32, .{ 0.25, 1 }), .{ v[2].u, v[2].v });
    }
    try std.testing.expectEqual(@as(usize, 1), sprites);
    try std.testing.expectEqual(@as(f32, 0), f.doc.world().get(sprite2d.Sprite2D, f.doc.entity(4).?).?.region.size.x);
}

const desk_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .prefab = "prefabs/desk.scene",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 50, 60 } },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "editor: a prefab tab opens with a context only when the scene it was opened from, or the started-on scene, holds the file" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    try f.scratch.write("scenes/desks.scene", desk_scene);

    try f.doc.save();

    _ = try f.doc.openTab("prefabs/torch.scene");
    try std.testing.expectEqualStrings("scenes/t.scene", f.doc.context.?.path);
    const desk = try f.doc.openTab("prefabs/desk.scene");
    try std.testing.expectEqual(@as(usize, 1), f.doc.contextCandidates(desk).len);
    try std.testing.expectEqual(@as(?[]const u8, null), f.doc.tabContext());
    try std.testing.expect(f.doc.context == null);

    f.doc.setContextOn(.{ .on = true });
    try std.testing.expectEqualStrings("scenes/desks.scene", f.doc.context.?.path);
    f.doc.setContextOn(.{ .on = false });
    try std.testing.expect(f.doc.context == null);
    f.doc.setContextOn(.{ .on = true });
    try f.doc.closeTab(desk);

    _ = try f.doc.openTab("scenes/desks.scene");
    _ = try f.doc.openTab("prefabs/desk.scene");
    try std.testing.expectEqualStrings("scenes/desks.scene", f.doc.context.?.path);
}

test "editor: leaving an instance out of a context says where its file sits in the parent" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    _ = try f.doc.instantiatePrefab("scenes/cluster.scene", .{ .x = 640, .y = 480 });
    // The instance is at 640,480; the file puts the root at 10,10.
    const before = f.game.world.entityCount();
    const off = context_mod.leaveOut(&f.game.world, &f.game.prefabs, "scenes/cluster.scene");
    try std.testing.expectEqual(@as(f32, 630), off.x);
    try std.testing.expectEqual(@as(f32, 470), off.y);
    try std.testing.expectEqual(before - 2, f.game.world.entityCount());
}

const nest_leaf: [:0]const u8 =
    \\.{ .version = 1, .components = .{
    \\    .Transform2D = .{ .pos = .{ 5, 0 } },
    \\    .Lamp = .{ .label = "leaf" },
    \\} }
;

/// Uses the leaf twice: at (10, 0) and at (0, 20).
const nest_mid: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "mid", .components = .{ .Transform2D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/nest_leaf.scene", .components = .{ .Transform2D = .{ .pos = .{ 10, 0 } }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .prefab = "prefabs/nest_leaf.scene", .components = .{ .Transform2D = .{ .pos = .{ 0, 20 } }, .ChildOf = .{ .parent = 1 } } },
    \\    },
    \\}
    \\
;

const nest_wing: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "wing", .components = .{ .Transform2D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/nest_mid.scene", .components = .{ .Transform2D = .{ .pos = .{ 30, 0 } }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .name = "pillar", .components = .{ .Transform2D = .{ .pos = .{ 1, 1 } }, .ChildOf = .{ .parent = 1 } } },
    \\    },
    \\}
    \\
;

/// The wing is moved, turned a quarter and doubled: the middle level of the chain.
const nest_outer: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest_wing.scene", .components = .{ .Transform2D = .{ .pos = .{ 100, 200 }, .rot_deg = 90, .scale = .{ 2, 2 } } } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform2D = .{ .pos = .{ -50, -50 } } } },
    \\    },
    \\}
    \\
;

const nest_near: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest_mid.scene", .components = .{ .Transform2D = .{ .pos = .{ 7, 7 } } } },
    \\    },
    \\}
    \\
;

/// The scene the editor starts on: the wing, so the leaf is three files down.
const nest_main: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest_wing.scene", .components = .{ .Transform2D = .{ .pos = .{ 1, 1 } } } },
    \\    },
    \\}
    \\
;

/// Two scenes that name each other, one of them a leaf's holder: the walk up from the leaf ends.
const nest_cyc_leaf: [:0]const u8 =
    \\.{ .version = 1, .components = .{ .Transform2D = .{} } }
;
const nest_cyc_a: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .prefab = "prefabs/nest_cyc_leaf.scene" },
    \\    .{ .id = 2, .prefab = "scenes/nest_cyc_b.scene" },
    \\} }
    \\
;
const nest_cyc_b: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .prefab = "scenes/nest_cyc_a.scene" },
    \\} }
    \\
;

const nest_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/nest_leaf.scene", .bytes = nest_leaf },
    .{ .path = "prefabs/nest_mid.scene", .bytes = nest_mid },
    .{ .path = "prefabs/nest_wing.scene", .bytes = nest_wing },
    .{ .path = "scenes/nest_outer.scene", .bytes = nest_outer },
    .{ .path = "scenes/nest_near.scene", .bytes = nest_near },
    .{ .path = "scenes/t.scene", .bytes = nest_main },
};

test "editor: a file used through other files shows the scene that holds it, placed through every level" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    for (nest_files) |nf| try f.scratch.write(nf.path, nf.bytes);
    _ = try f.doc.openTab("prefabs/nest_leaf.scene");

    // The leaf is two files down from the near scene and three from the outer one and the started-on
    // scene: that scene first, then the nearest, then by name.
    const cands = f.doc.contextCandidates(f.doc.active_tab);
    try std.testing.expectEqual(@as(usize, 3), cands.len);
    try std.testing.expectEqualStrings("scenes/t.scene", cands[0]);
    try std.testing.expectEqualStrings("scenes/nest_near.scene", cands[1]);
    try std.testing.expectEqualStrings("scenes/nest_outer.scene", cands[2]);
    var lb: [200]u8 = undefined;
    try std.testing.expectEqualStrings("scenes/t.scene (via prefabs/nest_wing.scene > prefabs/nest_mid.scene)", f.doc.contextLabel(f.doc.active_tab, 0, &lb));
    try std.testing.expectEqualStrings("scenes/nest_near.scene (via prefabs/nest_mid.scene)", f.doc.contextLabel(f.doc.active_tab, 1, &lb));
    try std.testing.expectEqualStrings("scenes/t.scene", f.doc.tabContext().?);

    try f.doc.setTabContext("scenes/nest_outer.scene");
    const cx = f.doc.context.?;
    // The leaf sits twice in the wing; the context uses the first and says so.
    try std.testing.expectEqual(@as(usize, 2), f.doc.contextInstances());
    var nb: [80]u8 = undefined;
    try std.testing.expectEqualStrings("2 instances, the first is shown", f.doc.contextNote(&nb));
    // The wing, its mid, the pillar and "other" are left; both leaves and nothing else are gone.
    try std.testing.expectEqual(@as(usize, 4), cx.world.entityCount());
    var lamps: usize = 0;
    var lq = cx.world.query(.{Lamp}).chunks();
    while (lq.next()) |ch| lamps += ch.entities().len;
    try std.testing.expectEqual(@as(usize, 0), lamps);

    // The first leaf is at (40, 0) in the wing: world (100, 280), turned a quarter, doubled. Drawn
    // through the context's transform, each of the four entities lands where the leaf's own file
    // would see it: the wing at (-35, 0), its mid (-5, 0), the pillar (-34, 1), "other" (-160, 75).
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
        cv.fx_params.deinit(fileio.alloc);
    }
    const loaded = try RunAssets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    cx.draw(loaded, host_mod.Host.from(Game, f.game), &cv);
    try std.testing.expectEqual(@as(usize, 48), cv.verts.items.len);
    const want = [_]Vec2{ .{ .x = -35, .y = 0 }, .{ .x = -5, .y = 0 }, .{ .x = -34, .y = 1 }, .{ .x = -160, .y = 75 } };
    var seen: [4]bool = @splat(false);
    for (0..4) |k| {
        var sum: Vec2 = .{};
        for (cv.verts.items[(k * 12)..][0..12]) |v| sum = sum.add(.{ .x = v.x, .y = v.y });
        const at = sum.scale(1.0 / 12.0);
        for (want, 0..) |w, i| {
            if (@abs(w.x - at.x) < 1e-2 and @abs(w.y - at.y) < 1e-2) seen[i] = true;
        }
    }
    for (seen) |x| try std.testing.expect(x);

    // The near scene holds the mid once, moved but not turned: the leaf is at (17, 7).
    try f.doc.setTabContext("scenes/nest_near.scene");
    try std.testing.expectEqual(@as(usize, 2), f.doc.contextInstances());
    try std.testing.expectEqual(@as(f32, 12), f.doc.context.?.offset.x);
    try std.testing.expectEqual(@as(f32, 7), f.doc.context.?.offset.y);
    // The tab is still just the file.
    try std.testing.expectEqual(@as(usize, 1), f.game.loaded.entities.len);
}

test "editor: finding a file's scenes ends when scenes name each other" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    for (nest_files) |nf| try f.scratch.write(nf.path, nf.bytes);
    try f.scratch.write("prefabs/nest_cyc_leaf.scene", nest_cyc_leaf);
    try f.scratch.write("scenes/nest_cyc_a.scene", nest_cyc_a);
    try f.scratch.write("scenes/nest_cyc_b.scene", nest_cyc_b);
    _ = try f.doc.openTab("prefabs/nest_cyc_leaf.scene");
    // Each scene of the cycle is a candidate once.
    try std.testing.expectEqual(@as(usize, 2), f.doc.contextCandidates(f.doc.active_tab).len);
    var lb: [200]u8 = undefined;
    try std.testing.expectEqualStrings("scenes/nest_cyc_a.scene", f.doc.contextCandidates(f.doc.active_tab)[0]);
    try std.testing.expectEqualStrings("scenes/nest_cyc_b.scene (via scenes/nest_cyc_a.scene)", f.doc.contextLabel(f.doc.active_tab, 1, &lb));
    try std.testing.expect(f.doc.context == null);
    f.doc.setContextOn(.{ .on = true });
    var said = false;
    for (0..f.con.len()) |i| said = said or std.mem.find(u8, f.con.at(i).slice(), "prefab cycle") != null;
    try std.testing.expect(said);
}

test "editor: a 2D prefab tab adds, moves and deletes nodes, and the scene that instances it follows" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    // The scene's desk, with an override on the shelf (local id 3) and the torch (local id 2).
    const desk = try f.doc.instantiatePrefab("prefabs/desk.scene", .{ .x = 100, .y = 100 });
    // desk tree: node 0 desk, 1 torch (a nested prefab), 2 shelf.
    const shelf = nodeSid(&f, desk, 2);
    try f.doc.setField(shelf, "Lamp", "energy", @as(f32, 9));
    try f.doc.setField(nodeSid(&f, desk, 1), "Lamp", "energy", @as(f32, 8));

    _ = try f.doc.openTab("prefabs/desk.scene");
    try std.testing.expect(f.doc.isPrefabTab());
    const tab_shelf = sidNamed(&f, "shelf");
    // A node under the shelf, a copy of the shelf, and the torch taken out.
    f.doc.select(tab_shelf);
    const shade = try f.doc.createEntity(.{ .name = "shade" });
    try std.testing.expect(f.doc.parentOf(f.doc.entity(shade).?).?.eql(f.doc.entity(tab_shelf).?));
    try f.doc.setPos(.{ .sid = shade, .pos = .{ .x = 1, .y = 2 } });
    try f.doc.duplicateEntities(.{ .ids = &.{tab_shelf} });
    const copy = f.doc.primary().?;
    try std.testing.expectEqualStrings("shelf copy", f.game.world.get(scene.Name, f.doc.entity(copy).?).?.str);
    f.doc.select(null);
    const torch = nodeSid(&f, doc_mod.prefab_root_id, 1);
    try f.doc.deleteEntities(&.{torch});
    // Nothing goes outside the root.
    try std.testing.expectError(error.PrefabRoot, f.doc.reparent(.{ .ids = &.{doc_mod.prefab_root_id}, .parent = tab_shelf }));
    try f.doc.reparent(.{ .ids = &.{copy}, .parent = null });
    try std.testing.expect(f.doc.parentOf(f.doc.entity(copy).?).?.eql(f.doc.entity(doc_mod.prefab_root_id).?));
    try f.doc.save();

    const file = try f.scratch.read("prefabs/desk.scene");
    defer fileio.alloc.free(file);
    try std.testing.expect(std.mem.find(u8, file, "torch.scene") == null);
    try std.testing.expect(std.mem.find(u8, file, ".local = 3") != null);
    try std.testing.expect(std.mem.find(u8, file, ".name = \"shade\"") != null);
    try std.testing.expect(std.mem.find(u8, file, ".name = \"shelf copy\"") != null);
    // The shade hangs from the shelf (3), the copy from the root (1).
    const shade_at = std.mem.find(u8, file, ".name = \"shade\"").?;
    try std.testing.expect(std.mem.find(u8, file[shade_at..], ".ChildOf = .{ .parent = 3 }") != null);

    // The scene: the shelf keeps its override, the shade is under it, the torch is gone.
    try f.doc.switchTab(0);
    const s2 = sidNamed(&f, "shelf");
    try std.testing.expectEqual(@as(f32, 9), try f.doc.getField(f32, s2, "Lamp", "energy"));
    const shade2 = sidNamed(&f, "shade");
    try std.testing.expect(shade2 != 0);
    try std.testing.expect(f.doc.parentOf(f.doc.entity(shade2).?).?.eql(f.doc.entity(s2).?));
    try std.testing.expect(sidNamed(&f, "shelf copy") != 0);
    var lamps: usize = 0;
    var q = f.game.world.query(.{Lamp}).chunks();
    while (q.next()) |ch| lamps += ch.entities().len;
    // The scene's lamp (id 2), the torch (id 3), the desk's shelf and its copy; the desk's torch is gone.
    try std.testing.expectEqual(@as(usize, 4), lamps);
}

test "editor: a game without ChildOf deletes the entity itself and undo brings it back" {
    var f = try Fixture.initKind(.plain);
    defer f.deinit();
    try f.doc.deleteEntities(&.{2});
    try std.testing.expect(f.doc.entity(2) == null);
    try std.testing.expect(f.doc.entity(1) != null);
    try f.doc.undo();
    try std.testing.expect(f.doc.entity(2) != null);
    try f.expectText(plain_scene);
}

test "editor: Add component offers the built-ins of the profile to a game that lists only its own" {
    var f = try Fixture.initKind(.builtin);
    defer f.deinit();
    const e = f.doc.entity(1).?;
    var offered: std.ArrayList([]const u8) = .empty;
    defer offered.deinit(alloc);
    for (f.doc.reg.entries, 0..) |en, i| {
        if (f.doc.offersAdd(e, i)) try offered.append(alloc, en.name);
    }
    const has = struct {
        fn name(list: []const []const u8, want: []const u8) bool {
            for (list) |n| if (std.mem.eql(u8, n, want)) return true;
            return false;
        }
    }.name;
    for ([_][]const u8{ "Tween", "TimelinePlayer", "Sprite2D", "PointLight2D", "Camera2D", "Body2D", "AudioSource", "Lamp" }) |want| {
        try std.testing.expect(has(offered.items, want));
    }
    try std.testing.expectEqual(profile.has3d, has(offered.items, "Mesh3D"));
    try std.testing.expect(!has(offered.items, "Transform2D"));
    try f.doc.addComponent(.{ .ids = &.{1}, .comp = "Tween" });
    try std.testing.expect(f.game.world.has(anim.Tween, e));
}

test "editor: an AudioSource offers sound files in the picker and takes the field values of the scene file" {
    var f = try Fixture.initKind(.builtin);
    defer f.deinit();
    const entry = f.doc.reg.indexOf(audio.AudioSource).?;
    const flds = &f.doc.reg.entries[entry].fields;
    const hint = fields.locate(flds, "asset").?.field.hint;
    try std.testing.expectEqual(@as(?scene.AssetKind, .sound), hint.asset);
    try std.testing.expect(hint.extFits("sfx/hit_0.wav") and hint.extFits("music/title.mp3") and !hint.extFits("art/sky.png"));
    for ([_][]const u8{ "volume_db", "loop", "play_on_start", "bus" }) |name| try std.testing.expect(fields.locate(flds, name) != null);
    for ([_][]const u8{ "playing", "voice", "started" }) |name| try std.testing.expect(fields.locate(flds, name) == null);
    try f.doc.addComponent(.{ .ids = &.{1}, .comp = "AudioSource" });
    try f.doc.setField(1, "AudioSource", "asset", "sfx/hit_0.wav");
    try f.doc.setField(1, "AudioSource", "loop", true);
    try std.testing.expect(f.game.world.get(audio.AudioSource, f.doc.entity(1).?).?.loop);
}

const door_timeline: [:0]const u8 =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Lamp", .field = "energy", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } } } },
    \\    .{ .component = "Lamp", .field = "energy", .path = "Door/Lamp", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\    .{ .component = "Lamp", .field = "energy", .path = "Door/Bulb", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\} }
;

const cutscene_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "cutscene", .components = .{ .Lamp = .{}, .TimelinePlayer = .{ .asset = "anim/door.timeline" } } },
    \\        .{ .id = 2, .name = "Door", .components = .{ .Lamp = .{}, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .id = 3, .name = "Lamp", .components = .{ .Lamp = .{}, .ChildOf = .{ .parent = 2 } } },
    \\    },
    \\}
    \\
;

test "editor: the Inspector rows of a TimelinePlayer name the entity of each track, or what is not found" {
    const reg = scene.Registry.init(scene.gameComponents(.{Lamp}));
    const files = [_]scene.EmbeddedFile{.{ .path = "anim/door.timeline", .bytes = door_timeline }};
    const source: scene.EmbeddedSource = .{ .files = &files };
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer world.deinit();
    anim.install(&world, .{ .registry = &reg, .source = source.source() });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&world, &prefabs, "s.scene", cutscene_scene, .{ .diag = &diag });
    defer loaded.deinit();

    var notes: scene.Notes = .{};
    const en = &reg.entries[reg.find("TimelinePlayer").?];
    fields.notesOf(en, &world, loaded.find(1).?, &notes);
    try std.testing.expectEqual(@as(usize, 3), notes.len);
    try std.testing.expect(notes.all()[0].ok and notes.all()[1].ok and !notes.all()[2].ok);
    try std.testing.expectEqualStrings("track 0 Lamp.energy: cutscene", notes.all()[0].message());
    try std.testing.expectEqualStrings("track 1 Lamp.energy: Lamp", notes.all()[1].message());
    try std.testing.expectEqualStrings("track 2 Lamp.energy: not found: Bulb", notes.all()[2].message());

    var none: scene.Notes = .{};
    fields.notesOf(&reg.entries[reg.find("Lamp").?], &world, loaded.find(1).?, &none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
}

const names_timeline: [:0]const u8 =
    \\.{ .version = 1, .tracks = .{
    \\    .{ .component = "Lamp", .field = "energy", .path = "#Lamp", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } } } },
    \\    .{ .component = "Lamp", .field = "energy", .path = "#Bulb", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\    .{ .component = "Lamp", .field = "energy", .path = "#Twin", .keys = .{ .{ .t = 0, .value = .{ .float = 1 } } } },
    \\} }
;

const names_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "cutscene", .components = .{ .Lamp = .{}, .TimelinePlayer = .{ .asset = "anim/names.timeline" } } },
    \\        .{ .id = 2, .name = "Lamp", .components = .{ .Lamp = .{} } },
    \\        .{ .id = 3, .name = "Twin", .components = .{ .Lamp = .{} } },
    \\        .{ .id = 4, .name = "Twin", .components = .{ .Lamp = .{}, .ChildOf = .{ .parent = 2 } } },
    \\    },
    \\}
    \\
;

test "editor: the Inspector rows of a TimelinePlayer show #Name tracks as found, missing and duplicate, live" {
    const reg = scene.Registry.init(scene.gameComponents(.{Lamp}));
    const files = [_]scene.EmbeddedFile{.{ .path = "anim/names.timeline", .bytes = names_timeline }};
    const source: scene.EmbeddedSource = .{ .files = &files };
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer world.deinit();
    anim.install(&world, .{ .registry = &reg, .source = source.source() });
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&world, &prefabs, "s.scene", names_scene, .{ .diag = &diag });
    defer loaded.deinit();

    const en = &reg.entries[reg.find("TimelinePlayer").?];
    var notes: scene.Notes = .{};
    fields.notesOf(en, &world, loaded.find(1).?, &notes);
    try std.testing.expectEqual(@as(usize, 3), notes.len);
    try std.testing.expect(notes.all()[0].ok and !notes.all()[1].ok and !notes.all()[2].ok);
    try std.testing.expectEqualStrings("track 0 Lamp.energy: Lamp", notes.all()[0].message());
    try std.testing.expectEqualStrings("track 1 Lamp.energy: not found: #Bulb", notes.all()[1].message());
    try std.testing.expectEqualStrings("track 2 Lamp.energy: 'Twin' is called by 2 entities in this scene: scene id 3 (no parent) and scene id 4 (parent 'Lamp')", notes.all()[2].message());

    world.get(scene.Name, loaded.find(4).?).?.str = "Bulb";
    var again: scene.Notes = .{};
    fields.notesOf(en, &world, loaded.find(1).?, &again);
    try std.testing.expect(again.all()[0].ok and again.all()[1].ok and again.all()[2].ok);
    try std.testing.expectEqualStrings("track 1 Lamp.energy: Bulb", again.all()[1].message());
    try std.testing.expectEqualStrings("track 2 Lamp.energy: Twin", again.all()[2].message());
}

test "editor: a timeline and a sprite sheet kept in the source folder are accepted, listed and have no error note" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Lamp" });
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "SpriteAnimator2D" });
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "TimelinePlayer" });
    try f.doc.setField(4, "SpriteAnimator2D", "sheet", "anim/walk.anim2d");
    try f.doc.setField(4, "TimelinePlayer", "asset", "anim/pulse.timeline");

    const reg = Kind.full.registry();
    const e = f.doc.entity(4).?;
    const cases = [_]struct { comp: []const u8, field: []const u8, path: []const u8 }{
        .{ .comp = "TimelinePlayer", .field = "asset", .path = "anim/pulse.timeline" },
        .{ .comp = "SpriteAnimator2D", .field = "sheet", .path = "anim/walk.anim2d" },
    };
    var listed: std.ArrayList([]u8) = .empty;
    defer {
        for (listed.items) |p| alloc.free(p);
        listed.deinit(alloc);
    }
    f.doc.listDataFiles(&listed);
    for (cases) |c| {
        const en = &reg.entries[reg.find(c.comp).?];
        var notes: scene.Notes = .{};
        fields.notesOf(en, f.doc.world(), e, &notes);
        try std.testing.expect(notes.len > 0);
        for (notes.all()) |n| try std.testing.expect(n.ok);

        var kind: ?scene.AssetKind = null;
        for (en.fields.fields) |fd| {
            if (std.mem.eql(u8, fd.name, c.field)) kind = fd.hint.asset;
        }
        try std.testing.expectEqual(scene.AssetKind.data, kind.?);

        const set = f.doc.dataSetFor(c.path) orelse return error.TestUnexpectedResult;
        try std.testing.expect(!f.doc.dataSets()[set].edit);

        var found = false;
        for (listed.items) |p| found = found or std.mem.eql(u8, p, c.path);
        try std.testing.expect(found);
    }
}

test "editor: the Scene view plays a sprite animator without changing the scene or the saved file" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "SpriteAnimator2D" });
    try f.doc.setField(4, "SpriteAnimator2D", "sheet", "anim/walk.anim2d");
    try f.doc.setField(4, "SpriteAnimator2D", "clip", "walk");
    try f.doc.save();
    const saved = try f.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    const before = try f.text();
    defer alloc.free(before);

    const w = f.doc.world();
    const e = f.doc.entity(4).?;
    var seen: [4]bool = @splat(false);
    for (0..40) |_| {
        f.doc.previewAnimators(1.0 / 60.0);
        const x = w.get(sprite2d.Sprite2D, e).?.region.pos.x;
        seen[@intFromFloat(x / 16)] = true;
        f.doc.previewAnimatorsEnd();
        try std.testing.expectEqual(@as(f32, 0), w.get(sprite2d.Sprite2D, e).?.region.size.x);
    }
    for (seen) |s| try std.testing.expect(s);
    try std.testing.expectEqual(@as(f64, 0), w.get(anim.SpriteAnimator2D, e).?.time);
    try f.expectText(before);
    try f.doc.save();
    const after = try f.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(after);
    try std.testing.expectEqualStrings(saved, after);

    try f.doc.play();
    f.doc.previewAnimators(1.0);
    try std.testing.expectEqual(@as(f32, 0), f.doc.world().get(sprite2d.Sprite2D, f.doc.entity(4).?).?.region.size.x);
}

const broken_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "walker",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 100, 50 } },
    \\                .Mover = .{ .energy = 3 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "wall",
    \\            .prefab = "prefabs/wall.scene",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 300, 40 } },
    \\                .Lamp = .{ .energy = 5 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .name = "sign",
    \\            .components = .{
    \\                .Transform2D = .{ .pos = .{ 1, 1 } },
    \\                .ChildOf = .{ .parent = 2 },
    \\                .Lamp = .{ .enrgy = 2 },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

fn consoleHas(con: *const Console, level: @import("console.zig").Level, text: []const u8) bool {
    for (0..con.len()) |i| {
        const line = con.at(i);
        if (line.level == level and std.mem.startsWith(u8, line.slice(), text)) return true;
    }
    return false;
}

test "editor: a scene with an unknown component, an unknown field and a missing prefab opens with its errors in the Console, and saving writes the file it was loaded from" {
    var f = try Fixture.initWith(.{ .scene_text = broken_scene });
    defer f.deinit();
    try std.testing.expect(consoleHas(f.con, .err, "scenes/t.scene:9:18: error: unknown component .Mover"));
    try std.testing.expect(consoleHas(f.con, .err, "scenes/t.scene:15:23: error: prefab \"prefabs/wall.scene\" not found"));
    try std.testing.expect(consoleHas(f.con, .err, "scenes/t.scene:27:29: error: unknown field .enrgy of Lamp"));

    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    try std.testing.expectEqual(@as(usize, 3), items.items.len);
    try std.testing.expectEqualStrings("has unread blocks", f.doc.rowTag(f.doc.entity(1).?).?);
    try std.testing.expectEqualStrings("prefab did not load", f.doc.rowTag(f.doc.entity(2).?).?);
    try std.testing.expectEqual(@as(f32, 300), f.game.world.get(Transform2D, f.doc.entity(2).?).?.pos.x);
    try std.testing.expect(f.doc.parentOf(f.doc.entity(3).?).?.eql(f.doc.entity(2).?));
    try std.testing.expect(!f.game.world.has(Lamp, f.doc.entity(3).?));

    try f.doc.save();
    const on_disk = try f.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(on_disk);
    try std.testing.expectEqualStrings(broken_scene, on_disk);

    try f.doc.setField(1, "Transform2D", "pos", Vec2{ .x = 7, .y = 8 });
    _ = try f.doc.createEntity(.{ .name = "new" });
    const edited = try f.text();
    defer alloc.free(edited);
    try std.testing.expect(std.mem.find(u8, edited, ".Mover = .{ .energy = 3 },") != null);
    try std.testing.expect(std.mem.find(u8, edited, ".Lamp = .{ .enrgy = 2 },") != null);
    try f.doc.undo();
    try f.doc.undo();
    try f.expectText(broken_scene);
    try f.doc.play();
    f.doc.stop();
    try f.expectText(broken_scene);
}

test "editor: an unread block is removed, or renamed to the component the game has now, and undo brings it back" {
    var f = try Fixture.initWith(.{ .scene_text = broken_scene });
    defer f.deinit();
    const blocks = f.doc.unreadOf(f.doc.entity(1).?).?.blocks;
    try std.testing.expectEqual(@as(usize, 1), blocks.len);
    try std.testing.expectEqual(scene.Unread.Kind.component, blocks[0].kind);
    try std.testing.expectEqualStrings("Mover", blocks[0].name);
    try std.testing.expectEqualStrings(".{ .energy = 3 }", blocks[0].text);
    try std.testing.expectEqualStrings("unknown component .Mover", blocks[0].why);

    try std.testing.expectError(error.BadName, f.doc.renameUnread(1, 0, "not a name"));
    try std.testing.expectError(error.HasComponent, f.doc.renameUnread(1, 0, "Transform2D"));
    try std.testing.expectError(error.NoSuchBlock, f.doc.removeUnread(1, 4));
    try f.expectText(broken_scene);

    try f.doc.renameUnread(1, 0, "Walker");
    try std.testing.expectEqualStrings("Walker", f.doc.unreadOf(f.doc.entity(1).?).?.blocks[0].name);
    try f.doc.undo();
    try f.expectText(broken_scene);

    try f.doc.renameUnread(1, 0, "Lamp");
    try std.testing.expect(f.doc.unreadOf(f.doc.entity(1).?) == null);
    try std.testing.expectEqual(@as(f32, 3), try f.doc.getField(f32, 1, "Lamp", "energy"));
    try f.doc.undo();
    try f.expectText(broken_scene);

    try f.doc.removeUnread(1, 0);
    const without = try f.text();
    defer alloc.free(without);
    try std.testing.expect(std.mem.find(u8, without, "Mover") == null);
    try std.testing.expect(f.doc.unreadOf(f.doc.entity(1).?) == null);
    try f.doc.undo();
    try f.expectText(broken_scene);

    try std.testing.expectError(error.HasComponent, f.doc.addComponent(.{ .ids = &.{3}, .comp = "Lamp" }));
    try f.doc.removeUnread(3, 0);
    try f.doc.addComponent(.{ .ids = &.{3}, .comp = "Lamp" });
    try std.testing.expectEqual(@as(f32, 1), try f.doc.getField(f32, 3, "Lamp", "energy"));
}

test "editor: the placeholder of a missing prefab refuses edits, and a path that loads makes it an instance with the overrides the file had" {
    var f = try Fixture.initWith(.{ .scene_text = broken_scene });
    defer f.deinit();
    const held = f.doc.placeholderOf(f.doc.entity(2).?).?;
    try std.testing.expectEqualStrings("prefabs/wall.scene", held.path);
    try std.testing.expectEqualStrings("prefab \"prefabs/wall.scene\" not found", held.why);

    try std.testing.expectError(error.Placeholder, f.doc.setPos(.{ .sid = 2, .pos = .{ .x = 1, .y = 2 } }));
    try std.testing.expectError(error.Placeholder, f.doc.addComponent(.{ .ids = &.{2}, .comp = "Gizmo" }));
    try std.testing.expectError(error.Placeholder, f.doc.duplicateEntities(.{ .ids = &.{2} }));
    try std.testing.expectError(error.Placeholder, f.doc.reparent(.{ .ids = &.{2}, .parent = 1 }));
    try std.testing.expectError(error.NotSavable, f.doc.setPlaceholderPrefab(2, "scenes/t.scene"));
    try std.testing.expectEqualStrings("scenes/t.scene cannot hold an instance of scenes/t.scene: the file would contain itself (scenes/t.scene -> scenes/t.scene)", f.con.at(f.con.len() - 1).slice());
    try f.expectText(broken_scene);

    try f.doc.setPlaceholderPrefab(2, "prefabs/torch.scene");
    const wall = f.doc.entity(2).?;
    try std.testing.expect(f.doc.placeholderOf(wall) == null);
    try std.testing.expectEqualStrings("prefabs/torch.scene", f.game.world.get(scene.PrefabLink, wall).?.path);
    try std.testing.expectEqual(@as(f32, 5), try f.doc.getField(f32, 2, "Lamp", "energy"));
    try std.testing.expectEqualStrings("torch", try f.doc.getString(2, "Lamp", "label"));
    try std.testing.expectEqual(@as(f32, 300), (try f.doc.getField(Vec2, 2, "Transform2D", "pos")).x);
    try f.doc.undo();
    try f.expectText(broken_scene);

    try f.doc.deleteEntities(&.{2});
    try std.testing.expect(f.doc.entity(2) == null);
    try f.doc.undo();
    try f.expectText(broken_scene);
}

const odd_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform2D = .{},
    \\    .Lamp = .{ .energy = 2 },
    \\    .Mover = .{ .tiles = .{ 1, 2, 3, 4 } },
    \\} }
    \\
;

test "editor: a prefab file with an unknown component opens in a tab, its block is removed or renamed in the file, and saving the tab keeps it" {
    var f = try Fixture.initDisk();
    defer f.deinit();
    try f.scratch.write("prefabs/odd.scene", odd_prefab);
    const tab = try f.doc.openTab("prefabs/odd.scene");
    try std.testing.expectEqual(tab, f.doc.active_tab);
    try std.testing.expect(consoleHas(f.con, .err, "prefabs/odd.scene:4:6: error: unknown component .Mover"));
    const root = f.doc.entity(doc_mod.prefab_root_id).?;
    try std.testing.expect(f.doc.placeholderOf(root) == null);
    try std.testing.expect(f.doc.hasUnread(root));
    try std.testing.expectEqualStrings("Mover", f.doc.nodeOf(root).?.node.unread[0].block.name);

    try f.doc.setField(doc_mod.prefab_root_id, "Lamp", "energy", @as(f32, 6));
    try f.doc.save();
    const saved = try f.scratch.read("prefabs/odd.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".Lamp = .{ .energy = 6 },") != null);
    try std.testing.expect(std.mem.find(u8, saved, "    .Mover = .{ .tiles = .{ 1, 2, 3, 4 } },\n") != null);

    try std.testing.expectError(error.BadName, f.doc.renamePrefabUnread(doc_mod.prefab_root_id, 0, "no name"));
    try std.testing.expectError(error.HasComponent, f.doc.renamePrefabUnread(doc_mod.prefab_root_id, 0, "Lamp"));
    try f.doc.renamePrefabUnread(doc_mod.prefab_root_id, 0, "Wall");
    const renamed = try f.scratch.read("prefabs/odd.scene");
    defer fileio.alloc.free(renamed);
    try std.testing.expect(std.mem.find(u8, renamed, ".Wall = .{ .tiles = .{ 1, 2, 3, 4 } },") != null);
    try std.testing.expect(!f.doc.hasUnread(f.doc.entity(doc_mod.prefab_root_id).?));
    try std.testing.expectEqual(@as(f32, 3), (try f.doc.getField(m.Rect, doc_mod.prefab_root_id, "Wall", "tiles")).size.x);
    try f.doc.undo();
    const undone = try f.scratch.read("prefabs/odd.scene");
    defer fileio.alloc.free(undone);
    try std.testing.expectEqualStrings(saved, undone);
    try std.testing.expect(f.doc.hasUnread(f.doc.entity(doc_mod.prefab_root_id).?));

    try f.doc.removePrefabUnread(doc_mod.prefab_root_id, 0);
    const removed = try f.scratch.read("prefabs/odd.scene");
    defer fileio.alloc.free(removed);
    try std.testing.expect(std.mem.find(u8, removed, "Mover") == null);
    try f.doc.undo();

    try f.doc.switchTab(0);
    const sid = try f.doc.instantiatePrefab("prefabs/odd.scene", .{ .x = 5, .y = 5 });
    const inst = f.doc.entity(sid).?;
    try std.testing.expectEqualStrings("prefabs/odd.scene", f.game.world.get(scene.PrefabLink, inst).?.path);
    try std.testing.expectEqual(@as(usize, 1), f.doc.nodeOf(inst).?.node.unread.len);
    try std.testing.expect(!f.doc.hasUnread(inst));
    try std.testing.expectError(error.NotSavable, f.doc.removePrefabUnread(sid, 0));
}

const Click = struct { at: Vec2, hit: bool };

fn expectClicks(f: *Fixture, sid: u32, clicks: []const Click) !void {
    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    var hits: std.ArrayList(Doc.Hit) = .empty;
    defer hits.deinit(alloc);
    for (clicks) |c| {
        try f.doc.pick(.{ .items = items.items, .at = c.at, .slack = 0, .out = &hits });
        const first: ?u32 = if (hits.items.len > 0) hits.items[0].sid else null;
        std.testing.expectEqual(if (c.hit) sid else null, first) catch |err| {
            log.err("a click at {d}, {d} picks {?d}\n", .{ c.at.x, c.at.y, first });
            return err;
        };
    }
}

const sheet_path = "test/sheet.png";
const sheet_size = Vec2{ .x = 64, .y = 32 };

const SheetFixture = struct {
    f: Fixture,
    loaded: *RunAssets,

    fn init() !SheetFixture {
        var f = try Fixture.init();
        errdefer f.deinit();
        const loaded = try RunAssets.create(.{ .gpa = alloc });
        loaded.registerTexture(sheet_path, .{ .w = sheet_size.x, .h = sheet_size.y });
        f.doc.run_assets = loaded;
        return .{ .f = f, .loaded = loaded };
    }

    fn deinit(t: *SheetFixture) void {
        t.f.deinit();
        t.loaded.destroy();
    }
};

test "editor: a click on the body of a sprite picks it by the whole texture, from its pivot" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    try f.doc.setField(4, "Sprite2D", "pivot", sheet_size.scale(-0.5));
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 60, .y = 35 }, .hit = true }, .{ .at = .{ .x = 12, .y = 12 }, .hit = true }, .{ .at = .{ .x = 80, .y = 35 }, .hit = false }, .{ .at = .{ .x = 5, .y = 5 }, .hit = false } });
}

test "editor: a sprite with a region is picked by the region, and a flip mirrors it about the pivot" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    try f.doc.setField(4, "Sprite2D", "region", m.Rect.r(16, 0, 16, 16));
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 16, .y = 16 }, .hit = true }, .{ .at = .{ .x = 4, .y = 4 }, .hit = true }, .{ .at = .{ .x = 30, .y = 12 }, .hit = false } });

    try f.doc.setField(4, "Sprite2D", "pivot", Vec2{ .x = -8, .y = -8 });
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 20, .y = 20 }, .hit = true }, .{ .at = .{ .x = 0, .y = 20 }, .hit = false } });
    try f.doc.setField(4, "Sprite2D", "flip_x", true);
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 0, .y = 20 }, .hit = true }, .{ .at = .{ .x = 20, .y = 20 }, .hit = false } });
}

test "editor: a scaled and turned sprite is picked by the turned rectangle" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    try f.doc.setField(4, "Sprite2D", "region", m.Rect.r(16, 0, 16, 16));
    try f.doc.setField(4, "Sprite2D", "pivot", Vec2{ .x = -8, .y = -8 });
    try f.doc.setField(4, "Transform2D", "scale", Vec2{ .x = 2, .y = 1 });
    try f.doc.setField(4, "Transform2D", "rot_deg", @as(f32, 90));
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 0, .y = 38 }, .hit = true }, .{ .at = .{ .x = -4, .y = 12 }, .hit = true }, .{ .at = .{ .x = 20, .y = 20 }, .hit = false }, .{ .at = .{ .x = 0, .y = 44 }, .hit = false } });
}

test "editor: an entity that draws a sprite has its outline and no marker, and one that draws nothing has a marker at its world position" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    const empty = f.doc.shapesOf(f.doc.entity(4).?);
    try std.testing.expectEqual(@as(usize, 1), empty.len);
    try std.testing.expectEqual(host_mod.ShapeKind.marker, empty.slice()[0].kind);

    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    const drawn = f.doc.shapesOf(f.doc.entity(4).?);
    try std.testing.expectEqual(@as(usize, 1), drawn.len);
    try std.testing.expectEqual(host_mod.ShapeKind.sprite, drawn.slice()[0].kind);

    const child = f.doc.shapesOf(f.doc.entity(5).?);
    try std.testing.expectEqual(@as(usize, 1), child.len);
    try std.testing.expectEqual(Vec2{ .x = 101, .y = 51 }, child.slice()[0].geom.point);
    try expectClicks(f, 5, &.{ .{ .at = .{ .x = 103, .y = 53 }, .hit = true }, .{ .at = .{ .x = 1, .y = 40 }, .hit = false } });
}

test "editor: a click on two sprites that overlap picks the one drawn on top, by z and then by scene order, and the other comes second" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    for ([_]u32{ 2, 5 }) |sid| {
        try f.doc.addComponent(.{ .ids = &.{sid}, .comp = "Sprite2D" });
        try f.doc.setField(sid, "Sprite2D", "texture", sheet_path);
    }
    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    var hits: std.ArrayList(Doc.Hit) = .empty;
    defer hits.deinit(alloc);

    try f.doc.pick(.{ .items = items.items, .at = .{ .x = 100, .y = 50 }, .slack = 0, .out = &hits });
    try std.testing.expectEqual(@as(usize, 2), hits.items.len);
    try std.testing.expectEqual(@as(u32, 5), hits.items[0].sid);
    try std.testing.expectEqual(@as(u32, 2), hits.items[1].sid);

    try f.doc.setField(2, "Sprite2D", "z", @as(i32, 3));
    try f.doc.pick(.{ .items = items.items, .at = .{ .x = 100, .y = 50 }, .slack = 0, .out = &hits });
    try std.testing.expectEqual(@as(u32, 2), hits.items[0].sid);
    try std.testing.expectEqual(@as(u32, 5), hits.items[1].sid);

    try f.doc.pick(.{ .items = items.items, .at = .{ .x = 68.5, .y = 50 }, .slack = 0, .out = &hits });
    try std.testing.expectEqual(@as(usize, 1), hits.items.len);
    try std.testing.expectEqual(@as(u32, 2), hits.items[0].sid);
}

test "editor: a sprite with an animator is picked by the frame the Scene view shows, not by its whole sheet" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    try expectClicks(f, 4, &.{.{ .at = .{ .x = 35, .y = 10 }, .hit = true }});

    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "SpriteAnimator2D" });
    try f.doc.setField(4, "SpriteAnimator2D", "sheet", "anim/walk.anim2d");
    try f.doc.setField(4, "SpriteAnimator2D", "clip", "walk");
    f.doc.previewAnimators(1.0 / 60.0);
    f.doc.previewAnimatorsEnd();
    f.doc.forgetShapes();
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 16, .y = 16 }, .hit = true }, .{ .at = .{ .x = 35, .y = 10 }, .hit = false } });
}

test "editor: a sprite with a Parallax2D is picked where the game's view draws it" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    const gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: ecs.RunLink = .{ .gpa = alloc, .gfx = gx, .assets = t.loaded };
    defer link.deinit();
    f.game.link = &link;
    try f.doc.reloadFiles();
    gx.setView(.{ .x = 200, .y = 0 }, 1);

    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Sprite2D" });
    try f.doc.setField(4, "Sprite2D", "texture", sheet_path);
    try expectClicks(f, 4, &.{.{ .at = .{ .x = 10, .y = 10 }, .hit = true }});
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Parallax2D" });
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 110, .y = 10 }, .hit = true }, .{ .at = .{ .x = 10, .y = 10 }, .hit = false } });

    try f.doc.setField(4, "Parallax2D", "repeat", Vec2{ .x = 300, .y = 0 });
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 110, .y = 10 }, .hit = true }, .{ .at = .{ .x = 410, .y = 10 }, .hit = false } });
    gx.setView(.{ .x = 800, .y = 0 }, 1);
    f.doc.forgetShapes();
    try expectClicks(f, 4, &.{ .{ .at = .{ .x = 710, .y = 10 }, .hit = true }, .{ .at = .{ .x = 410, .y = 10 }, .hit = false } });
}

const corner_mesh = [_]gfx.MeshVertex{ .{ .pos = .{} }, .{ .pos = .{ .x = 40, .y = 0 } }, .{ .pos = .{ .x = 0, .y = 20 } } };

test "editor: a click on a Mesh2D picks it by the rectangle around its vertices, turned with the entity" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.doc.addComponent(.{ .ids = &.{4}, .comp = "Mesh2D" });
    const mesh = f.doc.world().get(mesh2d.Mesh2D, f.doc.entity(4).?).?;
    mesh.vertices = &corner_mesh;
    mesh.indices = &.{ 0, 1, 2 };
    try expectClicks(&f, 4, &.{ .{ .at = .{ .x = 45, .y = 28 }, .hit = true }, .{ .at = .{ .x = 60, .y = 20 }, .hit = false } });
    try std.testing.expectEqual(host_mod.ShapeKind.sprite, f.doc.shapesOf(f.doc.entity(4).?).slice()[0].kind);

    try f.doc.setField(4, "Transform2D", "rot_deg", @as(f32, 90));
    try expectClicks(&f, 4, &.{ .{ .at = .{ .x = 0, .y = 45 }, .hit = true }, .{ .at = .{ .x = 45, .y = 28 }, .hit = false } });
}

test "editor: a click on overlapping outlines lists the higher z first, then at one z a point, the sprites with the later scene id first, and the other outlines with the smaller first" {
    var t = try SheetFixture.init();
    defer t.deinit();
    const f = &t.f;
    const at = Vec2{ .x = 150, .y = 160 };
    const small = try f.doc.createEntity(.{ .name = "small" });
    try f.doc.addComponent(.{ .ids = &.{small}, .comp = "Wall" });
    try f.doc.setField(small, "Wall", "tiles", m.Rect.r(3, 3, 1, 1));
    for ([_]u32{ 3, 4, 5 }) |sid| {
        try f.doc.addComponent(.{ .ids = &.{sid}, .comp = "Sprite2D" });
        try f.doc.setField(sid, "Sprite2D", "texture", sheet_path);
    }
    try f.doc.setField(3, "Sprite2D", "z", @as(i32, 2));
    for ([_]u32{ 2, 3, 4 }) |sid| try f.doc.setPos(.{ .sid = sid, .pos = at });
    try f.doc.closeEdit();

    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try f.doc.list(&items);
    var hits: std.ArrayList(Doc.Hit) = .empty;
    defer hits.deinit(alloc);
    try f.doc.pick(.{ .items = items.items, .at = at, .slack = 0, .out = &hits });
    var order: [6]u32 = undefined;
    try std.testing.expectEqual(order.len, hits.items.len);
    for (&order, hits.items) |*o, h| o.* = h.sid;
    try std.testing.expectEqualSlices(u32, &.{ 3, 2, 5, 4, small, 1 }, &order);
}

const tile_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "room",
    \\            .components = .{
    \\                .Transform2D = .{},
    \\                .TileMap2D = .{ .tile_set = "t.tileset", .columns = 4, .rows = 1, .cells = "0*4" },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

fn tilesOf(f: *Fixture, sid: u32) tilemap2d.Map {
    return tilemap2d.Map.of(f.doc.world(), f.doc.entity(sid).?).?;
}

test "editor: a duplicated and a pasted TileMap2D keep cells of their own, and a tile set written to disk is read again" {
    var f = try Fixture.initWith(.{ .kind = .builtin, .scene_text = tile_scene });
    defer f.deinit();
    const assets = try RunAssets.create(.{ .gpa = alloc });
    defer assets.destroy();
    var buf: [256]u8 = undefined;
    assets.files.setRoot(try f.scratch.pathOf(&buf, "assets"));
    assets.registerTexture("tiles.png", .{ .w = 16, .h = 8 });
    try f.scratch.write("assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 } }");
    var link: ecs.RunLink = .{ .gpa = alloc, .assets = assets };
    defer link.deinit();
    f.game.link = &link;
    try f.doc.reloadFiles();

    tilesOf(&f, 1).set(1, 0, 1);
    try f.doc.duplicateEntities(.{ .ids = &.{1} });
    const twin = f.doc.primary().?;
    try std.testing.expect(twin != 1);
    try std.testing.expectEqual(@as(u16, 1), tilesOf(&f, twin).get(1, 0));
    tilesOf(&f, twin).set(2, 0, 1);
    tilesOf(&f, 1).set(3, 0, 1);
    try std.testing.expectEqual(@as(u16, 0), tilesOf(&f, 1).get(2, 0));
    try std.testing.expectEqual(@as(u16, 0), tilesOf(&f, twin).get(3, 0));

    try f.doc.copyComponent(.{ .sid = 1, .comp = "TileMap2D" });
    try f.doc.pasteComponent(&.{twin});
    try std.testing.expectEqual(@as(u16, 1), tilesOf(&f, twin).get(3, 0));
    try std.testing.expectEqual(@as(u16, 0), tilesOf(&f, twin).get(2, 0));
    tilesOf(&f, twin).set(0, 0, 1);
    try std.testing.expectEqual(@as(u16, 0), tilesOf(&f, 1).get(0, 0));

    try std.testing.expectEqualStrings("", tilesOf(&f, 1).tile(.{ .x = 1, .y = 0 }).?.name);
    try f.scratch.write("assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 }, .tiles = .{.{ .index = 1, .name = \"gate\" }} }");
    f.doc.retryFailedLoads();
    try std.testing.expectEqualStrings("gate", tilesOf(&f, 1).tile(.{ .x = 1, .y = 0 }).?.name);
}

fn paintCell(f: *Fixture, o: struct { sid: u32, x: i32, tile: u16 }) !void {
    const e = f.doc.entity(o.sid).?;
    const entry = f.doc.entryIndex("TileMap2D").?;
    const before = try f.doc.takeBefore(e, entry);
    defer f.doc.freeBytes(before);
    tilesOf(f, o.sid).set(o.x, 0, o.tile);
    try f.doc.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = false, .label = "Paint" });
    try f.doc.closeEdit();
}

fn rowOf(f: *Fixture, sid: u32) [4]u16 {
    const map = tilesOf(f, sid);
    return .{ map.get(0, 0), map.get(1, 0), map.get(2, 0), map.get(3, 0) };
}

test "editor: a thousand paint strokes with undo and redo between keep a bounded number of cell texts, and undo still gives back the cells" {
    var f = try Fixture.initWith(.{ .kind = .builtin, .scene_text = tile_scene });
    defer f.deinit();
    const assets = try RunAssets.create(.{ .gpa = alloc });
    defer assets.destroy();
    var buf: [256]u8 = undefined;
    assets.files.setRoot(try f.scratch.pathOf(&buf, "assets"));
    assets.registerTexture("tiles.png", .{ .w = 16, .h = 8 });
    try f.scratch.write("assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 } }");
    var link: ecs.RunLink = .{ .gpa = alloc, .assets = assets };
    defer link.deinit();
    f.game.link = &link;
    try f.doc.reloadFiles();

    var most: usize = 0;
    for (0..1000) |i| {
        try paintCell(&f, .{ .sid = 1, .x = @intCast(i % 4), .tile = @intCast((i / 4) % 2) });
        if (i % 7 == 3) try f.doc.undo();
        if (i % 14 == 3) try f.doc.redo();
        _ = tilesOf(&f, 1);
        most = @max(most, tilemap2d.Grids.of(f.doc.world()).texts());
    }
    try std.testing.expect(most <= 3);

    const r0 = rowOf(&f, 1);
    try paintCell(&f, .{ .sid = 1, .x = 2, .tile = 1 - r0[2] });
    const r1 = rowOf(&f, 1);
    try paintCell(&f, .{ .sid = 1, .x = 3, .tile = 1 - r1[3] });
    const r2 = rowOf(&f, 1);
    try std.testing.expect(r1[2] != r0[2] and r2[3] != r1[3]);
    try f.doc.undo();
    try std.testing.expectEqual(r1, rowOf(&f, 1));
    try f.doc.undo();
    try std.testing.expectEqual(r0, rowOf(&f, 1));
    try f.doc.redo();
    try std.testing.expectEqual(r1, rowOf(&f, 1));
}

test "editor: an edit of a TileMap2D held open across frames of saves keeps the cell texts its copy may name, and undo gives back the cells it started from" {
    var f = try Fixture.initWith(.{ .kind = .builtin, .scene_text = tile_scene });
    defer f.deinit();
    const assets = try RunAssets.create(.{ .gpa = alloc });
    defer assets.destroy();
    var buf: [256]u8 = undefined;
    assets.files.setRoot(try f.scratch.pathOf(&buf, "assets"));
    assets.registerTexture("tiles.png", .{ .w = 16, .h = 8 });
    try f.scratch.write("assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 } }");
    var link: ecs.RunLink = .{ .gpa = alloc, .assets = assets };
    defer link.deinit();
    f.game.link = &link;
    try f.doc.reloadFiles();

    try paintCell(&f, .{ .sid = 1, .x = 1, .tile = 1 });
    const start = rowOf(&f, 1);
    const e = f.doc.entity(1).?;
    const entry = f.doc.entryIndex("TileMap2D").?;
    const before = try f.doc.takeBefore(e, entry);
    for (0..60) |i| {
        tilesOf(&f, 1).set(@intCast(i % 4), 0, @intCast((i / 4) % 2));
        const text = try f.doc.sceneBytes();
        alloc.free(text);
        _ = tilesOf(&f, 1);
    }
    try std.testing.expect(tilemap2d.Grids.of(f.doc.world()).texts() > 10);
    tilesOf(&f, 1).set(0, 0, 1 - start[0]);
    try f.doc.commit(.{ .sid = 1, .entry = entry, .before = before, .merge = false, .label = "Paint" });
    f.doc.freeBytes(before);
    try f.doc.closeEdit();
    const after = rowOf(&f, 1);
    try f.doc.undo();
    try std.testing.expectEqual(start, rowOf(&f, 1));
    try f.doc.redo();
    try std.testing.expectEqual(after, rowOf(&f, 1));
    _ = tilesOf(&f, 1);
    try std.testing.expect(tilemap2d.Grids.of(f.doc.world()).texts() <= 3);
}

const sign_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "sign", .components = .{ .Label = .{ .text = "start" }, .OnAction = .{ .rules = .{ .{ .action = "start" } } } } },
    \\    },
    \\}
    \\
;

const SignEdits = struct {
    const texts = [_][]const u8{ "open", "a longer line of text for the sign", "shut", "press to talk", "x" };

    f: *Fixture,
    counting: *std.testing.FailingAllocator,

    fn held(s: SignEdits) usize {
        return s.counting.allocated_bytes - s.counting.freed_bytes;
    }

    fn rule(s: SignEdits) *behaviour.OnAction.Rule {
        return &s.f.game.world.get(behaviour.OnAction, s.f.doc.entity(1).?).?.rules.buf[0];
    }

    fn labelThenRule(s: SignEdits, i: usize) !void {
        const doc = &s.f.doc;
        const text = texts[(i / 2) % texts.len];
        if (i % 2 == 0) return doc.setField(1, "Label", "text", text);
        const entry = doc.entryIndex("OnAction").?;
        const before = try doc.takeBefore(doc.entity(1).?, entry);
        defer doc.freeBytes(before);
        s.rule().action = text;
        try doc.commit(.{ .sid = 1, .entry = entry, .before = before, .merge = false, .label = "Edit OnAction" });
        try doc.closeEdit();
    }

    fn expectAfter(s: SignEdits, n: usize) !void {
        try std.testing.expectEqualStrings(if (n == 0) "start" else texts[((n - 1) / 2) % texts.len], try s.f.doc.getString(1, "Label", "text"));
        try std.testing.expectEqualStrings(if (n < 2) "start" else texts[((n - 2) / 2) % texts.len], s.rule().action);
    }
};

test "editor: three thousand edits of string fields hold no more memory than a full undo history, which still undoes and redoes each string, and a redo tail dropped by a new edit is freed" {
    var counting = std.testing.FailingAllocator.init(alloc, .{});
    var f = try Fixture.initWith(.{ .kind = .builtin, .scene_text = sign_scene, .doc_gpa = counting.allocator() });
    defer f.deinit();
    const s: SignEdits = .{ .f = &f, .counting = &counting };
    const depth = doc_mod.max_history;
    const total = 10 * depth;

    var at_depth: usize = 0;
    for (0..total) |i| {
        try s.labelThenRule(i);
        if (i + 1 == depth) at_depth = s.held();
    }
    try s.expectAfter(total);
    try std.testing.expectEqual(@as(usize, depth), f.doc.undo_stack.items.len);
    if (s.held() > at_depth) {
        log.err("the document holds {d} bytes after {d} edits, and held {d} after {d}\n", .{ s.held(), total, at_depth, depth });
        return error.TestUnexpectedResult;
    }

    for (0..depth) |k| {
        try f.doc.undo();
        try s.expectAfter(total - k - 1);
    }
    try std.testing.expect(!f.doc.canUndo());
    for (0..depth) |k| {
        try f.doc.redo();
        try s.expectAfter(total - depth + k + 1);
    }
    try std.testing.expect(!f.doc.canRedo());

    for (0..depth) |_| try f.doc.undo();
    const with_tail = s.held();
    try s.labelThenRule(total);
    try std.testing.expect(!f.doc.canRedo());
    const copies = (depth - 1) * 2 * @min(@sizeOf(ui.Label), @sizeOf(behaviour.OnAction));
    if (s.held() + copies > with_tail) {
        log.err("a new edit left {d} bytes of {d}: the {d} redo steps it dropped hold at least {d}\n", .{ s.held(), with_tail, depth - 1, copies });
        return error.TestUnexpectedResult;
    }
}

test "editor: closing a tab frees the copies its undo steps hold" {
    var counting = std.testing.FailingAllocator.init(alloc, .{});
    var f = try Fixture.initWith(.{ .kind = .builtin, .doc_gpa = counting.allocator() });
    defer f.deinit();
    const s: SignEdits = .{ .f = &f, .counting = &counting };
    const tab = try f.doc.openTab("prefabs/torch.scene");
    const steps = 50;
    for (0..steps) |i| try f.doc.setField(doc_mod.prefab_root_id, "Lamp", "label", SignEdits.texts[i % SignEdits.texts.len]);
    try std.testing.expectEqual(@as(usize, steps), f.doc.undo_stack.items.len);
    const open = s.held();
    try f.doc.closeTab(tab);
    const copies = steps * 2 * @sizeOf(Lamp);
    if (s.held() + copies > open) {
        log.err("closing the tab left {d} bytes of {d}: its {d} steps hold at least {d}\n", .{ s.held(), open, steps, copies });
        return error.TestUnexpectedResult;
    }
}
