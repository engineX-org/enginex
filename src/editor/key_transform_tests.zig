const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;
const sel = @import("selection_tests.zig");
const tests3d = if (profile.has3d) @import("tests3d.zig") else struct {};
const View3d = @import("View3d.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectApproxEqAbs = std.testing.expectApproxEqAbs;
const Rig = sel.Rig;
const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const ImVec2 = ig.ImVec2;

fn from(r: *Rig, at: Vec2, dx: f32, dy: f32) ImVec2 {
    const p = r.onScreen(at);
    return .{ .x = p.x + dx, .y = p.y + dy };
}

fn local(r: *Rig, sid: u32) tr.Transform2D {
    return r.ed.doc.world().get(tr.Transform2D, r.ed.doc.entity(sid).?).?.*;
}

fn expectScale(r: *Rig, sid: u32, want: Vec2) !void {
    const got = local(r, sid).scale;
    try expectApproxEqAbs(want.x, got.x, 1e-3);
    try expectApproxEqAbs(want.y, got.y, 1e-3);
}

fn expectNote(r: *Rig, want: []const u8) !void {
    var buf: [200]u8 = undefined;
    const note = r.ed.key_transform.note(&buf);
    if (std.mem.startsWith(u8, note, want)) return;
    log.err("the note is '{s}', want it to start with '{s}'\n", .{ note, want });
    return error.TestUnexpectedResult;
}

fn pressShifted(r: *Rig, k: c.ImGuiKey) void {
    r.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    r.press(k);
    r.key(.{ .k = c.ImGuiMod_Shift, .down = false });
}

const view_middle = Vec2{ .x = 40, .y = 30 };

test "editor: G moves a 2D selection with the pointer, X and Y keep it to an axis, a typed number with Backspace and minus sets the distance, and Enter makes one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    r.mouseTo(from(r, view_middle, 0, 0));
    r.press(c.ImGuiKey_G);
    try expect(r.ed.key_transform.on());
    try expectNote(r, "Move  ");

    r.mouseTo(from(r, view_middle, 20, 10));
    try r.expectPos(sel.a_id, .{ .x = 10, .y = 5 });
    try r.expectPos(sel.b_id, .{ .x = 50, .y = 5 });
    try r.expectPos(sel.c_id, .{ .x = 80, .y = 0 });
    try r.expectPos(sel.kid_id, .{ .x = 10, .y = 10 });
    try expect(r.worldPos(sel.kid_id).dist(.{ .x = 20, .y = 15 }) < 1e-3);

    r.press(c.ImGuiKey_X);
    try expectNote(r, "Move X  ");
    try r.expectPos(sel.b_id, .{ .x = 50, .y = 0 });
    r.press(c.ImGuiKey_X);
    try expectNote(r, "Move local X  ");
    r.press(c.ImGuiKey_X);
    try expectNote(r, "Move  ");
    try r.expectPos(sel.b_id, .{ .x = 50, .y = 5 });
    r.press(c.ImGuiKey_Y);
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 5 });

    r.typeText("25");
    try expectNote(r, "Move Y = 25  ");
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 25 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 25 });
    r.press(c.ImGuiKey_Backspace);
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 2 });
    r.typeText("-");
    try r.expectPos(sel.b_id, .{ .x = 40, .y = -2 });
    r.typeText(".5");
    try expectNote(r, "Move Y = -2.5  ");
    try r.expectPos(sel.b_id, .{ .x = 40, .y = -2.5 });
    try expectEqual(@as(usize, 5), r.ed.items.items.len);

    r.press(c.ImGuiKey_Enter);
    try expect(!r.ed.key_transform.on());
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Move", doc.undoLabel().?);
    try r.expectSelection(&.{ sel.a_id, sel.b_id });
    try r.expectPos(sel.a_id, .{ .x = 0, .y = -2.5 });

    try doc.undo();
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try expect(!doc.canUndo());
}

test "editor: Esc or a right click puts a 2D selection back with no undo step, and with snap a move goes in grid steps and a left click commits it without changing the selection" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    r.mouseTo(from(r, view_middle, 0, 0));

    r.press(c.ImGuiKey_G);
    r.mouseTo(from(r, view_middle, 30, 20));
    try r.expectPos(sel.b_id, .{ .x = 55, .y = 10 });
    r.press(c.ImGuiKey_Escape);
    try expect(!r.ed.key_transform.on());
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try expect(!doc.canUndo() and !doc.dirty);
    try r.expectSelection(&.{ sel.a_id, sel.b_id });

    r.press(c.ImGuiKey_S);
    r.typeText("3");
    try expectScale(r, sel.a_id, .{ .x = 3, .y = 3 });
    r.rightClick(from(r, view_middle, 60, 0));
    try expect(!r.ed.key_transform.on());
    try expectScale(r, sel.a_id, .{ .x = 1, .y = 1 });
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try expect(!doc.canUndo() and !doc.dirty);

    r.mouseTo(from(r, view_middle, 0, 0));
    r.press(c.ImGuiKey_G);
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.mouseTo(from(r, view_middle, 22, 9));
    const step = r.ed.grid;
    try r.expectPos(sel.b_id, .{ .x = 40 + @round(11 / step) * step, .y = @round(4.5 / step) * step });
    r.button(.{ .down = true });
    r.button(.{ .down = false });
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expect(!r.ed.key_transform.on());
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try r.expectSelection(&.{ sel.a_id, sel.b_id });
    try r.expectPos(sel.a_id, .{ .x = @round(11 / step) * step, .y = @round(4.5 / step) * step });
}

test "editor: R turns a 2D selection about its middle by a typed angle or by the pointer, and with snap in steps of 15 degrees" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.c_id, sel.b_id } });
    const middle = Vec2{ .x = 60, .y = 0 };
    r.mouseTo(from(r, middle, 50, 0));

    r.press(c.ImGuiKey_R);
    r.typeText("90");
    try expectNote(r, "Rotate = 90  90.0 deg");
    r.press(c.ImGuiKey_Enter);
    try r.expectPos(sel.b_id, .{ .x = 60, .y = -20 });
    try r.expectPos(sel.c_id, .{ .x = 60, .y = 20 });
    try expectApproxEqAbs(@as(f32, 90), try doc.getField(f32, sel.b_id, "Transform2D", "rot_deg"), 1e-3);
    try expectApproxEqAbs(@as(f32, 90), try doc.getField(f32, sel.c_id, "Transform2D", "rot_deg"), 1e-3);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Rotate", doc.undoLabel().?);
    try doc.undo();
    try r.expectPos(sel.c_id, .{ .x = 80, .y = 0 });

    r.press(c.ImGuiKey_R);
    r.mouseTo(from(r, middle, 35, 35));
    r.mouseTo(from(r, middle, 0, 50));
    r.button(.{ .down = true });
    r.button(.{ .down = false });
    try r.expectPos(sel.b_id, .{ .x = 60, .y = -20 });
    try expectApproxEqAbs(@as(f32, 90), try doc.getField(f32, sel.c_id, "Transform2D", "rot_deg"), 0.1);
    try r.expectSelection(&.{ sel.c_id, sel.b_id });
    try doc.undo();

    r.mouseTo(from(r, middle, 50, 0));
    r.press(c.ImGuiKey_R);
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.mouseTo(from(r, middle, 50 * @cos(0.28), 50 * @sin(0.28)));
    r.press(c.ImGuiKey_Enter);
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expectApproxEqAbs(@as(f32, 15), try doc.getField(f32, sel.b_id, "Transform2D", "rot_deg"), 1e-3);
    try expectApproxEqAbs(@as(f32, 15), try doc.getField(f32, sel.c_id, "Transform2D", "rot_deg"), 1e-3);
}

test "editor: S scales a 2D selection about its middle by a typed factor or by the pointer, X keeps it to the world axis or the primary's own, Shift and X leaves X out, and with snap in steps of 0.1" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.setField(sel.b_id, "Transform2D", "rot_deg", @as(f32, 90));
    try doc.closeEdit();
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    const middle = Vec2{ .x = 20, .y = 0 };
    r.mouseTo(from(r, middle, 40, 0));

    r.press(c.ImGuiKey_S);
    r.typeText("2");
    r.press(c.ImGuiKey_Enter);
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 2 });
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 2 });
    try r.expectPos(sel.a_id, .{ .x = -20, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 60, .y = 0 });
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqualStrings("Scale", doc.undoLabel().?);
    try doc.undo();
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });

    r.press(c.ImGuiKey_S);
    r.press(c.ImGuiKey_X);
    r.typeText("3");
    try expectNote(r, "Scale X = 3  ");
    try expectScale(r, sel.a_id, .{ .x = 3, .y = 1 });
    try expectScale(r, sel.b_id, .{ .x = 1, .y = 3 });
    try r.expectPos(sel.a_id, .{ .x = -40, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 80, .y = 0 });
    r.press(c.ImGuiKey_X);
    try expectNote(r, "Scale local X = 3  ");
    try expectScale(r, sel.a_id, .{ .x = 1, .y = 3 });
    try expectScale(r, sel.b_id, .{ .x = 3, .y = 1 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    r.press(c.ImGuiKey_Escape);
    try expectScale(r, sel.b_id, .{ .x = 1, .y = 1 });

    r.press(c.ImGuiKey_S);
    pressShifted(r, c.ImGuiKey_X);
    r.typeText("3");
    try expectNote(r, "Scale Y = 3  ");
    try expectScale(r, sel.a_id, .{ .x = 1, .y = 3 });
    try expectScale(r, sel.b_id, .{ .x = 3, .y = 1 });
    r.press(c.ImGuiKey_Escape);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    r.press(c.ImGuiKey_S);
    r.mouseTo(from(r, middle, 80, 0));
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 2 });
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.mouseTo(from(r, middle, 53, 0));
    r.button(.{ .down = true });
    r.button(.{ .down = false });
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expectScale(r, sel.a_id, .{ .x = 1.3, .y = 1.3 });
    try expectScale(r, sel.b_id, .{ .x = 1.3, .y = 1.3 });
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
}

test "editor: G, R and S do nothing with no selection, with the pointer off the Scene view, in a text field or while the game plays, and W and E no longer pick a tool" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    const keys = [_]c.ImGuiKey{ c.ImGuiKey_G, c.ImGuiKey_R, c.ImGuiKey_S };
    r.mouseTo(from(r, view_middle, 0, 0));
    doc.select(null);
    for (keys) |k| {
        r.press(k);
        try expect(!r.ed.key_transform.on());
    }

    doc.select(sel.a_id);
    r.mouseTo(try r.row(sel.b_id));
    for (keys) |k| {
        r.press(k);
        try expect(!r.ed.key_transform.on());
    }

    r.mouseTo(from(r, view_middle, 0, 0));
    r.press(c.ImGuiKey_W);
    r.press(c.ImGuiKey_E);
    try expectEqual(.translate, r.ed.scene_tool);
    try expect(!r.ed.key_transform.on());

    r.press(c.ImGuiKey_F2);
    try expect(ig.io().*.WantTextInput);
    for (keys) |k| {
        r.press(k);
        try expect(!r.ed.key_transform.on());
    }
    r.press(c.ImGuiKey_Escape);
    r.settle();

    try doc.play();
    r.settle();
    for (keys) |k| {
        r.press(k);
        try expect(!r.ed.key_transform.on());
    }
    doc.stop();
    r.settle();
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try expect(!doc.canUndo());

    r.press(c.ImGuiKey_G);
    try expect(r.ed.key_transform.on());
    r.chord(c.ImGuiKey_Z);
    r.press(c.ImGuiKey_Delete);
    try expect(r.ed.key_transform.on());
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    r.press(c.ImGuiKey_Escape);
}

test "editor: Tab gives each axis of a 2D move or scale its own typed number, and a pointer on the other side of the middle mirrors a scale" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    const middle = Vec2{ .x = 20, .y = 0 };
    r.mouseTo(from(r, middle, 40, 0));

    r.press(c.ImGuiKey_G);
    r.typeText("10");
    r.press(c.ImGuiKey_Tab);
    try expectNote(r, "Move = X 10 [Y _]  ");
    try r.expectPos(sel.a_id, .{ .x = 10, .y = 0 });
    r.typeText("-5");
    try expectNote(r, "Move = X 10 [Y -5]  10.00 -5.00");
    try r.expectPos(sel.a_id, .{ .x = 10, .y = -5 });
    try r.expectPos(sel.b_id, .{ .x = 50, .y = -5 });
    r.press(c.ImGuiKey_Tab);
    r.press(c.ImGuiKey_Backspace);
    try expectNote(r, "Move = [X 1] Y -5  ");
    try r.expectPos(sel.a_id, .{ .x = 1, .y = -5 });
    r.press(c.ImGuiKey_Enter);
    try expect(!r.ed.key_transform.on());
    try expect(!ig.io().*.WantTextInput);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });

    r.press(c.ImGuiKey_S);
    r.typeText("2");
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 2 });
    r.press(c.ImGuiKey_Tab);
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 1 });
    r.typeText("3");
    try expectNote(r, "Scale = X 2 [Y 3]  ");
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 3 });
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 3 });
    try r.expectPos(sel.a_id, .{ .x = -20, .y = 0 });
    r.press(c.ImGuiKey_Escape);
    try expectScale(r, sel.a_id, .{ .x = 1, .y = 1 });

    r.press(c.ImGuiKey_S);
    r.mouseTo(from(r, middle, -80, 0));
    try expectScale(r, sel.a_id, .{ .x = -2, .y = -2 });
    try expectScale(r, sel.b_id, .{ .x = -2, .y = -2 });
    try r.expectPos(sel.a_id, .{ .x = 60, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = -20, .y = 0 });
    r.press(c.ImGuiKey_Escape);
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try expect(!doc.canUndo());
}

const Harness = tests3d.Harness;

const slope_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "ground", .components = .{
    \\            .Transform3D = .{ .scale = .{ 20, 1, 20 } },
    \\            .Mesh3D = .{ .mesh = "builtin:ground" },
    \\        } },
    \\        .{ .id = 2, .name = "slope", .components = .{
    \\            .Transform3D = .{ .rot_deg = .{ 0, 0, 30 }, .scale = .{ 10, 1, 10 } },
    \\            .Mesh3D = .{ .mesh = "builtin:ground" },
    \\        } },
    \\        .{ .id = 3, .name = "box", .components = .{
    \\            .Transform3D = .{ .pos = .{ 2, 0, 3 }, .scale = .{ 0.5, 0.5, 0.5 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\    },
    \\}
    \\
;
const slope_rise: f32 = 0.57735027;

test "editor: with Surface on, a keyboard move in 3D puts the entity on the slope below it, follows the face under the pointer with no axis key, turns it upright with Align, and a move along Y does not snap" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try Harness.create(.{ .gpa = std.testing.allocator, .text = slope_scene });
    defer h.deinit();
    h.shortcuts = true;
    h.wideCamera();
    const doc = &h.ed.doc;
    const box = h.sid("box");
    doc.select(box);
    h.mouseTo(.{ .x = 500, .y = 350 });

    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.typeText("2");
    try expectVec(Vec3.v(4, 0, 3), h.world(box).pos, 1e-4);
    h.press(c.ImGuiKey_Escape);

    h.ed.view3d.surface_snap = true;
    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.typeText("2");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(4, 4 * slope_rise, 3), h.world(box).pos, 2e-3);
    try expect(h.local(box).rot.approx(.identity, 0));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_Y);
    h.typeText("1");
    try expectVec(Vec3.v(4, 4 * slope_rise + 1, 3), h.world(box).pos, 2e-3);
    h.press(c.ImGuiKey_Escape);
    try expectVec(Vec3.v(4, 4 * slope_rise, 3), h.world(box).pos, 2e-3);

    h.mouseTo(h.screen(Vec3.v(4, 4 * slope_rise, 3)));
    h.press(c.ImGuiKey_G);
    h.mouseTo(h.screen(Vec3.v(7, 7 * slope_rise, 1)));
    const followed = h.world(box).pos;
    try expectVec(Vec3.v(7, 7 * slope_rise, 1), followed, 0.25);
    try expectApproxEqAbs(followed.x * slope_rise, followed.y, 2e-3);
    h.button(.{ .b = 0, .down = true });
    h.button(.{ .b = 0, .down = false });
    try expect(!h.ed.key_transform.on());
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqual(@as(?u32, box), doc.primary());

    h.ed.view3d.surface_align = true;
    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.typeText("-1");
    h.press(c.ImGuiKey_Enter);
    try expectApproxEqAbs(h.world(box).pos.x * slope_rise, h.world(box).pos.y, 2e-3);
    try expectVec(Vec3.v(-0.5, 0.8660254, 0), h.world(box).rot.rotate(Vec3.up), 2e-3);
}

test "editor: Tab gives each axis of a 3D move or scale its own typed number, in the plane Shift and Y leaves too, and a pointer on the other side of the middle mirrors a scale" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const a = h.sid("box a");
    doc.select(a);
    h.mouseTo(.{ .x = 500, .y = 350 });

    h.press(c.ImGuiKey_G);
    h.typeText("1");
    h.press(c.ImGuiKey_Tab);
    h.typeText("2");
    h.press(c.ImGuiKey_Tab);
    h.typeText("3");
    try expectNote3(h, "Move = X 1 Y 2 [Z 3]  1.00 2.00 3.00");
    try expectVec(Vec3.v(1, 2, 3), h.local(a).pos, 1e-4);
    h.press(c.ImGuiKey_Tab);
    try expectNote3(h, "Move = [X 1] Y 2 Z 3  ");
    h.press(c.ImGuiKey_Escape);

    h.press(c.ImGuiKey_G);
    pressShifted3(h, c.ImGuiKey_Y);
    h.typeText("1");
    h.press(c.ImGuiKey_Tab);
    h.typeText("2");
    try expectNote3(h, "Move XZ = X 1 [Z 2]  ");
    try expectVec(Vec3.v(1, 0, 2), h.local(a).pos, 1e-4);
    h.press(c.ImGuiKey_Escape);

    h.press(c.ImGuiKey_S);
    h.typeText("2");
    h.press(c.ImGuiKey_Tab);
    h.press(c.ImGuiKey_Tab);
    h.typeText(".5");
    try expectVec(Vec3.v(2, 1, 0.5), h.local(a).scale, 1e-4);
    h.press(c.ImGuiKey_Enter);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();

    const o = h.screen(Vec3.zero);
    h.mouseTo(.{ .x = o.x + 40, .y = o.y });
    h.press(c.ImGuiKey_S);
    h.mouseTo(.{ .x = o.x - 60, .y = o.y });
    try expectVec(Vec3.v(-1.5, -1.5, -1.5), h.local(a).scale, 0.06);
    h.press(c.ImGuiKey_Escape);
    try expectVec(Vec3.one, h.local(a).scale, 0);
}

fn open3() !*Harness {
    const h = try Harness.create(.{ .gpa = std.testing.allocator, .text = tests3d.scene_text });
    h.shortcuts = true;
    h.placeCamera();
    return h;
}

fn expectVec(want: Vec3, got: Vec3, eps: f32) !void {
    if (want.approx(got, eps)) return;
    log.err("got {d:.4} {d:.4} {d:.4}, want {d:.4} {d:.4} {d:.4}\n", .{ got.x, got.y, got.z, want.x, want.y, want.z });
    return error.TestUnexpectedResult;
}

fn expectNote3(h: *Harness, want: []const u8) !void {
    var buf: [200]u8 = undefined;
    const note = h.ed.key_transform.note(&buf);
    if (std.mem.startsWith(u8, note, want)) return;
    log.err("the note is '{s}', want it to start with '{s}'\n", .{ note, want });
    return error.TestUnexpectedResult;
}

fn pressShifted3(h: *Harness, k: c.ImGuiKey) void {
    h.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    h.press(k);
    h.key(.{ .k = c.ImGuiMod_Shift, .down = false });
}

fn turnDeg(before: m3.Quat, after: m3.Quat) f32 {
    const by = after.mul(before.conjugate());
    return std.math.radiansToDegrees(2 * std.math.acos(std.math.clamp(@abs(by.w), 0, 1)));
}

test "editor: G moves a 3D selection by a typed distance along X, or the axis of a key, and Enter makes one undo step that undo takes back" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const a = h.sid("box a");
    const lamp = h.sid("lamp");
    try doc.selectMany(.{ .ids = &.{ lamp, a } });
    h.mouseTo(.{ .x = 500, .y = 350 });
    const steps = doc.undo_stack.items.len;

    h.press(c.ImGuiKey_G);
    try expect(h.ed.key_transform.on());
    h.typeText("2");
    try expectNote3(h, "Move = 2  2.00 0.00 0.00");
    try expectVec(Vec3.v(2, 0, 0), h.local(a).pos, 1e-4);
    try expectVec(Vec3.v(-3, 3, 0), h.local(lamp).pos, 1e-4);
    h.press(c.ImGuiKey_Y);
    try expectNote3(h, "Move Y = 2  ");
    try expectVec(Vec3.v(0, 2, 0), h.local(a).pos, 1e-4);
    h.press(c.ImGuiKey_Backspace);
    h.typeText("-1.5");
    try expectVec(Vec3.v(0, -1.5, 0), h.local(a).pos, 1e-4);
    try expectVec(Vec3.v(-5, 1.5, 0), h.local(lamp).pos, 1e-4);
    try expectEqual(@as(usize, 7), h.ed.items.items.len);
    h.press(c.ImGuiKey_Enter);
    try expect(!h.ed.key_transform.on());
    try expectEqual(steps + 1, doc.undo_stack.items.len);
    try expectEqualStrings("Move", doc.undoLabel().?);
    try std.testing.expectEqualSlices(u32, &.{ lamp, a }, doc.selection.items);

    try doc.undo();
    try expectVec(Vec3.zero, h.local(a).pos, 0);
    try expectVec(Vec3.v(-5, 3, 0), h.local(lamp).pos, 0);
}

test "editor: the pointer moves a 3D entity along X only, in the plane Shift and Y leaves, and in grid steps with snap; Esc and a right click put it back, a left click commits" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const a = h.sid("box a");
    doc.select(a);
    const o = h.screen(Vec3.zero);
    const along_x = h.screen(Vec3.right);
    const len = std.math.hypot(along_x.x - o.x, along_x.y - o.y);
    const to = ImVec2{ .x = o.x + (along_x.x - o.x) / len * 70, .y = o.y + (along_x.y - o.y) / len * 70 };
    const steps = doc.undo_stack.items.len;

    h.mouseTo(o);
    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.dragTo(o, to, 4);
    const moved = h.local(a).pos;
    try expect(moved.x > 0.3);
    try expectApproxEqAbs(@as(f32, 0), moved.y, 1e-4);
    try expectApproxEqAbs(@as(f32, 0), moved.z, 1e-4);
    h.press(c.ImGuiKey_Escape);
    try expect(!h.ed.key_transform.on());
    try expectVec(Vec3.zero, h.local(a).pos, 0);
    try expectEqual(steps, doc.undo_stack.items.len);
    try expect(!doc.dirty);

    h.mouseTo(o);
    h.press(c.ImGuiKey_G);
    pressShifted3(h, c.ImGuiKey_Y);
    try expectNote3(h, "Move XZ  ");
    h.dragTo(o, .{ .x = o.x + 60, .y = o.y + 40 }, 4);
    const slid = h.local(a).pos;
    try expectApproxEqAbs(@as(f32, 0), slid.y, 1e-4);
    try expect(slid.x * slid.x + slid.z * slid.z > 0.01);
    h.button(.{ .b = 1, .down = true });
    h.button(.{ .b = 1, .down = false });
    try expect(!h.ed.key_transform.on());
    try expect(!h.ed.view3d.flying);
    try expectVec(Vec3.zero, h.local(a).pos, 0);
    try expectEqual(steps, doc.undo_stack.items.len);

    h.mouseTo(o);
    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    h.dragTo(o, to, 4);
    h.button(.{ .b = 0, .down = true });
    h.button(.{ .b = 0, .down = false });
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    try expect(!h.ed.key_transform.on());
    const stepped = h.local(a).pos.x;
    try expect(stepped >= View3d.default_grid);
    try expectApproxEqAbs(@as(f32, 0), @mod(stepped + 0.01, View3d.default_grid) - 0.01, 1e-4);
    try expectEqual(steps + 1, doc.undo_stack.items.len);
    try expectEqual(@as(?u32, a), doc.primary());
}

test "editor: a 3D child moves along the world axis under a turned and scaled parent, stays in its place when the parent moves, and a second X press moves along the parent's own X" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const b = h.sid("box b");
    const pivot = h.sid("pivot");
    h.mouseTo(.{ .x = 500, .y = 350 });

    doc.select(b);
    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.typeText("4");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(10, 0, 2), h.world(b).pos, 1e-3);
    const kept = h.local(b);

    doc.select(pivot);
    h.press(c.ImGuiKey_G);
    h.typeText("1");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(7, 0, 2), h.world(pivot).pos, 1e-4);
    try expectVec(kept.pos, h.local(b).pos, 0);
    try expectVec(Vec3.v(11, 0, 2), h.world(b).pos, 1e-3);

    h.press(c.ImGuiKey_G);
    h.press(c.ImGuiKey_X);
    h.press(c.ImGuiKey_X);
    h.typeText("1");
    try expectNote3(h, "Move local X = 1  ");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(7, 0, 1), h.world(pivot).pos, 1e-4);
}

test "editor: R turns a 3D selection about Y by a typed angle around its middle, about the view axis with no key, and by the pointer in steps of 15 degrees with snap" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const a = h.sid("box a");
    const lamp = h.sid("lamp");
    h.mouseTo(.{ .x = 500, .y = 350 });

    try doc.selectMany(.{ .ids = &.{ lamp, a } });
    const steps = doc.undo_stack.items.len;
    h.press(c.ImGuiKey_R);
    h.press(c.ImGuiKey_Y);
    h.typeText("180");
    try expectNote3(h, "Rotate Y = 180  180.0 deg");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(-5, 0, 0), h.local(a).pos, 1e-3);
    try expectVec(Vec3.v(0, 3, 0), h.local(lamp).pos, 1e-3);
    try expectApproxEqAbs(@as(f32, 180), turnDeg(.identity, h.local(a).rot), 0.01);
    try expectEqual(steps + 1, doc.undo_stack.items.len);
    try expectEqualStrings("Rotate", doc.undoLabel().?);
    try doc.undo();
    try expectVec(Vec3.zero, h.local(a).pos, 0);

    doc.select(a);
    h.press(c.ImGuiKey_R);
    h.press(c.ImGuiKey_Y);
    h.typeText("90");
    h.press(c.ImGuiKey_Enter);
    try expect(h.local(a).rot.approx(m3.Quat.axisAngle(Vec3.up, std.math.pi / 2.0), 1e-4));
    const written = try doc.getField(Vec3, a, "Transform3D", "rot_deg");
    try expectVec(Vec3.v(0, 90, 0), written, 1e-2);
    try doc.undo();

    h.press(c.ImGuiKey_R);
    h.typeText("30");
    h.press(c.ImGuiKey_Enter);
    const turned = h.local(a).rot;
    try expectApproxEqAbs(@as(f32, 30), turnDeg(.identity, turned), 0.01);
    const axis = Vec3.v(turned.x, turned.y, turned.z).normalized();
    try expectApproxEqAbs(@as(f32, 1), @abs(axis.dot(h.ed.view3d.cam.forward())), 1e-3);
    try expectVec(Vec3.zero, h.local(a).pos, 1e-5);
    try doc.undo();

    const o = h.screen(Vec3.zero);
    h.mouseTo(.{ .x = o.x + 60, .y = o.y });
    h.press(c.ImGuiKey_R);
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    h.mouseTo(.{ .x = o.x + 60 * @cos(0.35), .y = o.y + 60 * @sin(0.35) });
    h.press(c.ImGuiKey_Enter);
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    try expect(!h.ed.key_transform.on());
    try expectApproxEqAbs(View3d.snap_rotate_deg, turnDeg(.identity, h.local(a).rot), 0.01);
}

test "editor: S scales a 3D selection by a typed factor about its middle, Z keeps it to one axis and Shift and Z leaves Z out, the pointer scales in steps of 0.1 with snap, and Esc or a right click puts it back" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const h = try open3();
    defer h.deinit();
    const doc = &h.ed.doc;
    const a = h.sid("box a");
    const lamp = h.sid("lamp");
    h.mouseTo(.{ .x = 500, .y = 350 });

    try doc.selectMany(.{ .ids = &.{ lamp, a } });
    h.press(c.ImGuiKey_S);
    h.typeText("2");
    try expectVec(Vec3.v(2, 2, 2), h.local(a).scale, 1e-4);
    try expectVec(Vec3.v(2, 2, 2), h.local(lamp).scale, 1e-4);
    try expectVec(Vec3.v(2.5, -1.5, 0), h.local(a).pos, 1e-4);
    try expectVec(Vec3.v(-7.5, 4.5, 0), h.local(lamp).pos, 1e-4);
    h.press(c.ImGuiKey_Escape);
    try expectVec(Vec3.one, h.local(a).scale, 0);
    try expectVec(Vec3.v(-5, 3, 0), h.local(lamp).pos, 0);
    try expect(!doc.canUndo() and !doc.dirty);

    doc.select(a);
    h.press(c.ImGuiKey_S);
    h.typeText("2");
    h.press(c.ImGuiKey_Enter);
    try expectVec(Vec3.v(2, 2, 2), h.local(a).scale, 1e-4);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Scale", doc.undoLabel().?);

    h.press(c.ImGuiKey_S);
    h.press(c.ImGuiKey_Z);
    h.typeText("3");
    try expectNote3(h, "Scale Z = 3  ");
    try expectVec(Vec3.v(2, 2, 6), h.local(a).scale, 1e-4);
    h.press(c.ImGuiKey_Escape);
    try expectVec(Vec3.v(2, 2, 2), h.local(a).scale, 0);

    h.press(c.ImGuiKey_S);
    pressShifted3(h, c.ImGuiKey_Z);
    h.typeText(".5");
    try expectNote3(h, "Scale XY = .5  ");
    try expectVec(Vec3.v(1, 1, 2), h.local(a).scale, 1e-4);
    h.button(.{ .b = 1, .down = true });
    h.button(.{ .b = 1, .down = false });
    try expect(!h.ed.key_transform.on());
    try expectVec(Vec3.v(2, 2, 2), h.local(a).scale, 0);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    const o = h.screen(Vec3.zero);
    h.mouseTo(.{ .x = o.x + 40, .y = o.y });
    h.press(c.ImGuiKey_S);
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    h.mouseTo(.{ .x = o.x + 53, .y = o.y });
    h.button(.{ .b = 0, .down = true });
    h.button(.{ .b = 0, .down = false });
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    try expect(!h.ed.key_transform.on());
    try expectVec(Vec3.v(2.6, 2.6, 2.6), h.local(a).scale, 1e-4);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqual(@as(?u32, a), doc.primary());
}
