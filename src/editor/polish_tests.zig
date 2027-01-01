const anim = @import("../anim/anim.zig");
const camera2d = @import("../camera2d/camera2d.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const transform = @import("../transform.zig");
const c = ig.c;
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const focus = @import("focus.zig");
const GraphPanel = @import("GraphPanel.zig");
const host_mod = @import("host.zig");
const profiler_panel = @import("profiler_panel.zig");
const widgets = @import("widgets.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Entity = ecs.Entity;
const Scratch = test_scratch.Scratch;
const Transform2D = transform.Transform2D;

const tick: f32 = 1.0 / 60.0;

fn registry() scene.Registry {
    return scene.Registry.init(.{ Transform2D, camera2d.Camera2D } ++ sprite2d.components ++ anim.components);
}

const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hub", .components = .{ .Transform2D = .{} } },
    \\        .{ .id = 2, .name = "lamp", .components = .{ .Transform2D = .{ .pos = .{ 30, 10 } } } },
    \\        .{ .id = 3, .name = "hero", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .region = .{ .pos = .{ 0, 0 }, .size = .{ 64, 32 } } } } },
    \\        .{ .id = 4, .name = "far", .components = .{ .Transform2D = .{ .pos = .{ 4000, 300 } }, .Sprite2D = .{ .region = .{ .pos = .{ 0, 0 }, .size = .{ 16, 16 } } } } },
    \\        .{ .id = 5, .name = "crystal-wall", .components = .{ .Transform2D = .{ .pos = .{ -200, 0 } } } },
    \\    },
    \\}
    \\
;

const empty_scene = ".{ .version = 1, .entities = .{} }\n";

const Game = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    files: scene.LayeredSource,
    gx: *gfx.Gfx,
    run_assets: *RunAssets,
    link: ecs.RunLink,

    fn load(g: *Game, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = scene.Source.none });
        sprite2d.install(&g.world);
        camera2d.install(&g.world, .{});
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, "scenes/t.scene", z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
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
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

const Rig = struct {
    scratch: Scratch,
    game: *Game,
    ed: *Editor,
    ctx: *c.ImGuiContext,
    toolbar: bool = false,
    scene_view: bool = false,
    docked: bool = false,

    fn open(text: []const u8) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.* = .{ .scratch = try Scratch.init(), .game = try alloc.create(Game), .ed = undefined, .ctx = undefined };
        errdefer r.scratch.deinit();
        errdefer alloc.destroy(r.game);
        r.game.reg = registry();
        r.game.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.game.run_assets = try RunAssets.create(.{ .gpa = alloc });
        r.game.link = .{ .gpa = alloc, .gfx = r.game.gx, .assets = r.game.run_assets };
        r.game.files = .{ .first = scene.Source.none, .second = scene.Source.none };
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source() });
        r.game.prefabs.quiet = true;
        try r.game.load(text);
        r.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, r.game), .scene_path = "scenes/t.scene", .source_dir = r.scratch.path() }, .gfx = r.game.gx, .assets = r.game.run_assets });
        r.ed.dpi_override = 1;
        r.ed.doc = doc_mod.Doc.init(alloc, r.ed.opts.boundHost(), .{ .scene_path = "scenes/t.scene", .source_dir = r.scratch.path(), .console = &r.ed.console });
        r.newContext();
        r.settle();
        return r;
    }

    fn newContext(r: *Rig) void {
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1400, 1000);
        io.*.DeltaTime = tick;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard | c.ImGuiConfigFlags_DockingEnable;
    }

    fn close(r: *Rig) void {
        c.igDestroyContext(r.ctx);
        r.ed.project_settings.reset();
        r.ed.doc.deinit();
        r.ed.assets.deinit(alloc);
        r.ed.items.deinit(alloc);
        r.ed.tabs.deinit(alloc);
        r.game.loaded.deinit();
        r.game.world.deinit();
        r.game.link.deinit();
        r.game.run_assets.destroy();
        r.game.gx.destroy();
        r.game.prefabs.deinit();
        alloc.destroy(r.game);
        r.ed.destroy();
        r.scratch.deinit();
        alloc.destroy(r);
    }

    fn frame(r: *Rig) void {
        const ed = r.ed;
        c.igNewFrame();
        ed.tabs.applyRequests(ed);
        ed.closeIdleEdit();
        ed.tabs.applyRequests(ed);
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.shortcuts();
        ed.mainMenu();
        ed.pathDialog();
        if (r.docked) {
            ed.dockHost();
            ed.hierarchy.draw(ed);
            ed.viewport.sceneView(ed);
            ed.viewport.gameView(ed);
            ed.inspector.draw(ed);
            ed.assets.draw(ed);
            ed.console_panel.draw(ed);
            profiler_panel.draw(ed, null);
            ed.graph_panel.draw(ed);
            ed.anim_debug.draw(ed);
            ed.anim_editor.draw(ed);
            ed.skel2d_editor.draw(ed);
            ed.sheet_editor.draw(ed);
            ed.tile_paint.draw(ed);
            ed.project_settings.draw(ed);
            if (comptime profile.has3d) ed.bonemap_editor.draw(ed);
        } else {
            c.igSetNextWindowPos(ig.v2(700, 24), 0);
            c.igSetNextWindowSize(ig.v2(500, 300), 0);
            ed.hierarchy.draw(ed);
            c.igSetNextWindowPos(ig.v2(0, 24), 0);
            c.igSetNextWindowSize(ig.v2(700, 900), 0);
            ed.inspector.draw(ed);
            if (r.toolbar) {
                c.igSetNextWindowPos(ig.v2(720, 340), 0);
                c.igSetNextWindowSize(ig.v2(680, 100), 0);
                if (c.igBegin("##toolbar", null, c.ImGuiWindowFlags_NoTitleBar)) ed.toolbar();
                c.igEnd();
            }
            if (r.scene_view) {
                c.igSetNextWindowPos(ig.v2(720, 460), 0);
                c.igSetNextWindowSize(ig.v2(640, 480), 0);
                ed.viewport.sceneView(ed);
            }
        }
        c.igEndFrame();
    }

    fn settle(r: *Rig) void {
        for (0..3) |_| r.frame();
    }

    fn select(r: *Rig, sid: u32) void {
        r.ed.doc.select(sid);
        r.settle();
    }

    fn world(r: *Rig) *ecs.World {
        return r.ed.doc.world();
    }

    fn entity(r: *Rig, sid: u32) Entity {
        return r.ed.doc.entity(sid).?;
    }

    fn has(r: *const Rig, key: []const u8) bool {
        return r.ed.inspector.marks.rect(key) != null;
    }

    fn clickAt(r: *Rig, x: f32, y: f32) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), x, y);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn clickIn(r: *Rig, marks: *const widgets.State, key: []const u8) !void {
        r.frame();
        const q = marks.rect(key) orelse {
            log.err("no widget called '{s}' was drawn\n", .{key});
            return error.TestUnexpectedResult;
        };
        r.clickAt(q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
    }

    fn click(r: *Rig, key: []const u8) !void {
        return r.clickIn(&r.ed.inspector.marks, key);
    }

    fn press(r: *Rig, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn layoutText(r: *Rig) ![]u8 {
        r.settle();
        return alloc.dupe(u8, std.mem.span(c.igSaveIniSettingsToMemory(null)));
    }

    fn tearOut(r: *Rig, o: struct { tab: m.Vec2, drop: m.Vec2 }) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), o.tab.x, o.tab.y);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        for (1..11) |step| {
            const at = o.tab.lerp(o.drop, @as(f32, @floatFromInt(step)) / 10);
            c.ImGuiIO_AddMousePosEvent(ig.io(), at.x, at.y);
            r.frame();
        }
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn assetsWindow(r: *Rig) !struct { left: f32, top: f32, height: f32, docked: bool } {
        r.settle();
        const text = std.mem.span(c.igSaveIniSettingsToMemory(null));
        const start = std.mem.find(u8, text, "[Window][Assets]\n") orelse return error.TestUnexpectedResult;
        const section = text[start .. std.mem.findPos(u8, text, start, "\n\n") orelse text.len];
        var left: f32 = 0;
        var top: f32 = 0;
        var height: f32 = 0;
        var lines = std.mem.splitScalar(u8, section, '\n');
        while (lines.next()) |line| {
            const comma = std.mem.findScalar(u8, line, ',') orelse continue;
            if (std.mem.startsWith(u8, line, "Pos=")) {
                left = try std.fmt.parseFloat(f32, line["Pos=".len..comma]);
                top = try std.fmt.parseFloat(f32, line[comma + 1 ..]);
            }
            if (std.mem.startsWith(u8, line, "Size=")) height = try std.fmt.parseFloat(f32, line[comma + 1 ..]);
        }
        return .{ .left = left, .top = top, .height = height, .docked = std.mem.find(u8, section, "\nDockId=") != null };
    }

    fn typeInto(r: *Rig, text: []const u8) void {
        @memset(&r.ed.path_buf, 0);
        @memcpy(r.ed.path_buf[0..text.len], text);
        r.settle();
    }
};

fn sprite(r: *Rig, sid: u32) *sprite2d.Sprite2D {
    return r.world().get(sprite2d.Sprite2D, r.entity(sid)).?;
}

fn posOf(r: *Rig, sid: u32) m.Vec2 {
    return r.world().get(Transform2D, r.entity(sid)).?.pos;
}

fn inView(cam: focus.Camera, size: m.Vec2, p: m.Vec2) bool {
    const d = p.sub(cam.center).scale(cam.zoom);
    return @abs(d.x) <= size.x / 2 and @abs(d.y) <= size.y / 2;
}

test "editor: a Sprite2D keeps its lighting fields in a closed group and sets its pivot from presets" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.select(3);
    try expect(r.has("group:Lighting"));
    try expect(r.has("value:Sprite2D.texture"));
    try expect(r.has("value:Sprite2D.visible"));
    try expect(!r.has("value:Sprite2D.normal_texture"));
    try expect(!r.has("value:Sprite2D.lit"));

    try r.click("group:Lighting");
    try expect(r.has("value:Sprite2D.normal_texture"));
    try expect(r.has("value:Sprite2D.lit"));
    try expect(r.has("value:Sprite2D.visible"));

    try r.click("pivot:top_left");
    try expectEqual(m.Vec2{ .x = -32, .y = -16 }, sprite(r, 3).pivot);
    try r.click("pivot:bottom");
    try expectEqual(m.Vec2{ .x = 0, .y = 16 }, sprite(r, 3).pivot);
    try r.click("pivot:centre");
    try expectEqual(m.Vec2{}, sprite(r, 3).pivot);
    try r.click("pivot:right");
    try expectEqual(m.Vec2{ .x = 32, .y = 0 }, sprite(r, 3).pivot);
}

const graph_text: [:0]const u8 =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }, .{ .name = "spare" } },
    \\    .passes = .{
    \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "fxaa", .kind = .{ .present = .{ .effect = "builtin:fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

test "editor: the Render Graph panel turns a target's clear on and off, sets its colour, and a graph that needs one keeps it" {
    var reg = try rg.effects.Registry.withBuiltins(alloc);
    defer reg.deinit();
    var diag: rg.schema.Diag = .{};
    const outputs = [_]m.Rect{m.Rect.r(0, 0, 1, 1)};
    var h = try rg.host.Host.init(alloc, &reg, .{ .name = "render.zon", .embedded = graph_text }, &outputs, &diag);
    defer h.deinit();
    const gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    const ctx = c.igCreateContext(null).?;
    defer c.igDestroyContext(ctx);
    const io = ig.io();
    io.*.IniFilename = null;
    io.*.LogFilename = null;
    io.*.DisplaySize = ig.v2(900, 700);
    io.*.DeltaTime = tick;
    io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
    var con: Console = .{};
    var panel: GraphPanel = .{ .console = &con };
    const Drive = struct {
        fn frame(p: *GraphPanel, gfx_: *gfx.Gfx, host: *rg.host.Host) void {
            c.igNewFrame();
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(800, 400), 0);
            if (c.igBegin("Render Graph", null, c.ImGuiWindowFlags_NoSavedSettings)) p.targetList(gfx_, host);
            c.igEnd();
            c.igEndFrame();
        }
        fn click(p: *GraphPanel, gfx_: *gfx.Gfx, host: *rg.host.Host, key: []const u8) !void {
            frame(p, gfx_, host);
            const q = p.marks.rect(key) orelse return error.TestUnexpectedResult;
            c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + q[2] * 0.5, q[1] + q[3] * 0.5);
            frame(p, gfx_, host);
            c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
            frame(p, gfx_, host);
            c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
            frame(p, gfx_, host);
            frame(p, gfx_, host);
        }
    };
    for (0..3) |_| Drive.frame(&panel, gx, &h);

    try expect(h.parsed.graph.targets[1].clear == null);
    try Drive.click(&panel, gx, &h, "clear_on:spare");
    try expectEqual([4]f32{ 0, 0, 0, 1 }, h.parsed.graph.targets[1].clear.?);
    try expect(h.dirty);
    try expect(panel.marks.rect("clear_color:spare") != null);
    try Drive.click(&panel, gx, &h, "clear_on:spare");
    try expect(h.parsed.graph.targets[1].clear == null);

    try Drive.click(&panel, gx, &h, "clear_on:scene");
    try expectEqual([4]f32{ 0, 0, 0, 1 }, h.parsed.graph.targets[0].clear.?);
    try expect(std.mem.find(u8, std.mem.sliceTo(&panel.toast, 0), "clear") != null);

    try expect(panel.setTargetClear(.{ .h = &h, .target = 0, .clear = .{ 0.25, 0.5, 0.75, 1 } }));
    const text = try h.graphText(alloc);
    defer alloc.free(text);
    try expect(std.mem.find(u8, text, ".clear = .{ 0.25, 0.5, 0.75, 1 }") != null);
}

test "editor: Step runs one tick of a paused game and the speed box scales the time that passes" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.toolbar = true;
    const ed = r.ed;
    r.settle();
    var pace = Editor.hookPace(ed);
    try expect(!pace.running and !pace.step);

    try ed.doc.play();
    r.settle();
    pace = Editor.hookPace(ed);
    try expect(pace.running);
    try expectEqual(@as(f64, 1), pace.scale);

    try r.clickIn(&r.ed.menu_marks, "step");
    try expect(!Editor.hookPace(ed).step);

    ed.time_scale = 0.5;
    pace = Editor.hookPace(ed);
    try expectEqual(@as(f64, 0.5), pace.scale);
    try expect(r.ed.menu_marks.rect("time_scale") != null);

    ed.doc.setPaused(.{ .paused = true });
    r.settle();
    pace = Editor.hookPace(ed);
    try expect(!pace.running and !pace.step);
    try r.clickIn(&r.ed.menu_marks, "step");
    pace = Editor.hookPace(ed);
    try expect(!pace.running and pace.step);
    pace = Editor.hookPace(ed);
    try expect(!pace.step);

    ed.doc.stop();
    r.settle();
    try expect(r.ed.menu_marks.rect("step") == null);
    try expect(!Editor.hookPace(ed).step);
}

test "editor: + Entity puts the new entity where the Scene view looks" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.ed.viewport.cam.center = .{ .x = 123, .y = -45 };
    r.clickAt(r.ed.hierarchy.add_entity.x, r.ed.hierarchy.add_entity.y);
    const sid = r.ed.doc.primary().?;
    try expect(sid > 5);
    try expectEqual(m.Vec2{ .x = 123, .y = -45 }, posOf(r, sid));
}

test "editor: a scene opens framed, Home frames all again, and the zoom readout has a backing" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.scene_view = true;
    r.settle();
    const ed = r.ed;
    const view = m.Vec2{ .x = ed.viewport.scene.size.x, .y = ed.viewport.scene.size.y };
    try expect(view.x > 100);
    for ([_]u32{ 1, 3, 4, 5 }) |sid| try expect(inView(ed.viewport.cam, view, posOf(r, sid)));
    try expect(ed.viewport.readout.w > 40 and ed.viewport.readout.h > 8);

    ed.viewport.cam = .{ .center = .{ .x = -9000, .y = 9000 }, .zoom = 3 };
    r.press(c.ImGuiKey_Home);
    focus.finish(&ed.viewport.cam, &ed.viewport.cam_move);
    for ([_]u32{ 1, 3, 4, 5 }) |sid| try expect(inView(ed.viewport.cam, view, posOf(r, sid)));
}

test "editor: a scene opens with every entity's outline inside the docked Scene view of the first-run layout, at two window sizes" {
    for ([_]m.Vec2{ .{ .x = 1920, .y = 1400 }, .{ .x = 1600, .y = 900 } }) |window| {
        const r = try Rig.open(scene_text);
        defer r.close();
        c.igDestroyContext(r.ctx);
        r.newContext();
        ig.io().*.DisplaySize = ig.v2(window.x, window.y);
        r.docked = true;
        for (0..12) |_| r.frame();
        const ed = r.ed;
        const view = m.Vec2{ .x = ed.viewport.scene.size.x, .y = ed.viewport.scene.size.y };
        try expect(view.x > 100 and view.x < window.x * 0.75);
        var outlines: usize = 0;
        for (ed.items.items) |it| {
            for (ed.doc.shapesOf(it.e).slice()) |s| {
                const b = s.bounds();
                try expect(inView(ed.viewport.cam, view, b.pos));
                try expect(inView(ed.viewport.cam, view, b.end()));
                outlines += 1;
            }
        }
        try expect(outlines >= 2);
    }
}

test "editor: a new scene tab starts with its origin in view, whatever the tab before showed" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.scene_view = true;
    r.settle();
    const ed = r.ed;
    ed.viewport.cam = .{ .center = .{ .x = 4000, .y = 300 }, .zoom = 2 };
    ed.tabs.newScene(ed);
    r.settle();
    r.settle();
    const view = m.Vec2{ .x = ed.viewport.scene.size.x, .y = ed.viewport.scene.size.y };
    try expect(inView(ed.viewport.cam, view, .{}));
    try expectEqual(m.Vec2{}, ed.viewport.cam.center);
}

test "editor: the bottom dock opens on Assets, not on the Animation Graph Editor" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.docked = true;
    for (0..12) |_| r.frame();
    try expect(r.ed.assets.marks.rect("refresh") != null);
    const drawn = r.ed.anim_editor.shown.draws;
    r.frame();
    try expectEqual(drawn, r.ed.anim_editor.shown.draws);
}

test "editor: a drag that starts 4 px below the bottom dock's line resizes the dock and tears no tab out" {
    const r = try Rig.open(scene_text);
    defer r.close();
    Editor.styleUp();
    r.docked = true;
    for (0..12) |_| r.frame();
    const before = try r.assetsWindow();
    try expect(before.docked);
    const line_width = 2;
    const x = before.left + 30;
    const y = before.top - c.igGetStyle().*.DockingSeparatorSize + line_width + 4;
    c.ImGuiIO_AddMousePosEvent(ig.io(), x, y);
    r.settle();
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
    r.settle();
    for (1..11) |step| {
        c.ImGuiIO_AddMousePosEvent(ig.io(), x, y + 6 * @as(f32, @floatFromInt(step)));
        r.frame();
    }
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
    const after = try r.assetsWindow();
    try expect(after.docked);
    try expectEqual(before.top + 60, after.top);
    try expectEqual(before.height - 60, after.height);
}

test "editor: Save as lists folders, warns before overwriting and says when it changes a name" {
    const r = try Rig.open(scene_text);
    defer r.close();
    const ed = r.ed;
    try r.scratch.write("scenes/other.scene", empty_scene);
    try r.scratch.write("prefabs/box.scene", empty_scene);

    ed.askPath(.save_as, 0);
    r.settle();
    try expect(ed.menu_marks.rect("save_folder:scenes") != null);
    try expect(ed.menu_marks.rect("save_folder:prefabs") != null);
    try expect(ed.menu_marks.rect("save_overwrite") == null);

    try r.clickIn(&ed.menu_marks, "save_folder:prefabs");
    try std.testing.expectEqualStrings("prefabs/t.scene", std.mem.sliceTo(&ed.path_buf, 0));

    r.typeInto("scenes/other.scene");
    try expect(ed.menu_marks.rect("save_overwrite") != null);

    r.typeInto("scenes/fresh");
    try expect(ed.menu_marks.rect("save_overwrite") == null);
    try expect(ed.menu_marks.rect("save_added") != null);
    try r.clickIn(&ed.menu_marks, "save_ok");
    const written = try r.scratch.read("scenes/fresh.scene");
    fileio.alloc.free(written);
    try std.testing.expectEqualStrings("scenes/fresh.scene", ed.doc.activePath());
}

test "editor: Save selection as scene names the file after the entity and says what it changed" {
    const r = try Rig.open(scene_text);
    defer r.close();
    const ed = r.ed;
    r.select(5);
    ed.askPath(.save_selection, 5);
    r.settle();
    try std.testing.expectEqualStrings("prefabs/crystal_wall.scene", std.mem.sliceTo(&ed.path_buf, 0));
    const note = std.mem.sliceTo(&ed.save_as_rename_note, 0);
    try expect(std.mem.find(u8, note, "crystal-wall") != null and std.mem.find(u8, note, "crystal_wall") != null);

    r.select(1);
    ed.askPath(.save_selection, 1);
    r.settle();
    try expectEqual(@as(usize, 0), std.mem.sliceTo(&ed.save_as_rename_note, 0).len);
}

test "editor: an id that was used is not given again after a delete, a save and a reload" {
    const r = try Rig.open(scene_text);
    defer r.close();
    const doc = &r.ed.doc;
    try doc.deleteEntities(&.{5});
    const made = try doc.createEntity(.{ .name = "new" });
    try expectEqual(@as(u32, 6), made);

    try doc.deleteEntities(&.{made});
    const text = try doc.sceneBytes();
    defer alloc.free(text);
    try expect(std.mem.find(u8, text, ".next_id = 7,") != null);

    try doc.rebuild();
    try expectEqual(@as(u32, 7), doc.refs().loaded.next_id);
    try expectEqual(@as(u32, 7), try doc.createEntity(.{ .name = "again" }));
}

fn savedValue(layout: []const u8, title: []const u8, key: []const u8) ?[]const u8 {
    var hb: [96]u8 = undefined;
    const header = ig.labelf(&hb, "[Window][{s}]\n", .{title});
    const start = (std.mem.find(u8, layout, header) orelse return null) + header.len;
    const section = layout[start .. std.mem.findPos(u8, layout, start, "\n\n") orelse layout.len];
    var lines = std.mem.splitScalar(u8, section, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len and std.mem.startsWith(u8, line, key) and line[key.len] == '=') return line[key.len + 1 ..];
    }
    return null;
}

fn savedNode(layout: []const u8, panel: Editor.Panel) ![]const u8 {
    const dock = savedValue(layout, panel.title(), "DockId") orelse {
        log.err("the saved layout has no dock for {s}\n", .{panel.title()});
        return error.TestUnexpectedResult;
    };
    return dock[0 .. std.mem.findScalar(u8, dock, ',') orelse dock.len];
}

test "editor: View > Reset layout docks every panel where the first run put it, a torn-out one too, and a restart loads that layout unchanged" {
    const r = try Rig.open(scene_text);
    defer r.close();
    r.docked = true;
    for (0..12) |_| r.frame();
    const first = try r.layoutText();
    defer alloc.free(first);
    const panels = std.enums.values(Editor.Panel);
    for (panels) |p| {
        for (panels) |q| {
            if (p.home() == q.home()) try std.testing.expectEqualStrings(try savedNode(first, p), try savedNode(first, q));
        }
    }
    try expect(!std.mem.eql(u8, try savedNode(first, .hierarchy), try savedNode(first, .inspector)));
    try expect(!std.mem.eql(u8, try savedNode(first, .scene), try savedNode(first, .console)));

    var at = std.mem.splitScalar(u8, savedValue(first, "Assets", "Pos").?, ',');
    const tab = m.Vec2{ .x = try std.fmt.parseFloat(f32, at.next().?) + 30, .y = try std.fmt.parseFloat(f32, at.next().?) + 8 };
    r.tearOut(.{ .tab = tab, .drop = tab.add(.{ .x = 20, .y = 150 }) });
    r.tearOut(.{ .tab = tab, .drop = tab.add(.{ .x = 20, .y = -300 }) });
    const torn = try r.layoutText();
    defer alloc.free(torn);
    try expectEqual(@as(?[]const u8, null), savedValue(torn, "Assets", "DockId"));
    try expectEqual(@as(?[]const u8, null), savedValue(torn, "Console", "DockId"));

    try r.clickIn(&r.ed.menu_marks, "View");
    try r.clickIn(&r.ed.menu_marks, "Reset layout");
    const reset = try r.layoutText();
    defer alloc.free(reset);
    for (panels) |p| {
        for (panels) |q| try expectEqual(std.mem.eql(u8, try savedNode(first, p), try savedNode(first, q)), std.mem.eql(u8, try savedNode(reset, p), try savedNode(reset, q)));
        inline for (.{ "Pos", "Size" }) |key| {
            const was = savedValue(first, p.title(), key);
            const now = savedValue(reset, p.title(), key);
            try expectEqual(was == null, now == null);
            if (was) |w| try std.testing.expectEqualStrings(w, now.?);
        }
    }

    c.igDestroyContext(r.ctx);
    r.newContext();
    c.igLoadIniSettingsFromMemory(reset.ptr, reset.len);
    for (0..12) |_| r.frame();
    const restarted = try r.layoutText();
    defer alloc.free(restarted);
    for (panels) |p| {
        inline for (.{ "DockId", "Pos", "Size" }) |key| {
            const was = savedValue(reset, p.title(), key);
            const now = savedValue(restarted, p.title(), key);
            try expectEqual(was == null, now == null);
            if (was) |w| try std.testing.expectEqualStrings(w, now.?);
        }
    }
}
