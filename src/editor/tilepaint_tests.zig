const fields = @import("fields.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
const widgets = @import("widgets.zig");
const c = ig.c;
const sel = @import("selection_tests.zig");
const TilePaint = @import("TilePaint.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Rig = sel.Rig;

const room_id = 1;
const lost_id = 2;
const plain_id = 3;
const columns = 6;
const rows = 4;
const tile_px = 8;
const blank = "....../....../....../......";

const scene_head =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "room", .components = .{ .Transform2D = .{}, .TileMap2D = .{ .tile_set = "t.tileset", .columns = 6, .rows = 4 } } },
    \\        .{ .id = 3, .name = "plain", .components = .{ .Transform2D = .{ .pos = .{ 80, 0 } } } },
    \\
;
const lost_entity =
    \\        .{ .id = 2, .name = "lost", .components = .{ .Transform2D = .{ .pos = .{ 0, 40 } }, .TileMap2D = .{ .tile_set = "gone.tileset", .columns = 6, .rows = 4 } } },
    \\
;
const scene_tail =
    \\    },
    \\}
    \\
;
const tile_scene = scene_head ++ scene_tail;

const tile_set =
    \\.{
    \\    .version = 1,
    \\    .atlas = "tiles.png",
    \\    .tile_size = .{ 8, 8 },
    \\    .tiles = .{
    \\        .{ .index = 1, .name = "wall", .value = 5, .collision = .full, .walkable = false },
    \\        .{ .index = 2, .name = "ledge", .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },
    \\    },
    \\}
    \\
;

fn open() !*Rig {
    return openScene(tile_scene);
}

fn openScene(text: []const u8) !*Rig {
    const r = try Rig.openWith(.{ .text = text, .files = &.{.{ "assets/t.tileset", tile_set }}, .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = 4 * tile_px, .h = tile_px } }} });
    r.ed.doc.select(room_id);
    r.settle();
    return r;
}

fn room(r: *Rig) tilemap2d.Map {
    return tilemap2d.Map.of(r.ed.doc.world(), r.ed.doc.entity(room_id).?).?;
}

fn at(r: *Rig, x: i32, y: i32) ig.ImVec2 {
    return r.onScreen(room(r).worldOf(.{ .x = x, .y = y }));
}

fn stroke(r: *Rig, from: ig.ImVec2, to: ig.ImVec2) void {
    r.mouseTo(from);
    r.button(.{ .down = true });
    r.mouseTo(to);
    r.button(.{ .down = false });
}

fn expectCells(r: *Rig, want: []const u8) !void {
    var got: [rows * (columns + 1) - 1]u8 = undefined;
    const map = room(r);
    for (0..rows) |y| {
        for (0..columns) |x| {
            const tile = map.get(@intCast(x), @intCast(y));
            got[y * (columns + 1) + x] = if (tile == tilemap2d.empty) '.' else '0' + @as(u8, @intCast(tile));
        }
        if (y + 1 < rows) got[y * (columns + 1) + columns] = '/';
    }
    try expectEqualStrings(want, &got);
}

fn pickTile(r: *Rig, index: u16) !void {
    r.settle();
    var kb: [16]u8 = undefined;
    const q = r.ed.tile_paint.marks.rect(try std.mem.print(&kb, "tile:{d}", .{index})) orelse return error.TestUnexpectedResult;
    r.click(.{ .x = q[0] + q[2] * 0.5, .y = q[1] + q[3] * 0.5 });
    try expectEqual(index, r.ed.tile_paint.tile);
}

test "editor: the tile brush paints every cell of a fast drag as one undo step that undo restores, Shift erases, cells off the map are ignored, and the saved scene holds the cells" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;

    try pickTile(r, 1);
    try expectEqual(@as(?TilePaint.Tool, .brush), r.ed.tile_paint.tool);
    stroke(r, at(r, 0, 0), at(r, 5, 3));
    try expectCells(r, "1...../.11.../...11./.....1");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Paint tiles", doc.undoLabel().?);
    try r.expectSelection(&.{room_id});

    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".cells = \"1 .*6 1*2 .*6 1*2 .*6 1\"") != null);

    try doc.undo();
    try expectCells(r, blank);
    try expect(!doc.canUndo());
    try doc.redo();
    try expectCells(r, "1...../.11.../...11./.....1");

    try pickTile(r, 2);
    stroke(r, at(r, -3, 1), at(r, 1, 1));
    try expectCells(r, "1...../221.../...11./.....1");
    stroke(r, at(r, 5, 5), at(r, 5, 9));
    try expectEqual(@as(u32, columns), room(r).grid.columns);
    try expectEqual(@as(u32, rows), room(r).grid.rows);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    stroke(r, at(r, 0, 1), at(r, 1, 1));
    r.key(.{ .k = c.ImGuiMod_Shift, .down = false });
    try expectCells(r, "1...../..1.../...11./.....1");
    try expectEqualStrings("Erase tiles", doc.undoLabel().?);
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);
    try doc.undo();
    try expectCells(r, "1...../221.../...11./.....1");

    r.press(c.ImGuiKey_Escape);
    try expect(r.ed.tile_paint.tool == null);
    stroke(r, at(r, 0, 3), at(r, 3, 3));
    try expectCells(r, "1...../221.../...11./.....1");
}

test "editor: the tile line tool puts a straight line of cells down when the button is let go, as one undo step" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    try pickTile(r, 1);
    r.press(c.ImGuiKey_L);
    try expectEqual(@as(?TilePaint.Tool, .line), r.ed.tile_paint.tool);

    r.mouseTo(at(r, 0, 0));
    r.button(.{ .down = true });
    r.mouseTo(at(r, 5, 0));
    r.mouseTo(at(r, 3, 3));
    try expectCells(r, blank);
    r.button(.{ .down = false });
    try expectCells(r, "1...../.1..../..1.../...1..");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Tile line", doc.undoLabel().?);

    stroke(r, at(r, 5, 3), at(r, 5, 0));
    try expectCells(r, "1....1/.1...1/..1..1/...1.1");
    try doc.undo();
    try expectCells(r, "1...../.1..../..1.../...1..");
    try doc.undo();
    try expectCells(r, blank);
    try expect(!doc.canUndo());
}

test "editor: the tile rectangle tool fills the cells between press and release, with Alt only their outline, each as one undo step" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    try pickTile(r, 1);
    r.press(c.ImGuiKey_U);

    stroke(r, at(r, 4, 3), at(r, 1, 1));
    try expectCells(r, "....../.1111./.1111./.1111.");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Tile rectangle", doc.undoLabel().?);
    stroke(r, at(r, 1, 1), at(r, 4, 3));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expectCells(r, blank);

    try pickTile(r, 2);
    r.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    stroke(r, at(r, 0, 0), at(r, 5, 3));
    r.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    try expectCells(r, "222222/2....2/2....2/222222");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expectCells(r, blank);
}

test "editor: the tile fill tool fills the clicked region and stops at other tiles, as one undo step" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    try pickTile(r, 1);
    r.press(c.ImGuiKey_L);
    stroke(r, at(r, 2, 0), at(r, 2, 3));
    try pickTile(r, 3);
    r.press(c.ImGuiKey_G);
    try expectEqual(@as(?TilePaint.Tool, .fill), r.ed.tile_paint.tool);

    r.click(at(r, 0, 1));
    try expectCells(r, "331.../331.../331.../331...");
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqualStrings("Fill tiles", doc.undoLabel().?);
    r.click(at(r, 1, 2));
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.clickWith(c.ImGuiMod_Shift, at(r, 2, 2));
    try expectCells(r, "33..../33..../33..../33....");
    try doc.undo();
    try doc.undo();
    try expectCells(r, "..1.../..1.../..1.../..1...");
}

test "editor: the tile erase tool empties the cells of a drag as one undo step, and the pick tool makes a cell's tile the brush" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    try pickTile(r, 2);
    r.press(c.ImGuiKey_U);
    stroke(r, at(r, 0, 0), at(r, 5, 1));
    try pickTile(r, 1);

    r.press(c.ImGuiKey_D);
    try expectEqual(@as(?TilePaint.Tool, .erase), r.ed.tile_paint.tool);
    stroke(r, at(r, 1, 0), at(r, 4, 0));
    try expectCells(r, "2....2/222222/....../......");
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqualStrings("Erase tiles", doc.undoLabel().?);
    try doc.undo();
    try expectCells(r, "222222/222222/....../......");

    r.press(c.ImGuiKey_I);
    try expectEqual(@as(?TilePaint.Tool, .pick), r.ed.tile_paint.tool);
    r.click(at(r, 3, 1));
    try expectEqual(@as(u16, 2), r.ed.tile_paint.tile);
    try expectEqual(@as(?TilePaint.Tool, .brush), r.ed.tile_paint.tool);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    r.click(at(r, 0, 3));
    try expectCells(r, "222222/222222/....../2.....");

    r.press(c.ImGuiKey_I);
    r.click(at(r, 3, 2));
    try expectEqual(tilemap2d.empty, r.ed.tile_paint.tile);
}

test "editor: a tile stroke on a map whose tile set is missing, or with no map selected, changes nothing and the Console says why" {
    log.expectErr(.{ .contains = "gone.tileset: error: file not found" });
    const r = try openScene(scene_head ++ lost_entity ++ scene_tail);
    defer r.close();
    try expect(log.endExpectedErr());
    const doc = &r.ed.doc;
    try pickTile(r, 1);

    doc.select(lost_id);
    r.settle();
    stroke(r, r.onScreen(.{ .x = 4, .y = 44 }), r.onScreen(.{ .x = 28, .y = 44 }));
    try expect(!doc.canUndo());
    try expect(r.consoleHas("tile paint: #2 is not painted"));
    try expect(r.consoleHas("gone.tileset"));
    try expect(tilemap2d.Map.of(doc.world(), doc.entity(lost_id).?) == null);

    doc.select(plain_id);
    r.settle();
    stroke(r, at(r, 0, 0), at(r, 3, 0));
    try expect(!doc.canUndo());
    try expect(r.consoleHas("select an entity with a TileMap2D"));
    try expectCells(r, blank);

    const corner = at(r, 0, 0);
    try doc.setField(room_id, "Transform2D", "scale", m.Vec2{ .x = 0, .y = 0 });
    doc.select(room_id);
    r.settle();
    stroke(r, corner, .{ .x = corner.x + 40, .y = corner.y });
    try expect(r.consoleHas("it has no cell under the pointer"));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectCells(r, blank);
}

test "editor: the Tile Palette shows the data of the hovered tile, its tool buttons and the shortcuts pick a tool, and the stamp tool and Esc end it" {
    const r = try open();
    defer r.close();
    const marks = &r.ed.tile_paint.marks;
    try expect(r.ed.panelOpen(.tile_palette));

    const q = marks.rect("tile:1").?;
    r.mouseTo(.{ .x = q[0] + q[2] * 0.5, .y = q[1] + q[3] * 0.5 });
    r.settle();
    try expectEqualStrings("tile 1\nname wall\nvalue 5\ncollision full\nwalkable no\none-way no\ntrigger no", marks.tooltip());
    const ledge = marks.rect("tile:2").?;
    r.mouseTo(.{ .x = ledge[0] + ledge[2] * 0.5, .y = ledge[1] + ledge[3] * 0.5 });
    r.settle();
    try expectEqualStrings("tile 2\nname ledge\nvalue 0\ncollision rect 0 0.5 1 0.5\nwalkable yes\none-way no\ntrigger no", marks.tooltip());
    try expect(marks.rect("tile:3") != null and marks.rect("tile:4") == null);

    inline for (.{ c.ImGuiKey_B, c.ImGuiKey_L, c.ImGuiKey_U, c.ImGuiKey_G, c.ImGuiKey_D, c.ImGuiKey_I }, comptime std.enums.values(TilePaint.Tool)) |key, tool| {
        r.press(key);
        try expectEqual(@as(?TilePaint.Tool, tool), r.ed.tile_paint.tool);
    }
    const fill = marks.rect("tool:fill").?;
    r.click(.{ .x = fill[0] + fill[2] * 0.5, .y = fill[1] + fill[3] * 0.5 });
    try expectEqual(@as(?TilePaint.Tool, .fill), r.ed.tile_paint.tool);
    try pickTile(r, 3);
    try expectEqual(@as(?TilePaint.Tool, .fill), r.ed.tile_paint.tool);

    try r.scratch.write("prefabs/crate.scene", ".{ .version = 1, .components = .{\n    .Transform2D = .{},\n} }\n");
    r.ed.stamp.pick(.{ .ed = r.ed, .file = "prefabs/crate.scene" });
    try expect(r.ed.tile_paint.tool == null and r.ed.stamp.path() != null);
    r.press(c.ImGuiKey_B);
    try expect(r.ed.tile_paint.tool == .brush and r.ed.stamp.path() == null);
    r.press(c.ImGuiKey_Escape);
    try expect(r.ed.tile_paint.tool == null);
    r.press(c.ImGuiKey_G);
    try expect(r.ed.tile_paint.tool == null);

    r.ed.doc.select(plain_id);
    r.settle();
    try expect(marks.rect("tile:0") == null and marks.rect("tool:brush") != null);
}

test "editor: while the game plays no key, toolbar button or Tile Palette click changes the tool, and after Stop they do again" {
    const r = try open();
    defer r.close();
    const ed = r.ed;
    try pickTile(r, 1);
    try expectEqual(@as(?TilePaint.Tool, .brush), ed.tile_paint.tool);

    try ed.doc.play();
    r.settle();
    inline for (.{ c.ImGuiKey_D, c.ImGuiKey_S, c.ImGuiKey_R, c.ImGuiKey_L, c.ImGuiKey_U, c.ImGuiKey_G, c.ImGuiKey_I, c.ImGuiKey_Escape }) |key| r.press(key);
    const fill = ed.tile_paint.marks.rect("tool:fill").?;
    r.click(.{ .x = fill[0] + fill[2] * 0.5, .y = fill[1] + fill[3] * 0.5 });
    const tile = ed.tile_paint.marks.rect("tile:2").?;
    r.click(.{ .x = tile[0] + tile[2] * 0.5, .y = tile[1] + tile[3] * 0.5 });
    try expectEqual(@as(?TilePaint.Tool, .brush), ed.tile_paint.tool);
    try expectEqual(@as(u16, 1), ed.tile_paint.tile);
    try expect(!ed.key_transform.on());

    ed.doc.stop();
    r.settle();
    try expectEqual(@as(?TilePaint.Tool, .brush), ed.tile_paint.tool);
    r.press(c.ImGuiKey_D);
    try expectEqual(@as(?TilePaint.Tool, .erase), ed.tile_paint.tool);
    r.press(c.ImGuiKey_Escape);
    try expect(ed.tile_paint.tool == null);
}

test "editor: a click on a painted cell of a TileMap2D in the Scene view selects it, and F frames its whole grid" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    doc.select(null);
    room(r).set(4, 2, 1);
    r.settle();

    r.click(at(r, 4, 2));
    try r.expectSelection(&.{room_id});
    const focus = doc.focusOf(room_id).?;
    try expect(focus.bounds.?.eql(.{ .size = .{ .x = columns * tile_px, .y = rows * tile_px } }));

    r.mouseTo(at(r, 4, 2));
    r.press(c.ImGuiKey_F);
    try expect(r.ed.viewport.cam_move.active());
    try expectEqual(@as(f32, columns * tile_px / 2), r.ed.viewport.cam_move.to.center.x);
    try expectEqual(@as(f32, rows * tile_px / 2), r.ed.viewport.cam_move.to.center.y);
}

test "editor: the Tile Palette of a tile set of 40000 tiles draws only the tiles inside the panel" {
    const side = 200;
    const r = try Rig.openWith(.{
        .text = tile_scene,
        .files = &.{.{ "assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 } }" }},
        .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = side * tile_px, .h = side * tile_px } }},
    });
    defer r.close();
    r.ed.doc.select(room_id);
    r.settle();
    try expectEqual(@as(u32, side * side), room(r).tile_set.count);

    const marks = &r.ed.tile_paint.marks;
    var drawn: usize = 0;
    for (marks.marks[0..marks.mark_n]) |mk| {
        if (std.mem.startsWith(u8, mk.key[0..mk.len], "tile:")) drawn += 1;
    }
    try expect(drawn >= 100 and drawn <= 400);
    try expect(marks.mark_n < marks.marks.len);
    try expect(marks.rect("tile:0") != null and marks.rect("tile:201") != null);
    try expect(marks.rect("tile:199") == null and marks.rect("tile:39999") == null);
    try pickTile(r, 201);
}

fn clickMark(r: *Rig, marks: *const widgets.State, key: []const u8) !void {
    r.settle();
    const q = marks.rect(key) orelse {
        log.err("no widget called '{s}' was drawn\n", .{key});
        return error.TestUnexpectedResult;
    };
    r.click(.{ .x = q[0] + @min(q[2] * 0.5, 12), .y = q[1] + q[3] * 0.5 });
    r.settle();
}

fn typeIn(r: *Rig, key: []const u8, chars: [:0]const u8) !void {
    return typeInto(r, &r.ed.inspector.marks, key, chars);
}

fn typeInto(r: *Rig, marks: *const widgets.State, key: []const u8, chars: [:0]const u8) !void {
    try clickMark(r, marks, key);
    r.chord(c.ImGuiKey_A);
    r.typeText(chars);
    r.press(c.ImGuiKey_Enter);
}

test "editor: New tile set... on the tile_set field writes a .tileset from a picked image and a typed tile size, names it in the field as one undo step, and the map loads it" {
    const r = try Rig.openWith(.{
        .text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{ .id = 1, .name = "room", .components = .{ .Transform2D = .{}, .TileMap2D = .{ .columns = 6, .rows = 4 } } },
        \\    },
        \\}
        \\
        ,
        .files = &.{ .{ "assets/art/tiles.png", "an image the rig gives a size" }, .{ "assets/art/spaced.png", "an image the rig gives a size" } },
        .textures_without_file = &.{ .{ .path = "art/tiles.png", .image = .{ .w = 4 * tile_px, .h = 2 * tile_px } }, .{ .path = "art/spaced.png", .image = .{ .w = 36, .h = 20 } } },
    });
    defer r.close();
    const doc = &r.ed.doc;
    doc.select(room_id);
    r.settle();
    const inspector = &r.ed.inspector.marks;
    const map = doc.world().get(tilemap2d.TileMap2D, doc.entity(room_id).?).?;
    try expectEqualStrings("", map.tile_set);

    try clickMark(r, inspector, "new_tile_set:TileMap2D.tile_set");
    try clickMark(r, inspector, "tile_set_create");
    try expectEqualStrings("", doc.world().get(tilemap2d.TileMap2D, doc.entity(room_id).?).?.tile_set);
    try clickMark(r, inspector, "tile_set_image");
    try clickMark(r, inspector, "file:art/tiles.png");
    try typeIn(r, "tile_set_w", "8");
    try typeIn(r, "tile_set_h", "8");
    try clickMark(r, inspector, "tile_set_create");

    try r.scratch.expectFile("assets/art/tiles.tileset",
        \\.{
        \\    .version = 1,
        \\    .atlas = "art/tiles.png",
        \\    .tile_size = .{ 8, 8 },
        \\}
        \\
    );
    try expectEqualStrings("art/tiles.tileset", room(r).map.tile_set);
    try expectEqual(@as(u32, 8), room(r).tile_set.count);
    try expectEqual(@as(u32, 4), room(r).tile_set.columns);
    try expect(inspector.rect("tile_set_create") == null);

    try pickTile(r, 5);
    stroke(r, at(r, 1, 1), at(r, 1, 1));
    try expectEqual(@as(u16, 5), room(r).get(1, 1));

    try doc.undo();
    try doc.undo();
    try expectEqualStrings("", doc.world().get(tilemap2d.TileMap2D, doc.entity(room_id).?).?.tile_set);
    try clickMark(r, inspector, "new_tile_set:TileMap2D.tile_set");
    try clickMark(r, inspector, "tile_set_image");
    try clickMark(r, inspector, "file:art/tiles.png");
    try clickMark(r, inspector, "tile_set_create");
    try expectEqualStrings("", doc.world().get(tilemap2d.TileMap2D, doc.entity(room_id).?).?.tile_set);
    try expect(inspector.rect("tile_set_create") != null);

    try clickMark(r, inspector, "tile_set_image");
    try clickMark(r, inspector, "file:art/spaced.png");
    try typeIn(r, "tile_set_w", "8");
    try typeIn(r, "tile_set_h", "8");
    try typeIn(r, "tile_set_margin", "1");
    try typeIn(r, "tile_set_spacing", "2");
    try clickMark(r, inspector, "tile_set_create");
    try r.scratch.expectFile("assets/art/spaced.tileset",
        \\.{
        \\    .version = 1,
        \\    .atlas = "art/spaced.png",
        \\    .tile_size = .{ 8, 8 },
        \\    .margin = 1,
        \\    .spacing = 2,
        \\}
        \\
    );
    try expectEqualStrings("art/spaced.tileset", room(r).map.tile_set);
    try expectEqual(@as(u32, 3), room(r).tile_set.columns);
    try expectEqual(@as(u32, 6), room(r).tile_set.count);
    try expect(room(r).tile_set.rect(4).eql(m.Rect.r(11, 11, 8, 8)));
}

test "editor: with Collision on, a click on a tile of the Tile Palette goes from no collision to the whole tile to its lower half and back and changes only the line of that tile in a file written by hand, a tile with a rect of its own keeps it, each click is one undo step, and the painted cells stay" {
    const by_hand =
        \\// the tiles of the room
        \\.{
        \\    .version = 1,
        \\    .atlas = "tiles.png", // 4 tiles
        \\
        \\    .tile_size = .{ 8, 8 },
        \\    .tiles = .{
        \\        .{ .index = 1, .name = "wall", .value = 5, .collision = .full, .walkable = false }, // solid
        \\
        \\        // the ledge blocks its lower half
        \\        .{ .index = 2, .name = "ledge", .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },
        \\        .{ .index = 3, .name = "step", .collision = .{ .rect = .{ 0, 0.75, 0.5, 0.25 } } },
        \\    },
        \\}
        \\
    ;
    const r = try Rig.openWith(.{ .text = tile_scene, .files = &.{.{ "assets/t.tileset", by_hand }}, .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = 4 * tile_px, .h = tile_px } }} });
    defer r.close();
    const doc = &r.ed.doc;
    doc.select(room_id);
    r.settle();
    const palette = &r.ed.tile_paint.marks;

    try pickTile(r, 1);
    stroke(r, at(r, 0, 0), at(r, 2, 0));
    try expectCells(r, "111.../....../....../......");

    try clickMark(r, palette, "mode:collision");
    try expectEqual(TilePaint.Mode.collision, r.ed.tile_paint.mode);
    try clickMark(r, palette, "tile:0");
    try expectEqual(@as(u16, 1), r.ed.tile_paint.tile);
    try expect(room(r).tile_set.tile(0).?.collision == .full);
    try expectEqualStrings("Tile collision", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = "assets/t.tileset", .original = by_hand, .old = "        .{ .index = 1,", .new = "        .{ .index = 0, .collision = .full },\n        .{ .index = 1,", .expected_count = 1 });
    try expectCells(r, "111.../....../....../......");

    try clickMark(r, palette, "tile:0");
    try expect(room(r).tile_set.tile(0).?.collision.rect.eql(m.Rect.r(0, 0.5, 1, 0.5)));
    try clickMark(r, palette, "tile:0");
    try expect(room(r).tile_set.tile(0).?.collision == .none);
    try r.scratch.expectFile("assets/t.tileset", by_hand);

    try clickMark(r, palette, "tile:2");
    try expect(room(r).tile_set.tile(2).?.collision == .none);
    try r.scratch.expectReplaced(.{ .rel = "assets/t.tileset", .original = by_hand, .old = ".{ .index = 2, .name = \"ledge\", .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } }", .new = ".{ .index = 2, .name = \"ledge\" }", .expected_count = 1 });

    const undo_steps = doc.undo_stack.items.len;
    try clickMark(r, palette, "tile:3");
    try expect(room(r).tile_set.tile(3).?.collision.rect.eql(m.Rect.r(0, 0.75, 0.5, 0.25)));
    try expectEqual(undo_steps, doc.undo_stack.items.len);
    try expect(std.mem.find(u8, palette.tooltip(), "a rect of its own that a click leaves as it is") != null);

    try doc.undo();
    r.settle();
    try expect(room(r).tile_set.tile(2).?.collision == .rect);
    try doc.undo();
    try doc.undo();
    try doc.undo();
    r.settle();
    try r.scratch.expectFile("assets/t.tileset", by_hand);
    try expect(room(r).tile_set.tile(0).?.collision == .none);
    try expectCells(r, "111.../....../....../......");
    try expectEqualStrings("Paint tiles", doc.undoLabel().?);

    try clickMark(r, palette, "mode:collision");
    try clickMark(r, palette, "tile:2");
    try expectEqual(@as(u16, 2), r.ed.tile_paint.tile);
    try r.scratch.expectFile("assets/t.tileset", by_hand);
}

test "editor: with One-way or Trigger on, a click on a tile of the Tile Palette turns that flag on and the other off in the line of the tile, a second click turns it off, and each click is one undo step" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    const palette = &r.ed.tile_paint.marks;

    try clickMark(r, palette, "mode:one_way");
    try expectEqual(TilePaint.Mode.one_way, r.ed.tile_paint.mode);
    try clickMark(r, palette, "tile:0");
    try expect(room(r).tile_set.tile(0).?.one_way and !room(r).tile_set.tile(0).?.trigger);
    try expectEqualStrings("Tile one-way", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = "assets/t.tileset", .original = tile_set, .old = "        .{ .index = 1,", .new = "        .{ .index = 0, .one_way = true },\n        .{ .index = 1,", .expected_count = 1 });

    try clickMark(r, palette, "mode:trigger");
    try expectEqual(TilePaint.Mode.trigger, r.ed.tile_paint.mode);
    try clickMark(r, palette, "tile:0");
    try expect(room(r).tile_set.tile(0).?.trigger and !room(r).tile_set.tile(0).?.one_way);
    try expectEqualStrings("Tile trigger", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = "assets/t.tileset", .original = tile_set, .old = "        .{ .index = 1,", .new = "        .{ .index = 0, .trigger = true },\n        .{ .index = 1,", .expected_count = 1 });
    try expect(std.mem.find(u8, palette.tooltip(), "one-way no\ntrigger yes") != null);

    try clickMark(r, palette, "tile:0");
    try expect(!room(r).tile_set.tile(0).?.trigger);
    try r.scratch.expectFile("assets/t.tileset", tile_set);

    try clickMark(r, palette, "tile:2");
    try expect(room(r).tile_set.tile(2).?.trigger and room(r).tile_set.tile(2).?.collision == .rect);
    try r.scratch.expectReplaced(.{ .rel = "assets/t.tileset", .original = tile_set, .old = ".collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },", .new = ".collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } }, .trigger = true },", .expected_count = 1 });

    for (0..4) |_| try doc.undo();
    r.settle();
    try r.scratch.expectFile("assets/t.tileset", tile_set);
    try expect(!doc.canUndo());
    try expect(!room(r).tile_set.tile(0).?.one_way and !room(r).tile_set.tile(2).?.trigger);
}

test "editor: the collision_layer of a TileMap2D is picked from the layers of the game's Collider2D, and a layer the game lacks is noted" {
    const r = try open();
    defer r.close();
    const doc = &r.ed.doc;
    const inspector = &r.ed.inspector.marks;

    try clickMark(r, inspector, "pick:TileMap2D.collision_layer");
    try expect(inspector.rect("opt:world") != null and inspector.rect("opt:player") != null);
    try clickMark(r, inspector, "opt:player");
    try expectEqualStrings("player", room(r).map.collision_layer);

    const problems = struct {
        fn of(rig: *Rig) usize {
            const d = &rig.ed.doc;
            const i = d.reg.find("TileMap2D").?;
            const e = d.entity(room_id).?;
            var out: scene.Notes = .{};
            fields.pickNotes(.{ .reg = d.reg, .w = d.world(), .e = e, .en = &d.reg.entries[i], .bytes = d.world().componentBytes(e, d.reg.ids[i]).?, .out = &out });
            var n: usize = 0;
            for (out.all()) |*row| {
                if (!row.ok and std.mem.find(u8, row.message(), "collision_layer: the Collider2D of the game has no layer 'walls'") != null) n += 1;
            }
            return n;
        }
    };
    try expectEqual(@as(usize, 0), problems.of(r));
    try doc.setField(room_id, "TileMap2D", "collision_layer", "walls");
    try expectEqual(@as(usize, 1), problems.of(r));
}

fn openBlocks() !*Rig {
    const r = try Rig.openWith(.{
        .text = tile_scene,
        .files = &.{.{ "assets/t.tileset", ".{ .version = 1, .atlas = \"tiles.png\", .tile_size = .{ 8, 8 } }" }},
        .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = 4 * tile_px, .h = 2 * tile_px } }},
    });
    r.ed.doc.select(room_id);
    r.settle();
    return r;
}

fn pickBlock(r: *Rig, from: u16, to: u16) !void {
    r.settle();
    var kb: [16]u8 = undefined;
    const a = r.ed.tile_paint.marks.rect(try std.mem.print(&kb, "tile:{d}", .{from})) orelse return error.TestUnexpectedResult;
    const b = r.ed.tile_paint.marks.rect(try std.mem.print(&kb, "tile:{d}", .{to})) orelse return error.TestUnexpectedResult;
    stroke(r, .{ .x = a[0] + a[2] * 0.5, .y = a[1] + a[3] * 0.5 }, .{ .x = b[0] + b[2] * 0.5, .y = b[1] + b[3] * 0.5 });
    r.settle();
}

test "editor: a drag over 2 by 2 tiles of the Tile Palette picks them as a block, a brush click paints its 4 cells in one undo step, a brush drag repeats the block side by side, the rectangle repeats it from the cell of the press, and the fill repeats it over the joined cells" {
    const r = try openBlocks();
    defer r.close();
    const doc = &r.ed.doc;

    try pickBlock(r, 0, 5);
    try expectEqual(@as(u16, 0), r.ed.tile_paint.tile);
    try expectEqual([2]u16{ 2, 2 }, r.ed.tile_paint.block);
    try expectEqual(@as(?TilePaint.Tool, .brush), r.ed.tile_paint.tool);

    stroke(r, at(r, 1, 1), at(r, 1, 1));
    try expectCells(r, "....../.01.../.45.../......");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expectCells(r, blank);
    try expect(!doc.canUndo());

    stroke(r, at(r, 0, 0), at(r, 3, 0));
    try expectCells(r, "0101../4545../....../......");
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    r.press(c.ImGuiKey_U);
    stroke(r, at(r, 5, 3), at(r, 1, 2));
    try expectCells(r, "0101../4545../.45454/.01010");
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.mouseTo(at(r, 0, 2));
    r.press(c.ImGuiKey_G);
    stroke(r, at(r, 0, 2), at(r, 0, 2));
    try expectCells(r, "0101../4545../045454/401010");
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);

    try pickBlock(r, 6, 6);
    try expectEqual([2]u16{ 1, 1 }, r.ed.tile_paint.block);
    try expectEqual(@as(u16, 6), r.ed.tile_paint.tile);
}

test "editor: the flip key and the turn key flip and turn the picked block, the cells it paints hold each tile flipped and turned, the saved scene writes them with h and r, the line repeats a block a block apart, the pick tool takes a cell as it is, and a new pick in the palette is plain again" {
    const r = try openBlocks();
    defer r.close();
    const doc = &r.ed.doc;
    const Orient = tilemap2d.Orient;

    try pickBlock(r, 0, 1);
    try expectEqual([2]u16{ 2, 1 }, r.ed.tile_paint.block);
    var nb: [160]u8 = undefined;
    try expect(std.mem.find(u8, r.ed.tile_paint.note(&nb), "X flips, Z turns") != null);

    r.press(c.ImGuiKey_X);
    try expectEqual(Orient{ .flip = true }, r.ed.tile_paint.orient);
    stroke(r, at(r, 0, 0), at(r, 0, 0));
    try expectCells(r, "10..../....../....../......");
    try expectEqual(Orient{ .flip = true }, room(r).orient(0, 0));
    try expectEqual(Orient{ .flip = true }, room(r).orient(1, 0));

    r.press(c.ImGuiKey_Z);
    try expectEqual(Orient{ .flip = true, .turns = 1 }, r.ed.tile_paint.orient);
    stroke(r, at(r, 3, 0), at(r, 3, 0));
    try expectCells(r, "10.1../...0../....../......");
    try expectEqual(Orient{ .flip = true, .turns = 1 }, room(r).orient(3, 1));

    try pickBlock(r, 2, 2);
    try expectEqual(Orient{}, r.ed.tile_paint.orient);
    r.press(c.ImGuiKey_Z);
    stroke(r, at(r, 5, 0), at(r, 5, 0));
    try expectEqual(Orient{ .turns = 1 }, room(r).orient(5, 0));

    try pickBlock(r, 4, 5);
    r.press(c.ImGuiKey_L);
    stroke(r, at(r, 0, 3), at(r, 5, 3));
    try expectCells(r, "10.1.2/...0../....../454545");
    try expectEqualStrings("Tile line", doc.undoLabel().?);
    try expectEqual(@as(usize, 4), doc.undo_stack.items.len);

    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".cells = \"1h 0h . 1hr . 2r .*3 0hr .*8 4 5 4 5 4 5\"") != null);

    r.press(c.ImGuiKey_I);
    r.click(at(r, 3, 1));
    try expectEqual(@as(u16, 0), r.ed.tile_paint.tile);
    try expectEqual([2]u16{ 1, 1 }, r.ed.tile_paint.block);
    try expectEqual(Orient{ .flip = true, .turns = 1 }, r.ed.tile_paint.orient);
    stroke(r, at(r, 0, 2), at(r, 0, 2));
    try expectEqual(Orient{ .flip = true, .turns = 1 }, room(r).orient(0, 2));

    try doc.undo();
    try doc.undo();
    try expectCells(r, "10.1.2/...0../....../......");
    try doc.redo();
    try expectEqual(Orient{}, room(r).orient(0, 3));
    try doc.undo();
    try doc.undo();
    try doc.undo();
    try doc.undo();
    try expectCells(r, blank);
    try expectEqual(Orient{}, room(r).orient(0, 0));
}

test "editor: the fields above the tiles of the Tile Palette edit the picked tile's name, value, walkable, collision with its rect, one-way and trigger; each edit changes only the line of that tile and is one undo step, a rect with no area inside the tile is refused with a note, and a rect of its own is edited there" {
    const by_hand =
        \\// the tiles of the room
        \\.{
        \\    .version = 1,
        \\    .atlas = "tiles.png", // 4 tiles
        \\
        \\    .tile_size = .{ 8, 8 },
        \\    .tiles = .{
        \\        .{ .index = 1, .value = 5, .name = "wall", .collision = .full, .walkable = false }, // solid
        \\
        \\        // a step in the corner
        \\        .{ .index = 3, .name = "step", .collision = .{ .rect = .{ 0, 0.75, 0.5, 0.25 } } },
        \\    },
        \\}
        \\
    ;
    const wall = ".{ .index = 1, .value = 5, .name = \"wall\", .collision = .full, .walkable = false }";
    const r = try Rig.openWith(.{ .text = tile_scene, .files = &.{.{ "assets/t.tileset", by_hand }}, .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = 4 * tile_px, .h = tile_px } }} });
    defer r.close();
    const doc = &r.ed.doc;
    doc.select(room_id);
    r.settle();
    const palette = &r.ed.tile_paint.marks;
    const file = "assets/t.tileset";

    try pickTile(r, 1);
    try typeInto(r, palette, "tile_name", "brick");
    try expectEqualStrings("brick", room(r).tile_set.tile(1).?.name);
    try expectEqualStrings("Tile name", doc.undoLabel().?);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = wall, .new = ".{ .index = 1, .value = 5, .name = \"brick\", .collision = .full, .walkable = false }", .expected_count = 1 });
    try doc.undo();
    r.settle();
    try r.scratch.expectFile(file, by_hand);
    try expectEqualStrings("wall", room(r).tile_set.tile(1).?.name);

    try typeInto(r, palette, "tile_value", "-3");
    try expectEqual(@as(i32, -3), room(r).tile_set.tile(1).?.value);
    try expectEqualStrings("Tile value", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = ".value = 5,", .new = ".value = -3,", .expected_count = 1 });

    try clickMark(r, palette, "tile_walkable");
    try expect(room(r).tile_set.tile(1).?.walkable);
    try expectEqualStrings("Tile walkable", doc.undoLabel().?);

    try clickMark(r, palette, "tile_collision");
    try clickMark(r, palette, "opt:rect");
    try expect(room(r).tile_set.tile(1).?.collision.rect.eql(m.Rect.r(0, 0.5, 1, 0.5)));
    try expectEqualStrings("Tile collision", doc.undoLabel().?);
    try typeInto(r, palette, "tile_rect_w", "0.25");
    try expect(room(r).tile_set.tile(1).?.collision.rect.eql(m.Rect.r(0, 0.5, 0.25, 0.5)));
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = wall, .new = ".{ .index = 1, .value = -3, .name = \"wall\", .collision = .{ .rect = .{ 0, 0.5, 0.25, 0.5 } } }", .expected_count = 1 });
    try expectEqual(@as(usize, 4), doc.undo_stack.items.len);

    const before_refusal = try r.scratch.read(file);
    defer fileio.alloc.free(before_refusal);
    try expect(palette.rect("tile_refused") == null);
    try typeInto(r, palette, "tile_rect_w", "2");
    try expect(palette.rect("tile_refused") != null);
    try expect(std.mem.find(u8, r.ed.tile_paint.refused[0..r.ed.tile_paint.refused_len], "A rect of 0 0.5 2 0.5 is refused") != null);
    try typeInto(r, palette, "tile_rect_h", "0");
    try expect(std.mem.find(u8, r.ed.tile_paint.refused[0..r.ed.tile_paint.refused_len], "A rect of 0 0.5 0.25 0 is refused") != null);
    try typeInto(r, palette, "tile_rect_x", "-0.5");
    try expect(palette.rect("tile_refused") != null);
    try r.scratch.expectFile(file, before_refusal);
    try expectEqual(@as(usize, 4), doc.undo_stack.items.len);
    try expect(room(r).tile_set.tile(1).?.collision.rect.eql(m.Rect.r(0, 0.5, 0.25, 0.5)));

    try clickMark(r, palette, "tile_one_way");
    try expect(palette.rect("tile_refused") == null);
    try expect(room(r).tile_set.tile(1).?.one_way);
    try clickMark(r, palette, "tile_trigger");
    try expect(room(r).tile_set.tile(1).?.trigger and !room(r).tile_set.tile(1).?.one_way);
    try expectEqualStrings("Tile trigger", doc.undoLabel().?);
    try clickMark(r, palette, "mode:trigger");
    try clickMark(r, palette, "tile:1");
    try expect(!room(r).tile_set.tile(1).?.trigger);
    try clickMark(r, palette, "mode:trigger");
    try expectEqual(@as(usize, 7), doc.undo_stack.items.len);

    try pickTile(r, 3);
    try typeInto(r, palette, "tile_rect_y", "0.5");
    try expect(room(r).tile_set.tile(3).?.collision.rect.eql(m.Rect.r(0, 0.5, 0.5, 0.25)));
    try clickMark(r, palette, "tile_collision");
    try clickMark(r, palette, "opt:none");
    try expect(room(r).tile_set.tile(3).?.collision == .none);
    try expect(palette.rect("tile_rect_y") == null);
    {
        const now = try r.scratch.read(file);
        defer fileio.alloc.free(now);
        try expect(std.mem.find(u8, now, "        // a step in the corner\n        .{ .index = 3, .name = \"step\" },\n    },\n}\n") != null);
        try expect(std.mem.find(u8, now, ".atlas = \"tiles.png\", // 4 tiles\n\n") != null);
    }

    for (0..9) |_| try doc.undo();
    r.settle();
    try r.scratch.expectFile(file, by_hand);
    try expect(!doc.canUndo());
    try expect(room(r).tile_set.tile(3).?.collision.rect.eql(m.Rect.r(0, 0.75, 0.5, 0.25)));
}

test "editor: the tile set fields of the Tile Palette change the spacing, the tile size, the margin and the atlas in their own lines of a file written by hand, each as one undo step that undo takes back byte for byte, and refuse a change that would leave tile entries outside the atlas, with how many" {
    const by_hand =
        \\// the tiles of the room
        \\.{
        \\    .version = 1,
        \\    .atlas = "tiles.png", // 36 x 20 texels
        \\
        \\    .tile_size = .{ 8, 8 }, // square
        \\    .tiles = .{
        \\        .{ .index = 1, .name = "wall", .collision = .full },
        \\        // the last tile of the second row
        \\        .{ .index = 5, .name = "door" },
        \\    },
        \\}
        \\
    ;
    const r = try Rig.openWith(.{
        .text = tile_scene,
        .files = &.{ .{ "assets/t.tileset", by_hand }, .{ "assets/tiles.png", "an image the rig gives a size" }, .{ "assets/other.png", "an image the rig gives a size" } },
        .textures_without_file = &.{ .{ .path = "tiles.png", .image = .{ .w = 36, .h = 20 } }, .{ .path = "other.png", .image = .{ .w = 36, .h = 20 } } },
    });
    defer r.close();
    const doc = &r.ed.doc;
    doc.select(room_id);
    r.settle();
    const palette = &r.ed.tile_paint.marks;
    const file = "assets/t.tileset";
    try expectEqual(@as(u32, 8), room(r).tile_set.count);

    try typeInto(r, palette, "set_spacing", "2");
    try expectEqual(@as(u32, 2), room(r).tile_set.file.spacing);
    try expectEqual(@as(u32, 6), room(r).tile_set.count);
    try expectEqualStrings("Tile set spacing", doc.undoLabel().?);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = "    .tiles = .{\n", .new = "    .spacing = 2,\n    .tiles = .{\n", .expected_count = 1 });
    try doc.undo();
    r.settle();
    try r.scratch.expectFile(file, by_hand);
    try expectEqual(@as(u32, 8), room(r).tile_set.count);

    try typeInto(r, palette, "set_tile_h", "10");
    try expectEqual([2]u32{ 8, 10 }, room(r).tile_set.file.tile_size);
    try expectEqualStrings("Tile set tile size", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = ".{ 8, 8 }, // square", .new = ".{ 8, 10 }, // square", .expected_count = 1 });
    try doc.undo();
    r.settle();
    try r.scratch.expectFile(file, by_hand);

    try expect(palette.rect("tile_refused") == null);
    try typeInto(r, palette, "set_tile_w", "16");
    try expect(palette.rect("tile_refused") != null);
    try expect(std.mem.find(u8, r.ed.tile_paint.refused[0..r.ed.tile_paint.refused_len], "the set would hold 2 x 2 tiles, and 1 tile entry of tile 4 and above would be lost") != null);
    try typeInto(r, palette, "set_tile_h", "20");
    try expect(std.mem.find(u8, r.ed.tile_paint.refused[0..r.ed.tile_paint.refused_len], "the set would hold 4 x 1 tiles, and 1 tile entry of tile 4 and above would be lost") != null);
    try typeInto(r, palette, "set_tile_w", "40");
    try expect(std.mem.find(u8, r.ed.tile_paint.refused[0..r.ed.tile_paint.refused_len], "would hold no tile of 40 x 8") != null);
    try r.scratch.expectFile(file, by_hand);
    try expect(!doc.canUndo());
    try expectEqual(@as(u32, 8), room(r).tile_set.count);

    try typeInto(r, palette, "set_margin", "1");
    try expect(palette.rect("tile_refused") == null);
    try expectEqual(@as(u32, 1), room(r).tile_set.file.margin);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = "    .tiles = .{\n", .new = "    .margin = 1,\n    .tiles = .{\n", .expected_count = 1 });
    try doc.undo();
    r.settle();

    try clickMark(r, palette, "set_atlas");
    try clickMark(r, palette, "file:other.png");
    try expectEqualStrings("other.png", room(r).tile_set.file.atlas);
    try expectEqualStrings("Tile set atlas", doc.undoLabel().?);
    try r.scratch.expectReplaced(.{ .rel = file, .original = by_hand, .old = "\"tiles.png\", // 36", .new = "\"other.png\", // 36", .expected_count = 1 });
    try doc.undo();
    r.settle();
    try r.scratch.expectFile(file, by_hand);
    try expect(!doc.canUndo());
}
