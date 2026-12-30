const app = @import("../app.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const runner_editor = @import("../runner_editor.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");

const alloc = std.testing.allocator;
const tick: f32 = 1.0 / 60.0;

const one_scene: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} } } }";
const two_scene: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} }, .{ .id = 2, .name = \"two\", .components = .{} } } }";
const start_project: [:0]const u8 = ".{ .version = 1, .start_scene = \"scenes/one.scene\" }\n";

const Act = enum { jump, fire };

const Game = struct {
    map: input.ActionMap(Act) = .{},
    jumps: u32 = 0,

    pub fn tick(g: *Game, ctx: *app.Ctx, _: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.jump)) g.jumps += 1;
    }
};

const Rig = struct {
    h: app.Harness(Game),
    scratch: test_scratch.Scratch,
    ed: *Editor,
    ctx: *c.ImGuiContext,

    fn open(o: struct { game_view: ?gfx.ViewPolicy = null }) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.scratch = try test_scratch.Scratch.init();
        errdefer r.scratch.deinit();
        try r.scratch.write("project.zon", start_project);
        try r.scratch.write("scenes/one.scene", one_scene);
        try r.scratch.write("scenes/two.scene", two_scene);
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
        r.ed.dpi_override = 1;
        r.ed.panels.insert(.project_settings);
        r.ed.doc = doc_mod.Doc.init(alloc, eo.host.?, .{ .scene_path = eo.scene_path, .source_dir = r.scratch.path(), .console = &r.ed.console });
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
        r.h.deinit();
        r.scratch.deinit();
        alloc.destroy(r);
    }

    fn settle(r: *Rig) void {
        const ed = r.ed;
        for (0..3) |_| {
            c.igNewFrame();
            if (!c.igIsAnyItemActive()) ed.report("edit", ed.doc.closeEdit());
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

test "editor: project: an edit in the Project Settings panel keeps the collisions of project.zon" {
    const r = try Rig.open(.{});
    defer r.close();
    try r.scratch.write("project.zon", ".{ .version = 1, .collisions = .{ .player = .{ .world, .pickup }, .enemy = .{.world} } }\n");
    r.ed.project_settings.reset();
    try r.typeIn("width", "1280");
    try r.scratch.expectFile("project.zon",
        \\.{
        \\    .version = 1,
        \\    .window = .{ .width = 1280, .height = 900 },
        \\    .view = .{ .base = .{ .w = 1280, .h = 720 }, .aspect = .expand, .scale = .fractional },
        \\    .collisions = .{
        \\        .player = .{ .world, .pickup },
        \\        .enemy = .{ .world },
        \\    },
        \\}
        \\
    );
}
