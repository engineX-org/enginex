const anim = @import("../anim/anim.zig");
const anim_debug = @import("anim_debug.zig");
const AnimEditor = @import("AnimEditor.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const focus = @import("focus.zig");
const gfx = @import("../gfx.zig");
const graph = @import("../anim/graph.zig");
const ig = @import("ig.zig");
const ik_overlay = @import("ik_overlay.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const paths = @import("../platform/paths.zig");
const profile = @import("../profile.zig");
const sapp = @import("sokol").app;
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

const Check = @This();
const Editor = @import("Editor.zig");
const Inspector = @import("Inspector.zig");
const Viewport = @import("Viewport.zig");

const Allocator = std.mem.Allocator;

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

const Phase = enum { ready, picture, emptied_edit, emptied_picture, unread_open, unread_shot, unread_picture, saved, reloaded, clipboard, graph_open, graph_idle, graph_still, graph_scrub, graph_reset, graph_swap, graph_bad, graph_back, graph_play, graph_pause, graph_stop, node_open, node_rest, node_jump, node_picture, node_live, models, ik_open, ik_off, ik_off_picture, ik_on, ik_on_picture, ik_undone, bone_open, bone_off, bone_off_picture, bone_on, bone_on_picture, skel_open, skel_off, skel_off_picture, skel_on, skel_on_picture, done };

const IkMark = struct { name: []const u8, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } };

const ik_marks = [_]IkMark{
    .{ .name = "the look-at target", .color = ik_overlay.col_target },
    .{ .name = "the arm's target", .color = ik_overlay.col_target },
    .{ .name = "the arm's pole", .color = ik_overlay.col_pole },
    .{ .name = "the start of the left foot's ray", .color = ik_overlay.col_ray },
    .{ .name = "the start of the right foot's ray", .color = ik_overlay.col_ray },
};

const SkelMark = struct { name: []const u8, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } };

const skel_marks = [_]SkelMark{
    .{ .name = "the middle of the selected bone", .color = Skel2dEditor.col_selected },
    .{ .name = "a vertex the selected bone moves alone", .color = Skel2dEditor.col_weight_full },
    .{ .name = "a vertex the selected bone does not move", .color = Skel2dEditor.col_weight_none },
};

const bone_marks = if (profile.has3d) [_]struct { name: []const u8, role: BonemapEditor.Role, color: m.Color, at: ig.ImVec2 = .{ .x = 0, .y = 0 } }{
    .{ .name = "the joint of the picked role", .role = .hand_l, .color = BonemapEditor.col_selected },
    .{ .name = "a mapped joint of the right side", .role = .lower_leg_r, .color = BonemapEditor.col_right },
    .{ .name = "a mapped joint of the left side", .role = .lower_leg_l, .color = BonemapEditor.col_left },
    .{ .name = "a mapped joint of the centre", .role = .hips, .color = BonemapEditor.col_centre },
} else no_value;

gpa: Allocator,
app_name: []const u8,
phase: Phase = .ready,
frames: u32 = 0,
original: ?[]u8 = null,
scene_file: [1024]u8 = undefined,
scene_len: usize = 0,
file_entities: usize = 0,
full: ?gfx.Rgba = null,
undo_base: usize = 0,
changed_percent: f64 = 0,
failed: bool = false,
shot_dir_buf: [1024]u8 = undefined,
shot_dir_len: usize = 0,
shot_buf: [1100]u8 = undefined,
ready_view_size: ig.ImVec2 = .{ .x = 0, .y = 0 },

ubefore: ?[]u8 = null,
usid: u32 = 0,
uwait: u32 = 0,
unread_checked: bool = false,
clipboard_checked: bool = false,
unread_marked: bool = false,

gsid: u32 = 0,
graph_checked: bool = false,
gbefore: ?[]u8 = null,
gdirty: bool = false,
gundo_base: usize = 0,
gmark: u32 = 0,
gseeks: u32 = 0,
gweights: [graph.max_leaves]f32 = @splat(0),
gparam_value: f32 = 0,
gparam_index: usize = 0,
gticks: u32 = 0,
gundone: bool = false,

nmark: u32 = 0,
node_checked: bool = false,

models_since: u32 = 0,
modelsThen: *const fn (ck: *Check, e: *Editor) void = afterGraph,

isid: u32 = 0,
iundo_base: usize = 0,
iwait: u32 = 0,
ik_checked: bool = false,
ioff: ?gfx.Rgba = null,
imarks: @TypeOf(ik_marks) = ik_marks,

ssid: u32 = 0,
swait: u32 = 0,
skel_checked: bool = false,
soff: ?gfx.Rgba = null,
smarks: @TypeOf(skel_marks) = skel_marks,

bsid: u32 = 0,
bwait: u32 = 0,
bone_checked: bool = false,
boff: ?gfx.Rgba = null,
bmarks: @TypeOf(bone_marks) = bone_marks,

/// The editor check runs when `ENGINEX_EDITOR_CHECK` is set. It needs a GPU, and a window unless the run is offscreen.
pub fn enabled() bool {
    return paths.ProcessEnv.get(.{}, env_name) != null;
}

/// The check of one editor session, at its first step. The editor that runs it steps it once a frame
/// and destroys it when the session ends.
pub fn create(o: struct { gpa: Allocator, app_name: []const u8 }) !*Check {
    const ck = try o.gpa.create(Check);
    ck.* = .{ .gpa = o.gpa, .app_name = o.app_name };
    return ck;
}

pub fn destroy(ck: *Check) void {
    if (ck.original) |bytes| fileio.alloc.free(bytes);
    if (ck.gbefore) |bytes| ck.gpa.free(bytes);
    if (ck.ubefore) |bytes| ck.gpa.free(bytes);
    inline for (.{ ck.full, ck.ioff, ck.soff, ck.boff }) |img| {
        if (img) |i| i.deinit();
    }
    ck.gpa.destroy(ck);
}

fn fail(ck: *Check, comptime what: []const u8, args: anytype) void {
    if (ck.failed) return;
    ck.failed = true;
    _ = log.endExpectedErr();
    log.err("editor check: FAILED {s} in state {s}: " ++ what ++ "\n", .{ ck.app_name, @tagName(ck.phase) } ++ args);
    if (ck.original) |o| _ = fileio.writeFile(ck.scenePath(), o);
}

fn shotPath(ck: *Check, name: []const u8) [:0]const u8 {
    return fileio.pathIn(&ck.shot_buf, ck.shot_dir_buf[0..ck.shot_dir_len], name).?;
}

fn scenePath(ck: *Check) [:0]const u8 {
    ck.scene_file[ck.scene_len] = 0;
    return ck.scene_file[0..ck.scene_len :0];
}

const Parsed = struct { entities: usize, has_name: bool };

fn parse(e: *Editor, bytes: []const u8, sid: u32, name: []const u8) ?Parsed {
    const z = scene.dupeZ(e.gpa, bytes) catch return null;
    defer e.gpa.free(z);
    var w = ecs.World.init(.{ .gpa = e.gpa, .threads = 0, .link = null }) catch return null;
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

/// Runs one frame of the check on `e`. It ends the run of `e` once the check failed or finished.
pub fn step(ck: *Check, e: *Editor) void {
    if (ck.failed or ck.phase == .done) return;
    defer {
        if (e.app_run) |r| {
            if (ck.failed) r.requestQuit(1) else if (ck.phase == .done) r.requestQuit(0);
        }
    }
    ck.frames += 1;
    if (ck.frames > give_up_frames) return ck.fail("still waiting after {d} frames", .{give_up_frames});
    switch (ck.phase) {
        .ready => {
            drawMarker();
            ck.ready(e);
        },
        .picture => {
            drawMarker();
            ck.picture(e);
        },
        .emptied_edit => {
            drawMarker();
            ck.emptiedEdit(e);
        },
        .emptied_picture => {
            drawMarker();
            ck.emptiedPicture(e);
        },
        .unread_open => ck.unreadOpen(e),
        .unread_shot => ck.unreadShot(e),
        .unread_picture => ck.unreadPicture(e),
        .saved => ck.saved(e),
        .reloaded => ck.reloaded(e),
        .clipboard => ck.clipboard(e),
        .graph_open => ck.graphOpen(e),
        .graph_idle => ck.graphIdle(e),
        .graph_still => ck.graphStill(e),
        .graph_scrub => ck.graphScrub(e),
        .graph_reset => ck.graphReset(e),
        .graph_swap => ck.graphSwap(e),
        .graph_bad => ck.graphBad(e),
        .graph_back => ck.graphBack(e),
        .graph_play => ck.graphPlay(e),
        .graph_pause => ck.graphPause(e),
        .graph_stop => ck.graphStop(e),
        .node_open => ck.nodeOpen(e),
        .node_rest => ck.nodeRest(e),
        .node_jump => ck.nodeJump(e),
        .node_picture => ck.nodePicture(e),
        .node_live => ck.nodeLive(e),
        .models => ck.models(e),
        .ik_open => ck.ikOpen(e),
        .ik_off => ck.ikOff(e),
        .ik_off_picture => ck.ikOffPicture(e),
        .ik_on => ck.ikOn(e),
        .ik_on_picture => ck.ikOnPicture(e),
        .ik_undone => ck.ikUndone(e),
        .bone_open => ck.boneOpen(e),
        .bone_off => ck.boneOff(e),
        .bone_off_picture => ck.boneOffPicture(e),
        .bone_on => ck.boneOn(e),
        .bone_on_picture => ck.boneOnPicture(e),
        .skel_open => ck.skelOpen(e),
        .skel_off => ck.skelOff(e),
        .skel_off_picture => ck.skelOffPicture(e),
        .skel_on => ck.skelOn(e),
        .skel_on_picture => ck.skelOnPicture(e),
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

fn wholeWindow(ck: *Check, e: *Editor, img: gfx.Rgba, k: f32) ?void {
    const ww: u32 = @intCast(e.gx.windowSize().w);
    const wh: u32 = @intCast(e.gx.windowSize().h);
    if (img.w != ww or img.h != wh) {
        ck.fail("the picture is {d} x {d}, the window is {d} x {d}", .{ img.w, img.h, ww, wh });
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
        ck.fail("the picture does not show the marker", .{});
        return null;
    }
    const want = markerCentre();
    const got = [2]f32{ @as(f32, @floatFromInt(lo[0] + hi[0])) / 2, @as(f32, @floatFromInt(lo[1] + hi[1])) / 2 };
    if (@abs(got[0] - want[0] * k) > marker_tolerance or @abs(got[1] - want[1] * k) > marker_tolerance) {
        ck.fail("the marker is at {d:.1}, {d:.1} in the picture, want {d:.1}, {d:.1}", .{ got[0], got[1], want[0] * k, want[1] * k });
        return null;
    }
}

fn ready(ck: *Check, e: *Editor) void {
    if (!e.viewport.scene.visible or e.gx.viewImage(1) == null or e.items.items.len == 0) return;
    if (profile.has3d and scene3.modelsPending(&e.doc, e.items.items)) return;
    const is3d = profile.has3d and e.is3d;
    const placed = if (is3d) e.view3d.cam_placed else e.viewport.cam_placed;
    if (!placed) return;
    const view = e.viewport.scene;
    const resized = view.size.x != ck.ready_view_size.x or view.size.y != ck.ready_view_size.y;
    ck.ready_view_size = view.size;
    if (resized) return;
    for (e.items.items) |it| {
        var lo = ig.v2(std.math.inf(f32), std.math.inf(f32));
        var hi = ig.v2(-std.math.inf(f32), -std.math.inf(f32));
        if (is3d) {
            const b = scene3.ownBounds(&e.doc, it.e) orelse continue;
            for (0..8) |i| {
                const corner = m3.Vec3{ .x = if (i & 1 == 0) b.min.x else b.max.x, .y = if (i & 2 == 0) b.min.y else b.max.y, .z = if (i & 4 == 0) b.min.z else b.max.z };
                const at = e.view3d.screenPos(e, corner) orelse return ck.fail("the first view has entity {d} behind the camera", .{it.sid});
                lo = ig.v2(@min(lo.x, at.x), @min(lo.y, at.y));
                hi = ig.v2(@max(hi.x, at.x), @max(hi.y, at.y));
            }
        } else for (e.doc.shapesOf(it.e).slice()) |s| {
            const b = s.bounds();
            const from = view.toScreen(e.viewport.cam, b.pos);
            const to = view.toScreen(e.viewport.cam, b.end());
            lo = ig.v2(@min(lo.x, from.x), @min(lo.y, from.y));
            hi = ig.v2(@max(hi.x, to.x), @max(hi.y, to.y));
        }
        if (lo.x > hi.x) continue;
        if (lo.x < view.pos.x or lo.y < view.pos.y or hi.x > view.pos.x + view.size.x or hi.y > view.pos.y + view.size.y) {
            return ck.fail("the first view cuts entity {d}: its outline spans {d:.0}, {d:.0} to {d:.0}, {d:.0}, the Scene view {d:.0}, {d:.0} to {d:.0}, {d:.0}", .{ it.sid, lo.x, lo.y, hi.x, hi.y, view.pos.x, view.pos.y, view.pos.x + view.size.x, view.pos.y + view.size.y });
        }
    }
    const path = e.doc.sourcePath(&ck.scene_file, e.opts.scene_path) catch return ck.fail("the scene path is too long", .{});
    ck.scene_len = path.len;
    if (debug.Shapes.of(e.doc.world())) |s| s.line_width = overlay_line_width;
    ck.shot_dir_len = (fileio.pathIn(&ck.shot_dir_buf, e.opts.source_dir, shot_dir) orelse return ck.fail("the source folder path is too long", .{})).len;
    ck.original = fileio.readFile(ck.scenePath()) orelse return ck.fail("cannot read the scene file {s}", .{ck.scenePath()});
    const p = parse(e, ck.original.?, 0, "") orelse return ck.fail("the scene file {s} does not parse", .{ck.scenePath()});
    ck.file_entities = p.entities;
    const loaded = e.doc.refs().loaded.entities.len;
    if (ck.file_entities == 0) return ck.fail("the scene file {s} holds no entities", .{ck.scenePath()});
    if (loaded != ck.file_entities or e.items.items.len != ck.file_entities) return ck.fail("the scene file holds {d} entities, the editor loaded {d} and lists {d}", .{ ck.file_entities, loaded, e.items.items.len });
    ck.sameAsFile(e, "the loaded scene written back") orelse return;
    ck.projectFiles(e) orelse return;
    fileio.makeParentDirs(ck.shotPath(full_png));
    e.show_grid = false;
    e.show_outlines = false;
    e.gx.requestScreenshot(ck.shotPath(full_png));
    ck.phase = .picture;
}

fn projectFiles(ck: *Check, e: *Editor) ?void {
    if (!std.Io.Dir.path.isAbsolute(e.opts.source_dir)) {
        ck.fail("the source folder '{s}' is relative: the editor would read and save in the working directory", .{e.opts.source_dir});
        return null;
    }
    var listed = false;
    const scenes = e.assets.collect(e, .scenes);
    for (scenes) |rel| {
        listed = listed or std.mem.eql(u8, rel, e.opts.scene_path);
        const bytes = e.doc.refs().prefabs.source.read(e.gpa, rel) orelse {
            ck.fail("the Assets panel lists {s}, which the game cannot read", .{rel});
            return null;
        };
        e.gpa.free(bytes);
    }
    if (!listed) {
        ck.fail("the Assets panel lists {d} scene files of {s}, and {s} is not one of them", .{ scenes.len, e.opts.source_dir, e.opts.scene_path });
        return null;
    }
    const h = e.gx.graphHost() orelse {
        ck.fail("the game has no render graph", .{});
        return null;
    };
    const graph_file = h.source.path orelse {
        ck.fail("the render graph {s} has no file in the project", .{h.source.name});
        return null;
    };
    const graph_bytes = fileio.readFile(graph_file) orelse {
        ck.fail("the render graph file {s} cannot be read: the game draws its embedded copy", .{graph_file});
        return null;
    };
    defer fileio.alloc.free(graph_bytes);
    if (std.hash.Wyhash.hash(0, graph_bytes) != h.last_hash) {
        ck.fail("the render graph in use is not the file {s}", .{graph_file});
        return null;
    }
    const asset_files = &e.run_assets.files;
    if (asset_files.root().len == 0) return;
    var files: std.ArrayList([]u8) = .empty;
    defer {
        for (files.items) |f| e.gpa.free(f);
        files.deinit(e.gpa);
    }
    fileio.listFiles(e.gpa, asset_files.root(), "", &files) catch {
        ck.fail("cannot list the asset folder {s}", .{asset_files.root()});
        return null;
    };
    if (files.items.len == 0) return;
    const asset = asset_files.read(files.items[0]) orelse {
        ck.fail("the asset {s} of {s} cannot be read", .{ files.items[0], asset_files.root() });
        return null;
    };
    fileio.alloc.free(asset);
}

fn sameAsFile(ck: *Check, e: *Editor, comptime what: []const u8) ?void {
    const text = e.doc.sceneBytes() catch {
        ck.fail("the editor cannot write the scene (" ++ what ++ ")", .{});
        return null;
    };
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, ck.original.?)) {
        ck.fail(what ++ " differs from the scene file ({d} bytes, want {d})", .{ text.len, ck.original.?.len });
        return null;
    }
}

fn picture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    ck.full = gfx.readImageFile(ck.shotPath(full_png)) orelse return ck.fail("the picture {s} was not written", .{full_png});
    ck.wholeWindow(e, ck.full.?, e.dpi()) orelse return;
    ck.phase = .emptied_edit;
}

fn emptiedEdit(ck: *Check, e: *Editor) void {
    const d = &e.doc;
    d.closeEdit() catch |err| @panic(@errorName(err));
    ck.undo_base = d.undo_stack.items.len;
    var sids: std.ArrayList(u32) = .empty;
    defer sids.deinit(e.gpa);
    for (e.items.items) |it| sids.append(e.gpa, it.sid) catch return ck.fail("out of memory", .{});
    for (sids.items) |sid| d.deleteEntities(&.{sid}) catch |err| @panic(@errorName(err));
    d.list(&e.items) catch |err| @panic(@errorName(err));
    if (e.items.items.len != 0) return ck.fail("{d} entities are left after deleting them all", .{e.items.items.len});
    e.gx.requestScreenshot(ck.shotPath(empty_png));
    ck.phase = .emptied_picture;
}

fn emptiedPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    const a = ck.full orelse return;
    defer {
        a.deinit();
        ck.full = null;
    }
    const b = gfx.readImageFile(ck.shotPath(empty_png)) orelse return ck.fail("the picture {s} was not written", .{empty_png});
    defer b.deinit();
    if (a.w != b.w or a.h != b.h) return ck.fail("the pictures differ in size", .{});
    const k = e.dpi();
    const x0: usize = @intFromFloat(@max(0, e.viewport.scene.pos.x * k));
    const y0: usize = @intFromFloat(@max(0, e.viewport.scene.pos.y * k));
    const x1: usize = @min(a.w, x0 + @as(usize, @intFromFloat(@max(0, e.viewport.scene.size.x * k))));
    const y1: usize = @min(a.h, y0 + @as(usize, @intFromFloat(@max(0, e.viewport.scene.size.y * k))));
    if (x1 <= x0 or y1 <= y0) return ck.fail("the Scene view has no area in the picture", .{});
    var differing: usize = 0;
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            const i = (y * a.w + x) * 4;
            var d: u8 = 0;
            for (0..3) |c| d = @max(d, if (a.px[i + c] > b.px[i + c]) a.px[i + c] - b.px[i + c] else b.px[i + c] - a.px[i + c]);
            if (d > 8) differing += 1;
        }
    }
    ck.changed_percent = 100.0 * @as(f64, @floatFromInt(differing)) / @as(f64, @floatFromInt((x1 - x0) * (y1 - y0)));
    if (ck.changed_percent < min_changed_percent) return ck.fail("the Scene view shows no entities: {d:.2} percent of it changes without them, want at least {d:.2}", .{ ck.changed_percent, min_changed_percent });
    while (e.doc.undo_stack.items.len > ck.undo_base) e.doc.undo() catch return ck.fail("cannot undo the deletes", .{});
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
    if (e.items.items.len != ck.file_entities) return ck.fail("{d} entities after undoing the deletes, want {d}", .{ e.items.items.len, ck.file_entities });
    ck.sameAsFile(e, "the scene after undoing the deletes") orelse return;
    ck.phase = .unread_open;
}

const unread_png = "unread.png";
const unread_component = "EditorCheckGone";
const unread_prefab = "editor-check/gone.scene";
const unread_settle_frames: u32 = 30;
const unread_tolerance: i32 = 48;

fn unreadOpen(ck: *Check, e: *Editor) void {
    const d = &e.doc;
    const before = d.sceneBytes() catch return ck.fail("the editor cannot write the scene", .{});
    ck.ubefore = before;
    const tail = "    },\n}\n";
    if (!std.mem.endsWith(u8, before, tail)) return ck.fail("the scene text does not end with its entity list", .{});
    const place: []const u8 = if (e.is3d) ".Transform3D = .{}," else if (d.reg.indexOf(transform.Transform2D) != null) ".Transform2D = .{}," else "";
    const sid = d.refs().loaded.next_id;
    const text = e.gpa.print("{s}        .{{ .id = {d}, .name = \"unread\", .components = .{{ {s} ." ++ unread_component ++ " = .{{ .n = 1 }} }} }},\n        .{{ .id = {d}, .name = \"gone\", .prefab = \"" ++ unread_prefab ++ "\", .components = .{{ {s} }} }},\n{s}", .{ before[0 .. before.len - tail.len], sid, place, sid + 1, place, tail }) catch return ck.fail("out of memory", .{});
    defer e.gpa.free(text);
    log.expectErr(.{ .contains = "; kept as the file has it" });
    d.reloadTimed(.{ .bytes = text });
    _ = log.endExpectedErr();
    d.list(&e.items) catch |err| @panic(@errorName(err));
    const unread = d.entity(sid) orelse return ck.fail("a scene with an unknown component did not open", .{});
    const gone = d.entity(sid + 1) orelse return ck.fail("a scene with a missing prefab did not open", .{});
    const blocks = (d.unreadOf(unread) orelse return ck.fail("the unknown component was not kept", .{})).blocks;
    if (blocks.len != 1 or !std.mem.eql(u8, blocks[0].name, unread_component)) return ck.fail("the unknown component was kept as {d} blocks", .{blocks.len});
    if (d.placeholderOf(gone) == null) return ck.fail("the instance of a missing prefab is no placeholder", .{});
    for ([_][]const u8{ "unknown component ." ++ unread_component, "prefab \"" ++ unread_prefab ++ "\" not found" }) |want| {
        var said = false;
        for (0..e.console.len()) |i| said = said or (e.console.at(i).level == .err and std.mem.find(u8, e.console.at(i).slice(), want) != null);
        if (!said) return ck.fail("the Console has no error line with: {s}", .{want});
    }
    ck.usid = sid;
    d.select(sid);
    e.hierarchy.scroll_to = sid;
    if (!e.is3d) {
        e.viewport.focusEntity(.{ .ed = e, .sid = sid + 1, .fit = false });
        focus.finish(&e.viewport.cam, &e.viewport.cam_move);
    }
    ck.uwait = ck.frames;
    ck.phase = .unread_shot;
}

fn unreadShot(ck: *Check, e: *Editor) void {
    if (ck.frames < ck.uwait + unread_settle_frames) return;
    e.gx.requestScreenshot(ck.shotPath(unread_png));
    ck.phase = .unread_picture;
}

fn unreadPixels(img: gfx.Rgba, k: f32, rect: [4]f32) usize {
    const want = [3]i32{ @intFromFloat(Inspector.unread_col.x * 255), @intFromFloat(Inspector.unread_col.y * 255), @intFromFloat(Inspector.unread_col.z * 255) };
    const x0: usize = @intFromFloat(@max(0, rect[0] * k));
    const y0: usize = @intFromFloat(@max(0, rect[1] * k));
    const x1: usize = @min(img.w, @as(usize, @intFromFloat(@max(0, (rect[0] + rect[2]) * k))));
    const y1: usize = @min(img.h, @as(usize, @intFromFloat(@max(0, (rect[1] + rect[3]) * k))));
    var n: usize = 0;
    for (y0..@max(y0, y1)) |y| {
        for (x0..@max(x0, x1)) |x| {
            const i = (y * img.w + x) * 4;
            var near = true;
            for (want, 0..) |wc, ch| near = near and @abs(@as(i32, img.px[i + ch]) - wc) <= unread_tolerance;
            if (near) n += 1;
        }
    }
    return n;
}

fn unreadPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    const d = &e.doc;
    const img = gfx.readImageFile(ck.shotPath(unread_png)) orelse return ck.fail("the picture {s} was not written", .{unread_png});
    defer img.deinit();
    const k = e.dpi();
    const min_text: usize = @intFromFloat(12 * k * k);
    for ([_]u32{ ck.usid, ck.usid + 1 }) |sid| {
        const at = e.hierarchy.rowOf(sid) orelse return ck.fail("the Hierarchy draws no row for entity {d}", .{sid});
        const n = unreadPixels(img, k, .{ at.x - 70, at.y - 7, 150, 14 });
        if (n < min_text) return ck.fail("the Hierarchy row of entity {d} has {d} pixels in the colour of unread things, want at least {d}", .{ sid, n, min_text });
    }
    for (e.items.items) |it| {
        if (d.hasUnread(it.e)) continue;
        const at = e.hierarchy.rowOf(it.sid) orelse continue;
        const n = unreadPixels(img, k, .{ at.x - 70, at.y - 7, 150, 14 });
        if (n >= min_text) return ck.fail("the Hierarchy row of entity {d}, which the game reads in full, has {d} pixels in the colour of unread things", .{ it.sid, n });
        break;
    }
    const header = e.inspector.marks.rect("unread:0") orelse return ck.fail("the Inspector draws no block for the unknown component", .{});
    const hn = unreadPixels(img, k, header);
    if (hn < min_text) return ck.fail("the header of the unknown component's block has {d} pixels in the colour of unread things, want at least {d}", .{ hn, min_text });
    inline for (.{ "unread:remove:0", "unread:rename:0" }) |key| {
        if (e.inspector.marks.rect(key) == null) return ck.fail("the Inspector draws no button " ++ key, .{});
    }
    const w = d.world();
    const gone = d.entity(ck.usid + 1) orelse return ck.fail("the placeholder is gone", .{});
    const mark: ?ig.ImVec2 = if (e.is3d) (if (comptime profile.has3d) (if (scene3.worldOf(w, gone)) |g| e.view3d.screenPos(e, g.pos) else null) else null) else if (w.get(transform.Transform2D, gone)) |t| e.viewport.scene.toScreen(e.viewport.cam, t.pos) else null;
    if (mark) |at| {
        const half = Viewport.placeholder_half + 2;
        const n = unreadPixels(img, k, .{ at.x - half, at.y - half, 2 * half, 2 * half });
        const want: usize = @intFromFloat(4 * Viewport.placeholder_half * k);
        if (n < want) return ck.fail("the Scene view has {d} pixels of the placeholder's box at {d:.0}, {d:.0}, want at least {d}", .{ n, at.x, at.y, want });
        ck.unread_marked = true;
    }
    d.select(null);
    d.reloadTimed(.{ .bytes = ck.ubefore.? });
    d.list(&e.items) catch |err| @panic(@errorName(err));
    ck.sameAsFile(e, "the scene after the unread blocks went") orelse return;
    ck.unread_checked = true;
    ck.phase = .saved;
}

fn saved(ck: *Check, e: *Editor) void {
    const o = ck.original.?;
    const sid = e.items.items[0].sid;
    const d = &e.doc;
    d.rename(sid, renamed) catch |err| return ck.fail("cannot rename an entity: {s}", .{@errorName(err)});
    d.save() catch |err| return ck.fail("the save failed: {s}", .{@errorName(err)});
    const edited = fileio.readFile(ck.scenePath()) orelse return ck.fail("the save left no file at {s}", .{ck.scenePath()});
    defer fileio.alloc.free(edited);
    const p = parse(e, edited, sid, renamed) orelse return ck.fail("the saved file does not parse", .{});
    if (p.entities != ck.file_entities) return ck.fail("the saved file holds {d} entities, want {d}", .{ p.entities, ck.file_entities });
    if (!p.has_name) return ck.fail("the saved file does not hold the edit: entity {d} is not named {s}", .{ sid, renamed });
    d.undo() catch |err| return ck.fail("cannot undo the rename: {s}", .{@errorName(err)});
    d.save() catch |err| return ck.fail("the second save failed: {s}", .{@errorName(err)});
    const back = fileio.readFile(ck.scenePath()) orelse return ck.fail("the second save left no file", .{});
    defer fileio.alloc.free(back);
    if (!std.mem.eql(u8, back, o)) return ck.fail("the file after undo and save differs from the scene the game shipped ({d} bytes, want {d})", .{ back.len, o.len });
    ck.phase = .reloaded;
}

fn reloaded(ck: *Check, e: *Editor) void {
    e.doc.reloadFiles() catch |err| return ck.fail("the saved file does not load again: {s}", .{@errorName(err)});
    const n = e.doc.refs().loaded.entities.len;
    if (n != ck.file_entities) return ck.fail("the saved file loaded {d} entities, want {d}", .{ n, ck.file_entities });
    ck.sameAsFile(e, "the reloaded scene written back") orelse return;
    ck.phase = .clipboard;
}

fn clipboard(ck: *Check, e: *Editor) void {
    const d = &e.doc;
    const picked = for (e.items.items) |it| {
        if (!d.world().has(scene.PrefabChild, it.e) and d.placeholderOf(it.e) == null) break it.sid;
    } else return ck.fail("the scene has no entity to copy", .{});
    const entities = e.items.items.len;
    const steps = d.undo_stack.items.len;
    d.select(picked);
    e.copySelection(.{});
    const copied = d.clip_text orelse return ck.fail("copying entity {d} kept no text", .{picked});
    if (scene.fileKind(e.gpa, copied) != .scene) return ck.fail("the copy of entity {d} is not scene text", .{picked});
    if (sapp.isvalid()) {
        const system = sapp.getClipboardString();
        if (!std.mem.eql(u8, system, copied)) return ck.fail("the system clipboard holds {d} bytes that are not the {d} bytes of scene text copied", .{ system.len, copied.len });
        ck.clipboard_checked = true;
    }
    e.paste();
    d.list(&e.items) catch |err| @panic(@errorName(err));
    if (d.undo_stack.items.len != steps + 1 or e.items.items.len <= entities) return ck.fail("the paste left {d} entities and {d} undo steps, want more than {d} entities and {d} steps", .{ e.items.items.len, d.undo_stack.items.len, entities, steps + 1 });
    d.undo() catch |err| return ck.fail("cannot undo the paste: {s}", .{@errorName(err)});
    d.select(null);
    d.list(&e.items) catch |err| @panic(@errorName(err));
    if (e.items.items.len != entities) return ck.fail("{d} entities after undoing the paste, want {d}", .{ e.items.items.len, entities });
    ck.sameAsFile(e, "the scene after undoing the paste") orelse return;
    if (graphEntity(e)) |sid| {
        ck.gsid = sid;
        ck.phase = .graph_open;
        return;
    }
    for (e.items.items) |it| if (e.doc.world().get(graph.AnimGraph, it.e) != null) {
        ck.gsid = it.sid;
        ck.phase = .node_open;
        return;
    };
    ck.afterGraph(e);
}

fn finish(ck: *Check) void {
    log.debug("editor check: {s} ok: {d} entities, {d:.1} percent of the Scene view changes without them (want at least {d:.1}), edit saved and undone, loaded again{s}{s}{s}{s}{s}{s}{s}{s}\n", .{ ck.app_name, ck.file_entities, ck.changed_percent, min_changed_percent, if (ck.clipboard_checked) ", a copied entity read back from the system clipboard as scene text and pasted" else "", if (ck.unread_checked) ", a scene with an unknown component and a missing prefab opened with its errors, red rows and its Inspector block" else "", if (ck.unread_marked) ", the placeholder marked in the Scene view" else "", if (ck.graph_checked) ", animation graph panel driven in edit, Play, Pause and Stop" else "", if (ck.node_checked) ", graph editor preview equal to the entity's graph at rest and in a transition, live in Play" else "", if (ck.ik_checked) ", IK overlay drawn at its targets, pole and foot rays for the selected character only, the scene unchanged a frame after its undo" else "", if (ck.bone_checked) ", bone map opened to its own bytes, the picked role's joint and the mapped joints of each side marked for the selected character only" else "", if (ck.skel_checked) ", 2D rig opened to its own bytes, its bones and the selected bone's weight colours drawn for the selected entity only" else "" });
    ck.phase = .done;
}

const swapped_asset = "anim/idle_only.animgraph";
const missing_asset = "anim/missing.animgraph";

fn graphEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d) return null;
    const w = e.doc.world();
    for (e.items.items) |it| if (w.get(graph.AnimGraph, it.e) != null) return it.sid;
    return null;
}

fn freshShown(ck: *Check, e: *Editor) ?*const anim_debug.Shown {
    if (e.anim_debug.drawNo() == ck.gmark) return null;
    return e.anim_debug.shown();
}

fn markDraw(ck: *Check, e: *Editor) void {
    e.anim_debug.forgetShown();
    ck.gmark = e.anim_debug.drawNo();
}

fn sameAsBefore(ck: *Check, e: *Editor, comptime what: []const u8) bool {
    const text = e.doc.sceneBytes() catch {
        ck.fail("the editor cannot write the scene (" ++ what ++ ")", .{});
        return false;
    };
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, ck.gbefore.?)) {
        ck.fail(what ++ ": the scene text changed ({d} bytes, was {d})", .{ text.len, ck.gbefore.?.len });
        return false;
    }
    if (e.doc.dirty != ck.gdirty) {
        ck.fail(what ++ ": the dirty mark changed", .{});
        return false;
    }
    return true;
}

fn graphOpen(ck: *Check, e: *Editor) void {
    const d = &e.doc;
    ck.gundo_base = d.undo_stack.items.len;
    // zlinter-disable-next-line no_literal_args - setField takes the field's own value, and this field is a bool
    d.setField(ck.gsid, "AnimGraph", "logic.started", true) catch |err| return ck.fail("cannot set a saved graph state: {s}", .{@errorName(err)});
    d.setField(ck.gsid, "AnimGraph", "logic.ticks", @as(u32, 7)) catch |err| return ck.fail("cannot set the saved graph ticks: {s}", .{@errorName(err)});
    ck.gbefore = d.sceneBytes() catch return ck.fail("the editor cannot write the scene", .{});
    ck.gdirty = d.dirty;
    if (std.mem.eql(u8, ck.gbefore.?, ck.original.?)) return ck.fail("the saved graph state is not in the scene text", .{});
    d.select(ck.gsid);
    ig.c.igSetWindowFocusStr("Animation Graph");
    ck.markDraw(e);
    ck.phase = .graph_idle;
}

fn graphIdle(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    if (sh.live) return ck.fail("the panel is live in edit mode", .{});
    const s = &sh.snap;
    if (s.statePath().len == 0) return ck.fail("the panel shows no state path", .{});
    if (s.machine_n == 0 or !std.mem.startsWith(u8, s.statePath(), s.machines[0].state)) return ck.fail("the state path {s} does not start at the machine state", .{s.statePath()});
    if (s.weightSum() < 0.99) return ck.fail("the clip weights add up to {d:.2}", .{s.weightSum()});
    for (s.clips[0..s.clip_n]) |cl| if (!std.math.isFinite(cl.weight)) return ck.fail("a clip weight is not a number", .{});
    if (s.param_n == 0) return ck.fail("the panel shows no parameters", .{});
    for (s.params[0..s.param_n]) |p| if (p.name.len == 0 or !std.math.isFinite(p.value)) return ck.fail("a parameter row is empty or not a number", .{});
    if (sh.overridden != 0 or sh.time != 0) return ck.fail("a fresh preview has parameters or a time set", .{});
    if (!ck.sameAsBefore(e, "after the panel opened")) return;
    ck.gseeks = sh.seeks;
    ck.gmark = e.anim_debug.drawNo();
    ck.phase = .graph_still;
}

fn graphStill(ck: *Check, e: *Editor) void {
    if (e.anim_debug.drawNo() < ck.gmark + 5) return;
    const sh = e.anim_debug.shown() orelse return ck.fail("the panel stopped drawing", .{});
    if (sh.seeks != ck.gseeks) return ck.fail("the preview replayed {d} times in 5 frames with nothing changed", .{sh.seeks - ck.gseeks});
    if (!ck.sameAsBefore(e, "after idle frames")) return;
    const s = &sh.snap;
    ck.gparam_index = s.param_n;
    for (s.params[0..s.param_n], 0..) |p, i| if (p.kind == .float) {
        ck.gparam_index = i;
        break;
    };
    if (ck.gparam_index == s.param_n) return ck.fail("the graph has no float parameter", .{});
    ck.gparam_value = s.params[ck.gparam_index].value;
    for (s.clips[0..s.clip_n], 0..) |cl, i| ck.gweights[i] = cl.weight;
    e.anim_debug.setPreviewParam(ck.gparam_index, 5.4);
    e.anim_debug.setPreviewTime(1.0);
    ck.markDraw(e);
    ck.phase = .graph_scrub;
}

fn graphScrub(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    const s = &sh.snap;
    if (sh.overridden != 1) return ck.fail("{d} preview parameters are set, want 1", .{sh.overridden});
    if (sh.time != 1.0) return ck.fail("the preview is at {d} s, want 1", .{sh.time});
    if (s.params[ck.gparam_index].value != 5.4) return ck.fail("the parameter shows {d}, want 5.4", .{s.params[ck.gparam_index].value});
    if (s.ticks < 60 or s.ticks > 62) return ck.fail("the preview ticked {d} times in one second, want about 60", .{s.ticks});
    if (sh.seeks == ck.gseeks) return ck.fail("the preview did not replay after a change", .{});
    var moved: f32 = 0;
    for (s.clips[0..s.clip_n], 0..) |cl, i| moved = @max(moved, @abs(cl.weight - ck.gweights[i]));
    if (moved < 0.1) return ck.fail("the clip weights did not change with the parameter", .{});
    if (!ck.sameAsBefore(e, "after setting a preview parameter")) return;
    e.anim_debug.clearPreviewParams();
    ck.markDraw(e);
    ck.phase = .graph_reset;
}

fn graphReset(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    if (sh.overridden != 0) return ck.fail("{d} preview parameters are still set after a reset", .{sh.overridden});
    if (sh.snap.params[ck.gparam_index].value != ck.gparam_value) return ck.fail("the parameter shows {d} after a reset, want {d}", .{ sh.snap.params[ck.gparam_index].value, ck.gparam_value });
    if (!ck.sameAsBefore(e, "after resetting the preview parameters")) return;
    e.anim_debug.setPreviewParam(ck.gparam_index, 5.4);
    e.anim_debug.setPreviewParam(graph.max_params - 1, 1);
    e.doc.setField(ck.gsid, "AnimGraph", "asset", swapped_asset) catch |err| return ck.fail("cannot change the graph asset: {s}", .{@errorName(err)});
    ck.markDraw(e);
    ck.phase = .graph_swap;
}

fn graphSwap(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    const s = &sh.snap;
    if (s.param_n != 1 or !std.mem.eql(u8, s.params[0].name, "jump")) return ck.fail("the panel shows {d} parameters after the asset changed, want jump alone", .{s.param_n});
    if (sh.overridden != 0) return ck.fail("{d} preview parameters outlived the asset change", .{sh.overridden});
    if (s.params[0].value != 0) return ck.fail("the trigger shows {d} after the asset changed", .{s.params[0].value});
    if (!std.mem.eql(u8, s.statePath(), "idle")) return ck.fail("the state path is {s}, want idle", .{s.statePath()});
    log.expectErr(.{ .contains = missing_asset });
    e.doc.setField(ck.gsid, "AnimGraph", "asset", missing_asset) catch |err| return ck.fail("cannot change the graph asset: {s}", .{@errorName(err)});
    ck.phase = .graph_bad;
}

fn graphBad(ck: *Check, e: *Editor) void {
    const msg = e.anim_debug.problem();
    if (msg.len == 0) return;
    if (!log.endExpectedErr()) return ck.fail("the panel shows '{s}' but the loader printed no error for {s}", .{ msg, missing_asset });
    if (std.mem.find(u8, msg, "file not found") == null) return ck.fail("the panel says '{s}' for a graph file that is missing, want file not found", .{msg});
    if (std.mem.find(u8, msg, missing_asset) == null) return ck.fail("the panel says '{s}' for a graph that does not load, want the asset path", .{msg});
    if (std.mem.find(u8, msg, "idle_only") != null) return ck.fail("the panel shows the error of another asset: {s}", .{msg});
    ck.phase = .graph_back;
}

fn graphBack(ck: *Check, e: *Editor) void {
    if (!ck.gundone) {
        for (0..2) |_| e.doc.undo() catch |err| return ck.fail("cannot undo the asset change: {s}", .{@errorName(err)});
        ck.gundone = true;
        ck.markDraw(e);
        return;
    }
    const sh = ck.freshShown(e) orelse return;
    if (sh.snap.param_n < 2 or !std.mem.eql(u8, sh.snap.params[0].name, "speed")) return ck.fail("the panel shows {d} parameters after undoing the asset change", .{sh.snap.param_n});
    if (!ck.sameAsBefore(e, "after undoing the asset change")) return;
    while (e.doc.undo_stack.items.len > ck.gundo_base) e.doc.undo() catch return ck.fail("cannot undo the graph edits", .{});
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
    ck.sameAsFile(e, "the scene after undoing the graph edits") orelse return;
    e.doc.play() catch |err| return ck.fail("cannot play: {s}", .{@errorName(err)});
    ck.markDraw(e);
    ck.phase = .graph_play;
}

fn graphPlay(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    if (!sh.live) return ck.fail("the panel is not live while the game plays", .{});
    if (sh.snap.ticks < 5) return;
    const ent = e.doc.entity(ck.gsid) orelse return ck.fail("the entity is gone in Play", .{});
    const g = e.doc.world().get(graph.AnimGraph, ent) orelse return ck.fail("the entity lost its graph in Play", .{});
    if (sh.snap.ticks > g.logic.ticks) return ck.fail("the panel shows tick {d}, the game is at {d}", .{ sh.snap.ticks, g.logic.ticks });
    if (sh.snap.statePath().len == 0 or sh.overridden != 0) return ck.fail("the live panel shows no state or a preview parameter", .{});
    e.doc.setPaused(.{ .paused = true });
    ck.markDraw(e);
    ck.phase = .graph_pause;
}

fn graphPause(ck: *Check, e: *Editor) void {
    if (e.anim_debug.drawNo() < ck.gmark + 2) return;
    const sh = e.anim_debug.shown() orelse return ck.fail("the panel stopped drawing", .{});
    if (!sh.live) return ck.fail("the panel left live mode when paused", .{});
    if (ck.gticks == 0) {
        ck.gticks = sh.snap.ticks;
        ck.gmark = e.anim_debug.drawNo();
        return;
    }
    if (e.anim_debug.drawNo() < ck.gmark + 4) return;
    if (sh.snap.ticks != ck.gticks) return ck.fail("the paused game ticked from {d} to {d}", .{ ck.gticks, sh.snap.ticks });
    e.doc.stop();
    ck.markDraw(e);
    ck.phase = .graph_stop;
}

fn graphStop(ck: *Check, e: *Editor) void {
    const sh = ck.freshShown(e) orelse return;
    if (sh.live) return ck.fail("the panel is still live after Stop", .{});
    if (sh.overridden != 0 or sh.time != 0) return ck.fail("the preview kept a parameter or a time after Stop", .{});
    if (sh.snap.ticks > 1) return ck.fail("the preview shows tick {d} after Stop, want the saved state", .{sh.snap.ticks});
    ck.sameAsFile(e, "the scene after Play and Stop") orelse return;
    ck.graph_checked = true;
    ck.phase = .node_open;
}

const node_png = "animgraph.png";
const node_rest_seconds: f32 = 0.5;
const node_jump_ticks: u32 = 3;

const NodeState = struct { active: u32, next: u32, transition: ?usize, ticks: u32 };

const NodeCase = struct { rest: []const u8, param: []const u8, next: []const u8 };
const node_case_3d: NodeCase = .{ .rest = "ground", .param = "jump", .next = "jump_start" };
const node_case_2d: NodeCase = .{ .rest = "idle", .param = "speed", .next = "walk" };

fn nodeCase(ck: *Check, e: *Editor) NodeCase {
    const ent = e.doc.entity(ck.gsid) orelse return node_case_3d;
    return if (e.doc.world().get(skel2d.Skeleton2D, ent) != null) node_case_2d else node_case_3d;
}

fn stepReference(sim: *graph.AnimGraph, cg: *const graph.Compiled, binding: *const graph.Binding, ticks: u32, param: ?[]const u8) void {
    sim.rt = .{};
    sim.view = .{};
    graph.bindTo(sim, cg);
    if (param) |name| for (cg.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) anim_debug.setParam(sim, cg, i, 1);
    for (0..ticks) |_| (sim).step(cg, binding, anim_debug.tick_seconds);
}

fn nodeReference(ck: *Check, e: *Editor, ticks: u32, param: ?[]const u8) ?NodeState {
    const w = e.doc.world();
    const ent = e.doc.entity(ck.gsid) orelse return null;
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

fn nodeOpen(ck: *Check, e: *Editor) void {
    const ent = e.doc.entity(ck.gsid) orelse return ck.fail("the entity with the graph is gone", .{});
    const g = e.doc.world().get(graph.AnimGraph, ent) orelse return ck.fail("the entity has no graph", .{});
    e.doc.select(ck.gsid);
    e.anim_editor.open(g.asset);
    e.anim_editor.setPreviewTime(node_rest_seconds);
    ig.c.igSetWindowFocusStr("Animation Graph Editor");
    ck.nmark = e.anim_editor.shown.draws;
    ck.phase = .node_rest;
}

fn nodeMatches(ck: *Check, e: *Editor, ticks: u32, param: ?[]const u8) bool {
    const sh = e.anim_editor.shown;
    if (sh.live or !sh.running) {
        ck.fail("the graph editor shows no preview in edit mode", .{});
        return false;
    }
    if (sh.errors != 0 or sh.problems != 0) {
        ck.fail("the graph editor reports {d} problems for the example graph", .{sh.problems});
        return false;
    }
    const want = ck.nodeReference(e, ticks, param) orelse {
        ck.fail("the entity's own graph cannot be stepped for the comparison", .{});
        return false;
    };
    if (sh.ticks != want.ticks or sh.active != want.active or sh.next != want.next or !std.meta.eql(sh.transition, want.transition)) {
        ck.fail("at tick {d} the graph editor shows state {d} going to {d}, the entity's graph is in state {d} going to {d}", .{ sh.ticks, sh.active, sh.next, want.active, want.next });
        return false;
    }
    return true;
}

fn nodeRest(ck: *Check, e: *Editor) void {
    if (e.anim_editor.shown.draws < ck.nmark + 3) return;
    const ticks: u32 = @intFromFloat(node_rest_seconds / anim_debug.tick_seconds + 0.5);
    if (!ck.nodeMatches(e, ticks, null)) return;
    const case = ck.nodeCase(e);
    const ground = nodeStateNamed(e, case.rest);
    if (ground == 0 or e.anim_editor.shown.active != ground or e.anim_editor.shown.next != 0) return ck.fail("at rest the graph editor shows state {d}, want '{s}' ({d})", .{ e.anim_editor.shown.active, case.rest, ground });
    if (e.anim_editor.rect("canvas") == null or e.anim_editor.rect("add_state") == null) return ck.fail("the graph editor drew no canvas", .{});
    var key: [24]u8 = undefined;
    if (e.anim_editor.rect(std.mem.print(&key, "node:{d}", .{ground}) catch "") == null) return ck.fail("the graph editor drew no box for the state '{s}'", .{case.rest});
    ck.sameAsFile(e, "the scene after the graph editor opened") orelse return;
    e.anim_editor.setPreviewParam(case.param, 1);
    e.anim_editor.setPreviewTime(@as(f32, @floatFromInt(node_jump_ticks)) * anim_debug.tick_seconds);
    ck.nmark = e.anim_editor.shown.draws;
    ck.phase = .node_jump;
}

fn nodeJump(ck: *Check, e: *Editor) void {
    if (e.anim_editor.shown.draws < ck.nmark + 3) return;
    const case = ck.nodeCase(e);
    if (!ck.nodeMatches(e, node_jump_ticks, case.param)) return;
    const sh = e.anim_editor.shown;
    if (sh.active != nodeStateNamed(e, case.rest) or sh.next != nodeStateNamed(e, case.next) or sh.transition == null) return ck.fail("{d} ticks after '{s}' is set the graph editor shows state {d} going to {d}, want '{s}' going to '{s}'", .{ node_jump_ticks, case.param, sh.active, sh.next, case.rest, case.next });
    if (!(sh.progress > 0 and sh.progress < 1)) return ck.fail("the transition shows as {d:.2} done, want a part of it", .{sh.progress});
    if (!e.anim_editor.float) {
        e.anim_editor.float = true;
        e.anim_editor.sel = .{ .node = sh.active };
        e.anim_editor.fit = true;
        ck.nmark = e.anim_editor.shown.draws;
        return;
    }
    e.gx.requestScreenshot(ck.shotPath(node_png));
    ck.phase = .node_picture;
}

fn nodePicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    const img = gfx.readImageFile(ck.shotPath(node_png)) orelse return ck.fail("the picture {s} was not written", .{node_png});
    defer img.deinit();
    e.anim_editor.clearPreviewParams();
    e.anim_editor.setPreviewTime(0);
    e.anim_editor.float = false;
    if (AnimEditor.Edit.open(&e.doc, e.anim_editor.openPath())) |ed| {
        if (ed.dirty()) return ck.fail("the graph file is marked unsaved though nothing was edited", .{});
    } else |_| return ck.fail("the graph file is not open", .{});
    e.doc.play() catch |err| return ck.fail("cannot play: {s}", .{@errorName(err)});
    ck.nmark = e.anim_editor.shown.draws;
    ck.phase = .node_live;
}

fn nodeLive(ck: *Check, e: *Editor) void {
    if (e.anim_editor.shown.draws < ck.nmark + 3) return;
    const sh = e.anim_editor.shown;
    if (!sh.running or sh.ticks < 5) return;
    if (!sh.live) return ck.fail("the graph editor is not live while the game plays", .{});
    if (sh.active != nodeStateNamed(e, ck.nodeCase(e).rest)) return ck.fail("the running game shows state {d} in the graph editor, want '{s}'", .{ sh.active, ck.nodeCase(e).rest });
    e.doc.stop();
    ck.sameAsFile(e, "the scene after the graph editor's Play and Stop") orelse return;
    ck.node_checked = true;
    ck.afterModels(afterGraph);
}

fn afterModels(ck: *Check, then: *const fn (ck: *Check, e: *Editor) void) void {
    ck.models_since = ck.frames;
    ck.modelsThen = then;
    ck.phase = .models;
}

fn models(ck: *Check, e: *Editor) void {
    if (ck.frames < ck.models_since + 2) return;
    if (comptime profile.has3d) {
        if (scene3.modelsPending(&e.doc, e.items.items)) return;
    }
    ck.modelsThen(ck, e);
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

fn ikEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d or !debug.compiled) return null;
    const w = e.doc.world();
    next: for (e.items.items) |it| {
        if (w.get(render3d_anim.Animator3D, it.e) == null or w.get(ik.IkRig, it.e) != null) continue;
        const asset = scene3.modelOf(w, it.e) orelse continue;
        for (ik_joints) |name| if (asset.model.jointIndex(name) == null) continue :next;
        return it.sid;
    }
    return null;
}

fn afterGraph(ck: *Check, e: *Editor) void {
    if (ikEntity(e)) |sid| {
        ck.isid = sid;
        ck.phase = .ik_open;
        return;
    }
    ck.afterIk(e);
}

fn ikOpen(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    const d = &e.doc;
    const ent = d.entity(ck.isid) orelse return ck.fail("the character is gone", .{});
    ck.iundo_base = d.undo_stack.items.len;
    d.setTransform3D(.{ .sid = ck.isid, .t = .{ .pos = .{ .x = 0.7, .y = 0, .z = -0.5 }, .rot = m3.Quat.axisAngle(m3.Vec3.up, 0.6) }, .label = "Move" }) catch |err| return ck.fail("cannot move the character: {s}", .{@errorName(err)});
    d.addComponent(.{ .ids = &.{ck.isid}, .comp = "IkRig" }) catch |err| return ck.fail("cannot add an IkRig: {s}", .{@errorName(err)});
    const rig: ik.IkRig = .{ .constraints = .init(&.{
        .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l", .ray_up = ik_ray_up },
        .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r", .ray_up = ik_ray_up },
        .{ .kind = .look_at, .joints = .init(&.{ "spine_03", "neck_01", "Head" }), .target = ent, .target_pos = ik_look_at },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target = ent, .target_pos = ik_reach, .use_pole = true, .pole = ent, .pole_pos = ik_pole },
    }) };
    d.setField(ck.isid, "IkRig", "", rig) catch |err| return ck.fail("cannot set the IkRig: {s}", .{@errorName(err)});
    d.select(null);
    e.view3d.cam_move.cancel();
    e.view3d.cam = .{ .eye = .{ .x = 0.7, .y = 1.3, .z = 3.3 }, .yaw = 0, .pitch = -0.08, .dist = 3.8 };
    ig.c.igSetWindowFocusStr("Scene");
    ck.iwait = ck.frames;
    ck.phase = .ik_off;
}

fn ikOff(ck: *Check, e: *Editor) void {
    if (ck.frames < ck.iwait + ik_settle_frames) return;
    if (!e.viewport.scene.visible) return ck.fail("the Scene view is hidden", .{});
    e.gx.requestScreenshot(ck.shotPath(ik_off_png));
    ck.phase = .ik_off_picture;
}

fn ikOffPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    ck.ioff = gfx.readImageFile(ck.shotPath(ik_off_png)) orelse return ck.fail("the picture {s} was not written", .{ik_off_png});
    e.doc.select(ck.isid);
    ck.iwait = ck.frames;
    ck.phase = .ik_on;
}

fn ikOn(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    if (ck.frames < ck.iwait + ik_settle_frames) return;
    const w = e.doc.world();
    const ent = e.doc.entity(ck.isid) orelse return ck.fail("the character is gone", .{});
    const g = transform.computeWorld3D(w, ent) orelse return ck.fail("the character has no transform", .{});
    const foot_l = attach.jointWorldLogic(w, ent, "foot_l") orelse return ck.fail("the left foot has no pose", .{});
    const foot_r = attach.jointWorldLogic(w, ent, "foot_r") orelse return ck.fail("the right foot has no pose", .{});
    const points = [ik_marks.len]m3.Vec3{
        (transform.Transform3D{ .pos = ik_look_at }).under(g).pos,
        (transform.Transform3D{ .pos = ik_reach }).under(g).pos,
        (transform.Transform3D{ .pos = ik_pole }).under(g).pos,
        foot_l.pos.add(m3.Vec3.up.scale(ik_ray_up)),
        foot_r.pos.add(m3.Vec3.up.scale(ik_ray_up)),
    };
    for (&ck.imarks, points) |*mk, p| {
        mk.at = e.view3d.screenPos(e, p) orelse return ck.fail("{s} is behind the camera", .{mk.name});
        const s = e.viewport.scene;
        if (mk.at.x < s.pos.x + 8 or mk.at.y < s.pos.y + 8 or mk.at.x > s.pos.x + s.size.x - 8 or mk.at.y > s.pos.y + s.size.y - 8) return ck.fail("{s} is outside the Scene view", .{mk.name});
    }
    e.gx.requestScreenshot(ck.shotPath(ik_on_png));
    ck.phase = .ik_on_picture;
}

fn ikOnPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    const off = ck.ioff orelse return;
    defer {
        off.deinit();
        ck.ioff = null;
    }
    const on = gfx.readImageFile(ck.shotPath(ik_on_png)) orelse return ck.fail("the picture {s} was not written", .{ik_on_png});
    defer on.deinit();
    for (ck.imarks) |mk| {
        const with = on.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = ik_radius_points, .scale = e.dpi(), .color = mk.color, .tolerance = ik_tolerance });
        const without = off.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = ik_radius_points, .scale = e.dpi(), .color = mk.color, .tolerance = ik_tolerance });
        if (with < ik_min_pixels) return ck.fail("{d} pixels of the overlay's colour at {s} ({d:.0}, {d:.0}) with the character selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, ik_min_pixels });
        if (without != 0) return ck.fail("{d} pixels of the overlay's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    while (e.doc.undo_stack.items.len > ck.iundo_base) e.doc.undo() catch return ck.fail("cannot undo the IkRig", .{});
    e.doc.list(&e.items) catch |err| @panic(@errorName(err));
    ck.sameAsFile(e, "the scene after undoing the IkRig") orelse return;
    ck.phase = .ik_undone;
}

fn ikUndone(ck: *Check, e: *Editor) void {
    ck.sameAsFile(e, "the scene a rendered frame after undoing the IkRig") orelse return;
    ck.ik_checked = true;
    ck.afterModels(afterIk);
}

const skel_off_png = "skel2d_off.png";
const skel_on_png = "skel2d_on.png";
const skel_settle_frames: u32 = 6;
const skel_clear_points: f32 = 9;
const skel_tolerance: i32 = 40;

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

fn boneEntity(e: *Editor) ?u32 {
    if (comptime !profile.has3d or !debug.compiled) return null;
    const w = e.doc.world();
    for (e.items.items) |it| {
        const asset = scene3.modelOf(w, it.e) orelse continue;
        if (asset.model.skeleton == null) continue;
        var pb: [1024]u8 = undefined;
        if (e.run_assets.files.size(render3d_retarget.pathOf(&pb, asset.model.path)) != null) return it.sid;
    }
    return null;
}

fn afterIk(ck: *Check, e: *Editor) void {
    if (boneEntity(e)) |sid| {
        ck.bsid = sid;
        ck.phase = .bone_open;
        return;
    }
    ck.afterBone(e);
}

fn boneOpen(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    const d = &e.doc;
    const ent = d.entity(ck.bsid) orelse return ck.fail("the character with the bone map is gone", .{});
    const g = transform.computeWorld3D(d.world(), ent) orelse return ck.fail("the character has no transform", .{});
    d.select(null);
    e.view3d.cam_move.cancel();
    e.view3d.cam = .{ .eye = g.pos.add(.{ .x = 0, .y = 1.0, .z = 3.4 }), .yaw = 0, .pitch = -0.04, .dist = 3.4 };
    ig.c.igSetWindowFocusStr("Bone Map");
    ck.bwait = ck.frames;
    ck.phase = .bone_off;
}

fn boneOff(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    if (ck.frames < ck.bwait + bone_settle_frames) return;
    if (!e.viewport.scene.visible) return ck.fail("the Scene view is hidden", .{});
    if (e.bonemap_editor.shown.draws == 0) return ck.fail("the Bone Map panel is not drawn", .{});
    if (e.bonemap_editor.shown.markers != 0) return ck.fail("the bone map overlay drew {d} markers with nothing selected", .{e.bonemap_editor.shown.markers});
    e.gx.requestScreenshot(ck.shotPath(bone_off_png));
    ck.phase = .bone_off_picture;
}

fn boneOffPicture(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    if (e.gx.screenshotPending()) return;
    ck.boff = gfx.readImageFile(ck.shotPath(bone_off_png)) orelse return ck.fail("the picture {s} was not written", .{bone_off_png});
    e.doc.select(ck.bsid);
    e.bonemap_editor.selectRole(ck.bmarks[0].role);
    e.bonemap_editor.setShowAll(.{ .on = true });
    ck.bwait = ck.frames;
    ck.phase = .bone_on;
}

fn boneOn(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    if (ck.frames < ck.bwait + bone_settle_frames) return;
    const d = &e.doc;
    const ent = d.entity(ck.bsid) orelse return ck.fail("the character with the bone map is gone", .{});
    const asset = scene3.modelOf(d.world(), ent) orelse return ck.fail("the character lost its model", .{});
    var pb: [1024]u8 = undefined;
    const path = render3d_retarget.pathOf(&pb, asset.model.path);
    if (!std.mem.eql(u8, e.bonemap_editor.openPath(), path)) return ck.fail("the Bone Map panel shows '{s}', the selected model's map is '{s}'", .{ e.bonemap_editor.openPath(), path });
    const ed = BonemapEditor.Edit.open(d, path) catch return ck.fail("the bone map {s} does not open in the editor", .{path});
    const on_disk = e.run_assets.files.read(path) orelse return ck.fail("the bone map {s} is not in the asset folder", .{path});
    defer fileio.alloc.free(on_disk);
    const text = ed.text() catch return ck.fail("the editor cannot write the bone map", .{});
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, on_disk)) return ck.fail("the bone map as the editor would save it differs from {s} ({d} bytes, want {d})", .{ path, text.len, on_disk.len });
    if (ed.dirty()) return ck.fail("the bone map is marked unsaved though nothing was edited", .{});
    if (e.bonemap_editor.problems().len != 0) return ck.fail("the panel lists {d} issues for {s}", .{ e.bonemap_editor.problems().len, path });
    if (e.bonemap_editor.shown.markers != e.bonemap_editor.shown.mapped or e.bonemap_editor.shown.mapped == 0) return ck.fail("the overlay drew {d} markers for {d} mapped roles", .{ e.bonemap_editor.shown.markers, e.bonemap_editor.shown.mapped });
    for (&ck.bmarks) |*mk| {
        const p = e.bonemap_editor.jointWorld(d, mk.role) orelse return ck.fail("{s} has no place in the world", .{mk.name});
        mk.at = e.view3d.screenPos(e, p) orelse return ck.fail("{s} is behind the camera", .{mk.name});
        const s = e.viewport.scene;
        if (mk.at.x < s.pos.x + 8 or mk.at.y < s.pos.y + 8 or mk.at.x > s.pos.x + s.size.x - 8 or mk.at.y > s.pos.y + s.size.y - 8) return ck.fail("{s} is outside the Scene view", .{mk.name});
    }
    e.gx.requestScreenshot(ck.shotPath(bone_on_png));
    ck.phase = .bone_on_picture;
}

fn boneOnPicture(ck: *Check, e: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return ck.finish();
    if (e.gx.screenshotPending()) return;
    const off = ck.boff orelse return;
    defer {
        off.deinit();
        ck.boff = null;
    }
    const on = gfx.readImageFile(ck.shotPath(bone_on_png)) orelse return ck.fail("the picture {s} was not written", .{bone_on_png});
    defer on.deinit();
    for (ck.bmarks) |mk| {
        const with = on.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = ik_radius_points, .scale = e.dpi(), .color = mk.color, .tolerance = ik_tolerance });
        const without = off.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = ik_radius_points, .scale = e.dpi(), .color = mk.color, .tolerance = ik_tolerance });
        if (with < ik_min_pixels) return ck.fail("{d} pixels of the marker's colour at {s} ({d:.0}, {d:.0}) with the character selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, ik_min_pixels });
        if (without != 0) return ck.fail("{d} pixels of the marker's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    e.bonemap_editor.selectRole(null);
    e.bonemap_editor.setShowAll(.{ .on = false });
    if (e.doc.anyDataDirty()) return ck.fail("a data file is marked unsaved after looking at the bone map", .{});
    ck.sameAsFile(e, "the scene after the bone map overlay") orelse return;
    ck.bone_checked = true;
    ck.afterBone(e);
}

fn afterBone(ck: *Check, e: *Editor) void {
    if (skelEntity(e)) |sid| {
        ck.ssid = sid;
        ck.phase = .skel_open;
        return;
    }
    ck.finish();
}

fn skelOpen(ck: *Check, e: *Editor) void {
    e.viewport.focusEntity(.{ .ed = e, .sid = ck.ssid, .fit = true });
    focus.finish(&e.viewport.cam, &e.viewport.cam_move);
    e.viewport.cam.zoom *= focus.margin;
    e.doc.select(null);
    ig.c.igSetWindowFocusStr("Skeleton 2D");
    ck.swait = ck.frames;
    ck.phase = .skel_off;
}

fn skelOff(ck: *Check, e: *Editor) void {
    if (ck.frames < ck.swait + skel_settle_frames) return;
    if (!e.viewport.scene.visible) return ck.fail("the Scene view is hidden", .{});
    if (e.skel2d_editor.shown.segments != 0) return ck.fail("the skeleton overlay drew {d} segments with nothing selected", .{e.skel2d_editor.shown.segments});
    e.gx.requestScreenshot(ck.shotPath(skel_off_png));
    ck.phase = .skel_off_picture;
}

fn skelOffPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    ck.soff = gfx.readImageFile(ck.shotPath(skel_off_png)) orelse return ck.fail("the picture {s} was not written", .{skel_off_png});
    e.doc.select(ck.ssid);
    ck.swait = ck.frames;
    ck.phase = .skel_on;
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

fn skelOn(ck: *Check, e: *Editor) void {
    if (ck.frames < ck.swait + skel_settle_frames) return;
    const d = &e.doc;
    const ent = d.entity(ck.ssid) orelse return ck.fail("the entity with the skeleton is gone", .{});
    const s = d.world().get(skel2d.Skeleton2D, ent) orelse return ck.fail("the entity lost its Skeleton2D", .{});
    if (!std.mem.eql(u8, e.skel2d_editor.openPath(), s.rig)) return ck.fail("the Skeleton 2D panel shows '{s}', the selected entity's rig is '{s}'", .{ e.skel2d_editor.openPath(), s.rig });
    const ed = Skel2dEditor.Edit.open(d, s.rig) catch return ck.fail("the rig {s} does not open in the editor", .{s.rig});
    const rig = ed.value() catch return ck.fail("the rig {s} has no value", .{s.rig});
    if (e.skel2d_editor.shown.bones != rig.bones.len or rig.bones.len == 0 or e.skel2d_editor.shown.problem) return ck.fail("the panel shows {d} bones of {d}, or a problem", .{ e.skel2d_editor.shown.bones, rig.bones.len });

    var pb: [1024]u8 = undefined;
    const rig_set = d.dataSetFor(s.rig) orelse return ck.fail("no data set owns {s}", .{s.rig});
    const file = d.dataPath(&pb, rig_set, s.rig) catch return ck.fail("the rig path is too long", .{});
    const on_disk = fileio.readFile(file) orelse return ck.fail("the rig is not at {s}: the editor would save it somewhere the game does not read", .{file});
    defer fileio.alloc.free(on_disk);
    const text = ed.text() catch return ck.fail("the editor cannot write the rig", .{});
    defer e.gpa.free(text);
    if (!std.mem.eql(u8, text, on_disk)) return ck.fail("the rig as the editor would save it differs from {s} ({d} bytes, want {d})", .{ file, text.len, on_disk.len });
    if (ed.dirty()) return ck.fail("the rig is marked unsaved though nothing was edited", .{});

    if (e.skel2d_editor.bone == null) {
        var best: f32 = 0;
        for (rig.bones, 0..) |b, i| if (b.tip.length() > best) {
            best = b.tip.length();
            e.skel2d_editor.bone = i;
        };
        ck.swait = ck.frames;
        return;
    }
    const bone = e.skel2d_editor.bone.?;
    const seg = e.skel2d_editor.boneWorld(d, bone) orelse return ck.fail("the selected bone has no place in the world", .{});
    ck.smarks[0].at = e.viewport.scene.toScreen(e.viewport.cam, seg[0].lerp(seg[1], 0.6));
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
            ck.smarks[1 + k].at = e.viewport.scene.toScreen(e.viewport.cam, at);
        }
    };
    for (found, ck.smarks[1..]) |clear, mk| if (clear < skel_clear_points) return ck.fail("no place for {s} is {d} points clear of the bones and of the other dots", .{ mk.name, skel_clear_points });
    for (ck.smarks) |mk| if (!skelInView(e, mk.at)) return ck.fail("{s} is outside the Scene view", .{mk.name});
    if (e.skel2d_editor.shown.segments == 0) return ck.fail("the skeleton overlay drew nothing for the selected entity", .{});
    e.gx.requestScreenshot(ck.shotPath(skel_on_png));
    ck.phase = .skel_on_picture;
}

fn skelOnPicture(ck: *Check, e: *Editor) void {
    if (e.gx.screenshotPending()) return;
    const off = ck.soff orelse return;
    defer {
        off.deinit();
        ck.soff = null;
    }
    const on = gfx.readImageFile(ck.shotPath(skel_on_png)) orelse return ck.fail("the picture {s} was not written", .{skel_on_png});
    defer on.deinit();
    const k = e.dpi();
    const dot: usize = @intFromFloat(Skel2dEditor.dot_points * k * Skel2dEditor.dot_points * k);
    for (ck.smarks, 0..) |mk, i| {
        const with = on.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = Skel2dEditor.dot_points, .scale = k, .color = mk.color, .tolerance = skel_tolerance });
        const without = off.texelsLike(.{ .at = .{ .x = mk.at.x, .y = mk.at.y }, .radius = Skel2dEditor.dot_points, .scale = k, .color = mk.color, .tolerance = skel_tolerance });
        const min: usize = if (i == 0) ik_min_pixels else dot;
        if (with < min) return ck.fail("{d} pixels of the overlay's colour at {s} ({d:.0}, {d:.0}) with the entity selected, want at least {d}", .{ with, mk.name, mk.at.x, mk.at.y, min });
        if (without != 0) return ck.fail("{d} pixels of the overlay's colour at {s} with nothing selected, want none", .{ without, mk.name });
    }
    e.skel2d_editor.bone = null;
    if (e.doc.anyDataDirty()) return ck.fail("a data file is marked unsaved after looking at the skeleton", .{});
    ck.sameAsFile(e, "the scene after the skeleton overlay") orelse return;
    ck.skel_checked = true;
    ck.finish();
}
