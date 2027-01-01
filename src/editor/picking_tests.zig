const context_mod = @import("context.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const sel = @import("selection_tests.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectApproxEqAbs = std.testing.expectApproxEqAbs;
const Rig = sel.Rig;

const room_id = 1;
const plain_id = 2;
const tile_px = 8;

const tile_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "room", .components = .{ .Transform2D = .{}, .TileMap2D = .{ .tile_set = "t.tileset", .columns = 6, .rows = 4, .cells = "1*2 .*4 .*18" } } },
    \\        .{ .id = 2, .name = "plain", .components = .{ .Transform2D = .{ .pos = .{ 80, 0 } } } },
    \\    },
    \\}
    \\
;

const tile_set =
    \\.{
    \\    .version = 1,
    \\    .atlas = "tiles.png",
    \\    .tile_size = .{ 8, 8 },
    \\    .tiles = .{ .{ .index = 1, .name = "wall" } },
    \\}
    \\
;

fn openTiles() !*Rig {
    return Rig.openWith(.{ .text = tile_scene, .files = &.{.{ "assets/t.tileset", tile_set }}, .textures_without_file = &.{.{ .path = "tiles.png", .image = .{ .w = 4 * tile_px, .h = tile_px } }} });
}

fn cell(r: *Rig, x: f32, y: f32) ig.ImVec2 {
    return r.onScreen(.{ .x = (x + 0.5) * tile_px, .y = (y + 0.5) * tile_px });
}

test "editor: a tile map is picked on its painted cells only: a click or a box select that starts on an empty cell does not take it, and an Alt drag from an empty cell copies nothing" {
    const r = try openTiles();
    defer r.close();
    const doc = &r.ed.doc;

    r.click(cell(r, 1, 0));
    try r.expectSelection(&.{room_id});
    r.click(cell(r, 4, 2));
    try r.expectSelection(&.{});

    r.drag(cell(r, 3, 1), cell(r, 5, 3));
    try r.expectSelection(&.{});
    try r.expectPos(room_id, .{});
    r.drag(cell(r, 3, 3), cell(r, 1, 0));
    try r.expectSelection(&.{room_id});

    doc.select(plain_id);
    const entities = r.ed.items.items.len;
    r.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    r.drag(cell(r, 4, 2), cell(r, 5, 3));
    r.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    r.settle();
    try expectEqual(entities, r.ed.items.items.len);
    try r.expectPos(room_id, .{});
    try expect(!doc.canUndo());
}

test "editor: a locked entity and the entities below it are not picked, box selected or dragged in the 2D Scene view, the Hierarchy still selects it, and its lock button is one undo step that the saved scene holds" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    r.settle();
    var lock_at: ?ig.ImVec2 = null;
    for (r.ed.hierarchy.rows[0..r.ed.hierarchy.rows_len]) |row| {
        if (row.sid == sel.a_id) lock_at = row.lock_centre;
    }
    r.click(lock_at.?);
    try expect(doc.locked(doc.entity(sel.a_id).?));
    try expect(doc.locked(doc.entity(sel.kid_id).?));
    try expect(!doc.locked(doc.entity(sel.b_id).?));
    try r.expectSelection(&.{});
    try expectEqualStrings("Lock", doc.undoLabel().?);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    const saved = try doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expect(std.mem.find(u8, saved, ".EditorLock = .{}") != null);

    r.click(r.onScreen(.{ .x = 0, .y = 0 }));
    try r.expectSelection(&.{});
    r.click(r.onScreen(.{ .x = 10, .y = 10 }));
    try r.expectSelection(&.{});
    r.drag(r.onScreen(.{ .x = -10, .y = -10 }), r.onScreen(.{ .x = 50, .y = 20 }));
    try r.expectSelection(&.{sel.b_id});

    r.click(try r.row(sel.a_id));
    try r.expectSelection(&.{sel.a_id});
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    r.drag(r.onScreen(.{ .x = 40, .y = 0 }), r.onScreen(.{ .x = 60, .y = 10 }));
    try r.expectPos(sel.b_id, .{ .x = 60, .y = 10 });
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });

    try doc.undo();
    try doc.undo();
    try expect(!doc.locked(doc.entity(sel.a_id).?));
    r.click(r.onScreen(.{ .x = 0, .y = 0 }));
    try r.expectSelection(&.{sel.a_id});
}

test "editor: in the 2D Scene view Ctrl snaps a drag and leaves the selection alone, and Shift is the key that adds to it" {
    const r = try Rig.open();
    defer r.close();

    r.click(r.onScreen(.{ .x = 0, .y = 60 }));
    try r.expectSelection(&.{sel.d_id});
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.drag(r.onScreen(.{ .x = 40, .y = 0 }), r.onScreen(.{ .x = 62, .y = 9 }));
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try r.expectSelection(&.{sel.b_id});
    try r.expectPos(sel.b_id, .{ .x = 64, .y = 16 });

    r.clickWith(c.ImGuiMod_Shift, r.onScreen(.{ .x = 80, .y = 0 }));
    try r.expectSelection(&.{ sel.b_id, sel.c_id });
}

test "editor: a click on a Hierarchy row selects and leaves the Scene view where it was, and a double click or F frames the entity" {
    const r = try Rig.open();
    defer r.close();
    const view = &r.ed.viewport;
    const before = view.cam;

    r.click(try r.row(sel.d_id));
    for (0..30) |_| r.frame();
    try r.expectSelection(&.{sel.d_id});
    try expectEqual(before.center.x, view.cam.center.x);
    try expectEqual(before.center.y, view.cam.center.y);
    try expectEqual(before.zoom, view.cam.zoom);
    try expect(!view.cam_move.active());

    r.press(c.ImGuiKey_F);
    try expect(view.cam_move.active());
    try expectApproxEqAbs(@as(f32, 0), view.cam_move.to.center.x, 1e-3);
    try expectApproxEqAbs(@as(f32, 60), view.cam_move.to.center.y, 1e-3);

    view.cam_move = .{};
    view.cam = before;
    const at = try r.row(sel.c_id);
    r.click(at);
    r.button(.{ .down = true });
    r.button(.{ .down = false });
    try r.expectSelection(&.{sel.c_id});
    try expect(view.cam_move.active());
    try expectApproxEqAbs(@as(f32, 80), view.cam_move.to.center.x, 1e-3);
}

const collider_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "crate", .components = .{ .Transform2D = .{ .pos = .{ 20, 20 } }, .Collider2D = .{ .shape = .{ .box = .{ 7, 16 } }, .offset = .{ 10, 0 }, .layer = .world } } },
    \\        .{ .id = 2, .name = "coin", .components = .{ .Transform2D = .{ .pos = .{ 90, 20 } }, .Collider2D = .{ .shape = .{ .circle = 6 }, .layer = .world, .is_trigger = true } } },
    \\        .{ .id = 3, .name = "pill", .components = .{ .Transform2D = .{ .pos = .{ 90, 70 } }, .Collider2D = .{ .shape = .{ .capsule = .{ .a = .{ 0, -5 }, .b = .{ 0, 5 }, .radius = 4 } }, .layer = .player } } },
    \\    },
    \\}
    \\
;

fn shapeOf(r: *Rig, sid: u32) !physics2d.Shape {
    return r.ed.doc.getField(physics2d.Shape, sid, "Collider2D", "shape");
}

test "editor: the 2D Scene view outlines the box, circle and capsule of a Collider2D with no game code, picks by them, and a drag on a handle resizes the collider as one undo step, snapped with Ctrl" {
    const r = try Rig.openWith(.{ .text = collider_scene });
    defer r.close();
    const doc = &r.ed.doc;

    const crate = doc.shapesOf(doc.entity(1).?);
    try expectEqual(@as(usize, 1), crate.len);
    try expectEqual(@import("host.zig").ShapeKind.collider, crate.items[0].kind);
    const box = crate.items[0].bounds();
    try expectApproxEqAbs(@as(f32, 23), box.pos.x, 1e-3);
    try expectApproxEqAbs(@as(f32, 4), box.pos.y, 1e-3);
    try expectApproxEqAbs(@as(f32, 14), box.size.x, 1e-3);
    try expectApproxEqAbs(@as(f32, 32), box.size.y, 1e-3);
    const coin = doc.shapesOf(doc.entity(2).?);
    try expectEqual(@import("host.zig").ShapeKind.trigger, coin.items[0].kind);
    try expectEqual(@as(f32, 6), coin.items[0].geom.circle.r);
    try expect(doc.shapesOf(doc.entity(3).?).items[0].geom == .capsule);

    r.click(r.onScreen(.{ .x = 35, .y = 30 }));
    try r.expectSelection(&.{1});
    r.drag(r.onScreen(.{ .x = 37, .y = 20 }), r.onScreen(.{ .x = 42, .y = 26 }));
    try expectApproxEqAbs(@as(f32, 12), (try shapeOf(r, 1)).box.x, 1e-3);
    try expectApproxEqAbs(@as(f32, 16), (try shapeOf(r, 1)).box.y, 1e-3);
    try r.expectPos(1, .{ .x = 20, .y = 20 });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Resize collider", doc.undoLabel().?);

    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.drag(r.onScreen(.{ .x = 30, .y = 4 }), r.onScreen(.{ .x = 30, .y = -5 }));
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expectApproxEqAbs(@as(f32, 24), (try shapeOf(r, 1)).box.y, 1e-3);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.click(r.onScreen(.{ .x = 90, .y = 22 }));
    try r.expectSelection(&.{2});
    r.drag(r.onScreen(.{ .x = 84, .y = 20 }), r.onScreen(.{ .x = 80, .y = 20 }));
    try expectApproxEqAbs(@as(f32, 10), (try shapeOf(r, 2)).circle, 1e-3);

    r.click(r.onScreen(.{ .x = 91, .y = 72 }));
    try r.expectSelection(&.{3});
    r.drag(r.onScreen(.{ .x = 90, .y = 79 }), r.onScreen(.{ .x = 90, .y = 85 }));
    r.drag(r.onScreen(.{ .x = 86, .y = 73 }), r.onScreen(.{ .x = 83, .y = 73 }));
    const pill = (try shapeOf(r, 3)).capsule;
    try expectApproxEqAbs(@as(f32, 11), pill.b.y, 1e-3);
    try expectApproxEqAbs(@as(f32, -5), pill.a.y, 1e-3);
    try expectApproxEqAbs(@as(f32, 7), pill.radius, 1e-3);
    try expectEqual(@as(usize, 5), doc.undo_stack.items.len);

    for (0..5) |_| try doc.undo();
    try expectApproxEqAbs(@as(f32, 7), (try shapeOf(r, 1)).box.x, 1e-3);
    try expectApproxEqAbs(@as(f32, 6), (try shapeOf(r, 2)).circle, 1e-3);
    try expect(!doc.canUndo());

    r.ed.show_outlines = false;
    doc.select(1);
    r.drag(r.onScreen(.{ .x = 37, .y = 20 }), r.onScreen(.{ .x = 42, .y = 20 }));
    try expectApproxEqAbs(@as(f32, 7), (try shapeOf(r, 1)).box.x, 1e-3);
}

test "editor: a scene with an EditorLock reads back as the same text" {
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .name = "floor",
        \\            .components = .{
        \\                .Transform2D = .{},
        \\                .EditorLock = .{},
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    const r = try Rig.openWith(.{ .text = text });
    defer r.close();
    try expect(r.ed.doc.world().has(scene.EditorLock, r.ed.doc.entity(1).?));
    const saved = try r.ed.doc.sceneBytes();
    defer std.testing.allocator.free(saved);
    try expectEqualStrings(text, saved);
}

test "editor: the context preview of a game with no draw hook of its own outlines each Collider2D" {
    const r = try Rig.open();
    defer r.close();
    const host = r.ed.opts.boundHost();
    const cx = try context_mod.Context.create(std.testing.allocator, host, .{ .bytes = collider_scene, .hide = "scenes/none.scene", .path = "scenes/colliders.scene", .console = &r.ed.console });
    defer cx.destroy(host);
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
        cv.items.deinit(fileio.alloc);
        cv.fx_params.deinit(fileio.alloc);
    }
    cx.draw(r.run_assets, host, &cv);

    var corners: usize = 0;
    for (cv.verts.items) |v| {
        if (@abs(v.x - 23) < 1e-3 and @abs(v.y - 4) < 1e-3) corners += 1;
        if (@abs(v.x - 37) < 1e-3 and @abs(v.y - 36) < 1e-3) corners += 1;
    }
    try expect(corners >= 2);
}
