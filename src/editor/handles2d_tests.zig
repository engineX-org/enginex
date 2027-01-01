const handles2d = @import("handles2d.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;
const sel = @import("selection_tests.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectApproxEqAbs = std.testing.expectApproxEqAbs;
const Rig = sel.Rig;
const Vec2 = m.Vec2;
const ImVec2 = ig.ImVec2;

fn near(r: *Rig, sid: u32, dx: f32, dy: f32) ImVec2 {
    const at = r.onScreen(r.worldPos(sid));
    return .{ .x = at.x + dx, .y = at.y + dy };
}

fn local(r: *Rig, sid: u32) tr.Transform2D {
    return r.ed.doc.world().get(tr.Transform2D, r.ed.doc.entity(sid).?).?.*;
}

fn expectScale(r: *Rig, sid: u32, want: Vec2) !void {
    const got = local(r, sid).scale;
    try expectApproxEqAbs(want.x, got.x, 1e-3);
    try expectApproxEqAbs(want.y, got.y, 1e-3);
}

test "editor: an arrow of the 2D move tool moves the selection along its axis only, as one undo step, and with snap the move lands on the grid" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    r.ed.scene_tool = .translate;
    r.settle();

    const on_x = near(r, sel.b_id, 30, 0);
    r.drag(on_x, .{ .x = on_x.x + 40, .y = on_x.y + 30 });
    try r.expectPos(sel.b_id, .{ .x = 60, .y = 0 });
    try r.expectPos(sel.a_id, .{ .x = 20, .y = 0 });
    try r.expectPos(sel.c_id, .{ .x = 80, .y = 0 });
    try r.expectSelection(&.{ sel.a_id, sel.b_id });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Move", doc.undoLabel().?);

    const on_y = near(r, sel.b_id, 0, 30);
    r.drag(on_y, .{ .x = on_y.x + 20, .y = on_y.y + 40 });
    try r.expectPos(sel.b_id, .{ .x = 60, .y = 20 });
    try r.expectPos(sel.a_id, .{ .x = 20, .y = 20 });
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    const snapped_x = near(r, sel.b_id, 30, 0);
    r.drag(snapped_x, .{ .x = snapped_x.x + 22, .y = snapped_x.y + 9 });
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try r.expectPos(sel.b_id, .{ .x = 64, .y = 20 });
    try r.expectPos(sel.a_id, .{ .x = 24, .y = 20 });

    try doc.undo();
    try doc.undo();
    try doc.undo();
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try expect(!doc.canUndo());
}

test "editor: the ring of the 2D rotate tool turns the selection around the primary as one undo step, with snap it turns in steps of 15 degrees, and with Alt it turns a copy" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.c_id, sel.b_id } });
    r.ed.scene_tool = .rotate;
    r.settle();

    r.drag(near(r, sel.b_id, handles2d.ring_pt, 0), near(r, sel.b_id, 0, handles2d.ring_pt));
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try r.expectPos(sel.c_id, .{ .x = 40, .y = 40 });
    try expectApproxEqAbs(@as(f32, std.math.pi / 2.0), local(r, sel.b_id).rot, 1e-3);
    try expectApproxEqAbs(@as(f32, std.math.pi / 2.0), local(r, sel.c_id).rot, 1e-3);
    try expectApproxEqAbs(@as(f32, 90), try doc.getField(f32, sel.b_id, "Transform2D", "rot_deg"), 0.1);
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Rotate", doc.undoLabel().?);

    try doc.undo();
    try r.expectPos(sel.c_id, .{ .x = 80, .y = 0 });
    try expectEqual(@as(f32, 0), local(r, sel.b_id).rot);
    try expectEqual(@as(f32, 0), local(r, sel.c_id).rot);

    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.drag(near(r, sel.b_id, handles2d.ring_pt, 0), near(r, sel.b_id, handles2d.ring_pt, 16));
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expectApproxEqAbs(@as(f32, 15), try doc.getField(f32, sel.b_id, "Transform2D", "rot_deg"), 1e-3);
    try expectApproxEqAbs(@as(f32, 15), try doc.getField(f32, sel.c_id, "Transform2D", "rot_deg"), 1e-3);

    const steps = doc.undo_stack.items.len;
    r.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    r.drag(near(r, sel.b_id, handles2d.ring_pt, 0), near(r, sel.b_id, 0, handles2d.ring_pt));
    r.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    r.settle();
    try expectEqual(@as(usize, 7), r.ed.items.items.len);
    try expectApproxEqAbs(@as(f32, 15), try doc.getField(f32, sel.b_id, "Transform2D", "rot_deg"), 1e-3);
    try expectApproxEqAbs(@as(f32, 105), try doc.getField(f32, doc.primary().?, "Transform2D", "rot_deg"), 0.1);
    try expectEqual(steps + 1, doc.undo_stack.items.len);
}

test "editor: the bars of the 2D scale tool scale one axis and the centre square both, every selected entity in place as one undo step, and with snap in steps of 0.1" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.selectMany(.{ .ids = &.{ sel.a_id, sel.b_id } });
    r.ed.scene_tool = .scale;
    r.settle();

    r.drag(near(r, sel.b_id, 40, 0), near(r, sel.b_id, 80, 0));
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 1 });
    try expectScale(r, sel.a_id, .{ .x = 2, .y = 1 });
    try r.expectPos(sel.a_id, .{ .x = 0, .y = 0 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
    try expectScale(r, sel.c_id, .{ .x = 1, .y = 1 });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Scale", doc.undoLabel().?);

    r.drag(near(r, sel.b_id, 0, 40), near(r, sel.b_id, 0, 20));
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 0.5 });

    r.drag(near(r, sel.b_id, 0, 0), near(r, sel.b_id, handles2d.axis_pt / 2, 0));
    try expectScale(r, sel.b_id, .{ .x = 3, .y = 0.75 });
    try expectScale(r, sel.a_id, .{ .x = 3, .y = 0.75 });
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);

    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = true });
    r.drag(near(r, sel.b_id, 40, 0), near(r, sel.b_id, 53, 0));
    r.key(.{ .k = c.ImGuiMod_Ctrl, .down = false });
    try expectScale(r, sel.b_id, .{ .x = 3.9, .y = 0.75 });

    for (0..4) |_| try doc.undo();
    try expectScale(r, sel.b_id, .{ .x = 1, .y = 1 });
    try expectScale(r, sel.a_id, .{ .x = 1, .y = 1 });
    try expect(!doc.canUndo());
}

test "editor: an arrow of the 2D move tool moves a child of a turned and scaled parent along the arrow's axis" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.setField(sel.a_id, "Transform2D", "rot_deg", @as(f32, 90));
    try doc.setField(sel.a_id, "Transform2D", "scale", Vec2{ .x = 2, .y = 2 });
    r.settle();
    try expect(r.worldPos(sel.kid_id).dist(.{ .x = -20, .y = 20 }) < 1e-3);
    doc.select(sel.kid_id);
    r.ed.scene_tool = .translate;
    r.settle();

    const on_x = near(r, sel.kid_id, 30, 0);
    r.drag(on_x, .{ .x = on_x.x + 40, .y = on_x.y + 30 });
    try expect(r.worldPos(sel.kid_id).dist(.{ .x = 0, .y = 20 }) < 1e-3);
    try r.expectPos(sel.kid_id, .{ .x = 10, .y = 0 });

    const on_y = near(r, sel.kid_id, 0, 30);
    r.drag(on_y, .{ .x = on_y.x + 30, .y = on_y.y + 40 });
    try expect(r.worldPos(sel.kid_id).dist(.{ .x = 0, .y = 40 }) < 1e-3);
    try r.expectPos(sel.kid_id, .{ .x = 20, .y = 0 });
}

test "editor: the bars of the 2D scale tool follow the turn of the entity" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.setField(sel.b_id, "Transform2D", "rot_deg", @as(f32, 90));
    doc.select(sel.b_id);
    r.ed.scene_tool = .scale;
    r.settle();

    r.drag(near(r, sel.b_id, 40, 0), near(r, sel.b_id, 80, 0));
    try expectScale(r, sel.b_id, .{ .x = 1, .y = 1 });
    doc.select(sel.b_id);

    r.drag(near(r, sel.b_id, 0, 40), near(r, sel.b_id, 0, 80));
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 1 });
    r.drag(near(r, sel.b_id, -40, 0), near(r, sel.b_id, -20, 0));
    try expectScale(r, sel.b_id, .{ .x = 2, .y = 0.5 });
    try r.expectPos(sel.b_id, .{ .x = 40, .y = 0 });
}
