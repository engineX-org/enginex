const app = @import("../app.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const profile = @import("../profile.zig");
const project = @import("../project.zig");
const RunAssets = @import("../Assets.zig");
const runner_editor = @import("../runner_editor.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const host_mod = @import("host.zig");
const physics3d = if (profile.has3d) @import("../physics3d/physics3d.zig") else struct {};

const alloc = std.testing.allocator;
const tick: f32 = 1.0 / 60.0;

const one_scene: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} } } }";
const two_scene: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} }, .{ .id = 2, .name = \"two\", .components = .{} } } }";
const start_project: [:0]const u8 = ".{ .version = 1, .start_scene = \"scenes/one.scene\" }\n";

const Act = enum { jump, fire };
const Layer = enum { world, player, pickup };

const Game = struct {
    pub const components = .{physics2d.Layers(Layer).Collider2D};

    map: input.ActionMap(Act) = .{},
    jumps: u32 = 0,

    pub fn install(ctx: *app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer) });
    }

    pub fn tick(g: *Game, _: *app.Ctx, _: f32) void {
        if (g.map.justPressed(.jump)) g.jumps += 1;
    }
};

const OwnHost = struct {
    world: ecs.World,
    reg: *const scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    files: scene.LayeredSource,
    gx: *gfx.Gfx,
    run_assets: *RunAssets,
    link: ecs.RunLink,
    player_touches_world: bool = false,

    fn load(g: *OwnHost, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = try scene.loadBytes(&g.world, &g.prefabs, "scenes/one.scene", z, .{ .diag = &diag });
    }

    pub fn editorWorld(g: *OwnHost) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *OwnHost) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *OwnHost, bytes: []const u8) void {
        g.loaded.deinit();
        g.world.deinit();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
    }
    pub fn editorFiles(g: *OwnHost) *scene.Source {
        return &g.files.first;
    }
    pub fn editorCollisions(g: *OwnHost, rows: []const project.Collision) void {
        const file: project.Project = .{ .collisions = rows };
        g.player_touches_world = file.touches("player", "world");
    }
};

const Rig = struct {
    h: app.Harness(Game),
    own: ?*OwnHost = null,
    scratch: test_scratch.Scratch,
    ed: *Editor,
    ctx: *c.ImGuiContext,

    fn open(o: struct { game_view: ?gfx.ViewPolicy = null, own_host: ?*const scene.Registry = null }) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.own = null;
        r.scratch = try test_scratch.Scratch.init();
        errdefer r.scratch.deinit();
        try r.scratch.write("project.zon", start_project);
        try r.scratch.write("scenes/one.scene", one_scene);
        try r.scratch.write("scenes/two.scene", two_scene);
        if (o.own_host) |reg| {
            const g = try alloc.create(OwnHost);
            g.* = .{ .world = undefined, .reg = reg, .prefabs = undefined, .loaded = undefined, .files = .{ .first = scene.Source.none, .second = scene.Source.none }, .gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true }), .run_assets = try RunAssets.create(.{ .gpa = alloc }), .link = undefined };
            g.link = .{ .gpa = alloc, .gfx = g.gx, .assets = g.run_assets };
            g.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = reg, .source = g.files.source() });
            g.prefabs.quiet = true;
            try g.load(one_scene);
            r.own = g;
            r.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(OwnHost, g), .scene_path = "scenes/one.scene", .source_dir = r.scratch.path() }, .gfx = g.gx, .assets = g.run_assets });
        } else {
            r.h = try app.Harness(Game).init(alloc, .{
                .name = "project-panel-test",
                .files = &.{ .{ .path = "project.zon", .bytes = start_project }, .{ .path = "scenes/one.scene", .bytes = one_scene }, .{ .path = "scenes/two.scene", .bytes = two_scene } },
                .assets = false,
                .audio = false,
            });
            errdefer r.h.deinit();
            if (o.game_view) |v| r.h.ctx.gfx.view_policy = v;
            var eo = runner_editor.options(@TypeOf(r.h.r.*), Game, r.h.r);
            eo.source_dir = r.scratch.path();
            r.ed = try Editor.create(.{ .gpa = alloc, .config = eo, .gfx = r.h.ctx.gfx, .assets = r.h.ctx.assets });
        }
        r.ed.dpi_override = 1;
        r.ed.panels.insert(.project_settings);
        r.ed.doc = doc_mod.Doc.init(alloc, r.ed.opts.boundHost(), .{ .scene_path = r.ed.opts.scene_path, .source_dir = r.scratch.path(), .console = &r.ed.console });
        r.ed.assets.scan(r.ed);
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1600, 1200);
        io.*.DeltaTime = tick;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        r.settle();
        return r;
    }

    fn close(r: *Rig) void {
        c.igDestroyContext(r.ctx);
        r.ed.project_settings.reset();
        r.ed.doc.deinit();
        r.ed.assets.deinit(alloc);
        r.ed.items.deinit(alloc);
        r.ed.tabs.deinit(alloc);
        r.ed.destroy();
        if (r.own) |g| {
            g.loaded.deinit();
            g.world.deinit();
            g.link.deinit();
            g.run_assets.destroy();
            g.gx.destroy();
            g.prefabs.deinit();
            alloc.destroy(g);
        } else r.h.deinit();
        r.scratch.deinit();
        alloc.destroy(r);
    }

    fn settle(r: *Rig) void {
        const ed = r.ed;
        for (0..3) |_| {
            c.igNewFrame();
            ed.closeIdleEdit();
            ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
            ed.assets.sync(.{ .ed = ed, .dt = 0 });
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(1600, 1200), 0);
            ed.project_settings.draw(ed);
            c.igEndFrame();
        }
    }

    fn click(r: *Rig, key: []const u8) !void {
        r.settle();
        const q = r.ed.project_settings.w.rect(key) orelse {
            log.err("no widget called '{s}' was drawn\n", .{key});
            return error.TestUnexpectedResult;
        };
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
        r.settle();
        inline for (.{ true, false }) |down| {
            c.ImGuiIO_AddMouseButtonEvent(ig.io(), c.ImGuiMouseButton_Left, down);
            r.settle();
        }
    }

    fn tapKey(r: *Rig, k: c.ImGuiKey) void {
        inline for (.{ true, false }) |down| {
            c.ImGuiIO_AddKeyEvent(ig.io(), k, down);
            r.settle();
        }
    }

    fn typeIn(r: *Rig, field: []const u8, chars: [:0]const u8) !void {
        try r.click(field);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        r.tapKey(c.ImGuiKey_A);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
        r.tapKey(c.ImGuiKey_Enter);
    }

    fn pick(r: *Rig, combo: []const u8, option: []const u8) !void {
        try r.click(combo);
        var buf: [96]u8 = undefined;
        try r.click(try std.mem.print(&buf, "opt:{s}", .{option}));
    }
};

const edited_project =
    \\.{
    \\    .version = 1,
    \\    .window = .{ .title = "Hopper", .width = 1280, .height = 720 },
    \\    .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer },
    \\    .start_scene = "scenes/two.scene",
    \\    .actions = .{
    \\        .jump = .{ .{ .key = .SPACE }, .{ .button = .a } },
    \\        .fire = .{ .{ .mouse = .right } },
    \\    },
    \\}
    \\
;

test "editor: project: the Project Settings panel edits the window, the view, the start scene and the actions, saves each edit to project.zon and undoes it" {
    const r = try Rig.open(.{});
    defer r.close();
    const ui = &r.ed.project_settings;
    try std.testing.expectEqual(m.Size{ .w = 1600, .h = 900 }, ui.window());

    try r.typeIn("title", "Hopper");
    try r.typeIn("width", "1280");
    try r.typeIn("height", "720");
    try std.testing.expectEqual(m.Size{ .w = 1280, .h = 720 }, ui.window());

    try r.typeIn("base_w", "320");
    try r.typeIn("base_h", "180");
    try r.pick("aspect", "keep");
    try r.pick("scale", "integer");
    try std.testing.expectEqual(gfx.ViewPolicy{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer }, r.h.ctx.gfx.view_policy);

    try r.click("start_scene");
    try r.click("file:scenes/two.scene");

    try r.click("action:jump:add_key");
    r.tapKey(c.ImGuiKey_Space);
    try r.pick("action:jump:pad", "a");
    try r.pick("action:fire:mouse", "right");
    try r.scratch.expectFile("project.zon", edited_project);

    try r.click("action:fire:remove:0");
    try std.testing.expectEqual(@as(usize, 0), ui.value.action("fire").?.len);
    try r.click("action:fire:reset");
    try std.testing.expect(ui.value.action("fire") == null);
    try r.ed.doc.undo();
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", edited_project);

    for (0..11) |_| try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", start_project);
    try std.testing.expectEqual(gfx.ViewPolicy{}, r.h.ctx.gfx.view_policy);
    try std.testing.expectEqual(m.Size{ .w = 1600, .h = 900 }, ui.window());
    try std.testing.expect(!r.ed.doc.canUndo());
}

test "editor: project: the view a game's code sets is kept when the editor starts and a file is written, and an edit of the view in the panel replaces it" {
    const keep: gfx.ViewPolicy = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep };
    const r = try Rig.open(.{ .game_view = keep });
    defer r.close();
    try std.testing.expectEqual(keep, r.h.ctx.gfx.view_policy);
    try r.click("start_scene");
    try r.click("file:scenes/two.scene");
    try std.testing.expectEqual(keep, r.h.ctx.gfx.view_policy);
    try r.typeIn("base_w", "640");
    try std.testing.expectEqual(gfx.ViewPolicy{ .base = .{ .w = 640, .h = 720 } }, r.h.ctx.gfx.view_policy);
}

test "editor: project: a game started on the file the panel saved loads its start scene and jumps on its key, with the same game type" {
    const r = try Rig.open(.{});
    defer r.close();
    try r.click("start_scene");
    try r.click("file:scenes/two.scene");
    try r.click("action:jump:add_key");
    r.tapKey(c.ImGuiKey_J);
    const saved = try r.scratch.read("project.zon");
    defer fileio.alloc.free(saved);
    const text = try scene.dupeZ(alloc, saved);
    defer alloc.free(text);

    try std.testing.expectEqual(@as(usize, 1), r.h.ctx.world.entityCount());
    const files = [_]scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = text }, .{ .path = "scenes/one.scene", .bytes = one_scene }, .{ .path = "scenes/two.scene", .bytes = two_scene } };
    var h = try app.Harness(Game).init(alloc, .{ .name = "project-panel-test", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 2), h.ctx.world.entityCount());
    try h.tap(.{ .target = .{ .key = .J } });
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps);
}

test "editor: project: a project.zon that does not parse is named in the panel's state and no edit overwrites it" {
    const r = try Rig.open(.{});
    defer r.close();
    try r.scratch.write("project.zon", ".{ .version = 1, .windo = .{} }\n");
    r.ed.doc.noteWritten();
    r.settle();
    const ui = &r.ed.project_settings;
    try std.testing.expect(std.mem.startsWith(u8, ui.broken[0..ui.broken_len], "project.zon:1:19: error: unknown field .windo"));
    var next = ui.value;
    next.window.width = 640;
    try std.testing.expectError(error.SceneError, ui.set(r.ed, next));
    try r.scratch.expectFile("project.zon", ".{ .version = 1, .windo = .{} }\n");
}

test "editor: project: renaming or moving the start scene in the Assets panel rewrites start_scene in project.zon in the same undo step" {
    const r = try Rig.open(.{});
    defer r.close();
    const ui = &r.ed.project_settings;
    try r.ed.doc.moveAsset(.{ .root = .source, .from = "scenes/one.scene", .to = "scenes/first.scene" });
    r.settle();
    try r.scratch.expectFile("project.zon", ".{ .version = 1, .start_scene = \"scenes/first.scene\" }\n");
    try std.testing.expectEqualStrings("scenes/first.scene", ui.value.start_scene);

    try r.ed.doc.moveAsset(.{ .root = .source, .from = "scenes", .to = "levels" });
    r.settle();
    try r.scratch.expectFile("project.zon", ".{ .version = 1, .start_scene = \"levels/first.scene\" }\n");
    try std.testing.expectEqualStrings("levels/first.scene", ui.value.start_scene);

    try r.ed.doc.undo();
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", start_project);
    try r.scratch.expectFile("scenes/one.scene", one_scene);
    try std.testing.expectEqualStrings("scenes/one.scene", ui.value.start_scene);
    try std.testing.expect(!r.ed.doc.canUndo());
}

fn collisionsFile(comptime rows: []const u8) []const u8 {
    return ".{\n    .version = 1,\n    .window = .{ .width = 1600, .height = 900 },\n    .view = .{ .base = .{ .w = 1280, .h = 720 }, .aspect = .expand, .scale = .fractional },\n    .start_scene = \"scenes/one.scene\",\n    .collisions = .{\n" ++ rows ++ "    },\n}\n";
}

test "editor: project: a tick in the collision grid makes two layers touch in project.zon, from either cell of the pair and as one undo step, and the physics of the next Play and of the next start has the matrix" {
    const r = try Rig.open(.{});
    defer r.close();
    const ui = &r.ed.project_settings;
    const both = collisionsFile("        .player = .{ .pickup, .world },\n");

    try r.click("collide:player:pickup");
    try r.scratch.expectFile("project.zon", collisionsFile("        .player = .{ .pickup },\n"));
    try std.testing.expect(ui.value.touches("pickup", "player"));
    try r.click("collide:world:player");
    try r.scratch.expectFile("project.zon", both);
    try r.click("collide:pickup:player");
    try r.scratch.expectFile("project.zon", collisionsFile("        .player = .{ .world },\n"));
    try std.testing.expect(!ui.value.touches("player", "pickup"));
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", both);

    var want = physics2d.Layers(Layer).Matrix.none();
    want.collide(.player, .pickup);
    want.collide(.player, .world);
    try r.ed.doc.play();
    r.settle();
    try std.testing.expectEqual(want.rows, r.h.ctx.world.resource(physics2d.Physics2D).?.masks);
    r.ed.doc.stop();
    r.settle();

    const saved = try r.scratch.read("project.zon");
    defer fileio.alloc.free(saved);
    const text = try scene.dupeZ(alloc, saved);
    defer alloc.free(text);
    const files = [_]scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = text }, .{ .path = "scenes/one.scene", .bytes = one_scene } };
    var h = try app.Harness(Game).init(alloc, .{ .name = "project-panel-test", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expectEqual(want.rows, h.ctx.world.resource(physics2d.Physics2D).?.masks);

    try r.ed.doc.undo();
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", start_project);
    try std.testing.expect(!r.ed.doc.canUndo());
}

test "editor: project: the panel names a layer of project.zon that the game lacks, keeps its rows through an edit, plays without it and removes it as one undo step" {
    const r = try Rig.open(.{});
    defer r.close();
    const ui = &r.ed.project_settings;
    try r.scratch.write("project.zon", ".{ .version = 1, .collisions = .{ .player = .{ .world, .pickup }, .enemy = .{.world} } }\n");
    ui.reset();
    try r.typeIn("width", "1280");
    try std.testing.expect(ui.w.rect("layer:enemy:unknown") != null);
    try std.testing.expect(ui.w.rect("layer:player:unknown") == null);
    try std.testing.expect(ui.w.rect("collide:enemy:world") == null);
    try r.click("collide:pickup:world");
    const with_enemy =
        \\.{
        \\    .version = 1,
        \\    .window = .{ .width = 1280, .height = 900 },
        \\    .view = .{ .base = .{ .w = 1280, .h = 720 }, .aspect = .expand, .scale = .fractional },
        \\    .collisions = .{
        \\        .player = .{ .world, .pickup },
        \\        .enemy = .{ .world },
        \\        .pickup = .{ .world },
        \\    },
        \\}
        \\
    ;
    try r.scratch.expectFile("project.zon", with_enemy);

    var want = physics2d.Layers(Layer).Matrix.none();
    want.collide(.player, .world);
    want.collide(.player, .pickup);
    want.collide(.pickup, .world);
    try r.ed.doc.play();
    r.settle();
    try std.testing.expectEqual(want.rows, r.h.ctx.world.resource(physics2d.Physics2D).?.masks);
    r.ed.doc.stop();
    r.settle();

    try r.click("layer:enemy:remove");
    try std.testing.expect(ui.w.rect("layer:enemy:unknown") == null);
    try r.scratch.expectFile("project.zon",
        \\.{
        \\    .version = 1,
        \\    .window = .{ .width = 1280, .height = 900 },
        \\    .view = .{ .base = .{ .w = 1280, .h = 720 }, .aspect = .expand, .scale = .fractional },
        \\    .collisions = .{
        \\        .player = .{ .world, .pickup },
        \\        .pickup = .{ .world },
        \\    },
        \\}
        \\
    );
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", with_enemy);
}

test "editor: project: a game that is its own editor host and registers a Collider3D has the grid of its layers, and a tick writes project.zon and gives the game the row" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const reg = scene.Registry.init(.{physics3d.Layers(Layer).Collider3D});
    const r = try Rig.open(.{ .own_host = &reg });
    defer r.close();
    const ui = &r.ed.project_settings;
    inline for (.{ "world", "player", "pickup" }) |a| {
        inline for (.{ "world", "player", "pickup" }) |b| try std.testing.expect(ui.w.rect("collide:" ++ a ++ ":" ++ b) != null);
    }
    try std.testing.expect(!r.own.?.player_touches_world);
    try r.click("collide:player:world");
    try r.scratch.expectFile("project.zon", collisionsFile("        .player = .{ .world },\n"));
    try std.testing.expect(r.own.?.player_touches_world);
    try r.ed.doc.undo();
    r.settle();
    try r.scratch.expectFile("project.zon", start_project);
    try std.testing.expect(!r.own.?.player_touches_world);
}

test "editor: project: a game with 2D and 3D colliders has one grid, of the layers both collider types have" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const reg = scene.Registry.init(.{ physics2d.Layers(Layer).Collider2D, physics3d.Layers(enum { world, player, ghost }).Collider3D });
    const r = try Rig.open(.{ .own_host = &reg });
    defer r.close();
    const ui = &r.ed.project_settings;
    try r.scratch.write("project.zon", ".{ .version = 1, .collisions = .{ .player = .{ .world, .pickup } } }\n");
    ui.reset();
    r.settle();
    try std.testing.expect(ui.w.rect("collide:world:player") != null);
    try std.testing.expect(ui.w.rect("collide:pickup:world") == null);
    try std.testing.expect(ui.w.rect("collide:ghost:world") == null);
    try std.testing.expect(ui.w.rect("layer:pickup:unknown") != null);
}
