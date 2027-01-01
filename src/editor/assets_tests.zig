const doc_mod = @import("doc.zig");
const fields = @import("fields.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const sel = @import("selection_tests.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const ui = @import("../ui/ui.zig");
const widgets = @import("widgets.zig");
const c = ig.c;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Rig = sel.Rig;

const png = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x04\x00\x00\x00\x02\x08\x06\x00\x00\x00\x7f\xa8\x7d\x63\x00\x00\x00\x12\x49\x44\x41\x54\x78\x9c\x63\xf8\xdf\xe0\xf0\x1f\x19\x33\xa0\x0b\x00\x00\x76\x21\x15\xf1\x77\xe1\xa4\xcb\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";

const png_8x8 = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x08\x00\x00\x00\x08\x08\x06\x00\x00\x00\xc4\x0f\xbe\x8b\x00\x00\x00\x12\x49\x44\x41\x54\x78\x9c\x63\x50\x68\xf8\xff\x1f\x1f\x66\x18\x19\x0a\x00\x00\x92\xa7\x81\xc1\x7a\x58\xdb\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";

const sheet =
    \\.{ .version = 1, .texture = "art/hero.png", .clips = .{} }
    \\
;

const box_prefab =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/hero.png" } } }
    \\
;

const other_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "prefabs", .prefab = "prefabs/box.scene" },
    \\        .{ .id = 2, .name = "art", .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "art/hero.png" } } },
    \\    },
    \\}
    \\
;

fn openProject() !*Rig {
    const r = try Rig.open();
    errdefer r.close();
    var buf: [256]u8 = undefined;
    r.run_assets.files.setRoot(try r.scratch.pathOf(&buf, "assets"));
    try r.scratch.write("assets/art/hero.png", png);
    try r.scratch.write("assets/sfx/step.wav", "RIFF");
    try r.scratch.write("assets/notes.txt", "not an asset");
    try r.scratch.write("prefabs/box.scene", box_prefab);
    try r.scratch.write("scenes/other.scene", other_scene);
    r.ed.assets.scan(r.ed);
    r.settle();
    return r;
}

fn at(r: *Rig, marks: *const widgets.State, key: []const u8) !ig.ImVec2 {
    r.settle();
    const q = marks.rect(key) orelse {
        log.err("no widget called '{s}' was drawn\n", .{key});
        return error.TestUnexpectedResult;
    };
    return .{ .x = q[0] + @min(q[2] * 0.5, 40), .y = q[1] + q[3] * 0.5 };
}

fn inPanel(r: *Rig, key: []const u8) !ig.ImVec2 {
    return at(r, &r.ed.assets.marks, key);
}

fn listed(r: *Rig, key: []const u8) bool {
    r.settle();
    return r.ed.assets.marks.rect(key) != null;
}

fn onDisk(r: *Rig, rel: []const u8) bool {
    var buf: [512]u8 = undefined;
    return fileio.exists(r.scratch.pathOf(&buf, rel) catch return false);
}

fn sprite(r: *Rig, sid: u32) *sprite2d.Sprite2D {
    return r.ed.doc.world().get(sprite2d.Sprite2D, r.ed.doc.entity(sid).?).?;
}

fn prefabOf(r: *Rig, sid: u32) []const u8 {
    return r.ed.doc.world().get(scene.PrefabLink, r.ed.doc.entity(sid).?).?.path;
}

test "editor: the Assets panel lists the scenes, images and sounds of both folders with a picture for an image and a prefab, and leaves out a file the engine does not read" {
    const r = try openProject();
    defer r.close();

    for ([_][]const u8{ "root:source", "root:assets", "folder:prefabs", "folder:art", "row:prefabs/box.scene", "row:scenes/other.scene", "row:art/hero.png", "row:sfx/step.wav", "thumb:art/hero.png", "thumb:prefabs/box.scene" }) |key| {
        if (!listed(r, key)) {
            log.err("the Assets panel drew no '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        }
    }
    try expect(!listed(r, "row:notes.txt"));
    try expect(!listed(r, "thumb:sfx/step.wav"));
    try expect(!listed(r, "row:assets/art/hero.png"));

    const pic = r.ed.assets.thumbs.of(.{ .gpa = r.ed.gpa, .host = r.ed.opts.boundHost(), .assets = r.run_assets, .path = "prefabs/box.scene" });
    try expectEqual(@as(usize, 1), pic.quads.len);
    try expectEqualStrings("art/hero.png", pic.quads[0].texture);
    try expectEqual(@as(f32, 4), pic.bounds.size.x);
    try expectEqual(@as(f32, 2), pic.bounds.size.y);
}

test "editor: an image dragged from the Assets panel into the Scene view becomes a sprite at the drop point, in one undo step" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;

    const drop: m.Vec2 = .{ .x = 20, .y = 10 };
    r.drag(try inPanel(r, "row:art/hero.png"), r.onScreen(drop));
    const sid = r.newest("hero") orelse return error.TestUnexpectedResult;
    try r.expectPos(sid, drop);
    try expectEqualStrings("art/hero.png", sprite(r, sid).texture);
    try r.expectSelection(&.{sid});
    try expect(doc.dirty);

    try doc.undo();
    try expectEqual(@as(?u32, null), r.newest("hero"));
    try doc.redo();
    try expectEqualStrings("art/hero.png", sprite(r, r.newest("hero").?).texture);

    r.drag(try inPanel(r, "row:prefabs/box.scene"), r.onScreen(.{ .x = 60, .y = 40 }));
    const box = doc.primary().?;
    try expectEqualStrings("prefabs/box.scene", prefabOf(r, box));
    try r.expectPos(box, .{ .x = 60, .y = 40 });
}

test "editor: in a 2D scene Add to scene is disabled for a model row and its tooltip says why, so a press adds nothing" {
    const r = try openProject();
    defer r.close();
    try r.scratch.write("assets/props/crate.glb", "glTF");
    r.ed.assets.scan(r.ed);
    r.click(try inPanel(r, "row:props/crate.glb"));
    const entities = r.ed.items.items.len;
    const lines = r.ed.console.len();
    try expect(!listed(r, "add_to_scene:why"));
    r.click(try inPanel(r, "add_to_scene"));
    try expect(listed(r, "add_to_scene:why"));
    try expectEqual(entities, r.ed.items.items.len);
    try expectEqual(lines, r.ed.console.len());
    try expect(!r.ed.doc.canUndo());
}

test "editor: a rename in the Assets panel moves the file and the scenes, prefabs and open tab that name it follow, as one undo step" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const box = try doc.instantiatePrefab("prefabs/box.scene", .{ .x = 5, .y = 5 });

    r.rightClick(try inPanel(r, "row:prefabs/box.scene"));
    r.click(try inPanel(r, "menu:Rename"));
    _ = try inPanel(r, "rename");
    r.typeText("crate.scene");
    r.press(c.ImGuiKey_Enter);

    try expect(onDisk(r, "prefabs/crate.scene") and !onDisk(r, "prefabs/box.scene"));
    try r.scratch.expectReplaced(.{ .rel = "scenes/other.scene", .original = other_scene, .old = "\"prefabs/box.scene\"", .new = "\"prefabs/crate.scene\"", .expected_count = 1 });
    try expectEqualStrings("prefabs/crate.scene", prefabOf(r, box));
    try expect(listed(r, "row:prefabs/crate.scene") and !listed(r, "row:prefabs/box.scene"));
    try expectEqualStrings("Rename file", doc.undoLabel().?);

    try doc.moveAsset(.{ .root = .assets, .from = "art", .to = "img" });
    try expect(onDisk(r, "assets/img/hero.png") and !onDisk(r, "assets/art/hero.png"));
    {
        const text = try r.scratch.read("scenes/other.scene");
        defer fileio.alloc.free(text);
        try expect(std.mem.find(u8, text, ".texture = \"img/hero.png\"") != null);
        try expect(std.mem.find(u8, text, ".name = \"art\"") != null);
        const prefab = try r.scratch.read("prefabs/crate.scene");
        defer fileio.alloc.free(prefab);
        try expect(std.mem.find(u8, prefab, "\"img/hero.png\"") != null);
    }
    try expect(listed(r, "row:img/hero.png"));

    try doc.undo();
    try expect(onDisk(r, "assets/art/hero.png") and !onDisk(r, "assets/img/hero.png"));
    try doc.undo();
    try expect(onDisk(r, "prefabs/box.scene") and !onDisk(r, "prefabs/crate.scene"));
    try r.scratch.expectFile("scenes/other.scene", other_scene);
    try r.scratch.expectFile("prefabs/box.scene", box_prefab);
    try expectEqualStrings("prefabs/box.scene", prefabOf(r, box));
    try doc.redo();
    try expectEqualStrings("prefabs/crate.scene", prefabOf(r, box));
    try expect(onDisk(r, "prefabs/crate.scene"));
}

test "editor: a row dragged onto a folder of the Assets panel moves the file there, and a move that cannot happen says why and changes nothing" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;

    r.drag(try inPanel(r, "row:prefabs/box.scene"), try inPanel(r, "folder:scenes"));
    try expect(onDisk(r, "scenes/box.scene") and !onDisk(r, "prefabs/box.scene"));
    try r.scratch.expectReplaced(.{ .rel = "scenes/other.scene", .original = other_scene, .old = "\"prefabs/box.scene\"", .new = "\"scenes/box.scene\"", .expected_count = 1 });
    try expectEqualStrings("Move file", doc.undoLabel().?);

    try std.testing.expectError(error.BadPath, doc.moveAsset(.{ .root = .source, .from = "scenes/box.scene", .to = "scenes/other.scene" }));
    try expect(r.consoleHas("the new path is taken"));
    try std.testing.expectError(error.BadPath, doc.moveAsset(.{ .root = .source, .from = "scenes/box.scene", .to = "scenes/box.png" }));
    try std.testing.expectError(error.BadPath, doc.moveAsset(.{ .root = .source, .from = "scenes", .to = "scenes/inner" }));
    try std.testing.expectError(error.BadPath, doc.moveAsset(.{ .root = .source, .from = "scenes/box.scene", .to = "../box.scene" }));
    try expect(onDisk(r, "scenes/box.scene"));

    try doc.moveAsset(.{ .root = .source, .from = "scenes", .to = "levels" });
    try expectEqualStrings("levels/sel.scene", doc.activePath());
    try expect(onDisk(r, "levels/other.scene") and onDisk(r, "levels/box.scene"));
    {
        const text = try r.scratch.read("levels/other.scene");
        defer fileio.alloc.free(text);
        try expect(std.mem.find(u8, text, ".prefab = \"levels/box.scene\"") != null);
    }
    try doc.undo();
    try expectEqualStrings(sel.scene_path, doc.activePath());
    try expect(onDisk(r, "scenes/other.scene") and !onDisk(r, "levels/other.scene"));
}

test "editor: Delete in the Assets panel asks first and names the files that use the file, undo brings it back, and New folder makes a folder to name" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;

    r.rightClick(try inPanel(r, "row:art/hero.png"));
    r.click(try inPanel(r, "menu:Delete"));
    r.settle();
    const asked = r.ed.assets.delete_asked orelse return error.TestUnexpectedResult;
    try expectEqualStrings("prefabs/box.scene, scenes/other.scene", asked.users[0..asked.users_len]);
    try expect(onDisk(r, "assets/art/hero.png"));
    r.click(try inPanel(r, "delete_no"));
    try expect(onDisk(r, "assets/art/hero.png") and r.ed.assets.delete_asked == null);

    r.rightClick(try inPanel(r, "row:art/hero.png"));
    r.click(try inPanel(r, "menu:Delete"));
    r.click(try inPanel(r, "delete_yes"));
    try expect(!onDisk(r, "assets/art/hero.png") and !listed(r, "row:art/hero.png"));
    try doc.undo();
    try r.scratch.expectFile("assets/art/hero.png", png);
    try expect(listed(r, "row:art/hero.png"));

    r.rightClick(try inPanel(r, "folder:art"));
    r.click(try inPanel(r, "menu:New folder"));
    _ = try inPanel(r, "rename");
    r.typeText("tiles");
    r.press(c.ImGuiKey_Enter);
    try expect(listed(r, "folder:art/tiles") and !listed(r, "folder:art/new_folder"));
    try std.testing.expectError(error.BadPath, doc.deleteAsset(.{ .root = .assets, .path = "art" }));
    try doc.deleteAsset(.{ .root = .assets, .path = "art/tiles" });
    try expect(!listed(r, "folder:art/tiles"));
}

test "editor: the texture picker of the Inspector shows a picture per image and a (none) row that clears the field" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;
    const sid = try doc.createSprite(.{ .texture = "", .at = .{} });
    r.settle();

    r.click(try at(r, marks, "asset:Sprite2D.texture"));
    try expect(marks.rect("thumb:art/hero.png") != null and marks.rect("none") != null);
    r.click(try at(r, marks, "file:art/hero.png"));
    try expectEqualStrings("art/hero.png", sprite(r, sid).texture);

    r.click(try at(r, marks, "asset:Sprite2D.texture"));
    r.click(try at(r, marks, "none"));
    try expectEqualStrings("", sprite(r, sid).texture);
}

test "editor: a field with the scene hint picks a scene or a prefab of the source folder in the Inspector, and a field that names a file that is not there is flagged" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "Door" });
    doc.select(sel.b_id);
    r.settle();
    try expect(marks.rect("missing:Door.next") == null);

    r.click(try at(r, marks, "asset:Door.next"));
    try expect(marks.rect("file:prefabs/box.scene") != null and marks.rect("file:art/hero.png") == null);
    r.click(try at(r, marks, "file:scenes/other.scene"));
    try expectEqualStrings("scenes/other.scene", try doc.getString(sel.b_id, "Door", "next"));
    r.settle();
    try expect(marks.rect("missing:Door.next") == null);

    try doc.setField(sel.b_id, "Door", "next", "scenes/gone.scene");
    try doc.setField(sel.b_id, "Door", "chime", "sfx/step.wav");
    r.settle();
    try expect(marks.rect("missing:Door.next") != null);
    try expect(marks.rect("missing:Door.chime") == null);

    try doc.setField(sel.b_id, "Door", "chime", "sfx/gone.wav");
    r.settle();
    try expect(marks.rect("missing:Door.chime") != null);

    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".next = \"scenes/gone.scene\"") != null);
}

test "editor: a TileMap2D names a tile set of the asset folder that the Inspector lists and shows plainly, and a tile set that is not there is flagged" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;
    try r.scratch.write("assets/tiles/t.tileset", ".{ .version = 1, .atlas = \"art/hero.png\", .tile_size = .{ 2, 2 } }");
    r.ed.assets.scan(r.ed);
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "TileMap2D" });
    doc.select(sel.b_id);
    r.settle();

    r.click(try at(r, marks, "asset:TileMap2D.tile_set"));
    try expect(marks.rect("file:tiles/t.tileset") != null and marks.rect("file:art/hero.png") == null);
    r.click(try at(r, marks, "file:tiles/t.tileset"));
    try expectEqualStrings("tiles/t.tileset", try doc.getString(sel.b_id, "TileMap2D", "tile_set"));
    r.settle();
    try expect(marks.rect("missing:TileMap2D.tile_set") == null);

    log.expectErr(.{ .contains = "tiles/gone.tileset: error: file not found" });
    try doc.setField(sel.b_id, "TileMap2D", "tile_set", "tiles/gone.tileset");
    r.settle();
    try expect(log.endExpectedErr());
    try expect(marks.rect("missing:TileMap2D.tile_set") != null);
}

fn labelProblems(doc: *doc_mod.Doc) usize {
    var notes: scene.Notes = .{};
    fields.notesOf(&doc.reg.entries[doc.reg.find("Label").?], doc.world(), doc.entity(sel.b_id).?, &notes);
    var n: usize = 0;
    for (notes.all()) |*row| n += @intFromBool(!row.ok);
    return n;
}

test "editor: a Label's font picker lists the font files of the asset folder, the Inspector flags a label with no font, and the scene saves the element" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;
    try r.scratch.write("assets/fonts/ui.ttf", "not parsed");
    r.ed.assets.scan(r.ed);
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "UiNode" });
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "Label" });
    doc.select(sel.b_id);
    r.settle();
    try expect(labelProblems(doc) == 1);

    r.click(try at(r, marks, "asset:Label.font"));
    try expect(marks.rect("file:fonts/ui.ttf") != null and marks.rect("file:art/hero.png") == null);
    r.click(try at(r, marks, "file:fonts/ui.ttf"));
    try expectEqualStrings("fonts/ui.ttf", try doc.getString(sel.b_id, "Label", "font"));
    try doc.setField(sel.b_id, "Label", "text", "Coins 3");
    try doc.setField(sel.b_id, "UiNode", "layer", "menu");
    r.settle();
    try expect(labelProblems(doc) == 0);

    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".UiNode = .{ .layer = \"menu\" }") != null);
    try expect(std.mem.find(u8, saved, ".Label = .{ .text = \"Coins 3\", .font = \"fonts/ui.ttf\" }") != null);
}

test "editor: a duplicated entity's Label keeps the text its source was given, and each label's text then changes on its own" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "Label" });
    const w = doc.world();
    var buf: [16]u8 = undefined;
    ui.Label.setText(w, doc.entity(sel.b_id).?, try std.mem.print(&buf, "Coins {d}", .{5}));
    @memset(&buf, 'x');
    try doc.duplicateEntities(.{ .ids = &.{sel.b_id} });
    const twin = doc.primary().?;
    try expect(twin != sel.b_id);
    try expectEqualStrings("Coins 5", try doc.getString(twin, "Label", "text"));
    ui.Label.setText(w, doc.entity(twin).?, "Coins 6");
    try expectEqualStrings("Coins 5", try doc.getString(sel.b_id, "Label", "text"));
    ui.Label.setText(w, doc.entity(sel.b_id).?, "Coins 7");
    try expectEqualStrings("Coins 6", try doc.getString(twin, "Label", "text"));
}

test "editor: the Inspector edits a Container and a Button: the columns show for a grid only, the looks sit under a header, and the scene saves both" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "UiNode" });
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "Container" });
    try doc.addComponent(.{ .ids = &.{sel.b_id}, .comp = "Button" });
    doc.select(sel.b_id);
    r.settle();
    try expect(marks.rect("label:Container.spacing") != null);
    try expect(marks.rect("label:Container.columns") == null);
    try expect(marks.rect("group:Looks") != null);

    try doc.setField(sel.b_id, "Container", "arrange", ui.Arrange.grid);
    try doc.setField(sel.b_id, "Container", "columns", @as(u32, 3));
    try doc.setField(sel.b_id, "Container", "padding.left", @as(f32, 6));
    try doc.setField(sel.b_id, "UiNode", "fill", ui.Fill.width);
    try doc.setField(sel.b_id, "Button", "name", "start");
    try doc.setField(sel.b_id, "Button", "disabled", true);
    r.settle();
    try expect(marks.rect("label:Container.columns") != null);

    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".UiNode = .{ .fill = .width }") != null);
    try expect(std.mem.find(u8, saved, ".Container = .{ .arrange = .grid, .padding = .{ .left = 6 }, .columns = 3 }") != null);
    try expect(std.mem.find(u8, saved, ".Button = .{ .name = \"start\", .disabled = true }") != null);
}

test "editor: after a rename no file, cache, undo step or recent entry keeps the old path, and a new file under the old name is a file of its own" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write("anim/hero.anim2d", sheet);
    try r.scratch.write("assets/mats/hero.material", sheet);
    r.ed.recent.add("scenes/other.scene");
    const hero = try doc.createSprite(.{ .texture = "art/hero.png", .at = .{} });
    try expectEqual(@as(f32, 4), r.run_assets.texture(sprite(r, hero).texture).w);

    try doc.moveAsset(.{ .root = .assets, .from = "art/hero.png", .to = "art/knight.png" });
    try expectEqualStrings("art/knight.png", sprite(r, hero).texture);
    for ([_][]const u8{ "anim/hero.anim2d", "assets/mats/hero.material" }) |rel| {
        try r.scratch.expectReplaced(.{ .rel = rel, .original = sheet, .old = "art/hero.png", .new = "art/knight.png", .expected_count = 1 });
    }
    try expect(!r.consoleHas("change it by hand"));

    try r.scratch.write("assets/art/hero.png", png_8x8);
    const other = try doc.createSprite(.{ .texture = "art/hero.png", .at = .{} });
    try expectEqual(@as(f32, 4), r.run_assets.texture(sprite(r, hero).texture).w);
    try expectEqual(@as(f32, 8), r.run_assets.texture(sprite(r, other).texture).w);
    const box = try doc.instantiatePrefab("prefabs/box.scene", .{ .x = 5, .y = 5 });

    _ = try doc.openTab("scenes/other.scene");
    try doc.moveAsset(.{ .root = .source, .from = "prefabs/box.scene", .to = "prefabs/crate.scene" });
    try doc.moveAsset(.{ .root = .source, .from = "scenes/other.scene", .to = "scenes/level2.scene" });
    try expectEqualStrings("scenes/level2.scene", doc.activePath());
    r.settle();
    try expectEqualStrings("scenes/level2.scene", r.ed.recent.at(0));

    try doc.switchTab(0);
    try expectEqualStrings("prefabs/crate.scene", prefabOf(r, box));
    try doc.undo();
    try expect(doc.entity(box) == null);
    try doc.undo();
    try std.testing.expectError(error.SaveFailed, doc.undo());
    try expectEqualStrings("Rename file", doc.undoLabel().?);
    try expect(onDisk(r, "assets/art/knight.png"));
    try r.scratch.expectFile("assets/art/hero.png", png_8x8);
    try doc.redo();
    try doc.redo();
    try expectEqualStrings("prefabs/crate.scene", prefabOf(r, box));
    try expectEqualStrings("art/hero.png", sprite(r, other).texture);
}

test "editor: with one folder for the source files and the assets, the panel lists each file once and the pickers and renames find the images" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.run_assets.files.setRoot(r.scratch.path());
    try r.scratch.write("art/hero.png", png);
    try r.scratch.write("prefabs/box.scene", box_prefab);
    r.ed.assets.scan(r.ed);

    try expect(listed(r, "root:source") and !listed(r, "root:assets"));
    try expect(listed(r, "row:art/hero.png") and listed(r, "thumb:art/hero.png") and listed(r, "thumb:prefabs/box.scene"));
    try expectEqual(@as(usize, 4), r.ed.assets.entries.items.len);
    const images = r.ed.assets.collect(r.ed, .images);
    try expectEqual(@as(usize, 1), images.len);
    try expectEqualStrings("art/hero.png", images[0]);

    r.drag(try inPanel(r, "row:art/hero.png"), r.onScreen(.{ .x = 20, .y = 10 }));
    const sid = r.newest("hero") orelse return error.TestUnexpectedResult;
    const marks = &r.ed.inspector.marks;
    r.click(try at(r, marks, "asset:Sprite2D.texture"));
    try expect(marks.rect("file:art/hero.png") != null);
    r.click(try at(r, marks, "none"));
    try expectEqualStrings("", sprite(r, sid).texture);

    r.drag(try inPanel(r, "row:art/hero.png"), try inPanel(r, "folder:prefabs"));
    try expect(onDisk(r, "prefabs/hero.png") and !onDisk(r, "art/hero.png"));
    try r.scratch.expectReplaced(.{ .rel = "prefabs/box.scene", .original = box_prefab, .old = "art/hero.png", .new = "prefabs/hero.png", .expected_count = 1 });
    try expectEqualStrings("Move file", doc.undoLabel().?);
}

const style =
    \\.{
    \\    .version = 1,
    \\    .sprite = "art/hero.png",
    \\    .gain = 2,
    \\}
    \\
;

test "editor: a rename reloads a loaded data file that names the path, drops the one loaded under the old path, and is refused while such a file has unsaved edits" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const styles = &r.game.styles;
    try r.scratch.write("styles/a.style", style);
    try expectEqual(@as(f32, 2), try doc.getDataField(f32, "styles/a.style", "gain"));

    try doc.moveAsset(.{ .root = .assets, .from = "art/hero.png", .to = "art/knight.png" });
    try r.scratch.expectReplaced(.{ .rel = "styles/a.style", .original = style, .old = "art/hero.png", .new = "art/knight.png", .expected_count = 1 });
    try expectEqualStrings("art/knight.png", styles.find("styles/a.style").?.sprite);

    try doc.setDataField("styles/a.style", "gain", @as(f32, 3));
    try std.testing.expectError(error.BadPath, doc.moveAsset(.{ .root = .assets, .from = "art/knight.png", .to = "art/x.png" }));
    try expect(r.consoleHas("styles/a.style has unsaved edits"));
    try expect(onDisk(r, "assets/art/knight.png"));
    try doc.saveData("styles/a.style");

    try doc.moveAsset(.{ .root = .source, .from = "styles/a.style", .to = "styles/b.style" });
    try expect(styles.find("styles/a.style") == null);
    try expectEqual(@as(f32, 3), try doc.getDataField(f32, "styles/b.style", "gain"));
    try expectEqualStrings("art/knight.png", styles.find("styles/b.style").?.sprite);

    try doc.undo();
    try expect(styles.find("styles/b.style") == null);
    try expectEqual(@as(f32, 3), try doc.getDataField(f32, "styles/a.style", "gain"));
    try doc.undo();
    try expectEqual(@as(f32, 2), try doc.getDataField(f32, "styles/a.style", "gain"));
    try doc.undo();
    try expectEqualStrings("art/hero.png", styles.find("styles/a.style").?.sprite);
}

test "editor: an undo step that holds a component's value follows a rename made in another tab" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    const sid = try doc.createSprite(.{ .texture = "", .at = .{} });
    try doc.setField(sid, "Sprite2D", "texture", "art/hero.png");

    _ = try doc.openTab("scenes/other.scene");
    try doc.moveAsset(.{ .root = .assets, .from = "art/hero.png", .to = "art/knight.png" });
    try doc.switchTab(0);
    try expectEqualStrings("art/knight.png", sprite(r, sid).texture);
    try doc.undo();
    try expectEqualStrings("", sprite(r, sid).texture);
    try doc.redo();
    try expectEqualStrings("art/knight.png", sprite(r, sid).texture);

    try doc.switchTab(1);
    try doc.undo();
    try doc.switchTab(0);
    try expectEqualStrings("art/hero.png", sprite(r, sid).texture);
    try doc.undo();
    try doc.redo();
    try expectEqualStrings("art/hero.png", sprite(r, sid).texture);
}

test "editor: a step that would write a deleted file is refused and stays on its stack until the delete is undone, and an open graph follows its file and closes with it" {
    const r = try openProject();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.moveAsset(.{ .root = .assets, .from = "art/hero.png", .to = "art/knight.png" });

    _ = try doc.openTab("prefabs/box.scene");
    try doc.deleteAsset(.{ .root = .source, .path = "scenes/other.scene" });
    try doc.switchTab(0);
    try std.testing.expectError(error.SaveFailed, doc.undo());
    try expect(r.consoleHas("scenes/other.scene was deleted"));
    try expectEqualStrings("Rename file", doc.undoLabel().?);
    try expect(onDisk(r, "assets/art/knight.png") and !onDisk(r, "scenes/other.scene"));

    try doc.switchTab(1);
    try doc.undo();
    try expect(onDisk(r, "scenes/other.scene"));
    try doc.switchTab(0);
    try doc.undo();
    try expect(onDisk(r, "assets/art/hero.png"));
    try r.scratch.expectFile("scenes/other.scene", other_scene);

    try r.scratch.write("graphs/walk.animgraph", ".{ .version = 1 }\n");
    r.ed.anim_editor.open("graphs/walk.animgraph");
    try doc.moveAsset(.{ .root = .source, .from = "graphs", .to = "anim" });
    r.settle();
    try expectEqualStrings("anim/walk.animgraph", r.ed.anim_editor.openPath());
    try doc.deleteAsset(.{ .root = .source, .path = "anim/walk.animgraph" });
    r.settle();
    try expectEqualStrings("", r.ed.anim_editor.openPath());
}
