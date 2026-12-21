const std = @import("std");
const app = @import("../app.zig");
const gfx = @import("../gfx.zig");
const fileio = @import("../fileio.zig");
const paths = @import("../platform/paths.zig");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const profile = @import("../profile.zig");
const state = @import("state.zig");
const scene3 = @import("scene3.zig");
const ig = @import("ig.zig");

const Editor = state.Editor;

const env_name: [:0]const u8 = "ENGINEX_EDITOR_CHECK";
const shot_dir = ".zig-cache/editor-check";
const full_png = shot_dir ++ "/scene.png";
const empty_png = shot_dir ++ "/empty.png";
const give_up_frames: u32 = 600;
const min_changed_percent: f64 = 0.5;
const renamed = "editor_check_renamed";

const Phase = enum { ready, picture, emptied_edit, emptied_picture, saved, reloaded };

var phase: Phase = .ready;
var frames: u32 = 0;
var original: ?[]u8 = null;
var scene_file: [1024]u8 = undefined;
var scene_len: usize = 0;
var file_entities: usize = 0;
var full: ?gfx.Rgba = null;
var undo_base: usize = 0;
var changed_percent: f64 = 0;
var failed = false;

/// The editor check runs when `ENGINEX_EDITOR_CHECK` is set. It needs a window and a GPU.
pub fn enabled() bool {
    return paths.ProcessEnv.get(.{}, env_name) != null;
}

fn fail(comptime what: []const u8, args: anytype) void {
    if (failed) return;
    failed = true;
    std.debug.print("editor check: FAILED {s} in state {s}: " ++ what ++ "\n", .{ fileio.appName(), @tagName(phase) } ++ args);
    if (original) |o| _ = fileio.writeFile(scenePath(), o);
    app.requestQuit(1);
}

fn scenePath() [:0]const u8 {
    scene_file[scene_len] = 0;
    return scene_file[0..scene_len :0];
}

const Parsed = struct { entities: usize, has_name: bool };

fn parse(e: *Editor, bytes: []const u8, sid: u32, name: []const u8) ?Parsed {
    const z = scene.loader_dupeZ(e.gpa, bytes) catch return null;
    defer e.gpa.free(z);
    var w = ecs.World.init(e.gpa, .{ .threads = 0 }) catch return null;
    defer w.deinit();
    var diag: scene.Diag = .{};
    var r = scene.loadBytes(&w, e.doc.refs().prefabs, "editor-check", z, .{ .diag = &diag }) catch |err| {
        std.debug.print("editor check: the scene does not load: {s} {s}\n", .{ @errorName(err), diag.message() });
        return null;
    };
    defer r.deinit();
    var out: Parsed = .{ .entities = r.entities.len, .has_name = false };
    for (r.entities, r.ids) |ent, id| {
        if (id != sid) continue;
        if (w.get(scene.Name, ent)) |n| out.has_name = std.mem.eql(u8, n.str, name);
    }
    return out;
}

pub fn step(e: *Editor) void {
    if (failed) return;
    frames += 1;
    if (frames > give_up_frames) return fail("still waiting after {d} frames", .{give_up_frames});
    switch (phase) {
        .ready => ready(e),
        .picture => picture(e),
        .emptied_edit => emptiedEdit(e),
        .emptied_picture => emptiedPicture(e),
        .saved => saved(e),
        .reloaded => reloaded(e),
    }
}

fn ready(e: *Editor) void {
    if (!e.scene.visible or gfx.viewImage(1) == null or e.items.items.len == 0) return;
    if (profile.has3d and scene3.modelsPending(e)) return;
    const path = std.fmt.bufPrint(&scene_file, "{s}/{s}", .{ e.opts.source_dir, e.opts.scene_path }) catch return fail("the scene path is too long", .{});
    scene_len = path.len;
    original = fileio.readFile(scenePath()) orelse return fail("cannot read the scene file {s}", .{scenePath()});
    const p = parse(e, original.?, 0, "") orelse return fail("the scene file {s} does not parse", .{scenePath()});
    file_entities = p.entities;
    const loaded = e.doc.refs().loaded.entities.len;
    if (file_entities == 0) return fail("the scene file {s} holds no entities", .{scenePath()});
    if (loaded != file_entities or e.items.items.len != file_entities) return fail("the scene file holds {d} entities, the editor loaded {d} and lists {d}", .{ file_entities, loaded, e.items.items.len });
    sameAsFile(e, "the loaded scene written back") orelse return;
    fileio.makeDir(shot_dir);
    e.show_grid = false;
    e.show_outlines = false;
    gfx.requestScreenshot(full_png);
    phase = .picture;
}

fn sameAsFile(e: *Editor, comptime what: []const u8) ?void {
    const text = e.doc.sceneBytes() catch {
        fail("the editor cannot write the scene (" ++ what ++ ")", .{});
        return null;
    };
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, original.?)) {
        fail(what ++ " differs from the scene file ({d} bytes, want {d})", .{ text.len, original.?.len });
        return null;
    }
}

fn picture(e: *Editor) void {
    _ = e;
    if (gfx.screenshotPending()) return;
    full = gfx.readImageFile(full_png) orelse return fail("the picture {s} was not written", .{full_png});
    phase = .emptied_edit;
}

fn emptiedEdit(e: *Editor) void {
    const d = &e.doc;
    d.closeEdit() catch {};
    undo_base = d.undo_stack.items.len;
    var sids: std.ArrayList(u32) = .empty;
    defer sids.deinit(e.gpa);
    for (e.items.items) |it| sids.append(e.gpa, it.sid) catch return fail("out of memory", .{});
    for (sids.items) |sid| d.deleteEntity(sid) catch {};
    d.list(&e.items) catch {};
    if (e.items.items.len != 0) return fail("{d} entities are left after deleting them all", .{e.items.items.len});
    gfx.requestScreenshot(empty_png);
    phase = .emptied_picture;
}

fn emptiedPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    const a = full orelse return;
    defer {
        a.deinit();
        full = null;
    }
    const b = gfx.readImageFile(empty_png) orelse return fail("the picture {s} was not written", .{empty_png});
    defer b.deinit();
    if (a.w != b.w or a.h != b.h) return fail("the pictures differ in size", .{});
    const k = ig.dpi();
    const x0: usize = @intFromFloat(@max(0, e.scene.pos.x * k));
    const y0: usize = @intFromFloat(@max(0, e.scene.pos.y * k));
    const x1: usize = @min(a.w, x0 + @as(usize, @intFromFloat(@max(0, e.scene.size.x * k))));
    const y1: usize = @min(a.h, y0 + @as(usize, @intFromFloat(@max(0, e.scene.size.y * k))));
    if (x1 <= x0 or y1 <= y0) return fail("the Scene view has no area in the picture", .{});
    var differing: usize = 0;
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            const i = (y * a.w + x) * 4;
            var d: u8 = 0;
            for (0..3) |c| d = @max(d, if (a.px[i + c] > b.px[i + c]) a.px[i + c] - b.px[i + c] else b.px[i + c] - a.px[i + c]);
            if (d > 8) differing += 1;
        }
    }
    changed_percent = 100.0 * @as(f64, @floatFromInt(differing)) / @as(f64, @floatFromInt((x1 - x0) * (y1 - y0)));
    if (changed_percent < min_changed_percent) return fail("the Scene view shows no entities: {d:.2} percent of it changes without them, want at least {d:.2}", .{ changed_percent, min_changed_percent });
    while (e.doc.undo_stack.items.len > undo_base) e.doc.undo() catch return fail("cannot undo the deletes", .{});
    e.doc.list(&e.items) catch {};
    if (e.items.items.len != file_entities) return fail("{d} entities after undoing the deletes, want {d}", .{ e.items.items.len, file_entities });
    sameAsFile(e, "the scene after undoing the deletes") orelse return;
    phase = .saved;
}

fn saved(e: *Editor) void {
    const o = original.?;
    const sid = e.items.items[0].sid;
    const d = &e.doc;
    d.rename(sid, renamed) catch |err| return fail("cannot rename an entity: {s}", .{@errorName(err)});
    d.save() catch |err| return fail("the save failed: {s}", .{@errorName(err)});
    const edited = fileio.readFile(scenePath()) orelse return fail("the save left no file at {s}", .{scenePath()});
    defer fileio.alloc.free(edited);
    const p = parse(e, edited, sid, renamed) orelse return fail("the saved file does not parse", .{});
    if (p.entities != file_entities) return fail("the saved file holds {d} entities, want {d}", .{ p.entities, file_entities });
    if (!p.has_name) return fail("the saved file does not hold the edit: entity {d} is not named {s}", .{ sid, renamed });
    d.undo() catch |err| return fail("cannot undo the rename: {s}", .{@errorName(err)});
    d.save() catch |err| return fail("the second save failed: {s}", .{@errorName(err)});
    const back = fileio.readFile(scenePath()) orelse return fail("the second save left no file", .{});
    defer fileio.alloc.free(back);
    if (!std.mem.eql(u8, back, o)) return fail("the file after undo and save differs from the scene the game shipped ({d} bytes, want {d})", .{ back.len, o.len });
    phase = .reloaded;
}

fn reloaded(e: *Editor) void {
    e.doc.reloadFiles() catch |err| return fail("the saved file does not load again: {s}", .{@errorName(err)});
    const n = e.doc.refs().loaded.entities.len;
    if (n != file_entities) return fail("the saved file loaded {d} entities, want {d}", .{ n, file_entities });
    sameAsFile(e, "the reloaded scene written back") orelse return;
    std.debug.print("editor check: {s} ok: {d} entities, {d:.1} percent of the Scene view changes without them (want at least {d:.1}), edit saved and undone, loaded again\n", .{ fileio.appName(), file_entities, changed_percent, min_changed_percent });
    app.requestQuit(0);
}
