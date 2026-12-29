const ig = @import("ig.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;
const tests3d = @import("tests3d.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectNear = tests3d.expectNear;
const Harness = tests3d.Harness;
const Vec3 = m3.Vec3;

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
    \\        .{ .id = 4, .name = "hat", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0.5, 0 } },
    \\            .ChildOf = .{ .parent = 3 },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\    },
    \\}
    \\
;

const rise: f32 = 0.57735027;
const slope_normal = Vec3.v(-0.5, 0.8660254, 0);
/// Dear ImGui rounds the pointer to whole points, which moves the brush on the slope by up to this
/// many metres from the place a test aims at.
const pointer_slack: f32 = 0.25;
const cube = "prefabs/cube.scene";
const shrine = "prefabs/shrine.scene";

fn expectOnSlope(g: tr.GlobalTransform3D) !void {
    try expectNear(g.pos.x * rise, g.pos.y, 2e-3);
}

fn expectUpAlongSlope(g: tr.GlobalTransform3D) !void {
    const up = g.rot.rotate(Vec3.up);
    try expectNear(slope_normal.x, up.x, 2e-3);
    try expectNear(slope_normal.y, up.y, 2e-3);
    try expectNear(slope_normal.z, up.z, 2e-3);
}

fn slopePoint(x: f32, z: f32) Vec3 {
    return Vec3.v(x, x * rise, z);
}

fn scattered(h: *Harness, out: *std.ArrayList(u32)) !void {
    h.settle();
    out.clearRetainingCapacity();
    const w = h.ed.doc.world();
    for (h.ed.items.items) |it| {
        const link = w.get(scene.PrefabLink, it.e) orelse continue;
        if (std.mem.eql(u8, link.path, cube) or std.mem.eql(u8, link.path, shrine)) try out.append(alloc, it.sid);
    }
}

fn clickOn(h: *Harness, p: Vec3) void {
    h.mouseTo(h.screen(p));
    h.button(.{ .b = 0, .down = true });
    h.button(.{ .b = 0, .down = false });
    h.settle();
}

test "editor: with Surface on, a gizmo move, a duplicate and a paste put an entity on the slope below it and not on itself or its child, each as one undo step, and Align random_yaw its up axis to the slope's normal" {
    var h = try Harness.create(.{ .gpa = alloc, .text = slope_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const box = h.sid("box");
    doc.select(box);
    h.settle();

    try tests3d.dragAxis(h, box, Vec3.right, 60);
    try expectNear(0, h.world(box).pos.y, 1e-5);
    try doc.undo();
    h.settle();

    h.ed.view3d.surface_snap = true;
    const start = h.local(box);
    try tests3d.dragAxis(h, box, Vec3.right, 60);
    const moved = h.world(box);
    try expect(moved.pos.x - start.pos.x > 0.3);
    try expectNear(start.pos.z, moved.pos.z, 1e-3);
    try expectOnSlope(moved);
    try expect(start.rot.approx(h.local(box).rot, 0));
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    h.settle();
    try expectNear(0, h.world(box).pos.y, 1e-5);
    try doc.redo();
    h.settle();
    try expectOnSlope(h.world(box));

    h.ed.view3d.surface_align = true;
    try tests3d.dragAxis(h, box, Vec3.right, 40);
    try expectOnSlope(h.world(box));
    try expectUpAlongSlope(h.world(box));
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    h.ed.hierarchy.duplicateSelection(h.ed);
    h.settle();
    const copy = doc.primary().?;
    try expect(copy != box);
    try expectNear(h.world(box).pos.x + 0.5, h.world(copy).pos.x, 1e-3);
    try expectOnSlope(h.world(copy));
    try expectUpAlongSlope(h.world(copy));
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);
    try expectEqualStrings("Duplicate entity", doc.undoLabel().?);
    try doc.undo();
    h.settle();
    try expect(doc.entity(copy) == null);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    h.ed.view3d.surface_align = false;
    doc.select(box);
    h.ed.copySelection(.{});
    h.ed.paste();
    h.settle();
    const pasted = doc.primary().?;
    try expect(pasted != box);
    try expectNear(h.world(box).pos.x + 0.5, h.world(pasted).pos.x, 1e-3);
    try expectOnSlope(h.world(pasted));
    try expectEqual(@as(usize, 3), doc.undo_stack.items.len);
    try expectEqualStrings("Paste", doc.undoLabel().?);
    try doc.undo();
    h.settle();
    try expect(doc.entity(pasted) == null);
}

fn holdAxis(h: *Harness, sid: u32, axis: Vec3, px: f32) !void {
    const pivot = h.world(sid).pos;
    const from = h.screen(pivot);
    const tip = h.screen(pivot.add(axis));
    const len = @sqrt((tip.x - from.x) * (tip.x - from.x) + (tip.y - from.y) * (tip.y - from.y));
    const dir: ig.ImVec2 = .{ .x = (tip.x - from.x) / len, .y = (tip.y - from.y) / len };
    const grab = h.handleAt(from, dir) orelse return error.NoGizmoHandle;
    h.button(.{ .b = 0, .down = true });
    h.dragTo(grab, .{ .x = grab.x + dir.x * px, .y = grab.y + dir.y * px }, 8);
}

test "editor: with Surface on, a drag of the Y handle moves the entity off the slope as dragged, the next move in the ground plane puts it back, the gizmo is drawn where the snapped entity is, and a move snapped to steps stays on the slope" {
    var h = try Harness.create(.{ .gpa = alloc, .text = slope_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const box = h.sid("box");
    doc.select(box);
    h.ed.view3d.surface_snap = true;
    h.settle();

    try holdAxis(h, box, Vec3.right, 60);
    try expectOnSlope(h.world(box));
    try expect(h.world(box).pos.y > 1);
    try expectNear(h.world(box).pos.y, h.ed.view3d.gz.mat.position().y, 1e-4);
    h.button(.{ .b = 0, .down = false });
    const on_slope = h.world(box);

    try tests3d.dragAxis(h, box, Vec3.up, -50);
    const lowered = h.world(box);
    try expect(on_slope.pos.y - lowered.pos.y > 0.3);
    try expectNear(on_slope.pos.x, lowered.pos.x, 1e-3);
    try expectNear(on_slope.pos.z, lowered.pos.z, 1e-3);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    try tests3d.dragAxis(h, box, Vec3.up, 90);
    try expect(h.world(box).pos.y - on_slope.pos.y > 0.3);

    h.ed.snap_always = true;
    const before = h.world(box);
    try tests3d.dragAxis(h, box, Vec3.right, 60);
    const stepped = h.world(box);
    const steps = (stepped.pos.x - before.pos.x) / 0.5;
    try expect(steps >= 1);
    try expectNear(@round(steps), steps, 1e-3);
    try expectOnSlope(stepped);
}

fn wideScene(comptime at: []const u8) [:0]const u8 {
    return ".{\n    .version = 1,\n    .entities = .{\n" ++
        "        .{ .id = 1, .name = \"ground\", .components = .{ .Transform3D = .{ .scale = .{ 20, 1, 20 } }, .Mesh3D = .{ .mesh = \"builtin:ground\" } } },\n" ++
        "        .{ .id = 2, .name = \"slope\", .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 0, 30 }, .scale = .{ 10, 1, 10 } }, .Mesh3D = .{ .mesh = \"builtin:ground\" } } },\n" ++
        "        .{ .id = 3, .name = \"slab\", .components = .{ .Transform3D = .{ .pos = " ++ at ++ ", .scale = .{ 3, 0.5, 3 } }, .Mesh3D = .{ .mesh = \"builtin:cube\" } } },\n" ++
        "    },\n}\n";
}

test "editor: with Surface on, the copy of an entity wider than the step it is moved by lands on the slope beside its source and not on top of it: a duplicate, a paste, and a second paste over the first" {
    var h = try Harness.create(.{ .gpa = alloc, .text = wideScene(".{ 2, 1.1547005, 3 }") });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const slab = h.sid("slab");
    h.ed.view3d.surface_snap = true;

    doc.select(slab);
    h.ed.hierarchy.duplicateSelection(h.ed);
    h.settle();
    const copy = doc.primary().?;
    try expect(copy != slab);
    try expectNear(2.5, h.world(copy).pos.x, 1e-3);
    try expectOnSlope(h.world(copy));
    try doc.undo();
    h.settle();

    doc.select(slab);
    h.ed.copySelection(.{});
    h.ed.paste();
    h.settle();
    const first = doc.primary().?;
    try expectNear(2.5, h.world(first).pos.x, 1e-3);
    try expectOnSlope(h.world(first));
    h.ed.paste();
    h.settle();
    const second = doc.primary().?;
    try expect(second != first);
    try expectNear(3, h.world(second).pos.x, 1e-3);
    try expectOnSlope(h.world(second));
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
}

test "editor: a scatter click fills the brush with density times area instances of the picked prefabs on the slope, scaled within the range; the same seed places them again and another seed does not, a full brush takes no more, and one undo takes the stroke back" {
    var h = try Harness.create(.{ .gpa = alloc, .text = slope_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const brush = &h.ed.scatter;
    brush.toggle(.{ .ed = h.ed, .file = cube });
    brush.toggle(.{ .ed = h.ed, .file = shrine });
    brush.radius = 2;
    brush.density = 0.5;
    brush.scale_min = 0.5;
    brush.scale_max = 1.5;
    try expectEqual(@as(usize, 6), brush.capacity());
    const centre = slopePoint(3, -2);
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(alloc);

    clickOn(h, centre);
    try scattered(h, &ids);
    try expectEqual(@as(usize, 6), ids.items.len);
    var first: [6]tr.GlobalTransform3D = undefined;
    var turned = false;
    for (ids.items, &first) |sid, *g| {
        g.* = h.world(sid);
        try expect(g.pos.sub(centre).length() <= brush.radius + pointer_slack);
        try expectOnSlope(g.*);
        try expectNear(g.scale.x, g.scale.y, 1e-5);
        try expectNear(g.scale.x, g.scale.z, 1e-5);
        try expect(g.scale.x >= 0.5 and g.scale.x <= 1.5);
        try expectNear(1, g.rot.rotate(Vec3.up).y, 1e-4);
        turned = turned or !g.rot.approx(.{}, 1e-3);
        try expect(doc.parentOf(doc.entity(sid).?) == null);
    }
    try expect(turned);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Scatter prefab", doc.undoLabel().?);

    clickOn(h, centre);
    try scattered(h, &ids);
    try expectEqual(@as(usize, 6), ids.items.len);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);

    try doc.undo();
    try scattered(h, &ids);
    try expectEqual(@as(usize, 0), ids.items.len);
    try expect(!doc.canUndo());

    clickOn(h, centre);
    try scattered(h, &ids);
    try expectEqual(@as(usize, 6), ids.items.len);
    for (ids.items, first) |sid, g| {
        try expect(h.world(sid).pos.approx(g.pos, 1e-5));
        try expect(h.world(sid).rot.approx(g.rot, 1e-5));
        try expectNear(g.scale.x, h.world(sid).scale.x, 1e-5);
    }

    try doc.undo();
    brush.seed = 77;
    clickOn(h, centre);
    try scattered(h, &ids);
    try expectEqual(@as(usize, 6), ids.items.len);
    var same: usize = 0;
    for (ids.items, first) |sid, g| {
        if (h.world(sid).pos.approx(g.pos, 1e-3)) same += 1;
    }
    try expect(same < 6);
}

test "editor: a scatter drag is one undo step, Align stands the instances along the slope's normal, they go under the primary's parent, Shift erases the picked prefabs inside the brush and nothing else, and Esc ends the brush" {
    var h = try Harness.create(.{ .gpa = alloc, .text = slope_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    h.wideCamera();
    const brush = &h.ed.scatter;
    h.ed.stamp.pick(.{ .ed = h.ed, .file = cube });
    brush.toggle(.{ .ed = h.ed, .file = cube });
    try expect(h.ed.stamp.path() == null);
    brush.radius = 1;
    brush.density = 1;
    brush.align_to_normal = true;
    try expectEqual(@as(usize, 3), brush.capacity());
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(alloc);
    const before = h.ed.items.items.len;
    const box = h.sid("box");
    doc.select(h.sid("hat"));

    const from = h.screen(slopePoint(1.5, -4));
    const to = h.screen(slopePoint(7.5, -4));
    h.mouseTo(from);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(from, to, 24);
    h.button(.{ .b = 0, .down = false });
    try scattered(h, &ids);
    try expect(ids.items.len > 3 * 3);
    for (ids.items) |sid| {
        const g = h.world(sid);
        try expectOnSlope(g);
        try expectUpAlongSlope(g);
        try expect(@abs(g.pos.z + 4) <= brush.radius + pointer_slack);
        try expectEqual(@as(?u32, box), doc.sidOf(doc.parentOf(doc.entity(sid).?).?));
    }
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    const painted = ids.items.len;

    const spot = slopePoint(4.5, -4);
    var inside: usize = 0;
    for (ids.items) |sid| {
        if (h.world(sid).pos.sub(spot).length() <= brush.radius - pointer_slack) inside += 1;
    }
    try expect(inside > 0);
    h.key(.{ .k = c.ImGuiMod_Shift, .down = true });
    clickOn(h, spot);
    h.key(.{ .k = c.ImGuiMod_Shift, .down = false });
    try scattered(h, &ids);
    try expect(ids.items.len <= painted - inside);
    for (ids.items) |sid| try expect(h.world(sid).pos.sub(spot).length() > brush.radius - pointer_slack);
    try expectEqual(before + ids.items.len, h.ed.items.items.len);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try expectEqualStrings("Erase prefab", doc.undoLabel().?);

    try doc.undo();
    try scattered(h, &ids);
    try expectEqual(painted, ids.items.len);
    try doc.undo();
    try scattered(h, &ids);
    try expectEqual(@as(usize, 0), ids.items.len);
    try expectEqual(before, h.ed.items.items.len);
    try expect(!doc.canUndo());

    h.key(.{ .k = c.ImGuiKey_Escape, .down = true });
    h.ed.shortcuts();
    h.key(.{ .k = c.ImGuiKey_Escape, .down = false });
    try expect(!brush.on());
    clickOn(h, spot);
    try scattered(h, &ids);
    try expectEqual(@as(usize, 0), ids.items.len);
}
