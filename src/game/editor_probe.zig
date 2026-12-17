//! Headless check of the scene editor on Courier's real scene (`courier --headless --editor-probe`).
//! It drives the editor's document the way the panels do and asserts on the scene text and the
//! world: saving without edits reproduces the file, edits and structural changes undo, Play runs
//! the game and Stop brings the scene back. Writes only to `.zig-cache/editor_probe/`.
const std = @import("std");
const e = @import("engine");
const editor = e.editor;
const m = e.math;
const Game = @import("game.zig").Game;
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;
const types = @import("scene_types.zig");

var failures: u32 = 0;

fn check(ok: bool, comptime what: []const u8) void {
    if (!ok) {
        failures += 1;
        std.debug.print("editor probe: FAILED {s}\n", .{what});
    }
}

fn same(d: *editor.Doc, want: []const u8, comptime what: []const u8) void {
    const got = d.sceneBytes() catch {
        check(false, what ++ " (cannot save)");
        return;
    };
    defer e.fileio.alloc.free(got);
    check(std.mem.eql(u8, got, want), what);
}

/// Returns the exit code: 0 when every check passed.
pub fn run(g: *Game) u8 {
    const alloc = e.fileio.alloc;
    const file = e.fileio.readFile("src/game/scenes/chapter1.scene") orelse {
        std.debug.print("editor probe: cannot read the scene file (run from the engine directory)\n", .{});
        return 1;
    };
    defer alloc.free(file);
    var d = editor.Doc.init(alloc, editor.Host.from(Game, g), .{ .scene_path = types.scene_path, .source_dir = ".zig-cache/editor_probe" });
    defer d.deinit();

    same(&d, file, "the scene saved without edits is the file");

    // A field of a prefab instance: edit, undo, redo.
    d.select(112);
    d.setField(112, "Enemy", "patrol_range", @as(f32, 200)) catch check(false, "set patrol_range");
    check((d.getField(f32, 112, "Enemy", "patrol_range") catch 0) == 200, "patrol_range reads back");
    check(d.canUndo(), "an edit can be undone");
    d.undo() catch check(false, "undo");
    same(&d, file, "undo restores the file");
    d.redo() catch check(false, "redo");
    check((d.getField(f32, 112, "Enemy", "patrol_range") catch 0) == 200, "redo applies the edit");
    d.undo() catch {};

    // A move, as a drag of several steps.
    const before = d.getField(m.Vec2, 112, "Transform2D", "pos") catch m.Vec2{};
    for (1..5) |i| d.setPos(112, .{ .x = before.x + @as(f32, @floatFromInt(i)) * 10, .y = before.y }, true) catch check(false, "move");
    d.closeEdit() catch {};
    d.undo() catch {};
    same(&d, file, "a drag is one undo step");

    // A solid gets its position from its tiles: its transform refuses to move.
    check(if (d.setPos(1, .{}, false)) |_| false else |err| err == error.IsDerived, "a derived transform refuses a move");
    // Editing the tiles of a solid rebuilds the scene and the derived rectangle follows.
    d.setField(1, "Solid", "tiles", m.Rect.r(-14, 10, 44, 17)) catch check(false, "set tiles");
    const solid = g.world.get(comps.Solid, d.entity(1).?).?;
    check(solid.rect.size.y == 17 * 48, "the derived rectangle follows the tiles");
    d.undo() catch {};
    same(&d, file, "undo of the tiles restores the file");

    // Structural changes.
    const dup = d.duplicateEntity(112) catch blk: {
        check(false, "duplicate");
        break :blk 0;
    };
    check(dup > 133 and d.entity(dup) != null, "a duplicate has a fresh id");
    d.deleteEntity(1) catch check(false, "delete");
    check(d.entity(1) == null, "delete removes the entity");
    d.undo() catch {};
    d.undo() catch {};
    same(&d, file, "undo of delete and duplicate restores the file");
    const made = d.instantiatePrefab("prefabs/rebel.scene", .{ .x = 100, .y = 100 }) catch 0;
    check(made != 0 and g.world.has(Enemy, d.entity(made).?), "a prefab instance appears");
    d.undo() catch {};
    d.addComponent(126, "Light") catch check(false, "add component");
    d.removeComponent(126, "Light") catch check(false, "remove component");
    d.undo() catch {};
    d.undo() catch {};
    same(&d, file, "undo of component changes restores the file");

    // Play and Stop.
    d.setField(112, "Enemy", "patrol_range", @as(f32, 120)) catch {};
    const edited = d.sceneBytes() catch return 1;
    defer alloc.free(edited);
    d.play() catch check(false, "play");
    for (0..120) |_| g.physicsTick(1.0 / 60.0, 1.0 / 60.0);
    check(g.state == .play, "Play starts the game");
    check(if (d.setField(112, "Enemy", "patrol_range", @as(f32, 1))) |_| false else |err| err == error.NotInEditMode, "no edits while playing");
    d.stop();
    same(&d, edited, "Stop brings back the edited scene");
    d.undo() catch {};
    same(&d, file, "the edit made before Play still undoes");

    // Save writes the canonical file.
    d.save() catch check(false, "save");
    if (e.fileio.readFile(".zig-cache/editor_probe/scenes/chapter1.scene")) |saved| {
        defer alloc.free(saved);
        check(std.mem.eql(u8, saved, file), "the saved file has the same bytes as the original");
    } else check(false, "the saved file exists");

    // A terrain style: edit, undo, save (canonical text, in the probe's folder).
    const st = "styles/rock_outpost.style";
    d.setDataField(st, "roughness", @as(f32, 9)) catch check(false, "edit a style");
    check((d.getDataField(f32, st, "roughness") catch 0) == 9, "a style edit reads back");
    d.undo() catch check(false, "undo a style edit");
    check((d.getDataField(f32, st, "roughness") catch 0) == 5, "a style edit undoes");
    d.setDataField(st, "roughness", @as(f32, 9)) catch {};
    d.saveData(st) catch check(false, "save a style");
    if (e.fileio.readFile(".zig-cache/editor_probe/styles/rock_outpost.style")) |saved| {
        defer alloc.free(saved);
        check(std.mem.indexOf(u8, saved, ".roughness = 9,") != null and !d.isDataDirty(st), "the saved style has the edit");
    } else check(false, "the saved style exists");
    d.undo() catch {};

    // A prefab in its own tab and back: the scene comes back as it was.
    _ = d.openTab("prefabs/lantern.scene") catch check(false, "open a prefab tab");
    check(d.isPrefabTab() and d.entity(editor.doc.prefab_root_id) != null, "a prefab tab holds one instance");
    d.switchTab(0) catch check(false, "switch back to the scene");
    same(&d, file, "the scene is unchanged after a visit to a prefab tab");

    if (failures == 0) std.debug.print("editor probe: ok\n", .{});
    return if (failures == 0) 0 else 1;
}
