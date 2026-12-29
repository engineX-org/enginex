const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");
const sel = @import("selection_tests.zig");
const tests3d = if (profile.has3d) @import("tests3d.zig") else struct {};

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expectEqualStrings = std.testing.expectEqualStrings;
const Rig = sel.Rig;
const a_id = sel.a_id;
const b_id = sel.b_id;
const c_id = sel.c_id;
const d_id = sel.d_id;
const kid_id = sel.kid_id;

const other_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "far", .components = .{ .Transform2D = .{ .pos = .{ 100, 100 } } } },
    \\    },
    \\}
    \\
;

const crate_prefab =
    \\.{ .version = 1, .components = .{
    \\    .Transform2D = .{},
    \\} }
    \\
;

const dangling_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "lost", .components = .{ .Transform2D = .{}, .ChildOf = .{ .parent = 9 } } },
    \\    },
    \\}
    \\
;

fn centre(q: [4]f32) ig.ImVec2 {
    return .{ .x = q[0] + @min(q[2] * 0.5, 12), .y = q[1] + q[3] * 0.5 };
}

test "editor: Copy and Paste put a copy of the selection, with its children, under the primary's parent one grid step away as one undo step, and Cut takes the entities out" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    doc.select(a_id);
    r.chord(c.ImGuiKey_C);
    try expect(!doc.canUndo());
    r.chord(c.ImGuiKey_V);
    try expectEqual(@as(usize, 7), r.ed.items.items.len);
    const a_copy = doc.primary().?;
    try expect(a_copy != a_id);
    try r.expectSelection(&.{a_copy});
    try r.expectPos(a_copy, .{ .x = 16, .y = 16 });
    const kid_copy = r.newest("kid").?;
    try expect(kid_copy != kid_id);
    try expectEqual(@as(?u32, a_copy), r.parentId(kid_copy));
    try r.expectPos(kid_copy, .{ .x = 10, .y = 10 });
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    doc.select(a_id);
    r.chord(c.ImGuiKey_V);
    const a_again = doc.primary().?;
    try expect(a_again != a_copy);
    try r.expectPos(a_again, .{ .x = 32, .y = 32 });
    try r.expectPos(a_copy, .{ .x = 16, .y = 16 });
    try doc.undo();
    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try r.expectSelection(&.{a_id});

    doc.select(d_id);
    r.chord(c.ImGuiKey_C);
    doc.select(kid_id);
    r.chord(c.ImGuiKey_V);
    const d_copy = doc.primary().?;
    try expectEqual(@as(?u32, a_id), r.parentId(d_copy));
    try r.expectPos(d_copy, .{ .x = 16, .y = 76 });
    try doc.undo();

    try doc.selectMany(.{ .ids = &.{ b_id, c_id } });
    try r.clickMenu("Edit");
    try r.clickMenu("Cut");
    try expect(doc.entity(b_id) == null and doc.entity(c_id) == null);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Cut", doc.undoLabel().?);
    try r.clickMenu("Edit");
    try r.clickMenu("Paste");
    try expectEqual(@as(usize, 2), doc.selection.items.len);
    const b_back = r.newest("b").?;
    const c_back = r.newest("c").?;
    try r.expectSelection(&.{ b_back, c_back });
    try r.expectPos(b_back, .{ .x = 56, .y = 16 });
    try r.expectPos(c_back, .{ .x = 96, .y = 16 });
    try expectEqual(@as(f32, 3), r.lamp(c_back).energy);
    try expectEqual(@as(usize, 2), doc.undo_stack.items.len);
    try doc.undo();
    try doc.undo();
    try expect(doc.entity(b_id) != null and doc.entity(c_id) != null);
    try r.expectSelection(&.{ b_id, c_id });
}

test "editor: a reference between copied entities points at the pasted copies, and a reference to an entity outside the copy is dropped with a note in the Console" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{b_id}, .comp = "Wire" });
    try doc.setField(b_id, "Wire", "to", doc.entity(c_id).?);

    try doc.selectMany(.{ .ids = &.{ b_id, c_id } });
    r.chord(c.ImGuiKey_C);
    try expect(!r.consoleHas("outside the copy"));
    r.chord(c.ImGuiKey_V);
    const b_copy = r.newest("b").?;
    const c_copy = r.newest("c").?;
    try expect(b_copy != b_id and c_copy != c_id);
    try expect(doc.world().get(sel.Wire, doc.entity(b_copy).?).?.to.eql(doc.entity(c_copy).?));
    try expect(doc.world().get(sel.Wire, doc.entity(b_id).?).?.to.eql(doc.entity(c_id).?));

    doc.select(b_id);
    r.chord(c.ImGuiKey_C);
    try expect(r.consoleHas("outside the copy"));
    r.chord(c.ImGuiKey_V);
    const alone = doc.primary().?;
    try expect(alone != b_id and alone != b_copy);
    try expect(doc.world().get(sel.Wire, doc.entity(alone).?).?.to.isNull());
}

test "editor: entities copied in one tab paste into another scene tab, and into a prefab tab as nodes of the file, and a node of the file pastes back as an entity" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try r.scratch.write(sel.scene_path, sel.scene_text);
    try r.scratch.write("scenes/other.scene", other_scene);
    try r.scratch.write("prefabs/crate.scene", crate_prefab);

    try doc.selectMany(.{ .ids = &.{ b_id, a_id } });
    r.chord(c.ImGuiKey_C);
    r.ed.tabs.open(r.ed, "scenes/other.scene");
    r.settle();
    try expectEqualStrings("scenes/other.scene", doc.activePath());
    r.chord(c.ImGuiKey_V);
    try expectEqual(@as(usize, 4), r.ed.items.items.len);
    const a_there = r.newest("a").?;
    const b_there = r.newest("b").?;
    const kid_there = r.newest("kid").?;
    try expect(a_there > 1 and b_there > 1 and kid_there > 1);
    try r.expectSelection(&.{ a_there, b_there });
    try expectEqual(@as(?u32, null), r.parentId(a_there));
    try expectEqual(@as(?u32, a_there), r.parentId(kid_there));
    try r.expectPos(a_there, .{ .x = 16, .y = 16 });
    try r.expectPos(b_there, .{ .x = 56, .y = 16 });
    try expectEqual(@as(f32, 2), r.lamp(b_there).energy);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.save();
    const other = try r.scratch.read("scenes/other.scene");
    defer fileio.alloc.free(other);
    try expect(std.mem.find(u8, other, "\"far\"") != null and std.mem.find(u8, other, "\"kid\"") != null);

    r.ed.tabs.open(r.ed, "prefabs/crate.scene");
    r.settle();
    try expect(doc.isPrefabTab());
    try expectError(error.PrefabRoot, doc.copyEntities(&.{doc_mod.prefab_root_id}));
    r.chord(c.ImGuiKey_V);
    const a_node = r.newest("a").?;
    try expectEqual(@as(?u32, doc_mod.prefab_root_id), r.parentId(a_node));
    try expectEqual(@as(?u32, doc_mod.prefab_root_id), r.parentId(r.newest("b").?));
    try expectEqual(@as(?u32, a_node), r.parentId(r.newest("kid").?));
    try doc.save();
    const crate = try r.scratch.read("prefabs/crate.scene");
    defer fileio.alloc.free(crate);
    try expect(std.mem.find(u8, crate, ".local") != null and std.mem.find(u8, crate, "\"kid\"") != null);

    r.settle();
    const saved_node = r.newest("a").?;
    try expect(doc.world().has(scene.PrefabChild, doc.entity(saved_node).?));
    doc.select(saved_node);
    r.chord(c.ImGuiKey_C);
    r.ed.tabs.switchTo(r.ed, 0);
    r.settle();
    try expectEqualStrings(sel.scene_path, doc.activePath());
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    doc.select(null);
    r.chord(c.ImGuiKey_V);
    try expectEqual(@as(usize, 7), r.ed.items.items.len);
    const a_back = doc.primary().?;
    const back = doc.entity(a_back).?;
    try expect(a_back != a_id);
    try expectEqualStrings("a", doc.world().get(scene.Name, back).?.str);
    try expect(!doc.world().has(scene.PrefabChild, back) and !doc.world().has(scene.PrefabLink, back));
    try expectEqual(@as(?u32, null), r.parentId(a_back));
    try expectEqual(@as(?u32, a_back), r.parentId(r.newest("kid").?));
}

test "editor: Paste refuses text that is not a scene, and a scene that does not load, with a note in the Console and leaves the tab as it was" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    r.chord(c.ImGuiKey_V);
    try expect(r.consoleHas("does not hold entities"));
    try expectError(error.NotSceneText, doc.pasteEntities(.{ .text = "a shopping list" }));
    try expectError(error.SceneError, doc.pasteEntities(.{ .text = dangling_scene }));
    try expect(r.consoleHas("does not name any entity"));
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try expect(!doc.canUndo() and !doc.dirty);
}

test "editor: Copy component values and Paste component values in the Inspector's component menu give one entity's values to every selected entity that has the component, as one undo step" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    const marks = &r.ed.inspector.marks;

    doc.select(c_id);
    r.settle();
    r.rightClick(centre(marks.rect("header:Lamp") orelse return error.TestUnexpectedResult));
    r.click(centre(marks.rect("copy:Lamp") orelse return error.TestUnexpectedResult));
    try expectEqualStrings("Lamp", doc.copiedComponent().?);
    try expect(!doc.canUndo());

    try doc.selectMany(.{ .ids = &.{ a_id, b_id } });
    r.settle();
    r.rightClick(centre(marks.rect("header:Lamp") orelse return error.TestUnexpectedResult));
    r.click(centre(marks.rect("paste:Lamp") orelse return error.TestUnexpectedResult));
    try expectEqual(@as(f32, 3), r.lamp(a_id).energy);
    try expectEqual(@as(f32, 3), r.lamp(b_id).energy);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    try expectEqual(@as(f32, 1), r.lamp(a_id).energy);
    try expectEqual(@as(f32, 2), r.lamp(b_id).energy);

    try doc.pasteComponent(&.{ d_id, a_id });
    try expectEqual(@as(f32, 3), r.lamp(a_id).energy);
    try expectError(error.LacksComponent, doc.pasteComponent(&.{d_id}));
}

test "editor: a duplicate of a parent and its child moves the parent's copy one grid step and keeps the child's copy under it, and an Alt drag in the 2D Scene view moves a copy and leaves the entity where it was" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;

    try doc.selectMany(.{ .ids = &.{ a_id, kid_id } });
    r.chord(c.ImGuiKey_D);
    const a_copy = doc.selection.items[0];
    const kid_copy = doc.selection.items[1];
    try r.expectPos(a_copy, .{ .x = 16, .y = 16 });
    try r.expectPos(kid_copy, .{ .x = 10, .y = 10 });
    try expectEqual(@as(?u32, a_copy), r.parentId(kid_copy));
    try doc.undo();
    r.settle();

    r.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    r.drag(r.onScreen(.{ .x = 80, .y = 0 }), r.onScreen(.{ .x = 100, .y = 30 }));
    r.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    try expectEqual(@as(usize, 6), r.ed.items.items.len);
    try r.expectPos(c_id, .{ .x = 80, .y = 0 });
    const c_copy = doc.primary().?;
    try expect(c_copy != c_id);
    try r.expectSelection(&.{c_copy});
    try r.expectPos(c_copy, .{ .x = 100, .y = 30 });
    try expectEqual(@as(f32, 3), r.lamp(c_copy).energy);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try r.expectPos(c_id, .{ .x = 80, .y = 0 });
    try r.expectSelection(&.{c_id});
    try doc.redo();
    r.settle();
    try expectEqual(@as(usize, 6), r.ed.items.items.len);
    try r.expectPos(doc.primary().?, .{ .x = 100, .y = 30 });
}

test "editor: an Alt drag with the undo history full is still one undo step, and undoing it removes the copy" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    for (0..doc_mod.max_history) |_| try doc.rename(d_id, "filler");
    try expectEqual(@as(usize, doc_mod.max_history), doc.undo_stack.items.len);
    const newest_before = doc.lastStep().?;
    r.settle();

    r.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    r.drag(r.onScreen(.{ .x = 80, .y = 0 }), r.onScreen(.{ .x = 100, .y = 30 }));
    r.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    try expectEqual(@as(usize, 6), r.ed.items.items.len);
    try r.expectPos(doc.primary().?, .{ .x = 100, .y = 30 });
    try expectEqual(@as(usize, doc_mod.max_history - 1), doc.undo_stack.items.len);
    try expectEqual(@backingInt(newest_before) + 1, @backingInt(doc.lastStep().?));

    try doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.ed.items.items.len);
    try r.expectPos(c_id, .{ .x = 80, .y = 0 });
    try expectEqual(@as(?doc_mod.Doc.StepSerial, newest_before), doc.lastStep());
    try expectEqualStrings("Rename", doc.undoLabel().?);
}

test "editor: in a 3D scene Duplicate and Paste put the copy one snap step away along x and z, and an Alt drag of a gizmo handle moves a copy as one undo step" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    var h = try tests3d.Harness.create(.{ .gpa = alloc, .text = tests3d.scene_text });
    defer h.deinit();
    const doc = &h.ed.doc;
    const box_a = h.sid("box a");
    const at = h.local(box_a).pos;
    const step = m3.Vec3.v(0.5, 0, 0.5);

    doc.select(box_a);
    h.ed.hierarchy.duplicateSelection(h.ed);
    const copy = doc.primary().?;
    try expect(copy != box_a);
    try expect(h.local(copy).pos.sub(at.add(step)).length() < 1e-4);

    h.ed.copySelection(.{});
    h.ed.paste();
    const pasted = doc.primary().?;
    try expect(pasted != copy);
    try expect(h.local(pasted).pos.sub(at.add(step).add(step)).length() < 1e-4);
    try expect(h.local(box_a).pos.sub(at).length() < 1e-6);
    try doc.undo();
    try doc.undo();

    h.placeCamera();
    doc.select(box_a);
    h.settle();
    const entities = h.ed.items.items.len;
    const steps = doc.undo_stack.items.len;
    h.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    try tests3d.dragAxis(h, box_a, m3.Vec3.right, 70);
    h.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    h.settle();
    try expectEqual(entities + 1, h.ed.items.items.len);
    const dragged = doc.primary().?;
    try expect(dragged != box_a);
    try expect(h.local(dragged).pos.x - at.x > 0.3);
    try expect(h.local(box_a).pos.sub(at).length() < 1e-6);
    try expectEqual(steps + 1, doc.undo_stack.items.len);
    try doc.undo();
    h.settle();
    try expectEqual(entities, h.ed.items.items.len);
    try std.testing.expectEqualSlices(u32, &.{box_a}, doc.selection.items);
}
