const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;
const sel = @import("selection_tests.zig");
const tests3d = if (profile.has3d) @import("tests3d.zig") else struct {};

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Rig = sel.Rig;
const Vec2 = m.Vec2;

const crate = "prefabs/crate.scene";

const crate_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform2D = .{},
    \\} }
    \\
;

const row_y = -32;

fn cratesAt(r: *Rig, at: Vec2, parent: ?u32) usize {
    r.settle();
    const w = r.ed.doc.world();
    var n: usize = 0;
    for (r.ed.items.items) |it| {
        const link = w.get(scene.PrefabLink, it.e) orelse continue;
        if (!std.mem.eql(u8, link.path, crate) or r.parentId(it.sid) != parent) continue;
        if (tr.computeWorld2D(w, it.e).?.pos.dist(at) < 1e-3) n += 1;
    }
    return n;
}

fn paintRow(r: *Rig, from_x: f32, to_x: f32) void {
    r.drag(r.onScreen(.{ .x = from_x, .y = row_y }), r.onScreen(.{ .x = to_x, .y = row_y }));
}

test "editor: the stamp tool paints one instance into each grid cell a drag crosses as one undo step, and a drag back over filled cells adds none" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write(crate, crate_prefab);
    r.ed.stamp.pick(.{ .ed = r.ed, .file = crate });

    paintRow(r, 0, 64);
    try expectEqual(@as(usize, 10), r.ed.items.items.len);
    for ([_]f32{ 0, 16, 32, 48, 64 }) |x| try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = x, .y = row_y }, null));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Stamp prefab", doc.undoLabel().?);
    try r.expectSelection(&.{});

    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try expect(!doc.canUndo());
    try doc.redo();
    r.settle();
    try expectEqual(@as(usize, 10), r.ed.items.items.len);
    for ([_]f32{ 0, 16, 32, 48, 64 }) |x| try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = x, .y = row_y }, null));

    paintRow(r, 64, 0);
    try expectEqual(@as(usize, 10), r.ed.items.items.len);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    paintRow(r, 32, 96);
    try expectEqual(@as(usize, 12), r.ed.items.items.len);
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 80, .y = row_y }, null));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 96, .y = row_y }, null));
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.click(r.onScreen(.{ .x = 0, .y = 96 }));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 0, .y = 96 }, null));
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);

    r.press(c.ImGuiKey_Escape);
    try expect(r.ed.stamp.path() == null);
    paintRow(r, 112, 144);
    try expectEqual(@as(usize, 13), r.ed.items.items.len);
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);
}

test "editor: the stamp tool refuses a prefab whose root has no transform, names it in the Console, and keeps the prefab it had" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write(crate, crate_prefab);
    try r.scratch.write("prefabs/bulb.scene", ".{ .version = 1, .components = .{\n    .Lamp = .{},\n} }\n");

    r.ed.stamp.pick(.{ .ed = r.ed, .file = "prefabs/bulb.scene" });
    try expect(r.ed.stamp.path() == null);
    try expect(r.consoleHas("prefabs/bulb.scene cannot be stamped"));
    try std.testing.expectError(error.NoTransform, doc.stampPrefab(.{ .path = "prefabs/bulb.scene", .parent = null, .at = &.{.{}}, .slack = 0.1 }));
    paintRow(r, 0, 32);
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try expect(!doc.canUndo());

    r.ed.stamp.pick(.{ .ed = r.ed, .file = crate });
    r.ed.stamp.pick(.{ .ed = r.ed, .file = "prefabs/bulb.scene" });
    try expectEqualStrings(crate, r.ed.stamp.path().?);
}

test "editor: the stamp tool places instances under the primary's parent, and with Shift held a stroke erases the picked prefab's instances under that parent in the cells it crosses and nothing else" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write(crate, crate_prefab);
    r.ed.stamp.pick(.{ .ed = r.ed, .file = crate });

    paintRow(r, 0, 16);
    doc.select(sel.kid_id);
    paintRow(r, 0, 48);
    try r.expectSelection(&.{sel.kid_id});
    for ([_]f32{ 0, 16, 32, 48 }) |x| try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = x, .y = row_y }, sel.a_id));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 0, .y = row_y }, null));
    try expectEqual(@as(usize, 11), r.ed.items.items.len);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    paintRow(r, 0, 32);
    r.key(.{ .k = c.ImGuiMod_Shift, .down = false });
    for ([_]f32{ 0, 16, 32 }) |x| try expectEqual(@as(usize, 0), cratesAt(r, .{ .x = x, .y = row_y }, sel.a_id));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 48, .y = row_y }, sel.a_id));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 0, .y = row_y }, null));
    try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = 16, .y = row_y }, null));
    try expectEqual(@as(usize, 8), r.ed.items.items.len);
    try r.expectSelection(&.{sel.kid_id});
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);
    try expectEqualStrings("Erase prefab", doc.undoLabel().?);

    r.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    r.drag(r.onScreen(.{ .x = 0, .y = 0 }), r.onScreen(.{ .x = 80, .y = 0 }));
    r.key(.{ .k = c.ImGuiMod_Shift, .down = false });
    try expectEqual(@as(usize, 8), r.ed.items.items.len);
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);

    try doc.undo();
    for ([_]f32{ 0, 16, 32, 48 }) |x| try expectEqual(@as(usize, 1), cratesAt(r, .{ .x = x, .y = row_y }, sel.a_id));
    try expectEqual(@as(usize, 11), r.ed.items.items.len);
}

test "editor: a stamp stroke in the 3D Scene view places one instance per snap cell of the ground, one undo takes the stroke back, and W, E or R ends the tool" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const before = h.ed.items.items.len;
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/cube.scene" });

    const from = h.screen(m3.Vec3.v(3, 0, 5));
    const to = h.screen(m3.Vec3.v(5, 0, 5));
    h.mouseTo(from);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(from, to, 6);
    h.dragTo(to, from, 6);
    h.button(.{ .b = 0, .down = false });
    h.settle();

    try expectEqual(before + 5, h.ed.items.items.len);
    for ([_]f32{ 3, 3.5, 4, 4.5, 5 }) |x| {
        var n: usize = 0;
        for (h.ed.items.items) |it| {
            const link = doc.world().get(scene.PrefabLink, it.e) orelse continue;
            if (!std.mem.eql(u8, link.path, "prefabs/cube.scene")) continue;
            if (h.world(it.sid).pos.sub(m3.Vec3.v(x, 0, 5)).length() < 1e-4) n += 1;
        }
        try expectEqual(@as(usize, 1), n);
    }
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    h.settle();
    try expectEqual(before, h.ed.items.items.len);
    try expect(!doc.canUndo());

    for ([_]c.ImGuiKey{ c.ImGuiKey_W, c.ImGuiKey_E, c.ImGuiKey_R }) |k| {
        h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/cube.scene" });
        h.key(.{ .k = k, .down = true });
        h.ed.shortcuts();
        h.key(.{ .k = k, .down = false });
        try expect(h.ed.stamp.path() == null);
    }
}
