const anim = @import("../anim/anim.zig");
const anim_debug = @import("anim_debug.zig");
const AnimEditor = @import("AnimEditor.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const graph = @import("../anim/graph.zig");
const ig = @import("ig.zig");
const ik_overlay = @import("ik_overlay.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const paths = @import("../platform/paths.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const scene3 = @import("scene3.zig");
const skel2d = @import("../skel2d.zig");
const skel2d_edit = @import("skel2d_edit.zig");
const Skel2dEditor = @import("Skel2dEditor.zig");
const std = @import("std");
const transform = @import("../transform.zig");

const no_value: void = {};
const BonemapEditor = if (profile.has3d) @import("BonemapEditor.zig") else struct {};
const render3d_retarget = if (profile.has3d) @import("../render3d/retarget.zig") else struct {};
const ik = if (profile.has3d) @import("../render3d/ik.zig") else struct {};
const render3d_anim = if (profile.has3d) @import("../render3d/anim.zig") else struct {};
const render3d_graph = if (profile.has3d) @import("../render3d/anim_graph.zig") else struct {};
const attach = if (profile.has3d) @import("../render3d/attach.zig") else struct {};

const Editor = @import("Editor.zig");

const env_name: [:0]const u8 = "ENGINEX_EDITOR_CHECK";
const shot_dir = fileio.generated_dir ++ "/editor-check";
const full_png = "scene.png";
const empty_png = "empty.png";
const give_up_frames: u32 = 1500;
const min_changed_percent: f64 = 0.5;
const renamed = "editor_check_renamed";
const marker_at = [2]f32{ 0.8, 0.7 };
const marker_half: f32 = 4;
const marker_tolerance: f32 = 1.5;

const Phase = enum { ready, picture, emptied_edit, emptied_picture, saved, reloaded, graph_open, graph_idle, graph_still, graph_scrub, graph_reset, graph_swap, graph_bad, graph_back, graph_play, graph_pause, graph_stop, node_open, node_rest, node_jump, node_picture, node_live, models, ik_open, ik_off, ik_off_picture, ik_on, ik_on_picture, bone_open, bone_off, bone_off_picture, bone_on, bone_on_picture, skel_open, skel_off, skel_off_picture, skel_on, skel_on_picture, done };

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

/// The editor check runs when `ENGINEX_EDITOR_CHECK` is set. It needs a GPU, and a window unless the run is offscreen.
pub fn enabled() bool {
    return paths.ProcessEnv.get(.{}, env_name) != null;
}

fn fail(comptime what: []const u8, args: anytype) void {
    if (failed) return;
    failed = true;
    _ = log.endExpectedErr();
    log.err("editor check: FAILED {s} in state {s}: " ++ what ++ "\n", .{ fileio.appName(), @tagName(phase) } ++ args);
    if (original) |o| _ = fileio.writeFile(scenePath(), o);
}

var shot_dir_buf: [1024]u8 = undefined;
var shot_dir_len: usize = 0;

fn shotPath(comptime name: []const u8) [:0]const u8 {
    const S = struct {
        var buf: [1100]u8 = undefined;
    };
    return fileio.pathIn(&S.buf, shot_dir_buf[0..shot_dir_len], name).?;
}

fn scenePath() [:0]const u8 {
    scene_file[scene_len] = 0;
    return scene_file[0..scene_len :0];
}

const Parsed = struct { entities: usize, has_name: bool };

fn parse(e: *Editor, bytes: []const u8, sid: u32, name: []const u8) ?Parsed {
    const z = scene.dupeZ(e.gpa, bytes) catch return null;
    defer e.gpa.free(z);
    var w = ecs.World.init(.{ .gpa = e.gpa, .threads = 0, .draw = null }) catch return null;
    defer w.deinit();
    var diag: scene.Diag = .{};
    var r = scene.loadBytes(&w, e.doc.refs().prefabs, "editor-check", z, .{ .diag = &diag }) catch |err| {
        log.err("editor check: the scene does not load: {s} {s}\n", .{ @errorName(err), diag.message() });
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
    if (failed or phase == .done) return;
    defer {
        if (e.app_run) |r| {
            if (failed) r.requestQuit(1) else if (phase == .done) r.requestQuit(0);
        }
    }
    frames += 1;
    if (frames > give_up_frames) return fail("still waiting after {d} frames", .{give_up_frames});
    switch (phase) {
        .ready => {
            drawMarker();
            ready(e);
        },
        .picture => {
            drawMarker();
            picture(e);
        },
        .emptied_edit => {
            drawMarker();
            emptiedEdit(e);
        },
        .emptied_picture => {
            drawMarker();
            emptiedPicture(e);
        },
        .saved => saved(e),
        .reloaded => reloaded(e),
        .graph_open => graphOpen(e),
        .graph_idle => graphIdle(e),
        .graph_still => graphStill(e),
        .graph_scrub => graphScrub(e),
        .graph_reset => graphReset(e),
        .graph_swap => graphSwap(e),
        .graph_bad => graphBad(e),
        .graph_back => graphBack(e),
        .graph_play => graphPlay(e),
        .graph_pause => graphPause(e),
        .graph_stop => graphStop(e),
        .node_open => nodeOpen(e),
        .node_rest => nodeRest(e),
        .node_jump => nodeJump(e),
        .node_picture => nodePicture(e),
        .node_live => nodeLive(e),
        .models => models(e),
        .ik_open => ikOpen(e),
        .ik_off => ikOff(e),
        .ik_off_picture => ikOffPicture(e),
        .ik_on => ikOn(e),
        .ik_on_picture => ikOnPicture(e),
        .bone_open => boneOpen(e),
        .bone_off => boneOff(e),
        .bone_off_picture => boneOffPicture(e),
        .bone_on => boneOn(e),
        .bone_on_picture => boneOnPicture(e),
        .skel_open => skelOpen(e),
        .skel_off => skelOff(e),
        .skel_off_picture => skelOffPicture(e),
        .skel_on => skelOn(e),
        .skel_on_picture => skelOnPicture(e),
        .done => return,
    }
}

fn markerCentre() [2]f32 {
    const size = ig.c.igGetIO().*.DisplaySize;
    return .{ @floor(size.x * marker_at[0]) + 0.5, @floor(size.y * marker_at[1]) + 0.5 };
}

fn drawMarker() void {
    const at = markerCentre();
    const lo = ig.v2(at[0] - 0.5 - marker_half, at[1] - 0.5 - marker_half);
    const hi = ig.v2(at[0] + 0.5 + marker_half, at[1] + 0.5 + marker_half);
    ig.c.ImDrawList_AddRectFilled(ig.c.igGetForegroundDrawList(), lo, hi, ig.col32(255, 0, 255, 255));
}

fn wholeWindow(img: gfx.Rgba, k: f32) ?void {
    const ww: u32 = @intCast(gfx.windowSize().w);
    const wh: u32 = @intCast(gfx.windowSize().h);
    if (img.w != ww or img.h != wh) {
        fail("the picture is {d} x {d}, the window is {d} x {d}", .{ img.w, img.h, ww, wh });
        return null;
    }
    var lo = [2]u32{ img.w, img.h };
    var hi = [2]u32{ 0, 0 };
    for (0..img.h) |y| {
        for (0..img.w) |x| {
            const i = (y * img.w + x) * 4;
            if (img.px[i] < 250 or img.px[i + 1] > 5 or img.px[i + 2] < 250) continue;
            lo = .{ @min(lo[0], @as(u32, @intCast(x))), @min(lo[1], @as(u32, @intCast(y))) };
            hi = .{ @max(hi[0], @as(u32, @intCast(x)) + 1), @max(hi[1], @as(u32, @intCast(y)) + 1) };
        }
    }
    if (hi[0] <= lo[0]) {
        fail("the picture does not show the marker", .{});
        return null;
    }
    const want = markerCentre();
    const got = [2]f32{ @as(f32, @floatFromInt(lo[0] + hi[0])) / 2, @as(f32, @floatFromInt(lo[1] + hi[1])) / 2 };
    if (@abs(got[0] - want[0] * k) > marker_tolerance or @abs(got[1] - want[1] * k) > marker_tolerance) {
        fail("the marker is at {d:.1}, {d:.1} in the picture, want {d:.1}, {d:.1}", .{ got[0], got[1], want[0] * k, want[1] * k });
        return null;
    }
}

fn ready(e: *Editor) void {
    if (!e.viewport.scene.visible or gfx.viewImage(1) == null or e.items.items.len == 0) return;
    if (profile.has3d and scene3.modelsPending(&e.doc, e.items.items)) return;
    const path = e.doc.sourcePath(&scene_file, e.opts.scene_path) catch return fail("the scene path is too long", .{});
    scene_len = path.len;
    if (debug.Shapes.of(e.doc.world())) |s| s.line_width = overlay_line_width;
    shot_dir_len = (fileio.pathIn(&shot_dir_buf, e.opts.source_dir, shot_dir) orelse return fail("the source folder path is too long", .{})).len;
    original = fileio.readFile(scenePath()) orelse return fail("cannot read the scene file {s}", .{scenePath()});
    const p = parse(e, original.?, 0, "") orelse return fail("the scene file {s} does not parse", .{scenePath()});
    file_entities = p.entities;
    const loaded = e.doc.refs().loaded.entities.len;
    if (file_entities == 0) return fail("the scene file {s} holds no entities", .{scenePath()});
    if (loaded != file_entities or e.items.items.len != file_entities) return fail("the scene file holds {d} entities, the editor loaded {d} and lists {d}", .{ file_entities, loaded, e.items.items.len });
    sameAsFile(e, "the loaded scene written back") orelse return;
    projectFiles(e) orelse return;
    fileio.makeParentDirs(shotPath(full_png));
    e.show_grid = false;
    e.show_outlines = false;
    gfx.requestScreenshot(shotPath(full_png));
    phase = .picture;
}

fn projectFiles(e: *Editor) ?void {
    if (!std.Io.Dir.path.isAbsolute(e.opts.source_dir)) {
        fail("the source folder '{s}' is relative: the editor would read and save in the working directory", .{e.opts.source_dir});
        return null;
    }
    var listed = false;
    for (e.assets.scenes.items) |rel| {
        listed = listed or std.mem.eql(u8, rel, e.opts.scene_path);
        const bytes = e.doc.refs().prefabs.source.read(e.gpa, rel) orelse {
            fail("the Assets panel lists {s}, which the game cannot read", .{rel});
            return null;
        };
        e.gpa.free(bytes);
    }
    if (!listed) {
        fail("the Assets panel lists {d} scene files of {s}, and {s} is not one of them", .{ e.assets.scenes.items.len, e.opts.source_dir, e.opts.scene_path });
        return null;
    }
    const h = gfx.graphHost() orelse {
        fail("the game has no render graph", .{});
        return null;
    };
    const graph_file = h.source.path orelse {
        fail("the render graph {s} has no file in the project", .{h.source.name});
        return null;
    };
    const graph_bytes = fileio.readFile(graph_file) orelse {
        fail("the render graph file {s} cannot be read: the game draws its embedded copy", .{graph_file});
        return null;
    };
    defer fileio.alloc.free(graph_bytes);
    if (std.hash.Wyhash.hash(0, graph_bytes) != h.last_hash) {
        fail("the render graph in use is not the file {s}", .{graph_file});
        return null;
    }
    if (fileio.assetRoot().len == 0) return;
    var files: std.ArrayList([]u8) = .empty;
    defer {
        for (files.items) |f| e.gpa.free(f);
        files.deinit(e.gpa);
    }
    fileio.listFiles(e.gpa, fileio.assetRoot(), "", &files) catch {
        fail("cannot list the asset folder {s}", .{fileio.assetRoot()});
        return null;
    };
    if (files.items.len == 0) return;
    const asset = fileio.readAsset(files.items[0]) orelse {
        fail("the asset {s} of {s} cannot be read", .{ files.items[0], fileio.assetRoot() });
        return null;
    };
    fileio.alloc.free(asset);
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
    if (gfx.screenshotPending()) return;
    full = gfx.readImageFile(shotPath(full_png)) orelse return fail("the picture {s} was not written", .{full_png});
    wholeWindow(full.?, e.dpi()) orelse return;
    phase = .emptied_edit;
}

fn emptiedEdit(e: *Editor) void {
    const d = &e.doc;
    d.closeEdit() catch |err| @panic(@errorName(err));
    undo_base = d.undo_stack.items.len;
    var sids: std.ArrayList(u32) = .empty;
    defer sids.deinit(e.gpa);
    for (e.items.items) |it| sids.append(e.gpa, it.sid) catch return fail("out of memory", .{});
    for (sids.items) |sid| d.deleteEntity(sid) catch |err| @panic(@errorName(err));
    d.list(&e.items) catch |err| @panic(@errorName(err));
    if (e.items.items.len != 0) return fail("{d} entities are left after deleting them all", .{e.items.items.len});
    gfx.requestScreenshot(shotPath(empty_png));
    phase = .emptied_picture;
}

fn emptiedPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    const a = full orelse return;
    defer {
        a.deinit();
        full = null;
    }
    const b = gfx.readImageFile(shotPath(empty_png)) orelse return fail("the picture {s} was not written", .{empty_png});
    defer b.deinit();
    if (a.w != b.w or a.h != b.h) return fail("the pictures differ in size", .{});
    const k = e.dpi();
    const x0: usize = @intFromFloat(@max(0, e.viewport.scene.pos.x * k));
    const y0: usize = @intFromFloat(@max(0, e.viewport.scene.pos.y * k));
    const x1: usize = @min(a.w, x0 + @as(usize, @intFromFloat(@max(0, e.viewport.scene.size.x * k))));
    const y1: usize = @min(a.h, y0 + @as(usize, @intFromFloat(@max(0, e.viewport.scene.size.y * k))));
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
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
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
    if (graphEntity(e)) |sid| {
        gsid = sid;
        phase = .graph_open;
        return;
    }
    for (e.items.items) |it| if (e.doc.world().get(graph.AnimGraph, it.e) != null) {
        gsid = it.sid;
        phase = .node_open;
        return;
    };
    afterGraph(e);
}

fn finish() void {
    log.debug("editor check: {s} ok: {d} entities, {d:.1} percent of the Scene view changes without them (want at least {d:.1}), edit saved and undone, loaded again{s}{s}{s}{s}{s}\n", .{ fileio.appName(), file_entities, changed_percent, min_changed_percent, if (graph_checked) ", animation graph panel driven in edit, Play, Pause and Stop" else "", if (node_checked) ", graph editor preview equal to the entity's graph at rest and in a transition, live in Play" else "", if (ik_checked) ", IK overlay drawn at its targets, pole and foot rays for the selected character only" else "", if (bone_checked) ", bone map opened to its own bytes, the picked role's joint and the mapped joints of each side marked for the selected character only" else "", if (skel_checked) ", 2D rig opened to its own bytes, its bones and the selected bone's weight colours drawn for the selected entity only" else "" });
    phase = .done;
}

const swapped_asset = "anim/idle_only.animgraph";
const missing_asset = "anim/missing.animgraph";

var gsid: u32 = 0;
var graph_checked = false;
var gbefore: ?[]u8 = null;
var gdirty = false;
var gundo_base: usize = 0;
var gmark: u32 = 0;
var gseeks: u32 = 0;
var gweights: [graph.max_leaves]f32 = @splat(0);
var gparam_value: f32 = 0;
var gparam_index: usize = 0;
var gticks: u32 = 0;
var gundone = false;

fn graphEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d) return null;
    const w = e.doc.world();
    for (e.items.items) |it| if (w.get(graph.AnimGraph, it.e) != null) return it.sid;
    return null;
}

fn freshShown(e: *Editor) ?*const anim_debug.Shown {
    if (e.anim_debug.drawNo() == gmark) return null;
    return e.anim_debug.shown();
}

fn markDraw(e: *Editor) void {
    e.anim_debug.forgetShown();
    gmark = e.anim_debug.drawNo();
}

fn sameAsBefore(e: *Editor, comptime what: []const u8) bool {
    const text = e.doc.sceneBytes() catch {
        fail("the editor cannot write the scene (" ++ what ++ ")", .{});
        return false;
    };
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, gbefore.?)) {
        fail(what ++ ": the scene text changed ({d} bytes, was {d})", .{ text.len, gbefore.?.len });
        return false;
    }
    if (e.doc.dirty != gdirty) {
        fail(what ++ ": the dirty mark changed", .{});
        return false;
    }
    return true;
}

fn weightSum(s: *const anim_debug.Snapshot) f32 {
    var sum: f32 = 0;
    for (s.clips[0..s.clip_n]) |cl| sum += cl.weight;
    return sum;
}

fn graphOpen(e: *Editor) void {
    const d = &e.doc;
    gundo_base = d.undo_stack.items.len;
    // zlinter-disable-next-line no_literal_args - setField takes the field's own value, and this field is a bool
    d.setField(gsid, "AnimGraph", "logic.started", true) catch |err| return fail("cannot set a saved graph state: {s}", .{@errorName(err)});
    d.setField(gsid, "AnimGraph", "logic.ticks", @as(u32, 7)) catch |err| return fail("cannot set the saved graph ticks: {s}", .{@errorName(err)});
    gbefore = d.sceneBytes() catch return fail("the editor cannot write the scene", .{});
    gdirty = d.dirty;
    if (std.mem.eql(u8, gbefore.?, original.?)) return fail("the saved graph state is not in the scene text", .{});
    d.select(gsid);
    ig.c.igSetWindowFocusStr("Animation Graph");
    markDraw(e);
    phase = .graph_idle;
}

fn graphIdle(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    if (sh.live) return fail("the panel is live in edit mode", .{});
    const s = &sh.snap;
    if (s.statePath().len == 0) return fail("the panel shows no state path", .{});
    if (s.machine_n == 0 or !std.mem.startsWith(u8, s.statePath(), s.machines[0].state)) return fail("the state path {s} does not start at the machine state", .{s.statePath()});
    if (weightSum(s) < 0.99) return fail("the clip weights add up to {d:.2}", .{weightSum(s)});
    for (s.clips[0..s.clip_n]) |cl| if (!std.math.isFinite(cl.weight)) return fail("a clip weight is not a number", .{});
    if (s.param_n == 0) return fail("the panel shows no parameters", .{});
    for (s.params[0..s.param_n]) |p| if (p.name.len == 0 or !std.math.isFinite(p.value)) return fail("a parameter row is empty or not a number", .{});
    if (sh.overridden != 0 or sh.time != 0) return fail("a fresh preview has parameters or a time set", .{});
    if (!sameAsBefore(e, "after the panel opened")) return;
    gseeks = sh.seeks;
    gmark = e.anim_debug.drawNo();
    phase = .graph_still;
}

fn graphStill(e: *Editor) void {
    if (e.anim_debug.drawNo() < gmark + 5) return;
    const sh = e.anim_debug.shown() orelse return fail("the panel stopped drawing", .{});
    if (sh.seeks != gseeks) return fail("the preview replayed {d} times in 5 frames with nothing changed", .{sh.seeks - gseeks});
    if (!sameAsBefore(e, "after idle frames")) return;
    const s = &sh.snap;
    gparam_index = s.param_n;
    for (s.params[0..s.param_n], 0..) |p, i| if (p.kind == .float) {
        gparam_index = i;
        break;
    };
    if (gparam_index == s.param_n) return fail("the graph has no float parameter", .{});
    gparam_value = s.params[gparam_index].value;
    for (s.clips[0..s.clip_n], 0..) |cl, i| gweights[i] = cl.weight;
    e.anim_debug.setPreviewParam(gparam_index, 5.4);
    e.anim_debug.setPreviewTime(1.0);
    markDraw(e);
    phase = .graph_scrub;
}

fn graphScrub(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    const s = &sh.snap;
    if (sh.overridden != 1) return fail("{d} preview parameters are set, want 1", .{sh.overridden});
    if (sh.time != 1.0) return fail("the preview is at {d} s, want 1", .{sh.time});
    if (s.params[gparam_index].value != 5.4) return fail("the parameter shows {d}, want 5.4", .{s.params[gparam_index].value});
    if (s.ticks < 60 or s.ticks > 62) return fail("the preview ticked {d} times in one second, want about 60", .{s.ticks});
    if (sh.seeks == gseeks) return fail("the preview did not replay after a change", .{});
    var moved: f32 = 0;
    for (s.clips[0..s.clip_n], 0..) |cl, i| moved = @max(moved, @abs(cl.weight - gweights[i]));
    if (moved < 0.1) return fail("the clip weights did not change with the parameter", .{});
    if (!sameAsBefore(e, "after setting a preview parameter")) return;
    e.anim_debug.clearPreviewParams();
    markDraw(e);
    phase = .graph_reset;
}

fn graphReset(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    if (sh.overridden != 0) return fail("{d} preview parameters are still set after a reset", .{sh.overridden});
    if (sh.snap.params[gparam_index].value != gparam_value) return fail("the parameter shows {d} after a reset, want {d}", .{ sh.snap.params[gparam_index].value, gparam_value });
    if (!sameAsBefore(e, "after resetting the preview parameters")) return;
    e.anim_debug.setPreviewParam(gparam_index, 5.4);
    e.anim_debug.setPreviewParam(graph.max_params - 1, 1);
    e.doc.setField(gsid, "AnimGraph", "asset", swapped_asset) catch |err| return fail("cannot change the graph asset: {s}", .{@errorName(err)});
    markDraw(e);
    phase = .graph_swap;
}

fn graphSwap(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    const s = &sh.snap;
    if (s.param_n != 1 or !std.mem.eql(u8, s.params[0].name, "jump")) return fail("the panel shows {d} parameters after the asset changed, want jump alone", .{s.param_n});
    if (sh.overridden != 0) return fail("{d} preview parameters outlived the asset change", .{sh.overridden});
    if (s.params[0].value != 0) return fail("the trigger shows {d} after the asset changed", .{s.params[0].value});
    if (!std.mem.eql(u8, s.statePath(), "idle")) return fail("the state path is {s}, want idle", .{s.statePath()});
    log.expectErr(.{ .contains = missing_asset });
    e.doc.setField(gsid, "AnimGraph", "asset", missing_asset) catch |err| return fail("cannot change the graph asset: {s}", .{@errorName(err)});
    phase = .graph_bad;
}

fn graphBad(e: *Editor) void {
    const msg = e.anim_debug.problem();
    if (msg.len == 0) return;
    if (!log.endExpectedErr()) return fail("the panel shows '{s}' but the loader printed no error for {s}", .{ msg, missing_asset });
    if (std.mem.find(u8, msg, "file not found") == null) return fail("the panel says '{s}' for a graph file that is missing, want file not found", .{msg});
    if (std.mem.find(u8, msg, missing_asset) == null) return fail("the panel says '{s}' for a graph that does not load, want the asset path", .{msg});
    if (std.mem.find(u8, msg, "idle_only") != null) return fail("the panel shows the error of another asset: {s}", .{msg});
    phase = .graph_back;
}

fn graphBack(e: *Editor) void {
    if (!gundone) {
        for (0..2) |_| e.doc.undo() catch |err| return fail("cannot undo the asset change: {s}", .{@errorName(err)});
        gundone = true;
        markDraw(e);
        return;
    }
    const sh = freshShown(e) orelse return;
    if (sh.snap.param_n < 2 or !std.mem.eql(u8, sh.snap.params[0].name, "speed")) return fail("the panel shows {d} parameters after undoing the asset change", .{sh.snap.param_n});
    if (!sameAsBefore(e, "after undoing the asset change")) return;
    while (e.doc.undo_stack.items.len > gundo_base) e.doc.undo() catch return fail("cannot undo the graph edits", .{});
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
    sameAsFile(e, "the scene after undoing the graph edits") orelse return;
    e.doc.play() catch |err| return fail("cannot play: {s}", .{@errorName(err)});
    markDraw(e);
    phase = .graph_play;
}

fn graphPlay(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    if (!sh.live) return fail("the panel is not live while the game plays", .{});
    if (sh.snap.ticks < 5) return;
    const ent = e.doc.entity(gsid) orelse return fail("the entity is gone in Play", .{});
    const g = e.doc.world().get(graph.AnimGraph, ent) orelse return fail("the entity lost its graph in Play", .{});
    if (sh.snap.ticks > g.logic.ticks) return fail("the panel shows tick {d}, the game is at {d}", .{ sh.snap.ticks, g.logic.ticks });
    if (sh.snap.statePath().len == 0 or sh.overridden != 0) return fail("the live panel shows no state or a preview parameter", .{});
    e.doc.setPaused(.{ .paused = true });
    markDraw(e);
    phase = .graph_pause;
}

fn graphPause(e: *Editor) void {
    if (e.anim_debug.drawNo() < gmark + 2) return;
    const sh = e.anim_debug.shown() orelse return fail("the panel stopped drawing", .{});
    if (!sh.live) return fail("the panel left live mode when paused", .{});
    if (gticks == 0) {
        gticks = sh.snap.ticks;
        gmark = e.anim_debug.drawNo();
        return;
    }
    if (e.anim_debug.drawNo() < gmark + 4) return;
    if (sh.snap.ticks != gticks) return fail("the paused game ticked from {d} to {d}", .{ gticks, sh.snap.ticks });
    e.doc.stop();
    markDraw(e);
    phase = .graph_stop;
}

fn graphStop(e: *Editor) void {
    const sh = freshShown(e) orelse return;
    if (sh.live) return fail("the panel is still live after Stop", .{});
    if (sh.overridden != 0 or sh.time != 0) return fail("the preview kept a parameter or a time after Stop", .{});
    if (sh.snap.ticks > 1) return fail("the preview shows tick {d} after Stop, want the saved state", .{sh.snap.ticks});
    sameAsFile(e, "the scene after Play and Stop") orelse return;
    graph_checked = true;
    phase = .node_open;
}

const node_png = "animgraph.png";
const node_rest_seconds: f32 = 0.5;
const node_jump_ticks: u32 = 3;

var nmark: u32 = 0;
var node_checked = false;

const NodeState = struct { active: u32, next: u32, transition: ?usize, ticks: u32 };

const NodeCase = struct { rest: []const u8, param: []const u8, next: []const u8 };
const node_case_3d: NodeCase = .{ .rest = "ground", .param = "jump", .next = "jump_start" };
const node_case_2d: NodeCase = .{ .rest = "idle", .param = "speed", .next = "walk" };

fn nodeCase(e: *Editor) NodeCase {
    const ent = e.doc.entity(gsid) orelse return node_case_3d;
    return if (e.doc.world().get(skel2d.Skeleton2D, ent) != null) node_case_2d else node_case_3d;
}

fn stepReference(sim: *graph.AnimGraph, cg: *const graph.Compiled, binding: *const graph.Binding, ticks: u32, param: ?[]const u8) void {
    sim.rt = .{};
    sim.view = .{};
    graph.bindTo(sim, cg);
    if (param) |name| for (cg.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) anim_debug.setParam(sim, cg, i, 1);
    for (0..ticks) |_| (sim).step(cg, binding, anim_debug.tick_seconds);
}

fn nodeReference(e: *Editor, ticks: u32, param: ?[]const u8) ?NodeState {
    const w = e.doc.world();
    const ent = e.doc.entity(gsid) orelse return null;
    const g = w.get(graph.AnimGraph, ent) orelse return null;
    var sim = g.*;
    const cg: *const graph.Compiled = if (w.get(skel2d.Skeleton2D, ent)) |sk| loaded: {
        const an = w.resource(anim.Anim) orelse return null;
        const compiled = an.loadGraph(g.asset) catch return null;
        const loaded = w.resource(skel2d.Assets).?.load(sk.rig, sk.clips) catch return null;
        const set = loaded.clips orelse return null;
        var durs: [graph.max_leaves]graph.ClipDuration = undefined;
        const n = @min(set.clips.len, durs.len);
        for (set.clips[0..n], durs[0..n]) |cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration };
        const binding = graph.Binding.fromDurations(e.gpa, compiled, durs[0..n]) catch return null;
        defer binding.deinit(e.gpa);
        stepReference(&sim, compiled, binding, ticks, param);
        break :loaded compiled;
    } else live: {
        if (comptime !profile.has3d) return null;
        const binding = switch (render3d_graph.lookupEntity(w, ent)) {
            .binding => |b| b,
            else => return null,
        };
        const compiled = g.rt.compiled orelse return null;
        stepReference(&sim, compiled, binding, ticks, param);
        break :live compiled;
    };
    const mi = cg.machineOfNode(e.anim_editor.shown.machine) orelse return null;
    const ms = sim.logic.machines[mi];
    return .{
        .active = cg.nodeOfState(cg.machineState(mi, ms.cur).index),
        .next = if (ms.next == graph.none) 0 else cg.nodeOfState(cg.machineState(mi, ms.next).index),
        .transition = if (ms.next == graph.none) null else cg.machines[mi].trans[ms.trans].src,
        .ticks = sim.logic.ticks,
    };
}

fn nodeStateNamed(e: *Editor, name: []const u8) u32 {
    const ed = AnimEditor.Edit.open(&e.doc, e.anim_editor.openPath()) catch return 0;
    const g = ed.value() catch return 0;
    for (g.nodes) |n| switch (n.kind) {
        .state => |s| if (std.mem.eql(u8, s.name, name)) return n.id,
        else => {},
    };
    return 0;
}

fn nodeOpen(e: *Editor) void {
    const ent = e.doc.entity(gsid) orelse return fail("the entity with the graph is gone", .{});
    const g = e.doc.world().get(graph.AnimGraph, ent) orelse return fail("the entity has no graph", .{});
    e.doc.select(gsid);
    e.anim_editor.open(g.asset);
    e.anim_editor.setPreviewTime(node_rest_seconds);
    ig.c.igSetWindowFocusStr("Animation Graph Editor");
    nmark = e.anim_editor.shown.draws;
    phase = .node_rest;
}

fn nodeMatches(e: *Editor, ticks: u32, param: ?[]const u8) bool {
    const sh = e.anim_editor.shown;
    if (sh.live or !sh.running) {
        fail("the graph editor shows no preview in edit mode", .{});
        return false;
    }
    if (sh.errors != 0 or sh.problems != 0) {
        fail("the graph editor reports {d} problems for the example graph", .{sh.problems});
        return false;
    }
    const want = nodeReference(e, ticks, param) orelse {
        fail("the entity's own graph cannot be stepped for the comparison", .{});
        return false;
    };
    if (sh.ticks != want.ticks or sh.active != want.active or sh.next != want.next or !std.meta.eql(sh.transition, want.transition)) {
        fail("at tick {d} the graph editor shows state {d} going to {d}, the entity's graph is in state {d} going to {d}", .{ sh.ticks, sh.active, sh.next, want.active, want.next });
        return false;
    }
    return true;
}

fn nodeRest(e: *Editor) void {
    if (e.anim_editor.shown.draws < nmark + 3) return;
    const ticks: u32 = @intFromFloat(node_rest_seconds / anim_debug.tick_seconds + 0.5);
    if (!nodeMatches(e, ticks, null)) return;
    const case = nodeCase(e);
    const ground = nodeStateNamed(e, case.rest);
    if (ground == 0 or e.anim_editor.shown.active != ground or e.anim_editor.shown.next != 0) return fail("at rest the graph editor shows state {d}, want '{s}' ({d})", .{ e.anim_editor.shown.active, case.rest, ground });
    if (e.anim_editor.rect("canvas") == null or e.anim_editor.rect("add_state") == null) return fail("the graph editor drew no canvas", .{});
    var key: [24]u8 = undefined;
    if (e.anim_editor.rect(std.mem.print(&key, "node:{d}", .{ground}) catch "") == null) return fail("the graph editor drew no box for the state '{s}'", .{case.rest});
    sameAsFile(e, "the scene after the graph editor opened") orelse return;
    e.anim_editor.setPreviewParam(case.param, 1);
    e.anim_editor.setPreviewTime(@as(f32, @floatFromInt(node_jump_ticks)) * anim_debug.tick_seconds);
    nmark = e.anim_editor.shown.draws;
    phase = .node_jump;
}

fn nodeJump(e: *Editor) void {
    if (e.anim_editor.shown.draws < nmark + 3) return;
    const case = nodeCase(e);
    if (!nodeMatches(e, node_jump_ticks, case.param)) return;
    const sh = e.anim_editor.shown;
    if (sh.active != nodeStateNamed(e, case.rest) or sh.next != nodeStateNamed(e, case.next) or sh.transition == null) return fail("{d} ticks after '{s}' is set the graph editor shows state {d} going to {d}, want '{s}' going to '{s}'", .{ node_jump_ticks, case.param, sh.active, sh.next, case.rest, case.next });
    if (!(sh.progress > 0 and sh.progress < 1)) return fail("the transition shows as {d:.2} done, want a part of it", .{sh.progress});
    if (!e.anim_editor.float) {
        e.anim_editor.float = true;
        e.anim_editor.sel = .{ .node = sh.active };
        e.anim_editor.fit = true;
        nmark = e.anim_editor.shown.draws;
        return;
    }
    gfx.requestScreenshot(shotPath(node_png));
    phase = .node_picture;
}

fn nodePicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    const img = gfx.readImageFile(shotPath(node_png)) orelse return fail("the picture {s} was not written", .{node_png});
    defer img.deinit();
    e.anim_editor.clearPreviewParams();
    e.anim_editor.setPreviewTime(0);
    e.anim_editor.float = false;
    if (AnimEditor.Edit.open(&e.doc, e.anim_editor.openPath())) |ed| {
        if (ed.dirty()) return fail("the graph file is marked unsaved though nothing was edited", .{});
    } else |_| return fail("the graph file is not open", .{});
    e.doc.play() catch |err| return fail("cannot play: {s}", .{@errorName(err)});
    nmark = e.anim_editor.shown.draws;
    phase = .node_live;
}

fn nodeLive(e: *Editor) void {
    if (e.anim_editor.shown.draws < nmark + 3) return;
    const sh = e.anim_editor.shown;
    if (!sh.running or sh.ticks < 5) return;
    if (!sh.live) return fail("the graph editor is not live while the game plays", .{});
    if (sh.active != nodeStateNamed(e, nodeCase(e).rest)) return fail("the running game shows state {d} in the graph editor, want '{s}'", .{ sh.active, nodeCase(e).rest });
    e.doc.stop();
    sameAsFile(e, "the scene after the graph editor's Play and Stop") orelse return;
    node_checked = true;
    afterModels(afterGraph);
}

var models_since: u32 = 0;
var modelsThen: *const fn (e: *Editor) void = afterGraph;

fn afterModels(then: *const fn (e: *Editor) void) void {
    models_since = frames;
    modelsThen = then;
    phase = .models;
}

fn models(e: *Editor) void {
    if (frames < models_since + 2) return;
    if (comptime profile.has3d) {
        if (scene3.modelsPending(&e.doc, e.items.items)) return;
    }
    modelsThen(e);
}

const ik_off_png = "ik_off.png";
const ik_on_png = "ik_on.png";
const ik_joints = [_][]const u8{ "thigh_l", "calf_l", "foot_l", "thigh_r", "calf_r", "foot_r", "spine_03", "neck_01", "Head", "upperarm_r", "lowerarm_r", "hand_r" };
const ik_look_at = m3.Vec3{ .x = 0.5, .y = 1.75, .z = 1.0 };
const ik_reach = m3.Vec3{ .x = -0.75, .y = 1.3, .z = 0.5 };
const ik_pole = m3.Vec3{ .x = -1.1, .y = 0.7, .z = -0.3 };
const ik_ray_up: f32 = 0.4;
const ik_settle_frames: u32 = 4;
const ik_radius_points: f32 = 3;
const ik_min_pixels: usize = 4;
const ik_tolerance: i32 = 60;
const overlay_line_width: f32 = 4;

const IkMark = struct { name: []const u8, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } };

var isid: u32 = 0;
var iundo_base: usize = 0;
var iwait: u32 = 0;
var ik_checked = false;
var ioff: ?gfx.Rgba = null;
var iconstraints: if (profile.has3d) [4]ik.Constraint else void = undefined;
var imarks = [_]IkMark{
    .{ .name = "the look-at target", .color = ik_overlay.col_target },
    .{ .name = "the arm's target", .color = ik_overlay.col_target },
    .{ .name = "the arm's pole", .color = ik_overlay.col_pole },
    .{ .name = "the start of the left foot's ray", .color = ik_overlay.col_ray },
    .{ .name = "the start of the right foot's ray", .color = ik_overlay.col_ray },
};

fn ikEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d or !debug.compiled) return null;
    const w = e.doc.world();
    next: for (e.items.items) |it| {
        if (w.get(render3d_anim.Animator3D, it.e) == null or w.get(ik.IkRig, it.e) != null) continue;
        const asset = scene3.modelOf(w, it.e) orelse continue;
        for (ik_joints) |name| if (ik.jointIndex(&asset.model, name) == null) continue :next;
        return it.sid;
    }
    return null;
}

fn afterGraph(e: *Editor) void {
    if (ikEntity(e)) |sid| {
        isid = sid;
        phase = .ik_open;
        return;
    }
    afterIk(e);
}

fn ikOpen(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    const d = &e.doc;
    const ent = d.entity(isid) orelse return fail("the character is gone", .{});
    iundo_base = d.undo_stack.items.len;
    d.setTransform3D(.{ .sid = isid, .t = .{ .pos = .{ .x = 0.7, .y = 0, .z = -0.5 }, .rot = m3.Quat.axisAngle(m3.Vec3.up, 0.6) }, .label = "Move" }) catch |err| return fail("cannot move the character: {s}", .{@errorName(err)});
    d.addComponent(isid, "IkRig") catch |err| return fail("cannot add an IkRig: {s}", .{@errorName(err)});
    iconstraints = .{
        .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l", .ray_up = ik_ray_up },
        .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r", .ray_up = ik_ray_up },
        .{ .kind = .look_at, .joints = &.{ "spine_03", "neck_01", "Head" }, .target = ent, .target_pos = ik_look_at },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target = ent, .target_pos = ik_reach, .use_pole = true, .pole = ent, .pole_pos = ik_pole },
    };
    d.setField(isid, "IkRig", "", ik.IkRig{ .constraints = &iconstraints }) catch |err| return fail("cannot set the IkRig: {s}", .{@errorName(err)});
    d.select(null);
    e.view3d.cam_move.cancel();
    e.view3d.cam = .{ .eye = .{ .x = 0.7, .y = 1.3, .z = 3.3 }, .yaw = 0, .pitch = -0.08, .dist = 3.8 };
    ig.c.igSetWindowFocusStr("Scene");
    iwait = frames;
    phase = .ik_off;
}

fn ikOff(e: *Editor) void {
    if (frames < iwait + ik_settle_frames) return;
    if (!e.viewport.scene.visible) return fail("the Scene view is hidden", .{});
    gfx.requestScreenshot(shotPath(ik_off_png));
    phase = .ik_off_picture;
}

fn ikOffPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    ioff = gfx.readImageFile(shotPath(ik_off_png)) orelse return fail("the picture {s} was not written", .{ik_off_png});
    e.doc.select(isid);
    iwait = frames;
    phase = .ik_on;
}

fn ikOn(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    if (frames < iwait + ik_settle_frames) return;
    const w = e.doc.world();
    const ent = e.doc.entity(isid) orelse return fail("the character is gone", .{});
    const g = transform.computeWorld3D(w, ent) orelse return fail("the character has no transform", .{});
    const foot_l = attach.jointWorldLogic(w, ent, "foot_l") orelse return fail("the left foot has no pose", .{});
    const foot_r = attach.jointWorldLogic(w, ent, "foot_r") orelse return fail("the right foot has no pose", .{});
    const points = [imarks.len]m3.Vec3{
        (transform.Transform3D{ .pos = ik_look_at }).under(g).pos,
        (transform.Transform3D{ .pos = ik_reach }).under(g).pos,
        (transform.Transform3D{ .pos = ik_pole }).under(g).pos,
        foot_l.pos.add(m3.Vec3.up.scale(ik_ray_up)),
        foot_r.pos.add(m3.Vec3.up.scale(ik_ray_up)),
    };
    for (&imarks, points) |*mk, p| {
        mk.at = e.view3d.screenPos(e, p) orelse return fail("{s} is behind the camera", .{mk.name});
        const s = e.viewport.scene;
        if (mk.at.x < s.pos.x + 8 or mk.at.y < s.pos.y + 8 or mk.at.x > s.pos.x + s.size.x - 8 or mk.at.y > s.pos.y + s.size.y - 8) return fail("{s} is outside the Scene view", .{mk.name});
    }
    gfx.requestScreenshot(shotPath(ik_on_png));
    phase = .ik_on_picture;
}

fn pixelsLike(img: gfx.Rgba, at: ig.ImVec2, color: m.Color, k: f32) usize {
    const r: i64 = @intFromFloat(@ceil(ik_radius_points * k));
    const cx: i64 = @intFromFloat(at.x * k);
    const cy: i64 = @intFromFloat(at.y * k);
    const want = [3]i32{ @intFromFloat(color.r * 255), @intFromFloat(color.g * 255), @intFromFloat(color.b * 255) };
    var n: usize = 0;
    var y = cy - r;
    while (y <= cy + r) : (y += 1) {
        var x = cx - r;
        while (x <= cx + r) : (x += 1) {
            if (x < 0 or y < 0 or x >= img.w or y >= img.h) continue;
            const i = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
            var near = true;
            for (0..3) |ch| near = near and @abs(@as(i32, img.px[i + ch]) - want[ch]) <= ik_tolerance;
            if (near) n += 1;
        }
    }
    return n;
}

fn ikOnPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    const off = ioff orelse return;
    defer {
        off.deinit();
        ioff = null;
    }
    const on = gfx.readImageFile(shotPath(ik_on_png)) orelse return fail("the picture {s} was not written", .{ik_on_png});
    defer on.deinit();
    for (imarks) |mk| {
        const with = pixelsLike(on, mk.at, mk.color, e.dpi());
        const without = pixelsLike(off, mk.at, mk.color, e.dpi());
        if (with < ik_min_pixels) return fail("{d} pixels of the overlay's colour at {s} ({d:.0}, {d:.0}) with the character selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, ik_min_pixels });
        if (without != 0) return fail("{d} pixels of the overlay's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    while (e.doc.undo_stack.items.len > iundo_base) e.doc.undo() catch return fail("cannot undo the IkRig", .{});
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
    sameAsFile(e, "the scene after undoing the IkRig") orelse return;
    ik_checked = true;
    afterModels(afterIk);
}

const skel_off_png = "skel2d_off.png";
const skel_on_png = "skel2d_on.png";
const skel_settle_frames: u32 = 6;
const skel_clear_points: f32 = 9;
const skel_tolerance: i32 = 40;

const SkelMark = struct { name: []const u8, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } };

var ssid: u32 = 0;
var swait: u32 = 0;
var skel_checked = false;
var soff: ?gfx.Rgba = null;
var smarks = [_]SkelMark{
    .{ .name = "the middle of the selected bone", .color = Skel2dEditor.col_selected },
    .{ .name = "a vertex the selected bone moves alone", .color = Skel2dEditor.col_weight_full },
    .{ .name = "a vertex the selected bone does not move", .color = Skel2dEditor.col_weight_none },
};

fn skelEntity(e: *Editor) ?u32 {
    if (comptime !debug.compiled) return null;
    if (e.is3d) return null;
    const w = e.doc.world();
    for (e.items.items) |it| if (w.get(skel2d.Skeleton2D, it.e)) |s| {
        if (s.rig.len > 0) return it.sid;
    };
    return null;
}

const bone_off_png = "bonemap_off.png";
const bone_on_png = "bonemap_on.png";
const bone_settle_frames: u32 = 6;

var bsid: u32 = 0;
var bwait: u32 = 0;
var bone_checked = false;
var boff: ?gfx.Rgba = null;
var bmarks = if (profile.has3d) [_]struct { name: []const u8, role: BonemapEditor.Role, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } }{
    .{ .name = "the joint of the picked role", .role = .hand_l, .color = BonemapEditor.col_selected },
    .{ .name = "a mapped joint of the right side", .role = .lower_leg_r, .color = BonemapEditor.col_right },
    .{ .name = "a mapped joint of the left side", .role = .lower_leg_l, .color = BonemapEditor.col_left },
    .{ .name = "a mapped joint of the centre", .role = .hips, .color = BonemapEditor.col_centre },
} else no_value;

fn boneEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d or !debug.compiled) return null;
    const w = e.doc.world();
    for (e.items.items) |it| {
        const asset = scene3.modelOf(w, it.e) orelse continue;
        if (asset.model.skeleton == null) continue;
        var pb: [1024]u8 = undefined;
        if (fileio.assetSize(render3d_retarget.pathOf(&pb, asset.model.path)) != null) return it.sid;
    }
    return null;
}

fn afterIk(e: *Editor) void {
    if (boneEntity(e)) |sid| {
        bsid = sid;
        phase = .bone_open;
        return;
    }
    afterBone(e);
}

fn boneOpen(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    const d = &e.doc;
    const ent = d.entity(bsid) orelse return fail("the character with the bone map is gone", .{});
    const g = transform.computeWorld3D(d.world(), ent) orelse return fail("the character has no transform", .{});
    d.select(null);
    e.view3d.cam_move.cancel();
    e.view3d.cam = .{ .eye = g.pos.add(.{ .x = 0, .y = 1.0, .z = 3.4 }), .yaw = 0, .pitch = -0.04, .dist = 3.4 };
    ig.c.igSetWindowFocusStr("Bone Map");
    bwait = frames;
    phase = .bone_off;
}

fn boneOff(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    if (frames < bwait + bone_settle_frames) return;
    if (!e.viewport.scene.visible) return fail("the Scene view is hidden", .{});
    if (e.bonemap_editor.shown.draws == 0) return fail("the Bone Map panel is not drawn", .{});
    if (e.bonemap_editor.shown.markers != 0) return fail("the bone map overlay drew {d} markers with nothing selected", .{e.bonemap_editor.shown.markers});
    gfx.requestScreenshot(shotPath(bone_off_png));
    phase = .bone_off_picture;
}

fn boneOffPicture(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    if (gfx.screenshotPending()) return;
    boff = gfx.readImageFile(shotPath(bone_off_png)) orelse return fail("the picture {s} was not written", .{bone_off_png});
    e.doc.select(bsid);
    e.bonemap_editor.selectRole(bmarks[0].role);
    e.bonemap_editor.setShowAll(.{ .on = true });
    bwait = frames;
    phase = .bone_on;
}

fn boneOn(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    if (frames < bwait + bone_settle_frames) return;
    const d = &e.doc;
    const ent = d.entity(bsid) orelse return fail("the character with the bone map is gone", .{});
    const asset = scene3.modelOf(d.world(), ent) orelse return fail("the character lost its model", .{});
    var pb: [1024]u8 = undefined;
    const path = render3d_retarget.pathOf(&pb, asset.model.path);
    if (!std.mem.eql(u8, e.bonemap_editor.openPath(), path)) return fail("the Bone Map panel shows '{s}', the selected model's map is '{s}'", .{ e.bonemap_editor.openPath(), path });
    const ed = BonemapEditor.Edit.open(d, path) catch return fail("the bone map {s} does not open in the editor", .{path});
    const on_disk = fileio.readAsset(path) orelse return fail("the bone map {s} is not in the asset folder", .{path});
    defer fileio.alloc.free(on_disk);
    const text = ed.text() catch return fail("the editor cannot write the bone map", .{});
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, on_disk)) return fail("the bone map as the editor would save it differs from {s} ({d} bytes, want {d})", .{ path, text.len, on_disk.len });
    if (ed.dirty()) return fail("the bone map is marked unsaved though nothing was edited", .{});
    if (e.bonemap_editor.problems().len != 0) return fail("the panel lists {d} issues for {s}", .{ e.bonemap_editor.problems().len, path });
    if (e.bonemap_editor.shown.markers != e.bonemap_editor.shown.mapped or e.bonemap_editor.shown.mapped == 0) return fail("the overlay drew {d} markers for {d} mapped roles", .{ e.bonemap_editor.shown.markers, e.bonemap_editor.shown.mapped });
    for (&bmarks) |*mk| {
        const p = e.bonemap_editor.jointWorld(d, mk.role) orelse return fail("{s} has no place in the world", .{mk.name});
        mk.at = e.view3d.screenPos(e, p) orelse return fail("{s} is behind the camera", .{mk.name});
        const s = e.viewport.scene;
        if (mk.at.x < s.pos.x + 8 or mk.at.y < s.pos.y + 8 or mk.at.x > s.pos.x + s.size.x - 8 or mk.at.y > s.pos.y + s.size.y - 8) return fail("{s} is outside the Scene view", .{mk.name});
    }
    gfx.requestScreenshot(shotPath(bone_on_png));
    phase = .bone_on_picture;
}

fn boneOnPicture(e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return finish();
    if (gfx.screenshotPending()) return;
    const off = boff orelse return;
    defer {
        off.deinit();
        boff = null;
    }
    const on = gfx.readImageFile(shotPath(bone_on_png)) orelse return fail("the picture {s} was not written", .{bone_on_png});
    defer on.deinit();
    for (bmarks) |mk| {
        const with = pixelsLike(on, mk.at, mk.color, e.dpi());
        const without = pixelsLike(off, mk.at, mk.color, e.dpi());
        if (with < ik_min_pixels) return fail("{d} pixels of the marker's colour at {s} ({d:.0}, {d:.0}) with the character selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, ik_min_pixels });
        if (without != 0) return fail("{d} pixels of the marker's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    e.bonemap_editor.selectRole(null);
    e.bonemap_editor.setShowAll(.{ .on = false });
    if (e.doc.anyDataDirty()) return fail("a data file is marked unsaved after looking at the bone map", .{});
    sameAsFile(e, "the scene after the bone map overlay") orelse return;
    bone_checked = true;
    afterBone(e);
}

fn afterBone(e: *Editor) void {
    if (skelEntity(e)) |sid| {
        ssid = sid;
        phase = .skel_open;
        return;
    }
    finish();
}

fn skelOpen(e: *Editor) void {
    e.doc.select(null);
    ig.c.igSetWindowFocusStr("Skeleton 2D");
    swait = frames;
    phase = .skel_off;
}

fn skelOff(e: *Editor) void {
    if (frames < swait + skel_settle_frames) return;
    if (!e.viewport.scene.visible) return fail("the Scene view is hidden", .{});
    if (e.skel2d_editor.shown.segments != 0) return fail("the skeleton overlay drew {d} segments with nothing selected", .{e.skel2d_editor.shown.segments});
    gfx.requestScreenshot(shotPath(skel_off_png));
    phase = .skel_off_picture;
}

fn skelOffPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    soff = gfx.readImageFile(shotPath(skel_off_png)) orelse return fail("the picture {s} was not written", .{skel_off_png});
    e.doc.select(ssid);
    swait = frames;
    phase = .skel_on;
}

fn skelClear(e: *Editor, at: m.Vec2, bones: usize) f32 {
    var clear = std.math.inf(f32);
    for (0..bones) |i| {
        const b = e.skel2d_editor.boneWorld(&e.doc, i) orelse continue;
        clear = @min(clear, skel2d_edit.distToSegment(at, b[0], b[1]) - Skel2dEditor.joint_points / e.viewport.cam.zoom);
    }
    return clear * e.viewport.cam.zoom;
}

fn skelInView(e: *Editor, at: ig.ImVec2) bool {
    const sv = e.viewport.scene;
    return at.x >= sv.pos.x + 8 and at.y >= sv.pos.y + 8 and at.x <= sv.pos.x + sv.size.x - 8 and at.y <= sv.pos.y + sv.size.y - 8;
}

fn skelOn(e: *Editor) void {
    if (frames < swait + skel_settle_frames) return;
    const d = &e.doc;
    const ent = d.entity(ssid) orelse return fail("the entity with the skeleton is gone", .{});
    const s = d.world().get(skel2d.Skeleton2D, ent) orelse return fail("the entity lost its Skeleton2D", .{});
    if (!std.mem.eql(u8, e.skel2d_editor.openPath(), s.rig)) return fail("the Skeleton 2D panel shows '{s}', the selected entity's rig is '{s}'", .{ e.skel2d_editor.openPath(), s.rig });
    const ed = Skel2dEditor.Edit.open(d, s.rig) catch return fail("the rig {s} does not open in the editor", .{s.rig});
    const rig = ed.value() catch return fail("the rig {s} has no value", .{s.rig});
    if (e.skel2d_editor.shown.bones != rig.bones.len or rig.bones.len == 0 or e.skel2d_editor.shown.problem) return fail("the panel shows {d} bones of {d}, or a problem", .{ e.skel2d_editor.shown.bones, rig.bones.len });

    var pb: [1024]u8 = undefined;
    const rig_set = d.dataSetFor(s.rig) orelse return fail("no data set owns {s}", .{s.rig});
    const file = d.dataPath(&pb, rig_set, s.rig) catch return fail("the rig path is too long", .{});
    const on_disk = fileio.readFile(file) orelse return fail("the rig is not at {s}: the editor would save it somewhere the game does not read", .{file});
    defer fileio.alloc.free(on_disk);
    const text = ed.text() catch return fail("the editor cannot write the rig", .{});
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, on_disk)) return fail("the rig as the editor would save it differs from {s} ({d} bytes, want {d})", .{ file, text.len, on_disk.len });
    if (ed.dirty()) return fail("the rig is marked unsaved though nothing was edited", .{});

    if (e.skel2d_editor.bone == null) {
        var best: f32 = 0;
        for (rig.bones, 0..) |b, i| if (b.tip.length() > best) {
            best = b.tip.length();
            e.skel2d_editor.bone = i;
        };
        swait = frames;
        return;
    }
    const bone = e.skel2d_editor.bone.?;
    const seg = e.skel2d_editor.boneWorld(d, bone) orelse return fail("the selected bone has no place in the world", .{});
    smarks[0].at = e.viewport.scene.toScreen(e.viewport.cam, seg[0].lerp(seg[1], 0.6));
    var found = [2]f32{ 0, 0 };
    for (rig.parts, 0..) |part, pi| for (part.vertices, 0..) |v, vi| {
        const w = skel2d_edit.Influences.of(v).weightOf(@intCast(bone));
        const k: usize = if (w == 1) 0 else if (w == 0) 1 else continue;
        const at = e.skel2d_editor.vertexWorld(d, pi, vi) orelse continue;
        if (!skelInView(e, e.viewport.scene.toScreen(e.viewport.cam, at))) continue;
        var clear = skelClear(e, at, rig.bones.len);
        for (rig.parts, 0..) |other, oi| for (other.vertices, 0..) |ov, ovi| {
            if (skel2d_edit.Influences.of(ov).weightOf(@intCast(bone)) == w) continue;
            const o = e.skel2d_editor.vertexWorld(d, oi, ovi) orelse continue;
            clear = @min(clear, o.dist(at) * e.viewport.cam.zoom);
        };
        if (clear > found[k]) {
            found[k] = clear;
            smarks[1 + k].at = e.viewport.scene.toScreen(e.viewport.cam, at);
        }
    };
    for (found, smarks[1..]) |clear, mk| if (clear < skel_clear_points) return fail("no place for {s} is {d} points clear of the bones and of the other dots", .{ mk.name, skel_clear_points });
    for (smarks) |mk| if (!skelInView(e, mk.at)) return fail("{s} is outside the Scene view", .{mk.name});
    if (e.skel2d_editor.shown.segments == 0) return fail("the skeleton overlay drew nothing for the selected entity", .{});
    gfx.requestScreenshot(shotPath(skel_on_png));
    phase = .skel_on_picture;
}

fn skelPixels(img: gfx.Rgba, at: ig.ImVec2, color: m.Color, k: f32) usize {
    const r: i64 = @intFromFloat(@ceil(Skel2dEditor.dot_points * k));
    const cx: i64 = @intFromFloat(at.x * k);
    const cy: i64 = @intFromFloat(at.y * k);
    const want = [3]i32{ @intFromFloat(color.r * 255), @intFromFloat(color.g * 255), @intFromFloat(color.b * 255) };
    var n: usize = 0;
    var y = cy - r;
    while (y <= cy + r) : (y += 1) {
        var x = cx - r;
        while (x <= cx + r) : (x += 1) {
            if (x < 0 or y < 0 or x >= img.w or y >= img.h) continue;
            const i = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
            var near = true;
            for (0..3) |ch| near = near and @abs(@as(i32, img.px[i + ch]) - want[ch]) <= skel_tolerance;
            if (near) n += 1;
        }
    }
    return n;
}

fn skelOnPicture(e: *Editor) void {
    if (gfx.screenshotPending()) return;
    const off = soff orelse return;
    defer {
        off.deinit();
        soff = null;
    }
    const on = gfx.readImageFile(shotPath(skel_on_png)) orelse return fail("the picture {s} was not written", .{skel_on_png});
    defer on.deinit();
    const k = e.dpi();
    const dot: usize = @intFromFloat(Skel2dEditor.dot_points * k * Skel2dEditor.dot_points * k);
    for (smarks, 0..) |mk, i| {
        const with = skelPixels(on, mk.at, mk.color, e.dpi());
        const without = skelPixels(off, mk.at, mk.color, e.dpi());
        const min: usize = if (i == 0) ik_min_pixels else dot;
        if (with < min) return fail("{d} pixels of the overlay's colour at {s} ({d:.0}, {d:.0}) with the entity selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, min });
        if (without != 0) return fail("{d} pixels of the overlay's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    e.skel2d_editor.bone = null;
    if (e.doc.anyDataDirty()) return fail("a data file is marked unsaved after looking at the skeleton", .{});
    sameAsFile(e, "the scene after the skeleton overlay") orelse return;
    skel_checked = true;
    finish();
}
