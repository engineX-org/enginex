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
const anim_debug = @import("anim_debug.zig");
const graph = @import("../anim/graph.zig");

const Editor = state.Editor;

const env_name: [:0]const u8 = "ENGINEX_EDITOR_CHECK";
const shot_dir = ".zig-cache/editor-check";
const full_png = shot_dir ++ "/scene.png";
const empty_png = shot_dir ++ "/empty.png";
const give_up_frames: u32 = 1500;
const min_changed_percent: f64 = 0.5;
const renamed = "editor_check_renamed";

const Phase = enum { ready, picture, emptied_edit, emptied_picture, saved, reloaded, graph_open, graph_idle, graph_still, graph_scrub, graph_reset, graph_swap, graph_bad, graph_back, graph_play, graph_pause, graph_stop };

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
    if (graphEntity(e)) |sid| {
        gsid = sid;
        phase = .graph_open;
        return;
    }
    finish();
}

fn finish() void {
    std.debug.print("editor check: {s} ok: {d} entities, {d:.1} percent of the Scene view changes without them (want at least {d:.1}), edit saved and undone, loaded again{s}\n", .{ fileio.appName(), file_entities, changed_percent, min_changed_percent, if (graph_checked) ", animation graph panel driven in edit, Play, Pause and Stop" else "" });
    app.requestQuit(0);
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

fn freshShown() ?*const anim_debug.Shown {
    if (anim_debug.drawNo() == gmark) return null;
    return anim_debug.shown();
}

fn markDraw() void {
    anim_debug.forgetShown();
    gmark = anim_debug.drawNo();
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
    d.setField(gsid, "AnimGraph", "logic.started", true) catch |err| return fail("cannot set a saved graph state: {s}", .{@errorName(err)});
    d.setField(gsid, "AnimGraph", "logic.ticks", @as(u32, 7)) catch |err| return fail("cannot set the saved graph ticks: {s}", .{@errorName(err)});
    gbefore = d.sceneBytes() catch return fail("the editor cannot write the scene", .{});
    gdirty = d.dirty;
    if (std.mem.eql(u8, gbefore.?, original.?)) return fail("the saved graph state is not in the scene text", .{});
    d.select(gsid);
    ig.c.igSetWindowFocusStr("Animation Graph");
    markDraw();
    phase = .graph_idle;
}

fn graphIdle(e: *Editor) void {
    const sh = freshShown() orelse return;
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
    gmark = anim_debug.drawNo();
    phase = .graph_still;
}

fn graphStill(e: *Editor) void {
    if (anim_debug.drawNo() < gmark + 5) return;
    const sh = anim_debug.shown() orelse return fail("the panel stopped drawing", .{});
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
    anim_debug.setPreviewParam(gparam_index, 5.4);
    anim_debug.setPreviewTime(1.0);
    markDraw();
    phase = .graph_scrub;
}

fn graphScrub(e: *Editor) void {
    const sh = freshShown() orelse return;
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
    anim_debug.clearPreviewParams();
    markDraw();
    phase = .graph_reset;
}

fn graphReset(e: *Editor) void {
    const sh = freshShown() orelse return;
    if (sh.overridden != 0) return fail("{d} preview parameters are still set after a reset", .{sh.overridden});
    if (sh.snap.params[gparam_index].value != gparam_value) return fail("the parameter shows {d} after a reset, want {d}", .{ sh.snap.params[gparam_index].value, gparam_value });
    if (!sameAsBefore(e, "after resetting the preview parameters")) return;
    anim_debug.setPreviewParam(gparam_index, 5.4);
    anim_debug.setPreviewParam(graph.max_params - 1, 1);
    e.doc.setField(gsid, "AnimGraph", "asset", swapped_asset) catch |err| return fail("cannot change the graph asset: {s}", .{@errorName(err)});
    markDraw();
    phase = .graph_swap;
}

fn graphSwap(e: *Editor) void {
    const sh = freshShown() orelse return;
    const s = &sh.snap;
    if (s.param_n != 1 or !std.mem.eql(u8, s.params[0].name, "jump")) return fail("the panel shows {d} parameters after the asset changed, want jump alone", .{s.param_n});
    if (sh.overridden != 0) return fail("{d} preview parameters outlived the asset change", .{sh.overridden});
    if (s.params[0].value != 0) return fail("the trigger shows {d} after the asset changed", .{s.params[0].value});
    if (!std.mem.eql(u8, s.statePath(), "idle")) return fail("the state path is {s}, want idle", .{s.statePath()});
    e.doc.setField(gsid, "AnimGraph", "asset", missing_asset) catch |err| return fail("cannot change the graph asset: {s}", .{@errorName(err)});
    phase = .graph_bad;
}

fn graphBad(_: *Editor) void {
    const msg = anim_debug.problem();
    if (msg.len == 0) return;
    if (std.mem.indexOf(u8, msg, missing_asset) == null) return fail("the panel says '{s}' for a graph that does not load, want the asset path", .{msg});
    if (std.mem.indexOf(u8, msg, "idle_only") != null) return fail("the panel shows the error of another asset: {s}", .{msg});
    phase = .graph_back;
}

fn graphBack(e: *Editor) void {
    if (!gundone) {
        for (0..2) |_| e.doc.undo() catch |err| return fail("cannot undo the asset change: {s}", .{@errorName(err)});
        gundone = true;
        markDraw();
        return;
    }
    const sh = freshShown() orelse return;
    if (sh.snap.param_n < 2 or !std.mem.eql(u8, sh.snap.params[0].name, "speed")) return fail("the panel shows {d} parameters after undoing the asset change", .{sh.snap.param_n});
    if (!sameAsBefore(e, "after undoing the asset change")) return;
    while (e.doc.undo_stack.items.len > gundo_base) e.doc.undo() catch return fail("cannot undo the graph edits", .{});
    e.doc.list(&e.items) catch {};
    sameAsFile(e, "the scene after undoing the graph edits") orelse return;
    e.doc.play() catch |err| return fail("cannot play: {s}", .{@errorName(err)});
    markDraw();
    phase = .graph_play;
}

fn graphPlay(e: *Editor) void {
    const sh = freshShown() orelse return;
    if (!sh.live) return fail("the panel is not live while the game plays", .{});
    if (sh.snap.ticks < 5) return;
    const ent = e.doc.entity(gsid) orelse return fail("the entity is gone in Play", .{});
    const g = e.doc.world().get(graph.AnimGraph, ent) orelse return fail("the entity lost its graph in Play", .{});
    if (sh.snap.ticks > g.logic.ticks) return fail("the panel shows tick {d}, the game is at {d}", .{ sh.snap.ticks, g.logic.ticks });
    if (sh.snap.statePath().len == 0 or sh.overridden != 0) return fail("the live panel shows no state or a preview parameter", .{});
    e.doc.setPaused(true);
    markDraw();
    phase = .graph_pause;
}

fn graphPause(e: *Editor) void {
    if (anim_debug.drawNo() < gmark + 2) return;
    const sh = anim_debug.shown() orelse return fail("the panel stopped drawing", .{});
    if (!sh.live) return fail("the panel left live mode when paused", .{});
    if (gticks == 0) {
        gticks = sh.snap.ticks;
        gmark = anim_debug.drawNo();
        return;
    }
    if (anim_debug.drawNo() < gmark + 4) return;
    if (sh.snap.ticks != gticks) return fail("the paused game ticked from {d} to {d}", .{ gticks, sh.snap.ticks });
    e.doc.stop();
    markDraw();
    phase = .graph_stop;
}

fn graphStop(e: *Editor) void {
    const sh = freshShown() orelse return;
    if (sh.live) return fail("the panel is still live after Stop", .{});
    if (sh.overridden != 0 or sh.time != 0) return fail("the preview kept a parameter or a time after Stop", .{});
    if (sh.snap.ticks > 1) return fail("the preview shows tick {d} after Stop, want the saved state", .{sh.snap.ticks});
    sameAsFile(e, "the scene after Play and Stop") orelse return;
    graph_checked = true;
    finish();
}
