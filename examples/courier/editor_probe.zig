//! Headless check of the scene editor on Courier's real scene (`courier --headless --editor-probe`).
//! It drives the editor's document the way the panels do and asserts on the scene text and the
//! world: saving without edits reproduces the file, edits and structural changes undo, Play runs
//! the game and Stop brings the scene back. It runs from any working directory and writes only to
//! `.enginex/editor-probe/` in the project folder.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const editor = e.editor;
const m = e.math;
const comps = @import("components.zig");
const Enemy = @import("enemy.zig").Enemy;
const Game = @import("game.zig").Game;
const types = @import("scene_types.zig");

var failures: u32 = 0;

fn check(ok: bool, comptime what: []const u8) void {
    if (!ok) {
        failures += 1;
        log.err("editor probe: FAILED {s}\n", .{what});
    }
}

fn same(d: *editor.Doc, want: []const u8, comptime what: []const u8) void {
    const got = d.sceneBytes() catch {
        check(false, what ++ " (cannot save)");
        return;
    };
    defer e.fileio.alloc.free(got);
    check(std.mem.eql(u8, got, want), what);
    if (!std.mem.eql(u8, got, want)) {
        var i: usize = 0;
        while (i < got.len and i < want.len and got[i] == want[i]) i += 1;
        const lo = if (i > 120) i - 120 else 0;
        log.err("  first difference at byte {d}:\n  got:  {s}\n  want: {s}\n", .{ i, got[lo..@min(got.len, i + 120)], want[lo..@min(want.len, i + 120)] });
    }
}

/// The scene id of the entity the scene called `name`.
fn idOf(g: *Game, name: []const u8) u32 {
    var it = g.world.query(.{ e.scene.Name, e.scene.SceneId }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(e.scene.Name), ch.slice(e.scene.SceneId)) |n, sid| if (std.mem.eql(u8, n.str, name)) return sid.id;
    }
    return 0;
}

const out_name = e.fileio.generated_dir ++ "/editor-probe";

fn readSaved(d: *editor.Doc, rel: []const u8) ?[]u8 {
    var buf: [1024]u8 = undefined;
    return e.fileio.readFile(d.sourcePath(&buf, rel) catch return null);
}

fn checkProjectFiles() void {
    const alloc = e.fileio.alloc;
    var buf: [1024]u8 = undefined;
    const graph_file = e.fileio.projectPath(&buf, "render.zon").?;
    if (e.fileio.readFile(graph_file)) |raw| {
        defer alloc.free(raw);
        const text = alloc.dupeSentinel(u8, raw, 0) catch return check(false, "out of memory");
        defer alloc.free(text);
        var diag: e.rendergraph.schema.Diag = .{};
        if (e.rendergraph.schema.parse(alloc, graph_file, text, &diag)) |parsed| {
            var p = parsed;
            p.deinit();
        } else |_| check(false, "the render graph of the project parses");
    } else check(false, "the render graph is read from the project folder");
    if (e.fileio.readAsset("art/rock_outpost.png")) |bytes| {
        alloc.free(bytes);
    } else check(false, "an asset is read from the asset folder");
}

/// Returns the exit code: 0 when every check passed.
pub fn run(g: *Game) u8 {
    const alloc = e.fileio.alloc;
    var scene_buf: [1024]u8 = undefined;
    const scene_file = e.fileio.projectPath(&scene_buf, types.scene_path) orelse {
        log.err("editor probe: a shipping build has no project folder\n", .{});
        return 1;
    };
    const file = e.fileio.readFile(scene_file) orelse {
        log.err("editor probe: cannot read the scene file {s}\n", .{scene_file});
        return 1;
    };
    defer alloc.free(file);
    var out_buf: [1024]u8 = undefined;
    const out_dir = e.fileio.projectPath(&out_buf, out_name).?;
    var d = editor.Doc.init(alloc, editor.Host.from(Game, g), .{ .scene_path = types.scene_path, .source_dir = out_dir });
    defer d.deinit();
    checkProjectFiles();

    same(&d, file, "the scene saved without edits is the file");
    const rebel = idOf(g, "rebel 1");
    const yard = idOf(g, "parade yard");
    check(rebel != 0 and yard != 0, "the nested scenes' entities have ids");

    // A field of a prefab instance: edit, undo, redo.
    d.select(rebel);
    d.setField(rebel, "Enemy", "patrol_range", @as(f32, 200)) catch check(false, "set patrol_range");
    check((d.getField(f32, rebel, "Enemy", "patrol_range") catch 0) == 200, "patrol_range reads back");
    check(d.canUndo(), "an edit can be undone");
    d.undo() catch check(false, "undo");
    same(&d, file, "undo restores the file");
    d.redo() catch check(false, "redo");
    check((d.getField(f32, rebel, "Enemy", "patrol_range") catch 0) == 200, "redo applies the edit");
    d.undo() catch |err| @panic(@errorName(err));

    // A move, as a drag of several steps.
    const before = d.getField(m.Vec2, rebel, "Transform2D", "pos") catch m.Vec2{};
    for (1..5) |i| d.setPos(rebel, .{ .x = before.x + @as(f32, @floatFromInt(i)) * 10, .y = before.y }, true) catch check(false, "move");
    d.closeEdit() catch |err| @panic(@errorName(err));
    d.undo() catch |err| @panic(@errorName(err));
    same(&d, file, "a drag is one undo step");

    // A solid gets its position from its tiles: its transform refuses to move.
    check(if (d.setPos(yard, .{}, false)) |_| false else |err| err == error.IsDerived, "a derived transform refuses a move");
    // Editing the tiles of a solid rebuilds the scene and the derived rectangle follows.
    d.setField(yard, "Solid", "tiles", m.Rect.r(-14, 10, 44, 17)) catch check(false, "set tiles");
    const solid = g.world.get(comps.Solid, d.entity(yard).?).?;
    check(solid.rect.size.y == 17 * 48, "the derived rectangle follows the tiles");
    d.undo() catch |err| @panic(@errorName(err));
    same(&d, file, "undo of the tiles restores the file");

    // Structural changes: an instance made in the scene can be duplicated and deleted; a node that
    // belongs to an instanced scene file cannot be deleted on its own.
    const made = d.instantiatePrefab("prefabs/rebel.scene", .{ .x = 100, .y = 100 }) catch 0;
    check(made != 0 and g.world.has(Enemy, d.entity(made).?), "a prefab instance appears");
    const dup = d.duplicateEntity(made) catch blk: {
        check(false, "duplicate");
        break :blk 0;
    };
    check(dup > made and d.entity(dup) != null, "a duplicate has a fresh id");
    d.deleteEntity(made) catch check(false, "delete");
    check(d.entity(made) == null, "delete removes the entity");
    check(if (d.deleteEntity(yard)) |_| false else |_| true, "a node of an instanced scene cannot be deleted alone");
    d.undo() catch |err| @panic(@errorName(err));
    d.undo() catch |err| @panic(@errorName(err));
    d.undo() catch |err| @panic(@errorName(err));
    same(&d, file, "undo of delete, duplicate and instance restores the file");
    d.addComponent(idOf(g, "hero"), "PointLight2D") catch check(false, "add component");
    d.removeComponent(idOf(g, "hero"), "PointLight2D") catch check(false, "remove component");
    d.undo() catch |err| @panic(@errorName(err));
    d.undo() catch |err| @panic(@errorName(err));
    same(&d, file, "undo of component changes restores the file");

    // Play and Stop.
    d.setField(rebel, "Enemy", "patrol_range", @as(f32, 120)) catch |err| @panic(@errorName(err));
    const edited = d.sceneBytes() catch return 1;
    defer alloc.free(edited);
    d.play() catch check(false, "play");
    for (0..120) |_| g.physicsTick(1.0 / 60.0);
    check(g.state == .play, "Play starts the game");
    check(if (d.setField(rebel, "Enemy", "patrol_range", @as(f32, 1))) |_| false else |err| err == error.NotInEditMode, "no edits while playing");
    d.stop();
    same(&d, edited, "Stop brings back the edited scene");
    d.undo() catch |err| @panic(@errorName(err));
    same(&d, file, "the edit made before Play still undoes");

    // Save writes the canonical file.
    d.save() catch check(false, "save");
    if (readSaved(&d, types.scene_path)) |saved| {
        defer alloc.free(saved);
        check(std.mem.eql(u8, saved, file), "the saved file has the same bytes as the original");
    } else check(false, "the saved file exists");

    // A terrain style: edit, undo, save (canonical text, in the probe's folder).
    const st = "styles/rock_outpost.style";
    d.setDataField(st, "roughness", @as(f32, 9)) catch check(false, "edit a style");
    check((d.getDataField(f32, st, "roughness") catch 0) == 9, "a style edit reads back");
    d.undo() catch check(false, "undo a style edit");
    check((d.getDataField(f32, st, "roughness") catch 0) == 5, "a style edit undoes");
    d.setDataField(st, "roughness", @as(f32, 9)) catch |err| @panic(@errorName(err));
    d.saveData(st) catch check(false, "save a style");
    if (readSaved(&d, st)) |saved| {
        defer alloc.free(saved);
        check(std.mem.find(u8, saved, ".roughness = 9,") != null and !d.isDataDirty(st), "the saved style has the edit");
    } else check(false, "the saved style exists");
    d.undo() catch |err| @panic(@errorName(err));

    // A prefab in its own tab and back: the scene comes back as it was.
    _ = d.openTab("prefabs/lantern.scene") catch check(false, "open a prefab tab");
    check(d.isPrefabTab() and d.entity(editor.doc.prefab_root_id) != null, "a prefab tab holds one instance");
    d.switchTab(0) catch check(false, "switch back to the scene");
    same(&d, file, "the scene is unchanged after a visit to a prefab tab");

    checkRows(&d);
    checkSubScenes(g, &d, file);
    checkContext(g, &d);

    if (failures == 0) log.debug("editor probe: ok\n", .{});
    return if (failures == 0) 0 else 1;
}

fn expectFiles(d: *editor.Doc, sid: u32, want: []const []const u8, comptime what: []const u8) void {
    const files = d.sceneFilesOf(sid) catch {
        check(false, what ++ " (no files)");
        return;
    };
    var ok = files.len == want.len;
    if (ok) for (want, files.slice()) |w, got| {
        ok = ok and std.mem.eql(u8, w, got);
    };
    check(ok, what);
    if (!ok) for (files.slice()) |f| log.err("  got {s}\n", .{f});
}

fn tagIs(d: *editor.Doc, sid: u32, want: ?[]const u8, comptime what: []const u8) void {
    const ent = d.entity(sid) orelse return check(false, what ++ " (no entity)");
    const got = d.rowTag(ent);
    check((got == null and want == null) or (got != null and want != null and std.mem.eql(u8, got.?, want.?)), what);
    if (got) |t| if (want == null or !std.mem.eql(u8, t, want.?)) log.err("  got {s}\n", .{t});
}

/// The Hierarchy's row tags and the files behind a row, on chapter1.scene: the stage (#4), the hero in
/// it (#5), a node of the hero's own file inside it (#164, the eye glint) and a plain entity.
fn checkRows(d: *editor.Doc) void {
    tagIs(d, 4, "instance", "row tag of the stage instance");
    tagIs(d, 5, "hero.scene", "row tag of the hero nested in the stage");
    tagIs(d, 164, "node", "row tag of a node of the hero inside the stage");
    expectFiles(d, 4, &.{ "scenes/stage.scene", "scenes/chapter1.scene" }, "files behind the stage instance");
    expectFiles(d, 5, &.{ "prefabs/hero.scene", "scenes/stage.scene", "scenes/chapter1.scene" }, "files behind the nested hero");
    expectFiles(d, 164, &.{ "prefabs/hero.scene", "scenes/stage.scene", "scenes/chapter1.scene" }, "files behind a node inside the hero");
}

/// A scene opened in a tab shows exactly its file: nothing is added to it, and the game's systems and
/// drawing cope without a hero or a camera. Each sub-scene is loaded alone, played and drawn.
fn checkSubScenes(g: *Game, d: *editor.Doc, chapter: []const u8) void {
    for ([_][]const u8{ "scenes/mine.scene", "scenes/outpost.scene", "scenes/backdrop.scene" }) |path| {
        _ = d.openTab(path) catch {
            check(false, "open a sub-scene in a tab");
            continue;
        };
        var buf: [1024]u8 = undefined;
        const on_disk = e.fileio.readFile(e.fileio.projectPath(&buf, path).?);
        if (on_disk) |bytes| {
            defer e.fileio.alloc.free(bytes);
            same(d, bytes, "a sub-scene's tab is exactly its file");
        } else check(false, "read the sub-scene file");
        // Everything in the world but the game's own effects belongs to the file: no hero, no camera rig.
        check(!g.hasHero(), "a sub-scene has no hero of its own");
        check(g.world.query(.{comps.Player}).count() == 0, "no hero entity is added to a sub-scene");
        check(g.world.query(.{e.camera2d.Camera2D}).count() == 0, "no camera entity is added to a sub-scene");
        d.play() catch check(false, "play a sub-scene");
        for (0..120) |_| g.physicsTick(1.0 / 60.0);
        for (0..3) |_| {
            e.gfx.beginFrame();
            g.render(0.5);
        }
        d.stop();
        d.switchTab(0) catch check(false, "back to the chapter");
        same(d, chapter, "the chapter is unchanged after a visit to a sub-scene");
    }
}

/// A digest of what a canvas holds that the Game view draws: every command that is not the context's,
/// with its vertices.
fn digest(cv: *e.gfx.Canvas) struct { cmds: usize, hash: u64, context: usize } {
    var h = std.hash.Wyhash.init(0);
    var n: usize = 0;
    var ctx: usize = 0;
    for (cv.cmds.items) |cmd| {
        if (cmd.context) {
            ctx += 1;
            continue;
        }
        n += 1;
        h.update(std.mem.asBytes(&cmd.z));
        h.update(std.mem.asBytes(&cmd.seq));
        h.update(std.mem.asBytes(&cmd.view.id));
        h.update(std.mem.asBytes(&cmd.count));
        if (cmd.effect == 0) h.update(std.mem.sliceAsBytes(cv.verts.items[cmd.first..][0..cmd.count]));
    }
    return .{ .cmds = n, .hash = h.final(), .context = ctx };
}

/// The context preview of a sub-scene's tab: the editor builds the parent scene in a world of its own,
/// Courier draws all of it through `render.zig` (terrain, sprites, enemies, lights), and the frame the
/// Game view draws is the same with the context on and off.
fn checkContext(g: *Game, d: *editor.Doc) void {
    const render = @import("render.zig");
    _ = d.openTab("scenes/mine.scene") catch return check(false, "open mine.scene");
    const cx = d.context orelse return check(false, "a sub-scene tab has a context");
    const host = editor.Host.from(Game, g);
    const cv = e.gfx.layer("world");

    // Without the context: what the game records.
    e.gfx.beginFrame();
    g.render(0.5);
    const off = digest(cv);
    const lights_off = e.gfx.lights.items.len;
    check(off.context == 0 and off.cmds > 0, "a frame without the editor's context has none of its commands");

    // With it: the game's commands and lights are the same, the context adds its own.
    e.gfx.beginFrame();
    g.render(0.5);
    cx.draw(host, cv);
    const on = digest(cv);
    check(on.cmds == off.cmds and on.hash == off.hash, "the game's own commands are the same with the context on");
    var own_lights: usize = 0;
    for (e.gfx.lights.items) |l| own_lights += @intFromBool(!l.context);
    check(own_lights == lights_off, "the game's own lights are the same with the context on");
    check(on.context > 0, "the context records commands");
    check(render.context_drawn.terrain > 0, "the context draws terrain");
    check(render.context_drawn.sprites > 0, "the context draws props");
    check(render.context_drawn.enemies > 0, "the context draws enemies");
    check(render.context_drawn.lights > 0, "the context has lights");
    var context_segments: usize = 0;
    for (e.gfx.occluder_segments.items) |s| context_segments += @intFromBool(s.context);
    check(context_segments > 0, "the context has shadow casters");
    d.switchTab(0) catch check(false, "back to the chapter");
}
