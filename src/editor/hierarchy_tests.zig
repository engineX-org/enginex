const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const Hierarchy = @import("Hierarchy.zig");
const scene = @import("../scene/scene.zig");
const sel = @import("selection_tests.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const Workspace = @import("Workspace.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn spawnSquad(w: *ecs.World) void {
    const squad = w.spawn(.{ tr.Transform2D{ .pos = .{ .x = 5, .y = 6 } }, scene.Name{ .str = "squad" } });
    _ = w.spawn(.{ tr.Transform2D{ .pos = .{ .x = 7, .y = 8 } }, tr.ChildOf{ .parent = squad }, scene.Name{ .str = "scout" } });
    _ = w.spawn(.{sel.Lamp{ .energy = 9 }});
}

fn spawnSwarm(w: *ecs.World) void {
    for (0..swarm) |i| _ = w.spawn(.{tr.Transform2D{ .pos = .{ .x = @floatFromInt(i), .y = 0 } }});
}

const swarm = 5000;

fn spawned(r: *sel.Rig, name: []const u8) !ecs.Entity {
    var it = r.ed.doc.world().query(.{ scene.Name, ecs.Without(scene.SceneId) }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |e, n| if (std.mem.eql(u8, n.str, name)) return e;
    }
    return error.TestUnexpectedResult;
}

test "editor: the Hierarchy lists the entities the game spawned in code below the scene, in edit mode and during Play, by ChildOf, the Inspector reads one live, and the saved scene holds none of them" {
    const r = try sel.Rig.openWith(.{ .spawn = spawnSquad });
    defer r.close();
    const ed = r.ed;
    const h = &ed.hierarchy;
    try expectEqual(@as(usize, 3), h.runtime_total);

    try ed.doc.play();
    r.settle();
    try expectEqual(@as(usize, 3), h.runtime_total);
    const squad = try spawned(r, "squad");
    const scout = try spawned(r, "scout");
    try expectEqual(@as(usize, 0), h.runtimeRowOf(squad).?.depth);
    try expectEqual(@as(usize, 1), h.runtimeRowOf(scout).?.depth);
    _ = try r.row(sel.a_id);

    ed.doc.select(sel.b_id);
    r.click(h.runtimeRowOf(scout).?.at);
    try expect(ed.doc.runtimeSelected().?.eql(scout));
    try expectEqual(@as(usize, 0), ed.doc.selection.items.len);
    try expect(r.marked("runtime"));
    try expect(r.marked("header:Transform2D"));
    try expect(r.marked("header:ChildOf"));
    try expect(!r.marked("header:Lamp"));
    const live = ed.doc.world().get(tr.Transform2D, ed.doc.runtimeSelected().?).?;
    try expectEqual(@as(f32, 7), live.pos.x);
    try std.testing.expectError(error.NotInEditMode, ed.doc.save());

    r.click(h.runtimeRowOf(squad).?.arrow);
    try expect(h.runtimeRowOf(scout) == null);
    try expectEqual(@as(usize, 3), h.runtime_total);
    try expectEqual(@as(usize, 2), h.runtime_drawn);
    r.click(h.runtimeRowOf(squad).?.arrow);
    try expect(h.runtimeRowOf(scout) != null);

    r.click(try r.row(sel.c_id));
    try expect(ed.doc.runtimeSelected() == null);
    try std.testing.expectEqualSlices(u32, &.{sel.c_id}, ed.doc.selection.items);
    r.click(h.runtimeRowOf(squad).?.at);
    try expect(ed.doc.runtimeSelected().?.eql(squad));

    ed.doc.stop();
    r.settle();
    try expectEqual(@as(usize, 3), h.runtime_total);
    try expect(ed.doc.runtimeSelected() == null);
    try expect(!r.marked("runtime"));
    try ed.doc.save();
    const saved = try r.scratch.read(sel.scene_path);
    defer fileio.alloc.free(saved);
    try expectEqual(@as(usize, 5), std.mem.count(u8, saved, ".id = "));
    try expect(std.mem.find(u8, saved, "squad") == null);
    try expect(std.mem.find(u8, saved, "scout") == null);
}

const Marker = struct {};

fn markLamps(w: *ecs.World) void {
    const lamps = w.query(.{ scene.SceneId, sel.Lamp }).count();
    if (w.query(.{Marker}).count() == lamps) return;
    var cmd = w.commands();
    var old = w.query(.{Marker}).chunks();
    while (old.next()) |ch| {
        for (ch.entities()) |e| cmd.destroy(e);
    }
    for (0..lamps) |i| _ = cmd.spawn(.{ Marker{}, scene.Name{ .str = "marker" }, tr.Transform2D{ .pos = .{ .x = @floatFromInt(i * 20), .y = 40 } }, sprite2d.Sprite2D{ .texture = "dot.png" } });
}

fn installMarkers(w: *ecs.World) void {
    sprite2d.install(w);
    w.addSystemWith(.update, .{ .name = "markers", .edit = true }, markLamps);
}

test "editor: the sprites a 2D edit system spawns are listed under Generated, draw in the Scene view, and are not saved" {
    const r = try sel.Rig.openWith(.{ .spawn = installMarkers, .textures_without_file = &.{.{ .path = "dot.png", .image = .{ .w = 4, .h = 4 } }} });
    defer r.close();
    const ed = r.ed;
    try expect(ed.gx.setupHeadless(.{ .name = "render.zon", .path = "tools/enginex/templates/2d/src/render.zon" }));
    r.settle();
    const w = ed.doc.world();
    const lamps = w.query(.{ scene.SceneId, sel.Lamp }).count();
    try expect(lamps > 0);
    try expectEqual(lamps, w.query(.{Marker}).count());
    try expectEqual(lamps, ed.hierarchy.runtime_total);
    try expectEqual(.generated, ed.hierarchy.runtime_title);

    const cv = ed.gx.layer("world");
    cv.reset();
    w.runRenderHooks(1);
    try expectEqual(w.query(.{sprite2d.Sprite2D}).count() * 6, cv.verts.items.len);
    try expect(cv.verts.items.len >= lamps * 6);

    try ed.doc.save();
    const saved = try r.scratch.read(sel.scene_path);
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, "marker") == null);
    try expect(std.mem.find(u8, saved, "dot.png") == null);

    try ed.doc.play();
    ed.doc.world().update(1.0 / 60.0);
    r.settle();
    try expectEqual(.runtime, ed.hierarchy.runtime_title);
}

test "editor: the Runtime section draws only the rows in view of five thousand spawned entities" {
    const r = try sel.Rig.openWith(.{ .spawn = spawnSwarm });
    defer r.close();
    try r.ed.doc.play();
    r.settle();
    try expectEqual(@as(usize, swarm), r.ed.hierarchy.runtime_total);
    try expect(r.ed.hierarchy.runtime_drawn > 0);
    try expect(r.ed.hierarchy.runtime_drawn < 64);
}

test "editor: a closed Hierarchy row hides its children, and the next session on the project opens the scene with the row closed" {
    const session = saved: {
        const r = try sel.Rig.open();
        defer r.close();
        defer r.ed.workspace.deinit(alloc);
        r.ed.workspace.keepIn(r.scratch.path());
        _ = try r.row(sel.kid_id);
        r.click(r.ed.hierarchy.rows[0].arrow);
        try expectEqual(@as(u32, sel.a_id), r.ed.hierarchy.rows[0].sid);
        try expect(r.ed.hierarchy.rowOf(sel.kid_id) == null);
        try expect(r.ed.hierarchy.rowOf(sel.b_id) != null);
        r.ed.workspace.save(r.ed);
        break :saved try r.scratch.read(Workspace.file_name);
    };
    defer fileio.alloc.free(session);

    const r = try sel.Rig.openWith(.{ .files = &.{.{ Workspace.file_name, session }} });
    defer r.close();
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) != null);
    r.ed.workspace.keepIn(r.scratch.path());
    r.ed.workspace.restore(r.ed);
    r.settle();
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) == null);
    try expect(!r.ed.doc.rowOpen(sel.a_id));
    r.click(r.ed.hierarchy.rowOf(sel.a_id).?);
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) == null);
    r.click(r.ed.hierarchy.rows[0].arrow);
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) != null);
}

test "editor: during Play a click in the Scene view selects a spawned entity and outlines it, a drag does not move it, and a click on a scene entity takes the selection back" {
    const r = try sel.Rig.openWith(.{ .spawn = spawnSquad });
    defer r.close();
    const ed = r.ed;
    try ed.doc.play();
    r.settle();
    const squad = try spawned(r, "squad");
    const at = r.onScreen(.{ .x = 5, .y = 6 });
    const before = ed.doc.world().get(tr.Transform2D, squad).?.pos;

    r.click(at);
    try expect(ed.doc.runtimeSelected().?.eql(squad));
    try expectEqual(@as(usize, 0), ed.doc.selection.items.len);
    try expect(r.marked("runtime"));
    try expect(ed.viewport.drag == null);
    r.drag(at, .{ .x = at.x + 40, .y = at.y + 10 });
    try expectEqual(before, ed.doc.world().get(tr.Transform2D, squad).?.pos);
    try expect(ed.doc.runtimeSelected().?.eql(squad));

    r.click(r.onScreen(r.worldPos(sel.d_id)));
    try expect(ed.doc.runtimeSelected() == null);
    try std.testing.expectEqualSlices(u32, &.{sel.d_id}, ed.doc.selection.items);
}

test "editor: a spawned entity that the game destroys is no longer selected, also after another entity takes its slot" {
    const r = try sel.Rig.openWith(.{ .spawn = spawnSquad });
    defer r.close();
    const ed = r.ed;
    try ed.doc.play();
    r.settle();
    const scout = try spawned(r, "scout");
    r.click(ed.hierarchy.runtimeRowOf(scout).?.at);
    try expect(ed.doc.runtimeSelected().?.eql(scout));

    const w = ed.doc.world();
    w.destroy(scout);
    const next = w.spawn(.{ tr.Transform2D{}, sel.Lamp{ .energy = 3 } });
    try expectEqual(scout.index, next.index);
    r.settle();
    try expect(ed.doc.runtimeSelected() == null);
    try expect(ed.doc.runtime_selection == null);
    try expect(!r.marked("runtime"));
    try expect(!r.marked("header:Lamp"));
}

test "editor: the closed rows of a scene follow its file when it is moved and when it is saved under another name" {
    const r = try sel.Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    _ = try r.row(sel.kid_id);
    r.click(r.ed.hierarchy.rows[0].arrow);
    try expect(!doc.rowOpen(sel.a_id));
    try doc.save();

    try doc.moveAsset(.{ .root = .source, .from = sel.scene_path, .to = "scenes/moved.scene" });
    try std.testing.expectEqualStrings("scenes/moved.scene", doc.activePath());
    r.settle();
    try expect(!doc.rowOpen(sel.a_id));
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) == null);

    try doc.saveAs("scenes/copy.scene");
    try std.testing.expectEqualStrings("scenes/copy.scene", doc.activePath());
    r.settle();
    try expect(!doc.rowOpen(sel.a_id));
    try expect(r.ed.hierarchy.rowOf(sel.kid_id) == null);
}

const kinds_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "plain", .components = .{ .Transform2D = .{} } },
    \\        .{ .id = 2, .name = "picture", .components = .{ .Transform2D = .{}, .Sprite2D = .{} } },
    \\        .{ .id = 3, .name = "ground", .components = .{ .Transform2D = .{}, .TileMap2D = .{} } },
    \\        .{ .id = 4, .name = "menu", .components = .{ .UiNode = .{} } },
    \\        .{ .id = 5, .name = "crate", .prefab = "prefabs/crate.scene" },
    \\        .{ .id = 6, .name = "poster", .prefab = "prefabs/poster.scene" },
    \\    },
    \\}
    \\
;

const crate_prefab = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Lamp = .{} } }\n";
const poster_prefab = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Sprite2D = .{} } }\n";

test "editor: each Hierarchy row has the icon of its main component kind, and an instance with none of them that of a prefab" {
    const r = try sel.Rig.openWith(.{ .text = kinds_scene, .files = &.{ .{ "prefabs/crate.scene", crate_prefab }, .{ "prefabs/poster.scene", poster_prefab } } });
    defer r.close();
    const want = [_]Hierarchy.Icon{ .none, .sprite, .tile_map, .ui, .prefab, .sprite };
    try expectEqual(want.len, r.ed.hierarchy.rows_len);
    for (want, r.ed.hierarchy.rows[0..want.len]) |icon, row| try expectEqual(icon, row.icon);
}
