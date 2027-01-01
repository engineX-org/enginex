const anim = @import("../anim/anim.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const sprite_anim = @import("../anim/sprite_anim.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const transform = @import("../transform.zig");
const widgets = @import("widgets.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const host_mod = @import("host.zig");
const sheet_edit = @import("sheet_edit.zig");
const SheetEditor = @import("SheetEditor.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const Rect = m.Rect;
const Sprite2D = sprite2d.Sprite2D;
const SpriteAnimator2D = sprite_anim.SpriteAnimator2D;

const tick: f32 = 1.0 / 60.0;
const art_dir = "examples/sprite2d/assets";
const walk_png = "art/walk.png";
const walk_sheet = "art/walk.anim2d";
const loops_sheet = "anim/loops.anim2d";

const hero_id = 1;
const walker_id = 2;
const dome_id = 3;
const looper_id = 4;
const packed_id = 5;
const packed_sheet = "anim/packed.anim2d";
const other_scene = "scenes/other.scene";
const varier_id = 6;
const vars_sheet = "anim/vars.anim2d";
const walker_prefab = "prefabs/walker.scene";
const cycler_prefab = "prefabs/cycler.scene";

const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hero", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" } } },
    \\        .{ .id = 2, .name = "walker", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{} } },
    \\        .{ .id = 3, .name = "dome", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/dome.png" } } },
    \\        .{ .id = 4, .name = "looper", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/loops.anim2d", .clip = "cycle" } } },
    \\        .{ .id = 6, .name = "varier", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/vars.anim2d", .clip = "walk", .variant = "left" } } },
    \\        .{ .id = 5, .name = "packed", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/packed.anim2d" } } },
    \\    },
    \\}
    \\
;

const loops_text =
    \\.{
    \\    .version = 1,
    \\    .texture = "art/walk.png",
    \\    .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2 },
    \\    .clips = .{
    \\        .{ .name = "cycle", .row = 0 },
    \\        .{ .name = "bob", .frames = .{ 4, 5, 6 }, .fps = 6, .mode = .ping_pong },
    \\    },
    \\}
    \\
;

const pack_atlas =
    \\.{
    \\    .version = 1,
    \\    .image = "art/walk.png",
    \\    .frames = .{
    \\        .{ .name = "a", .rect = .{ 0, 0, 16, 16 } },
    \\        .{ .name = "b", .rect = .{ 16, 0, 16, 16 } },
    \\        .{ .name = "c", .rect = .{ 32, 0, 16, 16 } },
    \\        .{ .name = "d", .rect = .{ 48, 0, 16, 16 } },
    \\    },
    \\}
    \\
;

const packed_text =
    \\.{ .version = 1, .atlas = "anim/pack.atlas", .clips = .{ .{ .name = "walk", .names = .{ "a", "b" } } } }
    \\
;

const other_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "one", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/loops.anim2d", .clip = "cycle" } } },
    \\        .{ .id = 2, .name = "two", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/loops.anim2d", .clip = "bob" } } },
    \\        .{ .id = 3, .name = "three", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/packed.anim2d", .clip = "cycle" } } },
    \\        .{ .id = 4, .name = "inst", .prefab = "prefabs/walker.scene", .components = .{ .SpriteAnimator2D = .{ .clip = "cycle" } } },
    \\        .{ .id = 5, .name = "left", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/vars.anim2d", .clip = "walk_left" } } },
    \\        .{ .id = 6, .name = "hit", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/vars.anim2d", .clip = "walker" } } },
    \\    },
    \\}
    \\
;

const walker_text =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/loops.anim2d", .clip = "bob" } } }
    \\
;

const cycler_text =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/walk.png" }, .SpriteAnimator2D = .{ .sheet = "anim/loops.anim2d", .clip = "cycle" } } }
    \\
;

const vars_text =
    \\.{
    \\    .version = 1,
    \\    .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2 },
    \\    .clips = .{
    \\        .{ .name = "walk", .row = 0 },
    \\        .{ .name = "walk_left", .row = 0, .flip_x = true },
    \\        .{ .name = "walker", .row = 1 },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    disk: scene.DiskSource,
    files: scene.LayeredSource,
    gx: *gfx.Gfx,
    run_assets: *RunAssets,
    link: ecs.RunLink,

    fn load(g: *Game, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = g.disk.source() });
        sprite2d.install(&g.world);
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
    scratch: test_scratch.Scratch,
    game: *Game,
    ed: *Editor,
    ctx: *c.ImGuiContext,

    fn open() !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.scratch = try test_scratch.Scratch.init();
        errdefer r.scratch.deinit();
        try r.scratch.write(loops_sheet, loops_text);
        try r.scratch.write("anim/pack.atlas", pack_atlas);
        try r.scratch.write(packed_sheet, packed_text);
        try r.scratch.write(other_scene, other_text);
        try r.scratch.write(vars_sheet, vars_text);
        try r.scratch.write(walker_prefab, walker_text);
        try r.scratch.write(cycler_prefab, cycler_text);
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.reg = scene.Registry.init(.{transform.Transform2D} ++ sprite2d.components ++ anim.components);
        r.game.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.game.run_assets = try RunAssets.create(.{ .gpa = alloc });
        r.game.run_assets.files.setRoot(art_dir);
        r.game.link = .{ .gpa = alloc, .gfx = r.game.gx, .assets = r.game.run_assets };
        r.game.disk = .{ .root = r.scratch.path() };
        r.game.files = .{ .first = scene.Source.none, .second = r.game.disk.source() };
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source() });
        try r.game.load(scene_text);
        r.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, r.game), .scene_path = "scenes/t.scene", .source_dir = r.scratch.path() }, .gfx = r.game.gx, .assets = r.game.run_assets });
        r.ed.dpi_override = 1;
        r.ed.doc = doc_mod.Doc.init(alloc, r.ed.opts.boundHost(), .{ .scene_path = "scenes/t.scene", .source_dir = r.scratch.path(), .console = &r.ed.console });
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
        r.ed.sheet_editor.reset();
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
        if (!c.igIsAnyItemActive()) ed.report("edit", ed.doc.closeEdit());
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(500, 1200), 0);
        ed.inspector.draw(ed);
        c.igSetNextWindowPos(ig.v2(500, 0), 0);
        c.igSetNextWindowSize(ig.v2(1100, 700), 0);
        ed.sheet_editor.draw(ed);
        c.igSetNextWindowPos(ig.v2(500, 700), 0);
        c.igSetNextWindowSize(ig.v2(1100, 500), 0);
        ed.assets.sync(.{ .ed = ed, .dt = 0 });
        ed.assets.draw(ed);
        c.igEndFrame();
    }

    fn settle(r: *Rig) void {
        for (0..3) |_| r.frame();
    }

    fn frames(r: *Rig, n: usize) void {
        for (0..n) |_| r.frame();
    }

    fn select(r: *Rig, sid: u32) void {
        r.ed.doc.select(sid);
        r.settle();
    }

    fn panel(r: *Rig) *SheetEditor {
        return &r.ed.sheet_editor;
    }

    fn centre(r: *Rig, marks: *const widgets.State, key: []const u8) !ig.ImVec2 {
        r.frame();
        const q = marks.rect(key) orelse {
            log.err("no widget called '{s}' was drawn\n", .{key});
            return error.TestUnexpectedResult;
        };
        return ig.v2(q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
    }

    fn mouseTo(r: *Rig, p: ig.ImVec2) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), p.x, p.y);
        r.settle();
    }

    fn button(r: *Rig, o: struct { down: bool }) void {
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), c.ImGuiMouseButton_Left, o.down);
        r.settle();
    }

    fn clickAt(r: *Rig, p: ig.ImVec2) void {
        r.mouseTo(p);
        r.button(.{ .down = true });
        r.button(.{ .down = false });
    }

    fn drag(r: *Rig, from: ig.ImVec2, to: ig.ImVec2) void {
        r.mouseTo(from);
        r.button(.{ .down = true });
        const steps = 5;
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / steps;
            r.mouseTo(ig.v2(from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t));
        }
        r.button(.{ .down = false });
    }

    fn click(r: *Rig, key: []const u8) !void {
        r.clickAt(try r.centre(&r.panel().w, key));
    }

    fn shiftClick(r: *Rig, key: []const u8) !void {
        r.keyEvent(.{ .k = c.ImGuiMod_Shift, .down = true });
        try r.click(key);
        r.keyEvent(.{ .k = c.ImGuiMod_Shift, .down = false });
    }

    fn inspect(r: *Rig, key: []const u8) !void {
        r.clickAt(try r.centre(&r.ed.inspector.marks, key));
    }

    fn inspectorHas(r: *Rig, key: []const u8) bool {
        r.settle();
        return r.ed.inspector.marks.rect(key) != null;
    }

    fn keyEvent(r: *Rig, o: struct { k: c.ImGuiKey, down: bool }) void {
        c.ImGuiIO_AddKeyEvent(ig.io(), o.k, o.down);
        r.settle();
    }

    fn typeIn(r: *Rig, field: []const u8, chars: [:0]const u8) !void {
        try r.click(field);
        r.keyEvent(.{ .k = c.ImGuiMod_Ctrl, .down = true });
        r.keyEvent(.{ .k = c.ImGuiKey_A, .down = true });
        r.keyEvent(.{ .k = c.ImGuiKey_A, .down = false });
        r.keyEvent(.{ .k = c.ImGuiMod_Ctrl, .down = false });
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
        r.keyEvent(.{ .k = c.ImGuiKey_Enter, .down = true });
        r.keyEvent(.{ .k = c.ImGuiKey_Enter, .down = false });
    }

    fn pick(r: *Rig, combo: []const u8, option: []const u8) !void {
        try r.click(combo);
        var buf: [96]u8 = undefined;
        try r.click(try std.mem.print(&buf, "opt:{s}", .{option}));
    }

    fn sheet(r: *Rig) !*sprite_anim.SpriteSheet {
        return (try sheet_edit.Edit.open(&r.ed.doc, r.panel().openPath())).value();
    }

    fn sprite(r: *Rig, sid: u32) *Sprite2D {
        const doc = &r.ed.doc;
        return doc.world().get(Sprite2D, doc.entity(sid).?).?;
    }

    fn animator(r: *Rig, sid: u32) ?*SpriteAnimator2D {
        const doc = &r.ed.doc;
        return doc.world().get(SpriteAnimator2D, doc.entity(sid).?);
    }

    fn image(r: *Rig, o: struct { rel: []const u8, w: u32, h: u32 }) !void {
        var bytes = [_]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 'I', 'D', 'A', 'T', 0, 0, 0, 0, 0, 0, 0, 0, 'I', 'E', 'N', 'D', 0, 0, 0, 0 };
        std.mem.writeInt(u32, bytes[16..20], o.w, .big);
        std.mem.writeInt(u32, bytes[20..24], o.h, .big);
        std.mem.writeInt(u32, bytes[29..33], std.hash.Crc32.hash(bytes[12..29]), .big);
        std.mem.writeInt(u32, bytes[41..45], std.hash.Crc32.hash(bytes[37..41]), .big);
        std.mem.writeInt(u32, bytes[53..57], std.hash.Crc32.hash(bytes[49..53]), .big);
        try r.scratch.write(o.rel, &bytes);
        r.game.run_assets.files.setRoot(r.scratch.path());
    }

    fn gridOf16(r: *Rig) !void {
        try r.typeIn("grid_w", "16");
        try r.typeIn("grid_h", "16");
        try r.typeIn("grid_cols", "4");
        try r.typeIn("grid_rows", "2");
    }
};

fn expectRect(want: Rect, got: Rect) !void {
    if (want.eql(got)) return;
    log.err("the rect is {d},{d} {d}x{d}, want {d},{d} {d}x{d}\n", .{ got.pos.x, got.pos.y, got.size.x, got.size.y, want.pos.x, want.pos.y, want.size.x, want.size.y });
    return error.TestUnexpectedResult;
}

test "sheet editor: New sheet... on the sheet field makes a sheet for the sprite's texture with a guessed grid, and a clip built in the panel saves, undoes and plays on the sprite" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(walker_id);

    try r.inspect("new_sheet:SpriteAnimator2D.sheet");
    try expectEqualStrings(walk_sheet, r.animator(walker_id).?.sheet);
    try expectEqualStrings(walk_sheet, r.panel().openPath());
    {
        const made = try r.scratch.read(walk_sheet);
        defer fileio.alloc.free(made);
        const sh = try r.sheet();
        try expectEqualStrings(walk_png, sh.texture);
        try expectEqual(sprite_anim.Grid{ .frame = .{ .x = 32, .y = 32 }, .columns = 2, .rows = 1 }, sh.grid);
        try expectEqual(@as(usize, 1), sh.clips.len);
        try expectEqualSlices(u32, &.{ 0, 1 }, sh.clips[0].frames);
        try expect(!doc.isDataDirty(walk_sheet));
    }
    try doc.undo();
    try expectEqualStrings("", r.animator(walker_id).?.sheet);
    try doc.redo();
    r.settle();

    try r.gridOf16();
    try expectEqual(@as(usize, 8), r.panel().shown.table_cells);
    try r.typeIn("clip_name", "walk");
    try r.click("cell:4");
    try expectEqualSlices(u32, &.{ 0, 1, 4 }, (try r.sheet()).clips[0].frames);
    try r.shiftClick("cell:7");
    try expectEqualSlices(u32, &.{ 0, 1, 4, 5, 6, 7 }, (try r.sheet()).clips[0].frames);
    try expectEqualSlices(u32, &.{ 4, 5, 6, 7 }, r.panel().selection());
    try r.click("set_selection");
    try expectEqualSlices(u32, &.{ 4, 5, 6, 7 }, (try r.sheet()).clips[0].frames);
    try r.click("cell:5");
    try expectEqualSlices(u32, &.{ 4, 6, 7 }, (try r.sheet()).clips[0].frames);
    try r.click("cell:5");
    try expectEqualSlices(u32, &.{ 4, 6, 7, 5 }, (try r.sheet()).clips[0].frames);
    try doc.undo();
    try doc.undo();
    r.settle();
    try r.typeIn("clip_fps", "6");
    try r.pick("clip_mode", "ping_pong");
    {
        const sh = try r.sheet();
        try expectEqualStrings("walk", sh.clips[0].name);
        try expectEqualSlices(u32, &.{ 4, 5, 6, 7 }, sh.clips[0].frames);
        try expectEqual(sprite_anim.Mode.ping_pong, sh.clips[0].mode);
        try doc.undo();
        try expectEqual(sprite_anim.Mode.loop, sh.clips[0].mode);
        try doc.redo();
        try expectEqual(sprite_anim.Mode.ping_pong, sh.clips[0].mode);
        try expect(doc.isDataDirty(walk_sheet));
    }
    r.settle();
    try expect(!r.panel().shown.edited_fails_to_load);

    try r.click("save");
    try expect(!doc.isDataDirty(walk_sheet));
    const saved = try doc.world().resource(anim.Anim).?.loadSheet(walk_sheet);
    try expectEqual(@as(usize, 1), saved.clips.len);
    const walk = saved.find("walk").?;
    try expectEqual(@as(usize, 4), walk.regions.len);
    try expectRect(Rect.r(0, 16, 16, 16), walk.regions[0]);
    try expectRect(Rect.r(48, 16, 16, 16), walk.regions[3]);
    try expectEqual(@as(f32, 6), walk.fps);
    try expectEqual(sprite_anim.Mode.ping_pong, walk.mode);

    try doc.play();
    doc.world().update(tick);
    try expectRect(Rect.r(0, 16, 16, 16), r.sprite(walker_id).region);
    for (0..10) |_| doc.world().update(tick);
    try expectRect(Rect.r(16, 16, 16, 16), r.sprite(walker_id).region);
    doc.stop();
}

test "sheet editor: the preview plays the picked clip of the selected animator's sheet at its fps and mode, and a row clip is listed as its frames" {
    const r = try Rig.open();
    defer r.close();
    r.select(looper_id);
    const p = r.panel();
    try expectEqualStrings(loops_sheet, p.openPath());
    try expectEqual(@as(usize, 2), p.shown.clips);
    try expectEqual(@as(usize, 4), p.shown.clip_frames);
    try expect(p.shown.preview != null);
    try expectRect(Rect.r(0, 0, 16, 16), p.shown.preview.?.region);

    const Run = struct {
        fn of(rig: *Rig, out: []u32) void {
            for (out) |*pos| {
                rig.frame();
                pos.* = rig.panel().shown.preview.?.pos;
            }
        }

        fn expectOrder(seen: []const u32, order: []const u32, held: usize) !void {
            var at: usize = 0;
            while (at < seen.len and seen[at] == seen[0]) at += 1;
            var k = std.mem.findScalar(u32, order, seen[at]).?;
            if (order[(k + order.len - 1) % order.len] != seen[0]) k = std.mem.findScalarLast(u32, order, seen[at]).?;
            while (at + held <= seen.len) : (at += held) {
                for (seen[at..][0..held]) |pos| try expectEqual(order[k % order.len], pos);
                k += 1;
            }
        }
    };

    try r.click("play");
    var cycle: [60]u32 = undefined;
    Run.of(r, &cycle);
    try Run.expectOrder(&cycle, &.{ 0, 1, 2, 3 }, 5);

    try r.click("play");
    try r.click("clip:1");
    try expectRect(Rect.r(0, 16, 16, 16), p.shown.preview.?.region);
    try r.click("play");
    var bob: [80]u32 = undefined;
    Run.of(r, &bob);
    try Run.expectOrder(&bob, &.{ 0, 1, 2, 1 }, 10);
}

test "sheet editor: frames of a clip are reordered by a drag and removed in the panel, each as one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(looper_id);

    r.drag(try r.centre(&r.panel().w, "frame:0"), try r.centre(&r.panel().w, "frame:2"));
    try expectEqualSlices(u32, &.{ 1, 2, 0, 3 }, (try r.sheet()).clips[0].frames);
    try expectEqual(@as(?u32, null), (try r.sheet()).clips[0].row);

    try r.click("frame:1");
    try r.click("remove_frame");
    try expectEqualSlices(u32, &.{ 1, 0, 3 }, (try r.sheet()).clips[0].frames);
    try doc.undo();
    try expectEqualSlices(u32, &.{ 1, 2, 0, 3 }, (try r.sheet()).clips[0].frames);
    try doc.undo();
    try expectEqual(@as(?u32, 0), (try r.sheet()).clips[0].row);

    var long: [80]u32 = undefined;
    for (&long, 0..) |*f, i| f.* = @intCast(i % 8);
    try (try sheet_edit.Edit.open(doc, loops_sheet)).setFrames(.{ .clip = 0, .frames = &long });
    r.settle();
    try expectEqual(@as(usize, 80), r.panel().shown.clip_frames);
    try expect(r.panel().rect("frame:79") != null);
    try doc.undo();

    try r.click("add_clip");
    try expectEqual(@as(usize, 3), (try r.sheet()).clips.len);
    try expectEqualStrings("clip_3", (try r.sheet()).clips[2].name);
    try r.typeIn("clip_name", "bob");
    try expectEqualStrings("clip_3", (try r.sheet()).clips[2].name);
    try r.click("delete_clip");
    try expectEqual(@as(usize, 2), (try r.sheet()).clips.len);
}

test "sheet editor: Pick region... writes the clicked cell, or the cells a drag crosses, into Sprite2D.region, with the cells of the sheet that names the texture" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(dome_id);
    try expectEqual(@as(?u32, null), r.panel().picking());

    try r.inspect("region_pick");
    try expectEqual(@as(?u32, dome_id), r.panel().picking());
    try r.click("cell:3");
    try expectRect(Rect.r(32, 32, 32, 32), r.sprite(dome_id).region);

    try r.gridOf16();
    try r.click("cell:5");
    try expectRect(Rect.r(16, 16, 16, 16), r.sprite(dome_id).region);
    r.drag(try r.centre(&r.panel().w, "cell:0"), try r.centre(&r.panel().w, "cell:6"));
    try expectRect(Rect.r(0, 0, 48, 32), r.sprite(dome_id).region);
    try doc.undo();
    try expectRect(Rect.r(16, 16, 16, 16), r.sprite(dome_id).region);

    try r.click("region_whole");
    try expectRect(Rect{}, r.sprite(dome_id).region);
    try r.click("region_done");
    try expectEqual(@as(?u32, null), r.panel().picking());

    r.select(hero_id);
    try r.inspect("region_pick");
    try r.click("cell:6");
    try expectRect(Rect.r(32, 16, 16, 16), r.sprite(hero_id).region);
}

test "sheet editor: a frame size typed in Pick region... on a 128 by 128 image sets the columns and rows that fit it, and a typed count is kept until the next frame size" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.image(.{ .rel = "art/gems.png", .w = 128, .h = 128 });
    try doc.setField(dome_id, "Sprite2D", "texture", @as([]const u8, "art/gems.png"));
    r.select(dome_id);

    try r.inspect("region_pick");
    try r.click("cell:3");
    try expectRect(Rect.r(64, 64, 64, 64), r.sprite(dome_id).region);

    try r.typeIn("grid_w", "16");
    try r.typeIn("grid_h", "16");
    try r.click("cell:63");
    try expectRect(Rect.r(112, 112, 16, 16), r.sprite(dome_id).region);

    try r.typeIn("grid_cols", "4");
    try r.click("cell:5");
    try expectRect(Rect.r(16, 16, 16, 16), r.sprite(dome_id).region);

    try r.typeIn("grid_mx", "16");
    try r.typeIn("grid_w", "32");
    try r.click("cell:23");
    try expectRect(Rect.r(80, 112, 32, 16), r.sprite(dome_id).region);
}

test "sheet editor: New sheet... and Pick region... guess the same grid for a 96 by 64 image, and a frame size typed for the sheet sets its columns and rows" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.image(.{ .rel = "art/torch.png", .w = 96, .h = 64 });
    try r.image(.{ .rel = "art/wide.png", .w = 120, .h = 80 });
    try doc.setField(dome_id, "Sprite2D", "texture", @as([]const u8, "art/wide.png"));
    try doc.setField(walker_id, "Sprite2D", "texture", @as([]const u8, "art/torch.png"));

    r.select(dome_id);
    try r.inspect("region_pick");
    try r.click("cell:5");
    try expectRect(Rect.r(80, 40, 40, 40), r.sprite(dome_id).region);
    try r.click("region_done");

    r.select(walker_id);
    try r.inspect("region_pick");
    try r.click("cell:5");
    try expectRect(Rect.r(64, 32, 32, 32), r.sprite(walker_id).region);
    try r.click("region_done");

    try r.inspect("new_sheet:SpriteAnimator2D.sheet");
    try expectEqualStrings("art/torch.anim2d", r.panel().openPath());
    try expectEqual(sprite_anim.Grid{ .frame = .{ .x = 32, .y = 32 }, .columns = 3, .rows = 2 }, (try r.sheet()).grid);
    r.settle();

    try r.typeIn("grid_w", "16");
    try r.typeIn("grid_h", "16");
    try expectEqual(sprite_anim.Grid{ .frame = .{ .x = 16, .y = 16 }, .columns = 6, .rows = 4 }, (try r.sheet()).grid);
    try expectEqual(@as(usize, 24), r.panel().shown.table_cells);
    try r.typeIn("grid_rows", "2");
    try r.typeIn("grid_sx", "4");
    try expectEqual(sprite_anim.Grid{ .frame = .{ .x = 16, .y = 16 }, .columns = 6, .rows = 2, .spacing = .{ .x = 4 } }, (try r.sheet()).grid);
    try r.typeIn("grid_w", "16.5");
    try r.typeIn("grid_w", "16");
    try expectEqual(sprite_anim.Grid{ .frame = .{ .x = 16, .y = 16 }, .columns = 5, .rows = 4, .spacing = .{ .x = 4 } }, (try r.sheet()).grid);
}

test "sheet editor: a Sprite2D with no animator is offered the sheets whose .texture is its texture, and gets a SpriteAnimator2D on the first clip of the one picked, in one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write("art/dome.anim2d", ".{ .version = 1, .grid = .{ .frame = .{ 32, 32 }, .columns = 2, .rows = 2 }, .clips = .{ .{ .name = \"spin\", .row = 0 } } }\n");
    doc.noteWritten();
    r.select(dome_id);
    try expect(!r.inspectorHas("add_animator") and r.inspectorHas("region_pick"));

    r.select(hero_id);
    try expectEqualStrings(loops_sheet, r.panel().openPath());
    try r.inspect("add_animator");
    {
        const a = r.animator(hero_id).?;
        try expectEqualStrings(loops_sheet, a.sheet);
        try expectEqualStrings("cycle", a.clip);
    }
    try expect(!r.inspectorHas("add_animator") and r.inspectorHas("sheet_edit"));
    doc.previewAnimators(0);
    try expectRect(Rect.r(0, 0, 16, 16), r.sprite(hero_id).region);
    doc.previewAnimatorsEnd();
    try doc.undo();
    try expect(r.animator(hero_id) == null);

    try r.scratch.write("anim/turn.anim2d", ".{ .version = 1, .texture = \"art/walk.png\", .grid = .{ .frame = .{ 32, 32 }, .columns = 2, .rows = 1 }, .clips = .{ .{ .name = \"spin\", .row = 0 } } }\n");
    doc.noteWritten();
    try r.inspect("add_animator");
    try expect(r.animator(hero_id) == null);
    try r.inspect("opt:anim/turn.anim2d");
    const a = r.animator(hero_id).?;
    try expectEqualStrings("anim/turn.anim2d", a.sheet);
    try expectEqualStrings("spin", a.clip);
}

fn expectCount(r: *Rig, rel: []const u8, needle: []const u8, want: usize) !void {
    const got = try r.scratch.read(rel);
    defer fileio.alloc.free(got);
    if (std.mem.count(u8, got, needle) == want) return;
    log.err("{s} has '{s}' {d} times, want {d}:\n{s}\n", .{ rel, needle, std.mem.count(u8, got, needle), want, got });
    return error.TestUnexpectedResult;
}

test "sheet editor: renaming a clip renames it in the animators that play it on the sheet, in the scene files, the prefab files, an instance that overrides only the clip and the open tab, as one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(looper_id);
    try expectEqualStrings("cycle", r.animator(looper_id).?.clip);

    try r.typeIn("clip_name", "run");
    try expectEqualStrings("run", (try r.sheet()).clips[0].name);
    try expectEqualStrings("run", r.animator(looper_id).?.clip);
    try expectCount(r, other_scene, ".sheet = \"anim/loops.anim2d\", .clip = \"run\"", 1);
    try expectCount(r, other_scene, ".prefab = \"prefabs/walker.scene\", .components = .{ .SpriteAnimator2D = .{ .clip = \"run\" } }", 1);
    try expectCount(r, other_scene, ".sheet = \"anim/packed.anim2d\", .clip = \"cycle\"", 1);
    try expectCount(r, other_scene, "\"bob\"", 1);
    try expectCount(r, cycler_prefab, ".clip = \"run\"", 1);
    try r.scratch.expectFile(walker_prefab, walker_text);
    try expect(!doc.isDataDirty(loops_sheet));
    try expect((try doc.world().resource(anim.Anim).?.loadSheet(loops_sheet)).find("run") != null);

    try doc.undo();
    try expectEqualStrings("cycle", (try r.sheet()).clips[0].name);
    try expectEqualStrings("cycle", r.animator(looper_id).?.clip);
    try r.scratch.expectFile(other_scene, other_text);
    try r.scratch.expectFile(cycler_prefab, cycler_text);
    try r.scratch.expectFile(loops_sheet, loops_text);
}

test "sheet editor: renaming a clip renames its variant clips and the animators that play them, and leaves a clip whose name only starts the same" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(varier_id);
    try expectEqualStrings(vars_sheet, r.panel().openPath());

    try r.typeIn("clip_name", "run");
    {
        const clips = (try r.sheet()).clips;
        try expectEqualStrings("run", clips[0].name);
        try expectEqualStrings("run_left", clips[1].name);
        try expectEqualStrings("walker", clips[2].name);
    }
    try expectEqualStrings("run", r.animator(varier_id).?.clip);
    try expectEqualStrings("left", r.animator(varier_id).?.variant);
    try expectCount(r, other_scene, ".sheet = \"anim/vars.anim2d\", .clip = \"run_left\"", 1);
    try expectCount(r, other_scene, ".sheet = \"anim/vars.anim2d\", .clip = \"walker\"", 1);
    const saved = try doc.world().resource(anim.Anim).?.loadSheet(vars_sheet);
    try expect(sprite_anim.resolve(saved, "run", "left").? == saved.find("run_left").?);

    try r.typeIn("clip_name", "walker");
    try expectEqualStrings("run", (try r.sheet()).clips[0].name);

    try doc.undo();
    try expectEqualStrings("walk_left", (try r.sheet()).clips[1].name);
    try expectEqualStrings("walk", r.animator(varier_id).?.clip);
    try r.scratch.expectFile(other_scene, other_text);
    try r.scratch.expectFile(vars_sheet, vars_text);
}

test "sheet editor: the clips of an atlas sheet take their frames by name: a click adds one, a drag moves one, and the saved sheet plays them" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(packed_id);
    try expectEqualStrings(packed_sheet, r.panel().openPath());
    try expectEqual(@as(usize, 4), r.panel().shown.table_cells);
    try expectEqual(@as(usize, 2), r.panel().shown.clip_frames);

    try r.click("cell:2");
    try expectEqual(@as(usize, 3), (try r.sheet()).clips[0].names.len);
    try expectEqualStrings("c", (try r.sheet()).clips[0].names[2]);
    r.drag(try r.centre(&r.panel().w, "frame:0"), try r.centre(&r.panel().w, "frame:2"));
    {
        const names = (try r.sheet()).clips[0].names;
        try expectEqualStrings("b", names[0]);
        try expectEqualStrings("c", names[1]);
        try expectEqualStrings("a", names[2]);
    }
    try r.click("save");
    const walk = (try doc.world().resource(anim.Anim).?.loadSheet(packed_sheet)).find("walk").?;
    try expectEqual(@as(usize, 3), walk.regions.len);
    try expectRect(Rect.r(16, 0, 16, 16), walk.regions[0]);
    try expectRect(Rect.r(0, 0, 16, 16), walk.regions[2]);
}

test "sheet editor: a double click on a .anim2d file in the Assets panel opens it in the Sprite Sheet panel" {
    const r = try Rig.open();
    defer r.close();
    r.ed.assets.scan(r.ed);
    r.settle();
    try expectEqualStrings("", r.panel().openPath());
    const row = try r.centre(&r.ed.assets.marks, "row:anim/loops.anim2d");
    r.clickAt(row);
    r.clickAt(row);
    try expectEqualStrings(loops_sheet, r.panel().openPath());
    try expectEqual(@as(usize, 2), r.panel().shown.clips);
}

test "sheet editor: a sheet another program changed is read again, and one with unsaved edits is kept until Revert" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(looper_id);
    try expectEqual(@as(f32, 12), (try r.sheet()).fps);

    const faster = try std.mem.replaceOwned(u8, alloc, loops_text, ".version = 1,", ".version = 1,\n    .fps = 20,");
    defer alloc.free(faster);
    try r.scratch.write(loops_sheet, faster);
    r.frames(70);
    try expectEqual(@as(f32, 20), (try r.sheet()).fps);
    try expect(!doc.isDataDirty(loops_sheet));
    try expectEqual(@as(f32, 20), (try doc.world().resource(anim.Anim).?.loadSheet(loops_sheet)).clips[0].fps);

    try r.typeIn("fps", "8");
    try expectEqual(@as(f32, 8), (try r.sheet()).fps);
    try r.scratch.write(loops_sheet, loops_text);
    r.frames(70);
    try expectEqual(@as(f32, 8), (try r.sheet()).fps);
    try expect(doc.isDataDirty(loops_sheet));
    try r.click("revert");
    try expectEqual(@as(f32, 12), (try r.sheet()).fps);
}
