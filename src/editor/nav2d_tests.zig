const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const nav2d = @import("../nav2d/nav2d.zig");
const phys = @import("../physics2d/components.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const fields_mod = @import("fields.zig");
const host_mod = @import("host.zig");
const Navigation = @import("Navigation.zig");

const alloc = std.testing.allocator;
const Vec2 = m.Vec2;
const Transform2D = phys.Transform2D;
const Body2D = phys.Body2D;
const Layer = enum { world };
const Collider = phys.Collider2D(Layer);
const Scratch = test_scratch.Scratch;

const asset = "level.navmesh2d";
const scene_path = "scenes/n2.scene";

const walker_id = 7;
const lamp_id = 8;
const idler_id = 9;
const navigation_id = 10;
const crate_id = 11;
const upper_wall_id = 5;

const nav_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "top", .components = .{ .Transform2D = .{ .pos = .{ 200, 5 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 200, 5 } }, .layer = .world } } },
    \\        .{ .id = 2, .name = "bottom", .components = .{ .Transform2D = .{ .pos = .{ 200, 295 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 200, 5 } }, .layer = .world } } },
    \\        .{ .id = 3, .name = "left", .components = .{ .Transform2D = .{ .pos = .{ 5, 150 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 5, 150 } }, .layer = .world } } },
    \\        .{ .id = 4, .name = "right", .components = .{ .Transform2D = .{ .pos = .{ 395, 150 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 5, 150 } }, .layer = .world } } },
    \\        .{ .id = 5, .name = "upper wall", .components = .{ .Transform2D = .{ .pos = .{ 200, 70 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 10, 60 } }, .layer = .world } } },
    \\        .{ .id = 6, .name = "lower wall", .components = .{ .Transform2D = .{ .pos = .{ 200, 230 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 10, 60 } }, .layer = .world } } },
    \\        .{ .id = 7, .name = "walker", .components = .{ .Transform2D = .{ .pos = .{ 40, 60 } }, .NavAgent2D = .{ .goal = .{ .point = .{ 350, 60 } } } } },
    \\        .{ .id = 8, .name = "lamp", .components = .{ .Transform2D = .{ .pos = .{ 60, 200 } } } },
    \\        .{ .id = 9, .name = "idler", .components = .{ .Transform2D = .{ .pos = .{ 40, 240 } }, .NavAgent2D = .{} } },
    \\        .{ .id = 10, .name = "navigation", .components = .{ .NavMesh2D = .{ .asset = "level.navmesh2d", .agent_radius = 9 } } },
    \\        .{ .id = 11, .name = "crate", .components = .{ .Transform2D = .{ .pos = .{ 300, 200 } }, .Body2D = .{}, .Collider2D = .{ .shape = .{ .box = .{ 8, 8 } }, .layer = .world } } },
    \\    },
    \\}
    \\
;

const bare_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "top", .components = .{ .Transform2D = .{ .pos = .{ 200, 5 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .box = .{ 200, 5 } }, .layer = .world } } },
    \\    },
    \\}
    \\
;

fn registry() scene.Registry {
    return scene.Registry.init(.{ Transform2D, Body2D, Collider } ++ nav2d.components);
}

const Game = struct {
    world: ecs.World,
    shapes: debug.Shapes = .{},
    link: ecs.RunLink = .{ .gpa = alloc },
    source: scene.EmbeddedSource = .{ .files = &.{} },
    files: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,

    fn load(g: *Game, text: []const u8) !void {
        g.link.debug = &g.shapes;
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        nav2d.install(&g.world, .{});
        nav2d.bakeFrom(&g.world, Layer);
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_path, z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
    }

    fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.world.deinit();
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        g.destroy();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

const Harness = struct {
    gpa: std.mem.Allocator,
    game: *Game,
    gx: *gfx.Gfx,
    ed: *Editor,
    ctx: *c.ImGuiContext,
    loaded: *RunAssets,
    source_buf: [64]u8 = undefined,

    fn create(o: struct { gpa: std.mem.Allocator, dir: []const u8, text: []const u8 }) !*Harness {
        const h = try o.gpa.create(Harness);
        errdefer o.gpa.destroy(h);
        h.gpa = o.gpa;
        const source_dir = try std.mem.print(&h.source_buf, "{s}/src", .{o.dir});
        h.loaded = try RunAssets.create(.{ .gpa = alloc });
        h.loaded.files.setRoot(o.dir);
        h.game = try alloc.create(Game);
        h.game.source = .{ .files = &.{} };
        h.game.reg = registry();
        h.game.shapes = .{};
        h.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        h.game.link = .{ .gpa = alloc, .gfx = h.gx, .assets = h.loaded };
        h.game.files = .{ .first = scene.Source.none, .second = h.game.source.source() };
        h.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &h.game.reg, .source = h.game.files.source(), .keep_unknown = true });
        try h.game.load(o.text);
        h.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, h.game), .scene_path = scene_path, .source_dir = source_dir, .new_entity_components = &.{"Transform2D"} }, .gfx = h.gx, .assets = h.loaded });
        h.ed.dpi_override = 1;
        h.ed.doc = doc_mod.Doc.init(alloc, h.ed.opts.boundHost(), .{ .scene_path = scene_path, .source_dir = source_dir, .new_entity_components = &.{"Transform2D"}, .console = &h.ed.console });
        h.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1000, 700);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        return h;
    }

    fn deinit(h: *Harness) void {
        c.igDestroyContext(h.ctx);
        h.ed.doc.deinit();
        h.ed.items.deinit(alloc);
        h.ed.tabs.cams.deinit(alloc);
        h.game.destroy();
        h.game.link.deinit();
        h.gx.destroy();
        h.game.shapes.deinit();
        h.game.prefabs.deinit();
        alloc.destroy(h.game);
        h.ed.destroy();
        h.loaded.destroy();
        h.gpa.destroy(h);
    }

    fn sceneAndGameLines(h: *Harness) [2]usize {
        const ed = h.ed;
        h.game.shapes.frameDone();
        c.igNewFrame();
        ed.report("edit", ed.doc.closeEdit());
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.is3d = false;
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1000, 700), 0);
        ed.viewport.sceneView(ed);
        c.igEndFrame();
        const f = h.game.shapes.collect();
        return .{ f.of(.{ .dim = .d2, .scene_view = true }).len, f.of(.{ .dim = .d2, .scene_view = false }).len };
    }

    fn notes(h: *Harness, T: type, sid: u32, buf: []u8, bad: *usize) []const u8 {
        const w = h.ed.doc.world();
        const entry = h.ed.doc.reg.indexOf(T).?;
        var list: scene.Notes = .{};
        h.ed.navigation.sync(&h.ed.doc);
        fields_mod.notesOf(&h.ed.doc.reg.entries[entry], w, h.ed.doc.entity(sid).?, &list);
        var n: usize = 0;
        bad.* = 0;
        for (list.all()) |*row| {
            const line = std.mem.print(buf[n..], "{s}\n", .{row.message()}) catch break;
            n += line.len;
            if (!row.ok) bad.* += 1;
        }
        return buf[0..n];
    }

    fn meshNotes(h: *Harness, buf: []u8, bad: *usize) []const u8 {
        return h.notes(nav2d.NavMesh2D, navigation_id, buf, bad);
    }
};

fn expectHas(hay: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, hay, needle) == null) {
        log.err("missing {s} in:\n{s}\n", .{ needle, hay });
        return error.TestExpectedContains;
    }
}

const path_marks = 2 + 32;

test "editor: Bake navigation writes the 2D mesh a fresh bake of the scene makes and loads it; the Scene view shows it and the selected agent's path, a moved wall or a changed setting marks it stale, and Play paths the agent to the goal the scene gave it" {
    const reg = registry();
    if (!debug.compiled) return error.SkipZigTest;
    var s = try Scratch.init();
    defer s.deinit();
    var pb: [256]u8 = undefined;
    const file = try s.pathOf(&pb, asset);
    try s.write(asset, "not a mesh");
    try s.write(asset ++ ".stamp", "old");

    var h = try Harness.create(.{ .gpa = alloc, .dir = s.path(), .text = nav_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    var nb: [1024]u8 = undefined;
    var bad: usize = 0;
    try expectHas(h.meshNotes(&nb, &bad), "missing or does not load");
    try std.testing.expectEqual(@as(usize, 1), bad);
    try std.testing.expectEqual([2]usize{ 0, 0 }, h.sceneAndGameLines());

    const text_before = try doc.sceneBytes();
    defer alloc.free(text_before);
    const report = try Navigation.bake(doc, .{});
    const text_after = try doc.sceneBytes();
    defer alloc.free(text_after);
    try std.testing.expectEqualStrings(text_before, text_after);
    try std.testing.expect(!doc.dirty and !doc.canUndo());
    try std.testing.expectEqualStrings(file, report.path());

    var fresh: Game = .{ .world = undefined, .reg = reg, .prefabs = undefined, .loaded = undefined, .link = .{ .gpa = alloc, .assets = h.loaded } };
    fresh.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &fresh.reg, .source = h.game.source.source(), .keep_unknown = true });
    try fresh.load(nav_scene);
    defer {
        fresh.destroy();
        fresh.prefabs.deinit();
    }
    var want_mesh = try nav2d.bakeWorld(&fresh.world, Layer, alloc, null);
    defer want_mesh.deinit();
    const want = try want_mesh.save(alloc);
    defer alloc.free(want);
    const written = fileio.readFile(file).?;
    defer fileio.alloc.free(written);
    try std.testing.expectEqualSlices(u8, want, written);
    const triangles = want_mesh.tris.len;
    try std.testing.expectEqual(triangles, report.polygons);
    try std.testing.expectEqual(want.len, report.bytes);
    try std.testing.expectEqual(nav2d.sourceHash(&fresh.world), nav2d.readStamp(&h.loaded.files, asset));
    try std.testing.expectEqual(nav2d.sourceHash(&fresh.world).?, report.stamp);

    try std.testing.expectEqual(triangles, nav2d.loadedMesh(doc.world()).?.tris.len);
    var lb: [64]u8 = undefined;
    var notes = h.meshNotes(&nb, &bad);
    try expectHas(notes, try std.mem.print(&lb, "{d} triangles", .{triangles}));
    try expectHas(notes, "up to date");
    try std.testing.expectEqual(@as(usize, 0), bad);
    const runs = nav2d.sourceHashRuns(doc.world());
    for (0..30) |_| _ = h.meshNotes(&nb, &bad);
    try std.testing.expectEqual(runs, nav2d.sourceHashRuns(doc.world()));

    try std.testing.expectEqual([2]usize{ 0, 0 }, h.sceneAndGameLines());
    h.ed.navigation.show = true;
    try std.testing.expectEqual([2]usize{ triangles * 3, 0 }, h.sceneAndGameLines());

    doc.select(walker_id);
    var path: nav2d.Path = .{};
    try std.testing.expect(nav2d.previewPath(doc.world(), doc.entity(walker_id).?, &path));
    try std.testing.expect(path.len >= 3 and path.corners[1].y > 130);
    try std.testing.expectEqual([2]usize{ triangles * 3 + path.len - 1 + path_marks, 0 }, h.sceneAndGameLines());
    h.ed.navigation.show = false;
    try std.testing.expectEqual([2]usize{ path.len - 1 + path_marks, 0 }, h.sceneAndGameLines());
    const first = h.game.shapes.collect().of(.{ .dim = .d2, .scene_view = true })[0];
    try std.testing.expectEqual([2]f32{ 40, 60 }, [2]f32{ first.a[0], first.a[1] });
    try std.testing.expectEqual(@as(u8, 1), first.scene_only);
    doc.select(lamp_id);
    try std.testing.expectEqual([2]usize{ 0, 0 }, h.sceneAndGameLines());
    doc.select(idler_id);
    try std.testing.expectEqual([2]usize{ 0, 0 }, h.sceneAndGameLines());
    try expectHas(h.notes(nav2d.NavAgent2D, idler_id, &nb, &bad), "no goal set, so no path preview");
    try std.testing.expectEqualStrings("", h.notes(nav2d.NavAgent2D, walker_id, &nb, &bad));

    try doc.setPos(.{ .sid = lamp_id, .pos = .{ .x = 80, .y = 220 } });
    try doc.setPos(.{ .sid = crate_id, .pos = .{ .x = 320, .y = 220 } });
    try doc.rename(upper_wall_id, "north wall");
    try expectHas(h.meshNotes(&nb, &bad), "up to date");
    try doc.setPos(.{ .sid = upper_wall_id, .pos = .{ .x = 200, .y = 60 } });
    try doc.closeEdit();
    try expectHas(h.meshNotes(&nb, &bad), "stale");
    try std.testing.expectEqual(@as(usize, 1), bad);
    try doc.undo();
    try expectHas(h.meshNotes(&nb, &bad), "up to date");
    try doc.redo();
    try expectHas(h.meshNotes(&nb, &bad), "stale");

    const again = try Navigation.bake(doc, .{});
    notes = h.meshNotes(&nb, &bad);
    try expectHas(notes, "up to date");
    try std.testing.expectEqual(@as(usize, 0), bad);
    const rewritten = fileio.readFile(file).?;
    defer fileio.alloc.free(rewritten);
    try std.testing.expect(!std.mem.eql(u8, written, rewritten));
    try std.testing.expectEqual(rewritten.len, again.bytes);
    try std.testing.expect(doc.canUndo());

    try doc.setField(navigation_id, "NavMesh2D", "agent_radius", @as(f32, 12));
    try expectHas(h.meshNotes(&nb, &bad), "stale");
    try doc.undo();
    try expectHas(h.meshNotes(&nb, &bad), "up to date");

    try doc.play();
    try std.testing.expectError(error.NotInEditMode, Navigation.bake(doc, .{}));
    const walker = doc.entity(walker_id).?;
    doc.world().update(1.0 / 60.0);
    try std.testing.expectEqual(again.stamp, nav2d.loadedStamp(doc.world()).?);
    const agent = doc.world().get(nav2d.NavAgent2D, walker).?;
    try std.testing.expect(agent.path().len >= 3);
    doc.select(walker_id);
    try std.testing.expectEqual([2]usize{ agent.path().len - 1 + path_marks, 0 }, h.sceneAndGameLines());
    doc.stop();
}

test "editor: a 2D bake says why it cannot run, and a .navmesh2d is a file kind of the asset folder" {
    var s = try Scratch.init();
    defer s.deinit();
    var h = try Harness.create(.{ .gpa = alloc, .dir = s.path(), .text = bare_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    try std.testing.expectError(error.NoNavMesh, Navigation.bake(doc, .{}));
    const sid = try doc.createEntity("navigation");
    try doc.addComponent(sid, "NavMesh2D");
    try std.testing.expectError(error.NoAsset, Navigation.bake(doc, .{}));
    h.ed.navigation.bakeAndReport(h.ed, .{});
    try expectHas(h.ed.console.at(h.ed.console.len() - 1).slice(), "the NavMesh2D names no file");

    const set = doc.dataSetFor("sub/cave.navmesh2d").?;
    try std.testing.expect(!doc.dataSets()[set].edit);
    const entry = doc.reg.indexOf(nav2d.NavMesh2D).?;
    const field = fields_mod.locate(&doc.reg.entries[entry].fields, "asset").?;
    try std.testing.expectEqual(scene.AssetKind.data, field.field.hint.asset.?);
    try std.testing.expectEqualStrings(".navmesh2d", field.field.hint.exts[0]);
}
