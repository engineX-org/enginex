const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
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
    try expectEqualStrings("tile 1\nname wall\nvalue 5\ncollision full\nwalkable no", marks.tooltip());
    const ledge = marks.rect("tile:2").?;
    r.mouseTo(.{ .x = ledge[0] + ledge[2] * 0.5, .y = ledge[1] + ledge[3] * 0.5 });
    r.settle();
    try expectEqualStrings("tile 2\nname ledge\nvalue 0\ncollision rect 0 0.5 1 0.5\nwalkable yes", marks.tooltip());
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
