const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const profile = @import("../profile.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const tilemap2d = @import("../tilemap2d.zig");
const tr = @import("../transform.zig");
const ui = @import("../ui/ui.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const focus = @import("focus.zig");
const gizmo = if (profile.has3d) @import("gizmo.zig") else struct {};
const host_mod = @import("host.zig");
const tests3d = if (profile.has3d) @import("tests3d.zig") else struct {};

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Vec2 = m.Vec2;
const ImVec2 = ig.ImVec2;

pub const scene_path = "scenes/sel.scene";

pub const Lamp = struct {
    energy: f32 = 1,
    on: bool = true,
};

pub const Style = struct {
    sprite: []const u8 = "",
    gain: f32 = 1,
};

pub const Door = struct {
    pub const scene_hints = .{ .next = .{ .asset = .scene }, .chime = .{ .asset = .sound } };
    next: []const u8 = "",
    chime: []const u8 = "",
};

pub const Layer = enum { world, player };

pub const Wire = struct {
    to: ecs.Entity = ecs.Entity.null_entity,
};

pub const a_id = 1;
pub const b_id = 2;
pub const c_id = 3;
pub const d_id = 4;
pub const kid_id = 5;

pub const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "a", .components = .{ .Transform2D = .{}, .Lamp = .{ .energy = 1 } } },
    \\        .{ .id = 2, .name = "b", .components = .{ .Transform2D = .{ .pos = .{ 40, 0 } }, .Lamp = .{ .energy = 2 } } },
    \\        .{ .id = 3, .name = "c", .components = .{ .Transform2D = .{ .pos = .{ 80, 0 } }, .Lamp = .{ .energy = 3 } } },
    \\        .{ .id = 4, .name = "d", .components = .{ .Transform2D = .{ .pos = .{ 0, 60 } } } },
    \\        .{ .id = 5, .name = "kid", .components = .{ .Transform2D = .{ .pos = .{ 10, 10 } }, .ChildOf = .{ .parent = 1 } } },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: ecs.World,
    shapes: debug.Shapes = .{},
    link: ecs.RunLink = .{ .gpa = alloc },
    disk: scene.DiskSource = .{ .root = "" },
    files: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    styles: scene.Store(Style),
    data_sets: [1]scene.DataSet,
    spawn: ?*const fn (w: *ecs.World) void,

    pub fn editorData(g: *Game) []const scene.DataSet {
        return &g.data_sets;
    }

    fn load(g: *Game, text: []const u8) !void {
        g.link.debug = &g.shapes;
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        tr.install2D(&g.world);
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_path, z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
        if (g.spawn) |spawn| spawn(&g.world);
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

const scene_window = [4]f32{ 0, 24, 600, 500 };
const hierarchy_window = [4]f32{ 600, 24, 300, 500 };
const inspector_window = [4]f32{ 900, 24, 600, 800 };
const assets_window = [4]f32{ 0, 524, 900, 376 };
const palette_window = [4]f32{ 1500, 24, 600, 376 };

pub const Rig = struct {
    scratch: test_scratch.Scratch,
    game: *Game,
    gx: *gfx.Gfx,
    run_assets: *RunAssets,
    ed: *Editor,
    ctx: *c.ImGuiContext,

    pub fn open() !*Rig {
        return openWith(.{});
    }

    pub fn openWith(o: struct { text: []const u8 = scene_text, files: []const [2][]const u8 = &.{}, textures_without_file: []const struct { path: []const u8, image: gfx.Texture } = &.{}, spawn: ?*const fn (w: *ecs.World) void = null }) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.scratch = try test_scratch.Scratch.init();
        errdefer r.scratch.deinit();
        for (o.files) |f| try r.scratch.write(f[0], f[1]);
        r.run_assets = try RunAssets.create(.{ .gpa = alloc });
        var root_buf: [1024]u8 = undefined;
        if (o.files.len > 0) r.run_assets.files.setRoot(try r.scratch.pathOf(&root_buf, "assets"));
        for (o.textures_without_file) |t| r.run_assets.registerTexture(t.path, t.image);
        r.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.game = try alloc.create(Game);
        r.game.shapes = .{};
        r.game.spawn = o.spawn;
        r.game.reg = scene.Registry.init(.{ tr.Transform2D, tr.ChildOf, Lamp, Wire, Door, sprite2d.Sprite2D, tilemap2d.TileMap2D, ui.UiNode, ui.Label, ui.Container, ui.Button, physics2d.Layers(Layer).Collider2D });
        r.game.link = .{ .gpa = alloc, .gfx = r.gx, .assets = r.run_assets };
        r.game.disk = .{ .root = r.scratch.path() };
        r.game.files = .{ .first = scene.Source.none, .second = r.game.disk.source() };
        r.game.styles = .init(alloc, r.game.disk.source());
        r.game.data_sets = .{r.game.styles.dataSet("style", ".style")};
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source() });
        try r.game.load(o.text);
        r.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, r.game), .scene_path = scene_path, .source_dir = r.scratch.path() }, .gfx = r.gx, .assets = r.run_assets });
        r.ed.dpi_override = 1;
        r.ed.doc = doc_mod.Doc.init(alloc, r.ed.opts.boundHost(), .{ .scene_path = scene_path, .source_dir = r.scratch.path(), .console = &r.ed.console });
        r.ed.viewport.cam = .{ .center = .{ .x = 40, .y = 30 }, .zoom = 2 };
        r.ed.viewport.cam_placed = true;
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(2100, 900);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        r.ed.assets.scan(r.ed);
        r.settle();
        return r;
    }

    pub fn close(r: *Rig) void {
        c.igDestroyContext(r.ctx);
        r.ed.doc.deinit();
        r.ed.assets.deinit(alloc);
        r.ed.items.deinit(alloc);
        r.ed.tabs.deinit(alloc);
        r.game.loaded.deinit();
        r.game.world.deinit();
        r.game.link.deinit();
        r.game.shapes.deinit();
        r.game.prefabs.deinit();
        r.game.styles.deinit();
        r.gx.destroy();
        alloc.destroy(r.game);
        r.ed.destroy();
        r.run_assets.destroy();
        r.scratch.deinit();
        alloc.destroy(r);
    }

    pub fn frame(r: *Rig) void {
        const ed = r.ed;
        r.game.shapes.frameDone();
        c.igNewFrame();
        if (ed.doc.mode == .edit) tr.propagate2D(ed.doc.world());
        ed.closeIdleEdit();
        ed.doc.updateEdit(1.0 / 60.0) catch |err| @panic(@errorName(err));
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.is3d = false;
        ed.shortcuts();
        ed.mainMenu();
        inline for (.{ scene_window, hierarchy_window, inspector_window, assets_window }, 0..) |at, i| {
            c.igSetNextWindowPos(ig.v2(at[0], at[1]), 0);
            c.igSetNextWindowSize(ig.v2(at[2], at[3]), 0);
            switch (i) {
                0 => ed.viewport.sceneView(ed),
                1 => ed.hierarchy.draw(ed),
                2 => ed.inspector.draw(ed),
                else => {
                    ed.assets.sync(.{ .ed = ed, .dt = 0 });
                    ed.assets.draw(ed);
                },
            }
        }
        if (ed.panelOpen(.tile_palette)) {
            c.igSetNextWindowPos(ig.v2(palette_window[0], palette_window[1]), 0);
            c.igSetNextWindowSize(ig.v2(palette_window[2], palette_window[3]), 0);
            ed.tile_paint.draw(ed);
        }
        c.igEndFrame();
    }

    pub fn settle(r: *Rig) void {
        for (0..3) |_| r.frame();
    }

    pub fn mouseTo(r: *Rig, p: ImVec2) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), p.x, p.y);
        r.settle();
    }

    pub fn button(r: *Rig, o: struct { down: bool, right: bool = false }) void {
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), if (o.right) c.ImGuiMouseButton_Right else c.ImGuiMouseButton_Left, o.down);
        r.settle();
    }

    pub fn key(r: *Rig, o: struct { k: c.ImGuiKey, down: bool }) void {
        c.ImGuiIO_AddKeyEvent(ig.io(), o.k, o.down);
        r.settle();
    }

    pub fn click(r: *Rig, p: ImVec2) void {
        r.mouseTo(p);
        r.button(.{ .down = true });
        r.button(.{ .down = false });
    }

    pub fn rightClick(r: *Rig, p: ImVec2) void {
        r.mouseTo(p);
        r.button(.{ .down = true, .right = true });
        r.button(.{ .down = false, .right = true });
    }

    pub fn clickWith(r: *Rig, mod: c.ImGuiKey, p: ImVec2) void {
        r.key(.{ .k = mod, .down = true });
        r.click(p);
        r.key(.{ .k = mod, .down = false });
    }

    pub fn drag(r: *Rig, from: ImVec2, to: ImVec2) void {
        r.mouseTo(from);
        r.button(.{ .down = true });
        const steps = 6;
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / steps;
            r.mouseTo(.{ .x = from.x + (to.x - from.x) * t, .y = from.y + (to.y - from.y) * t });
        }
        r.button(.{ .down = false });
    }

    pub fn typeText(r: *Rig, chars: [:0]const u8) void {
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
    }

    pub fn press(r: *Rig, k: c.ImGuiKey) void {
        r.key(.{ .k = k, .down = true });
        r.key(.{ .k = k, .down = false });
    }

    pub fn chord(r: *Rig, k: c.ImGuiKey) void {
        r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
        r.press(k);
        r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    }

    pub fn clickMenu(r: *Rig, entry: []const u8) !void {
        r.settle();
        const q = r.ed.menu_marks.rect(entry) orelse {
            log.err("the menus drew no entry called '{s}'\n", .{entry});
            return error.TestUnexpectedResult;
        };
        r.click(.{ .x = q[0] + @min(q[2] * 0.5, 12), .y = q[1] + q[3] * 0.5 });
    }

    pub fn onScreen(r: *Rig, at: Vec2) ImVec2 {
        return r.ed.viewport.scene.toScreen(r.ed.viewport.cam, at);
    }

    pub fn row(r: *Rig, sid: u32) !ImVec2 {
        r.settle();
        return r.ed.hierarchy.rowOf(sid) orelse {
            log.err("the Hierarchy drew no row for #{d}\n", .{sid});
            return error.TestUnexpectedResult;
        };
    }

    pub fn marked(r: *Rig, mark: []const u8) bool {
        r.settle();
        return r.ed.inspector.marks.rect(mark) != null;
    }

    pub fn pos(r: *Rig, sid: u32) Vec2 {
        return r.ed.doc.world().get(tr.Transform2D, r.ed.doc.entity(sid).?).?.pos;
    }

    pub fn worldPos(r: *Rig, sid: u32) Vec2 {
        return tr.computeWorld2D(r.ed.doc.world(), r.ed.doc.entity(sid).?).?.pos;
    }

    pub fn lamp(r: *Rig, sid: u32) Lamp {
        return r.ed.doc.world().get(Lamp, r.ed.doc.entity(sid).?).?.*;
    }

    pub fn parentId(r: *Rig, sid: u32) ?u32 {
        const doc = &r.ed.doc;
        return doc.sidOf(doc.parentOf(doc.entity(sid).?) orelse return null);
    }

    pub fn newest(r: *Rig, name: []const u8) ?u32 {
        var found: ?u32 = null;
        var q = r.ed.doc.world().query(.{ scene.Name, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(scene.Name), ch.slice(scene.SceneId)) |n, s| {
                if (std.mem.eql(u8, n.str, name) and s.id >= (found orelse 0)) found = s.id;
            }
        }
        return found;
    }

    pub fn consoleHas(r: *Rig, text: []const u8) bool {
        const con = &r.ed.console;
        for (0..con.len()) |i| {
            if (std.mem.find(u8, con.at(i).slice(), text) != null) return true;
        }
        return false;
    }

    pub fn expectSelection(r: *Rig, want: []const u32) !void {
        try std.testing.expectEqualSlices(u32, want, r.ed.doc.selection.items);
    }

    pub fn expectPos(r: *Rig, sid: u32, want: Vec2) !void {
        const got = r.pos(sid);
        if (got.dist(want) < 1e-3) return;
        log.err("#{d} is at {d},{d}, want {d},{d}\n", .{ sid, got.x, got.y, want.x, want.y });
        return error.TestUnexpectedResult;
    }
};

test "editor: in the Hierarchy a Ctrl click adds a row to the selection or takes it out, a Shift click selects the rows between, and Select all takes every entity" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    r.click(try r.row(b_id));
    try r.expectSelection(&.{b_id});
    r.clickWith(c.ImGuiMod_Ctrl, try r.row(d_id));
    try r.expectSelection(&.{ b_id, d_id });
    try expectEqual(@as(?u32, d_id), doc.primary());
    r.clickWith(c.ImGuiMod_Ctrl, try r.row(b_id));
    try r.expectSelection(&.{d_id});

    r.click(try r.row(a_id));
    r.clickWith(c.ImGuiMod_Shift, try r.row(c_id));
    try r.expectSelection(&.{ a_id, kid_id, b_id, c_id });
    r.clickWith(c.ImGuiMod_Shift, try r.row(a_id));
    try r.expectSelection(&.{ kid_id, b_id, c_id, a_id });

    r.click(try r.row(d_id));
    r.chord(c.ImGuiKey_A);
    try r.expectSelection(&.{ a_id, b_id, c_id, kid_id, d_id });

    r.click(try r.row(b_id));
    try r.expectSelection(&.{b_id});
    try r.clickMenu("Edit");
    try r.clickMenu("Select all");
    try r.expectSelection(&.{ a_id, c_id, d_id, kid_id, b_id });
    try expect(!doc.canUndo());
}

test "editor: a box dragged in the 2D Scene view selects what it touches, with Shift it adds to the selection, and a Shift click toggles one entity" {
    const r = try Rig.open();
    defer r.close();

    r.drag(r.onScreen(.{ .x = -10, .y = -10 }), r.onScreen(.{ .x = 50, .y = 5 }));
    try r.expectSelection(&.{ a_id, b_id });

    r.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    r.drag(r.onScreen(.{ .x = -10, .y = 50 }), r.onScreen(.{ .x = 10, .y = 70 }));
    r.key(.{ .k = c.ImGuiMod_Shift, .down = false });
    try r.expectSelection(&.{ a_id, b_id, d_id });

    r.clickWith(c.ImGuiMod_Shift, r.onScreen(.{ .x = 40, .y = 0 }));
    try r.expectSelection(&.{ a_id, d_id });
    r.clickWith(c.ImGuiMod_Shift, r.onScreen(.{ .x = 80, .y = 0 }));
    try r.expectSelection(&.{ a_id, d_id, c_id });

    r.click(r.onScreen(.{ .x = 60, .y = 40 }));
    try r.expectSelection(&.{});
    try expect(!r.ed.doc.canUndo());
}

test "editor: dragging one of several selected entities in the 2D Scene view moves them all by the same amount as one undo step, and a child moves with its parent" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ kid_id, a_id, b_id } });

    r.drag(r.onScreen(.{ .x = 40, .y = 0 }), r.onScreen(.{ .x = 60, .y = 10 }));
    try r.expectPos(a_id, .{ .x = 20, .y = 10 });
    try r.expectPos(b_id, .{ .x = 60, .y = 10 });
    try r.expectPos(kid_id, .{ .x = 10, .y = 10 });
    try expect(r.worldPos(kid_id).dist(.{ .x = 30, .y = 20 }) < 1e-3);
    try r.expectPos(c_id, .{ .x = 80, .y = 0 });
    try r.expectSelection(&.{ kid_id, a_id, b_id });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    try doc.undo();
    try r.expectPos(a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(b_id, .{ .x = 40, .y = 0 });
    try expect(!doc.canUndo());

    try doc.selectMany(.{ .ids = &.{ a_id, b_id } });
    r.click(r.onScreen(.{ .x = 40, .y = 0 }));
    try r.expectSelection(&.{b_id});
}

test "editor: Delete, Duplicate and a drag onto a Hierarchy row act on every selected entity, each as one undo step that brings the selection back" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    try doc.selectMany(.{ .ids = &.{ b_id, c_id } });
    r.press(c.ImGuiKey_Delete);
    try expect(doc.entity(b_id) == null and doc.entity(c_id) == null);
    try r.expectSelection(&.{});
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expect(doc.entity(b_id) != null and doc.entity(c_id) != null);
    try r.expectSelection(&.{ b_id, c_id });

    r.chord(c.ImGuiKey_D);
    try expectEqual(@as(usize, 7), r.ed.items.items.len);
    try expectEqual(@as(usize, 2), doc.selection.items.len);
    const b_copy = doc.selection.items[0];
    const c_copy = doc.selection.items[1];
    try expect(b_copy != b_id and c_copy != c_id);
    try r.expectPos(b_copy, .{ .x = 56, .y = 16 });
    try r.expectPos(c_copy, .{ .x = 96, .y = 16 });
    try expectEqual(@as(f32, 3), r.lamp(c_copy).energy);
    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try r.expectSelection(&.{ b_id, c_id });

    r.drag(try r.row(b_id), try r.row(d_id));
    try expectEqual(@as(?u32, d_id), r.parentId(b_id));
    try expectEqual(@as(?u32, d_id), r.parentId(c_id));
    try expect(r.worldPos(b_id).dist(.{ .x = 40, .y = 0 }) < 1e-3);
    try expect(r.worldPos(c_id).dist(.{ .x = 80, .y = 0 }) < 1e-3);
    try r.expectSelection(&.{ b_id, c_id });
    try doc.undo();
    try expectEqual(@as(?u32, null), r.parentId(b_id));
    try expectEqual(@as(?u32, null), r.parentId(c_id));
    try expect(!doc.canUndo());
}

test "editor: with several entities selected the Inspector shows the components they all have and marks a field whose values differ, and an edit reaches every one of them as one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    try doc.selectMany(.{ .ids = &.{ a_id, b_id } });
    try expect(r.marked("many"));
    try expect(r.marked("mixed:Lamp.energy"));
    try expect(!r.marked("mixed:Lamp.on"));

    try doc.selectMany(.{ .ids = &.{ b_id, d_id } });
    try expect(r.marked("label:Transform2D.pos"));
    try expect(!r.marked("label:Lamp.energy"));

    try doc.selectMany(.{ .ids = &.{ a_id, c_id, b_id } });
    r.settle();
    const box = r.ed.inspector.marks.rect("value:Lamp.on") orelse return error.TestUnexpectedResult;
    r.click(.{ .x = box[0] + 8, .y = box[1] + box[3] * 0.5 });
    for ([_]u32{ a_id, b_id, c_id }) |sid| try expect(!r.lamp(sid).on);
    try expectEqual(@as(f32, 1), r.lamp(a_id).energy);
    try expectEqual(@as(f32, 3), r.lamp(c_id).energy);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    for ([_]u32{ a_id, b_id, c_id }) |sid| try expect(r.lamp(sid).on);
    try r.expectSelection(&.{ a_id, c_id, b_id });

    try doc.selectMany(.{ .ids = &.{ d_id, b_id } });
    const entry = doc.entryIndex("Transform2D").?;
    const before = try doc.takeBefore(doc.entity(b_id).?, entry);
    defer doc.freeBytes(before);
    doc.world().get(tr.Transform2D, doc.entity(b_id).?).?.pos.x = 99;
    try doc.commitSelection(.{ .entry = entry, .before = before, .merge = false, .label = "Edit Transform2D" });
    try doc.closeEdit();
    try r.expectPos(b_id, .{ .x = 99, .y = 0 });
    try r.expectPos(d_id, .{ .x = 99, .y = 60 });
    try doc.undo();
    try r.expectPos(d_id, .{ .x = 0, .y = 60 });
}

test "editor: a box dragged in the 3D Scene view selects the entities inside it, and the gizmo moves every selected entity by the same amount as one undo step" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text });
    defer h.deinit();
    const doc = &h.ed.doc;
    const box_a = h.sid("box a");
    const lamp_id = h.sid("lamp");
    const zone = h.sid("zone");

    h.wideCamera();
    const p = h.screen(h.world(lamp_id).pos);
    const q = h.screen(h.world(zone).pos);
    const from = ImVec2{ .x = @min(p.x, q.x) - 25, .y = @min(p.y, q.y) - 25 };
    const to = ImVec2{ .x = @max(p.x, q.x) + 25, .y = @max(p.y, q.y) + 25 };
    h.mouseTo(from);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(from, to, 6);
    h.button(.{ .b = 0, .down = false });
    try std.testing.expectEqualSlices(u32, &.{ lamp_id, zone }, doc.selection.items);

    h.placeCamera();
    try doc.selectMany(.{ .ids = &.{ lamp_id, box_a } });
    h.settle();
    const a_before = h.local(box_a).pos;
    const lamp_before = h.local(lamp_id).pos;
    const steps_before = doc.undo_stack.items.len;
    try tests3d.dragAxis(h, box_a, m3.Vec3.right, 70);
    const moved = h.local(box_a).pos.sub(a_before);
    try expect(moved.x > 0.3);
    try tests3d.expectNear(moved.x, h.local(lamp_id).pos.x - lamp_before.x, 1e-4);
    try tests3d.expectNear(lamp_before.y, h.local(lamp_id).pos.y, 1e-4);
    try expectEqual(steps_before + 1, doc.undo_stack.items.len);
    try doc.undo();
    try tests3d.expectNear(a_before.x, h.local(box_a).pos.x, 0);
    try tests3d.expectNear(lamp_before.x, h.local(lamp_id).pos.x, 0);
    try std.testing.expectEqualSlices(u32, &.{ lamp_id, box_a }, doc.selection.items);
}

test "editor: the rotate gizmo turns every selected entity around the primary as one undo step" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text });
    defer h.deinit();
    const doc = &h.ed.doc;
    const box_a = h.sid("box a");
    const lamp_id = h.sid("lamp");
    h.placeCamera();
    try doc.selectMany(.{ .ids = &.{ lamp_id, box_a } });
    h.ed.scene_tool = .rotate;
    h.settle();
    const pivot = h.local(box_a).pos;
    const lamp_before = h.local(lamp_id);
    const steps_before = doc.undo_stack.items.len;

    const o = h.screen(pivot);
    var grab: ?ImVec2 = null;
    var ang: f32 = 0;
    search: while (ang < std.math.tau) : (ang += 0.3) {
        var ring: f32 = 40;
        while (ring < 70) : (ring += 3) {
            const at = ImVec2{ .x = o.x + @cos(ang) * ring, .y = o.y + @sin(ang) * ring };
            h.mouseTo(at);
            if (gizmo.isOver()) {
                grab = at;
                break :search;
            }
        }
    }
    const g = grab orelse return error.NoGizmoHandle;
    h.button(.{ .b = 0, .down = true });
    const rad = @sqrt((g.x - o.x) * (g.x - o.x) + (g.y - o.y) * (g.y - o.y));
    const a0 = std.math.atan2(g.y - o.y, g.x - o.x);
    for (1..7) |i| {
        const t = a0 + 0.25 * @as(f32, @floatFromInt(i));
        h.mouseTo(.{ .x = o.x + @cos(t) * rad, .y = o.y + @sin(t) * rad });
    }
    h.button(.{ .b = 0, .down = false });

    const turn = h.local(box_a).rot;
    try expect(@abs(turn.w) < 0.9999);
    try expect(h.local(box_a).pos.sub(pivot).length() < 1e-5);
    const lamp_now = h.local(lamp_id);
    try expect(lamp_now.pos.sub(pivot.add(turn.rotate(lamp_before.pos.sub(pivot)))).length() < 1e-3);
    try expect(lamp_now.pos.sub(lamp_before.pos).length() > 0.1);
    try expect(@abs(lamp_now.rot.dot(turn.mul(lamp_before.rot))) > 0.9999);
    try expectEqual(steps_before + 1, doc.undo_stack.items.len);
    try doc.undo();
    try expect(h.local(lamp_id).pos.sub(lamp_before.pos).length() == 0);
    try expect(h.local(box_a).rot.approx(.{}, 0));
}

test "editor: Frame selection shows every selected entity, in the 2D and the 3D Scene view" {
    const r = try Rig.open();
    defer r.close();
    try r.ed.doc.selectMany(.{ .ids = &.{ c_id, d_id } });
    r.ed.viewport.cam = .{ .center = .{ .x = 900, .y = 900 }, .zoom = 30 };
    r.press(c.ImGuiKey_F);
    focus.finish(&r.ed.viewport.cam, &r.ed.viewport.cam_move);
    r.settle();
    try expect(r.ed.viewport.cam.center.dist(.{ .x = 40, .y = 30 }) < 1e-3);
    const view = r.ed.viewport.scene;
    for ([_]Vec2{ .{ .x = 80, .y = 0 }, .{ .x = 0, .y = 60 } }) |at| {
        const p = r.onScreen(at);
        try expect(p.x > view.pos.x and p.x < view.pos.x + view.size.x and p.y > view.pos.y and p.y < view.pos.y + view.size.y);
    }

    if (comptime !profile.has3d) return;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text });
    defer h.deinit();
    h.placeCamera();
    const lamp_id = h.sid("lamp");
    const pivot = h.sid("pivot");
    try h.ed.doc.selectMany(.{ .ids = &.{ lamp_id, pivot } });
    h.settle();
    h.ed.viewport.frameSelected(h.ed);
    h.ed.view3d.cam_move.finish(&h.ed.view3d.cam);
    h.settle();
    const view3 = h.ed.viewport.scene;
    for ([_]u32{ lamp_id, pivot }) |sid| {
        const p = h.screen(h.world(sid).pos);
        try expect(p.x > view3.pos.x and p.x < view3.pos.x + view3.size.x and p.y > view3.pos.y and p.y < view3.pos.y + view3.size.y);
    }
}

test "editor: Add component in the Inspector adds to every selected entity that lacks it, and Remove component takes it from them all, each as one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ a_id, kid_id, d_id } });
    r.settle();
    r.click(r.ed.inspector.add_button);
    r.settle();
    const option = r.ed.inspector.add_option[doc.entryIndex("Lamp").?];
    try expect(option.x > 0);
    r.click(option);
    try expect(doc.world().has(Lamp, doc.entity(kid_id).?) and doc.world().has(Lamp, doc.entity(d_id).?));
    try expectEqual(@as(f32, 1), r.lamp(a_id).energy);
    try r.expectSelection(&.{ a_id, kid_id, d_id });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expect(!doc.world().has(Lamp, doc.entity(kid_id).?) and !doc.world().has(Lamp, doc.entity(d_id).?));
    try expect(doc.world().has(Lamp, doc.entity(a_id).?));

    try doc.selectMany(.{ .ids = &.{ a_id, b_id, d_id } });
    try doc.removeComponent(.{ .ids = doc.selection.items, .comp = "Lamp" });
    try expect(!doc.world().has(Lamp, doc.entity(a_id).?) and !doc.world().has(Lamp, doc.entity(b_id).?));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try std.testing.expectError(error.LacksComponent, doc.removeComponent(.{ .ids = doc.selection.items, .comp = "Lamp" }));
    try doc.undo();
    try expectEqual(@as(f32, 2), r.lamp(b_id).energy);
}

test "editor: Save selection as scene puts several selected entities under one new root in the file, where they were in the world, and one undo brings them back" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ kid_id, a_id, c_id } });
    const inst = try doc.saveSelectionAsScene(.{ .ids = doc.selection.items, .path = "prefabs/pair.scene" });
    r.settle();
    try r.expectSelection(&.{inst});
    try expect(doc.world().has(scene.PrefabLink, doc.entity(inst).?));
    try std.testing.expectEqualStrings("pair", doc.world().get(scene.Name, doc.entity(inst).?).?.str);
    try expect(doc.entity(b_id) != null and doc.entity(d_id) != null);
    var found: [3]bool = @splat(false);
    for (r.ed.items.items) |it| {
        const pc = doc.world().get(scene.PrefabChild, it.e) orelse continue;
        try expect(pc.root.eql(doc.entity(inst).?));
        const at = tr.computeWorld2D(doc.world(), it.e).?.pos;
        for ([_]Vec2{ .{ .x = 0, .y = 0 }, .{ .x = 80, .y = 0 }, .{ .x = 10, .y = 10 } }, 0..) |want, i| {
            if (at.dist(want) < 1e-3) found[i] = true;
        }
    }
    try expect(found[0] and found[1] and found[2]);
    const file = try r.scratch.read("prefabs/pair.scene");
    defer fileio.alloc.free(file);
    try expect(std.mem.find(u8, file, "\"kid\"") != null);

    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try r.expectPos(c_id, .{ .x = 80, .y = 0 });
    try expectEqual(@as(?u32, a_id), r.parentId(kid_id));
    try r.expectSelection(&.{ kid_id, a_id, c_id });
}

test "editor: Select all in a prefab tab leaves the root out" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.createDisk(tests3d.rig_scene);
    defer h.deinit();
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    const doc = &h.ed.doc;
    try expect(doc.isPrefabTab());
    try doc.selectAll();
    try expect(!doc.isSelected(doc_mod.prefab_root_id));
    try expectEqual(h.ed.items.items.len - 1, doc.selection.items.len);
}
