const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const ecs = e.ecs;
const m = e.math;
const Transform2D = e.transform.Transform2D;
const gpa = std.testing.allocator;

const street_text = @embedFile("project/scenes/street.scene");

// ANCHOR: tier1
pub const Wall = struct { size: m.Vec2 = .{ .x = 48, .y = 48 } };

pub const Game = struct {
    pub const components = .{Wall};

    pub fn editorFinalize(_: *Game, ctx: *e.app.Ctx, ent: ecs.Entity) e.editor.Rebuild {
        return if (ctx.world.has(Wall, ent)) .scene else .none;
    }

    pub fn editorShapes(_: *Game, ctx: *e.app.Ctx, ent: ecs.Entity, out: *e.editor.ShapeList) void {
        const w = ctx.world.get(Wall, ent) orelse return;
        const t = ctx.world.get(Transform2D, ent) orelse return;
        out.add(.{ .kind = .collider, .geom = .{ .rect = .{ .pos = t.pos.sub(w.size.scale(0.5)), .size = w.size } } });
    }
};
// ANCHOR_END: tier1

// ANCHOR: script
pub const Shots = struct {
    pub const Flags = struct { editor_shots: bool = false };

    pub fn configureEditor(o: *e.editor.Options, f: Flags) void {
        o.scene_path = "scenes/street.scene";
        o.grid = 48;
        o.script = if (f.editor_shots) .from_game else .none;
    }

    pub fn editorScript(_: *Shots) ?e.editor.ScriptHook {
        return .{ .step = step };
    }

    fn step(_: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        switch (frame) {
            40 => s.screenshot("shots/default.png"),
            60 => if (s.idNamed("lamp post")) |sid| s.selectAndFrame(sid),
            90 => s.screenshot("shots/selected.png"),
            100 => s.quit(0),
            else => {},
        }
    }
};
// ANCHOR_END: script

// ANCHOR: tier2
pub const OwnWorld = struct {
    registry: scene.Registry,
    files: scene.LayeredSource,
    editor: bool,
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,

    pub fn editorWorld(g: *OwnWorld) *ecs.World {
        return &g.world;
    }

    pub fn editorScene(g: *OwnWorld) e.editor.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }

    pub fn editorReload(g: *OwnWorld, bytes: []const u8) void {
        g.loaded.deinit();
        g.prefabs.deinit();
        g.world.deinit();
        g.build(bytes) catch @panic("the editor handed over a scene that does not load");
    }

    pub fn editorFiles(g: *OwnWorld) *scene.Source {
        return &g.files.first;
    }

    fn build(g: *OwnWorld, bytes: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
        g.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &g.registry, .source = g.files.source(), .keep_unknown = g.editor });
        const text = try scene.dupeZ(gpa, bytes);
        defer gpa.free(text);
        g.loaded = try scene.loadBytes(&g.world, &g.prefabs, "scenes/street.scene", text, .{});
    }
};
// ANCHOR_END: tier2

test "editor hooks: a tier 1 hook gets the run's context" {
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    var world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var ctx: e.app.Ctx = undefined;
    ctx.world = &world;
    const reg = scene.Registry.init(scene.gameComponents(.{Wall}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none, .keep_unknown = false });
    defer prefabs.deinit();
    const text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 96, 48 } }, .Wall = .{} } } } }";
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/walls.scene", text, .{});
    defer loaded.deinit();
    var g: Game = .{};
    const wall = loaded.find(1).?;
    var shapes: e.editor.ShapeList = .{};
    g.editorShapes(&ctx, wall, &shapes);
    try std.testing.expectEqual(@as(f32, 72), shapes.slice()[0].bounds().pos.x);
    try std.testing.expectEqual(e.editor.Rebuild.scene, g.editorFinalize(&ctx, wall));
}

test "editor hooks: configureEditor turns on the game's script" {
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    var o: e.editor.Options = .{ .scene_path = "" };
    Shots.configureEditor(&o, .{ .editor_shots = true });
    try std.testing.expect(o.script == .from_game);
    var shots: Shots = .{};
    try std.testing.expect(shots.editorScript() != null);
}

test "editor hooks: the document's commands run without a window" {
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [64]u8 = undefined;
    const dir = try std.mem.print(&dir_buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});

    const embedded: scene.EmbeddedSource = .{ .files = &.{.{ .path = "scenes/street.scene", .bytes = street_text }} };
    var g: OwnWorld = .{
        .registry = scene.Registry.init(scene.gameComponents(.{Wall})),
        .files = .{ .first = scene.Source.none, .second = embedded.source() },
        .editor = true,
        .world = undefined,
        .prefabs = undefined,
        .loaded = undefined,
    };
    try g.build(street_text);
    var con: e.editor.console.Console = .{};
    var doc = e.editor.Doc.init(gpa, e.editor.Host.from(OwnWorld, &g), .{ .scene_path = "scenes/street.scene", .source_dir = dir, .console = &con });
    defer {
        doc.deinit();
        g.loaded.deinit();
        g.prefabs.deinit();
        g.world.deinit();
    }
    const post_sid = 1;
    const crate_sid = 3;

    // ANCHOR: commands
    try doc.reparent(crate_sid, post_sid, .world);
    const inst = try doc.saveSelectionAsScene(post_sid, "prefabs/lamp_post.scene");
    try doc.saveAs("scenes/street_night.scene");
    const tab = try doc.newScene();
    // ANCHOR_END: commands

    try std.testing.expectEqual(@as(u32, post_sid), inst);
    try std.testing.expectEqual(@as(usize, 1), tab);
    try tmp.dir.access(std.testing.io, "prefabs/lamp_post.scene", .{});
    try tmp.dir.access(std.testing.io, "scenes/street_night.scene", .{});
}

// ANCHOR: pick
pub const Dancer = struct {
    moves: []const u8 = "",
    step: []const u8 = "",
    light_layers: u32 = 1,

    pub const scene_hints = .{
        .step = .{ .pick = .{ .clip = .{ .set = "dance", .from = .{"moves"} } } },
        .light_layers = .{ .bits = e.lights2d.light_bits },
    };
};

fn install(world: *ecs.World) void {
    const picks = scene.pick.Table.of(world);
    picks.register(.clip, "dance", listSteps);
    picks.nameBits(e.lights2d.light_bits, &.{ "world", "player", "ui" });
}

fn listSteps(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const moves = req.text(req.pick.clip.from[0]);
    if (moves.len == 0) return .unknown;
    var it = std.mem.splitScalar(u8, moves, ',');
    while (it.next()) |name| out.name(name);
    return .listed;
}
// ANCHOR_END: pick

const Names = struct {
    list: [8][]const u8 = undefined,
    n: usize = 0,

    fn sink(s: *Names) scene.ChoiceSink {
        return .{ .ctx = s, .add = add };
    }

    fn add(ctx: *anyopaque, c: scene.Choice) void {
        const s: *Names = @ptrCast(@alignCast(ctx));
        s.list[s.n] = c.name;
        s.n += 1;
    }
};

test "editor hooks: a module lists the values of a pick field and names bits" {
    var world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    install(&world);
    const reg = scene.Registry.init(scene.gameComponents(.{Dancer}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none, .keep_unknown = false });
    defer prefabs.deinit();
    const text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Dancer = .{ .moves = \"spin,hop\", .step = \"fly\" } } } } }";
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/dance.scene", text, .{});
    defer loaded.deinit();

    const req = scene.pick.Request.of(&reg, &world, loaded.find(1).?, "Dancer", "step").?;
    var names: Names = .{};
    try std.testing.expectEqual(scene.pick.Answer.listed, req.choices(names.sink()));
    try std.testing.expectEqual(@as(usize, 2), names.n);
    try std.testing.expectEqual(@as(?bool, true), req.accepts("hop"));
    try std.testing.expectEqual(@as(?bool, false), req.accepts("fly"));

    var bits: Names = .{};
    try std.testing.expectEqual(scene.pick.Answer.listed, scene.pick.Table.bitNames(&world, e.lights2d.light_bits, bits.sink()));
    try std.testing.expectEqualStrings("player", bits.list[1]);
}

// ANCHOR: context
pub const Painted = struct {
    gpa: std.mem.Allocator,

    const Look = struct { walls: std.ArrayList(m.Rect) = .empty };

    pub fn editorContextPrepare(g: *Painted, _: *e.app.Ctx, world: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque {
        const look = g.gpa.create(Look) catch return null;
        look.* = .{};
        for (loaded.entities) |ent| {
            const w = world.get(Wall, ent) orelse continue;
            const t = world.get(Transform2D, ent) orelse continue;
            look.walls.append(g.gpa, .{ .pos = t.pos.sub(w.size.scale(0.5)), .size = w.size }) catch break;
        }
        return look;
    }

    pub fn editorContextDraw(_: *Painted, _: *e.app.Ctx, state: ?*anyopaque, _: *ecs.World, cv: *e.gfx.Canvas, _: e.editor.DrawStyle) void {
        const look: *Look = @ptrCast(@alignCast(state orelse return));
        for (look.walls.items) |r| {
            cv.rect(r, m.Color.hex("5a6170"));
            cv.rectOutline(r, m.Color.hex("2e333f"), 2);
        }
    }

    pub fn editorContextFree(g: *Painted, _: *e.app.Ctx, state: ?*anyopaque) void {
        const look: *Look = @ptrCast(@alignCast(state orelse return));
        look.walls.deinit(g.gpa);
        g.gpa.destroy(look);
    }
};
// ANCHOR_END: context

test "editor hooks: the context hooks draw the game's walls into the canvas" {
    if (comptime !e.build_options.editor) return error.SkipZigTest;
    var world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var ctx: e.app.Ctx = undefined;
    ctx.world = &world;
    const reg = scene.Registry.init(scene.gameComponents(.{Wall}));
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none, .keep_unknown = false });
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/street.scene", street_text, .{});
    defer loaded.deinit();
    var g: Painted = .{ .gpa = gpa };
    const state = g.editorContextPrepare(&ctx, &world, &loaded);
    defer g.editorContextFree(&ctx, state);

    var cv: e.gfx.Canvas = .{};
    defer cv.deinit();
    g.editorContextDraw(&ctx, state, &world, &cv, .{});
    try std.testing.expect(cv.items.items.len > 1);
    const fill = cv.items.items[0];
    try std.testing.expectEqual(@as(f32, 276), fill.x0);
    try std.testing.expectEqual(@as(f32, 324), fill.x1);
    try std.testing.expectEqual(@as(f32, 72), fill.y0);
    try std.testing.expectEqual(@as(f32, 120), fill.y1);
    var left: f32 = fill.x0;
    for (cv.items.items[1..]) |it| left = @min(left, it.x0);
    try std.testing.expectApproxEqAbs(@as(f32, 275), left, 0.01);
}
