const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const scene3 = @import("scene3.zig");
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

const tile = "prefabs/tile.scene";

const tile_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{ .scale = .{ 4, 0.2, 2 } },
    \\    .Mesh3D = .{ .mesh = "builtin:cube" },
    \\} }
    \\
;

fn stroke3(h: *tests3d.Harness, from: m3.Vec3, to: m3.Vec3) void {
    const a = h.screen(from);
    const b = h.screen(to);
    h.mouseTo(a);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(a, b, 12);
    h.button(.{ .b = 0, .down = false });
    h.settle();
}

fn instances3(h: *tests3d.Harness, file: []const u8) usize {
    var n: usize = 0;
    for (h.ed.items.items) |it| {
        const link = h.ed.doc.world().get(scene.PrefabLink, it.e) orelse continue;
        if (std.mem.eql(u8, link.path, file)) n += 1;
    }
    return n;
}

fn instanceAt(h: *tests3d.Harness, file: []const u8, at: m3.Vec3) !u32 {
    var found: ?u32 = null;
    for (h.ed.items.items) |it| {
        const link = h.ed.doc.world().get(scene.PrefabLink, it.e) orelse continue;
        if (!std.mem.eql(u8, link.path, file) or h.world(it.sid).pos.sub(at).length() > 1e-4) continue;
        if (found != null) return error.TwoInstancesInOneCell;
        found = it.sid;
    }
    return found orelse error.NoInstanceInTheCell;
}

fn pressTurn(h: *tests3d.Harness) void {
    h.key(.{ .k = c.ImGuiKey_T, .down = true });
    h.ed.shortcuts();
    h.key(.{ .k = c.ImGuiKey_T, .down = false });
}

test "editor: a stamp stroke in the 3D Scene view places one instance per cell of the prefab's size, one undo takes the stroke back, and W, E or R ends the tool" {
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

    try expectEqual(before + 3, h.ed.items.items.len);
    for ([_]f32{ 3, 4, 5 }) |x| _ = try instanceAt(h, "prefabs/cube.scene", m3.Vec3.v(x, 0, 5));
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

test "editor: a 4 m prefab stamped along 8 m of the 3D ground gives three instances 4 m apart, T turns the next ones a quarter turn, and a cell size set in the toolbar field spaces them until another prefab is picked" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text, .disk = true, .files = &.{.{ .path = tile, .bytes = tile_prefab }} });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    h.ed.stamp.pick(.{ .ed = h.ed, .file = tile });
    try expectEqual(@as(f32, 4), h.ed.stamp.side(h.ed));

    stroke3(h, m3.Vec3.v(0, 0, 0), m3.Vec3.v(8, 0, 0));
    try expectEqual(@as(usize, 3), instances3(h, tile));
    for ([_]f32{ 0, 4, 8 }) |x| {
        const sid = try instanceAt(h, tile, m3.Vec3.v(x, 0, 0));
        try expect(h.world(sid).rot.rotate(m3.Vec3.right).approx(m3.Vec3.right, 1e-5));
    }
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    pressTurn(h);
    stroke3(h, m3.Vec3.v(0, 0, -4), m3.Vec3.v(8, 0, -4));
    try expectEqual(@as(usize, 6), instances3(h, tile));
    for ([_]f32{ 0, 4, 8 }) |x| {
        const sid = try instanceAt(h, tile, m3.Vec3.v(x, 0, -4));
        try expect(h.world(sid).rot.rotate(m3.Vec3.right).approx(m3.Vec3.v(0, 0, -1), 1e-5));
    }
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    for (0..3) |_| pressTurn(h);
    try expectEqual(@as(u2, 0), h.ed.stamp.turns);

    h.ed.stamp.setCell(2);
    h.ed.stamp.pick(.{ .ed = h.ed, .file = tile });
    stroke3(h, m3.Vec3.v(0, 0, 4), m3.Vec3.v(4, 0, 4));
    try expectEqual(@as(usize, 9), instances3(h, tile));
    for ([_]f32{ 0, 2, 4 }) |x| _ = try instanceAt(h, tile, m3.Vec3.v(x, 0, 4));

    pressTurn(h);
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/cube.scene" });
    try expectEqual(@as(f32, 1), h.ed.stamp.side(h.ed));
    try expectEqual(@as(u2, 0), h.ed.stamp.turns);

    try doc.play();
    h.settle();
    pressTurn(h);
    try expectEqual(@as(u2, 0), h.ed.stamp.turns);
    doc.stop();
    h.settle();
    pressTurn(h);
    try expectEqual(@as(u2, 1), h.ed.stamp.turns);
}

test "editor: the grid option of a 3D game is the step the gizmo moves by with snap on and the step a stamp cell is rounded to, and a prefab without a model gets a cell of one step" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text, .grid = 0.3 });
    defer h.deinit();
    h.wideCamera();
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/cube.scene" });
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), h.ed.stamp.side(h.ed), 1e-5);
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/lamp.scene" });
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), h.ed.stamp.side(h.ed), 1e-5);

    stroke3(h, m3.Vec3.v(3, 0, 5.1), m3.Vec3.v(3.6, 0, 5.1));
    try expectEqual(@as(usize, 3), instances3(h, "prefabs/lamp.scene"));
    for ([_]f32{ 3, 3.3, 3.6 }) |x| _ = try instanceAt(h, "prefabs/lamp.scene", m3.Vec3.v(x, 0, 5.1));

    h.ed.stamp.stop(h.ed);
    h.placeCamera();
    const a = h.sid("box a");
    h.ed.doc.select(a);
    h.settle();
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    try tests3d.dragAxis(h, a, m3.Vec3.right, 70);
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    const moved = h.local(a).pos.x;
    try expect(moved > 0.25);
    try std.testing.expectApproxEqAbs(@round(moved / 0.3) * 0.3, moved, 1e-4);
    try expect(@abs(@round(moved / 0.5) * 0.5 - moved) > 0.05);

    h.ed.view3d.grid = 0.7;
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    try tests3d.dragAxis(h, a, m3.Vec3.right, 90);
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    const again = h.local(a).pos.x - moved;
    try expect(again > 0.6);
    try std.testing.expectApproxEqAbs(@round(again / 0.7) * 0.7, again, 1e-4);
}

const slab = "prefabs/slab.scene";

const slab_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{ .rot_deg = .{ 0, 90, 0 }, .scale = .{ 4, 0.2, 2 } },
    \\    .Mesh3D = .{ .mesh = "builtin:cube" },
    \\} }
    \\
;

test "editor: a stamp stroke over cells whose instances are turned another way replaces them in one undo step, and a stroke with the same turn adds nothing" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text, .disk = true, .files = &.{.{ .path = slab, .bytes = slab_prefab }} });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    h.ed.stamp.pick(.{ .ed = h.ed, .file = slab });
    const unturned = m3.Quat.axisAngle(m3.Vec3.up, std.math.pi * 0.5);

    stroke3(h, m3.Vec3.v(0, 0, 0), m3.Vec3.v(8, 0, 0));
    try expectEqual(@as(usize, 3), instances3(h, slab));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    stroke3(h, m3.Vec3.v(0, 0, 0), m3.Vec3.v(8, 0, 0));
    try expectEqual(@as(usize, 3), instances3(h, slab));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    const kept = try instanceAt(h, slab, m3.Vec3.v(8, 0, 0));

    pressTurn(h);
    stroke3(h, m3.Vec3.v(0, 0, 0), m3.Vec3.v(4, 0, 0));
    try expectEqual(@as(usize, 3), instances3(h, slab));
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqualStrings("Stamp prefab", doc.undoLabel().?);
    for ([_]f32{ 0, 4 }) |x| {
        const sid = try instanceAt(h, slab, m3.Vec3.v(x, 0, 0));
        try expect(@abs(h.world(sid).rot.dot(m3.Quat.axisAngle(m3.Vec3.up, std.math.pi))) > 1 - 1e-5);
    }
    try expectEqual(kept, try instanceAt(h, slab, m3.Vec3.v(8, 0, 0)));
    try expect(@abs(h.world(kept).rot.dot(unturned)) > 1 - 1e-5);

    try doc.undo();
    h.settle();
    try expectEqual(@as(usize, 3), instances3(h, slab));
    for ([_]f32{ 0, 4, 8 }) |x| {
        const sid = try instanceAt(h, slab, m3.Vec3.v(x, 0, 0));
        try expect(@abs(h.world(sid).rot.dot(unturned)) > 1 - 1e-5);
    }
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
}

const ell = "prefabs/ell.scene";

const ell_prefab =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "ell", .components = .{ .Transform3D = .{} } },
    \\        .{ .local = 2, .name = "slab", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1, 0, 0.5 }, .scale = .{ 2, 1, 1 } },
    \\            .ChildOf = .{ .parent = 1 },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\    },
    \\}
    \\
;

fn expectOutline(h: *tests3d.Harness, at: m3.Vec3, lo: [2]f32, hi: [2]f32) !void {
    var got_lo = [2]f32{ std.math.inf(f32), std.math.inf(f32) };
    var got_hi = [2]f32{ -std.math.inf(f32), -std.math.inf(f32) };
    for (h.ed.stamp.outline(at)) |corner| {
        try std.testing.expectApproxEqAbs(@as(f32, 0), corner.y, 1e-5);
        got_lo = .{ @min(got_lo[0], corner.x), @min(got_lo[1], corner.z) };
        got_hi = .{ @max(got_hi[0], corner.x), @max(got_hi[1], corner.z) };
    }
    for (0..2) |i| {
        try std.testing.expectApproxEqAbs(lo[i], got_lo[i], 1e-4);
        try std.testing.expectApproxEqAbs(hi[i], got_hi[i], 1e-4);
    }
}

test "editor: the stamp outline of a prefab whose model is off its origin is the box the stamped model fills, before and after a turn" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text, .disk = true, .files = &.{.{ .path = ell, .bytes = ell_prefab }} });
    defer h.deinit();
    h.wideCamera();
    h.ed.stamp.pick(.{ .ed = h.ed, .file = ell });
    try expectEqual(@as(f32, 2), h.ed.stamp.side(h.ed));

    try expectOutline(h, m3.Vec3.v(4.3, 0, 3.8), .{ 4, 4 }, .{ 6, 5 });
    h.click3(m3.Vec3.v(4, 0, 4));
    const first = scene3.boundsOf(&h.ed.doc, h.ed.items.items, try instanceAt(h, ell, m3.Vec3.v(4, 0, 4))).?;
    try expect(first.min.approx(m3.Vec3.v(4, 0, 4), 1e-4) and first.max.approx(m3.Vec3.v(6, 1, 5), 1e-4));

    pressTurn(h);
    try expectOutline(h, m3.Vec3.v(4, 0, -4), .{ 4, -6 }, .{ 5, -4 });
    h.click3(m3.Vec3.v(4, 0, -4));
    const second = scene3.boundsOf(&h.ed.doc, h.ed.items.items, try instanceAt(h, ell, m3.Vec3.v(4, 0, -4))).?;
    try expect(second.min.approx(m3.Vec3.v(4, 0, -6), 1e-4) and second.max.approx(m3.Vec3.v(5, 1, -4), 1e-4));
}

const quad_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{ .scale = .{ 40, 40, 40 } },
    \\    .Mesh3D = .{ .mesh = "quads.glb" },
    \\} }
    \\
;

test "editor: a streamed model that loads after the stamp prefab was picked sets the cell and the outline, and leaves a cell set in the toolbar field alone" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const glb = fileio.readFile("assets/3d/checks/uv1_quads.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text, .disk = true, .scratch_assets = true, .files = &.{ .{ .path = "quads.glb", .bytes = glb_z }, .{ .path = "prefabs/quad.scene", .bytes = quad_prefab } } });
    defer h.deinit();
    h.wideCamera();
    h.loaded.streaming.settings.enabled = true;

    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/quad.scene" });
    h.settle();
    try expectEqual(@as(f32, 0.5), h.ed.stamp.side(h.ed));
    try expectOutline(h, .{}, .{ -0.25, -0.25 }, .{ 0.25, 0.25 });

    const model = try h.loaded.models.load(null, "quads.glb");
    const box = h.loaded.models.get(model).model.bounds;
    const width = @max(box.max.x - box.min.x, box.max.z - box.min.z) * 40;
    const want = @max(@round(width / 0.5), 1) * 0.5;
    try expect(want > 0.5);
    h.settle();
    try expectEqual(want, h.ed.stamp.side(h.ed));
    try expectOutline(h, .{}, .{ box.min.x * 40, box.min.z * 40 }, .{ box.max.x * 40, box.max.z * 40 });

    h.loaded.models.unload(model);
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/cube.scene" });
    h.ed.stamp.pick(.{ .ed = h.ed, .file = "prefabs/quad.scene" });
    h.ed.stamp.setCell(3);
    _ = try h.loaded.models.load(null, "quads.glb");
    h.settle();
    try expectEqual(@as(f32, 3), h.ed.stamp.side(h.ed));
    try expectOutline(h, .{}, .{ box.min.x * 40, box.min.z * 40 }, .{ box.max.x * 40, box.max.z * 40 });
}
