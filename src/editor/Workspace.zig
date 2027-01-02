//! What the editor keeps from one run on a project to the next: the open tabs in order, the active
//! tab, each tab's selection and Scene view cameras, the Hierarchy rows the user closed in each scene
//! file, the panels the user closed and the window the Game view shows the game in. `save` writes it to `file_name` below the source folder and
//! `restore` reads it. Dear ImGui's ini file holds the place of every panel, so this file does not.
const cam3 = @import("cam3.zig");
const fileio = @import("../fileio.zig");
const state = @import("state.zig");
const std = @import("std");

const Editor = @import("Editor.zig");
const Workspace = @This();

/// Below the source folder. `enginex init` lists the folder in the game's `.gitignore`.
pub const file_name = fileio.generated_dir ++ "/editor-session.zon";
pub const version = 1;
pub const save_seconds: f64 = 2;

const Cam2 = struct { center: [2]f32, zoom: f32 };
const Cam3 = struct { eye: [3]f32, yaw: f32, pitch: f32, dist: f32, speed: f32 };

const TabState = struct {
    path: []const u8,
    selection: []const u32 = &.{},
    cam2: ?Cam2 = null,
    cam3: ?Cam3 = null,
    preview_camera: ?u32 = null,
};

const Folded = struct { path: []const u8, closed: []const u32 };

const File = struct {
    version: u32,
    active: []const u8 = "",
    closed_panels: []const []const u8 = &.{},
    game_size: state.GameSize = .window,
    tabs: []const TabState = &.{},
    hierarchy: []const Folded = &.{},
};

path: ?[1024:0]u8 = null,
written: std.ArrayList(u8) = .empty,
since_save: f64 = 0,

pub fn deinit(ws: *Workspace, gpa: std.mem.Allocator) void {
    ws.written.deinit(gpa);
}

/// Keeps the session in `file_name` below `source_dir`. A path that does not fit leaves it off.
pub fn keepIn(ws: *Workspace, source_dir: []const u8) void {
    var buf: [1024:0]u8 = @splat(0);
    ws.path = if (fileio.pathIn(&buf, source_dir, file_name) != null) buf else null;
}

/// Writes the session when it differs from what the file holds.
pub fn save(ws: *Workspace, ed: *Editor) void {
    const path = ws.path orelse return;
    var arena_state = std.heap.ArenaAllocator.init(ed.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = &ed.doc;
    const tabs = arena.alloc(TabState, d.tabCount()) catch return ed.console.err("session: out of memory, not saved", .{});
    for (tabs, 0..) |*t, i| {
        const active = i == d.active_tab;
        const cam2d = if (active) ed.viewport.cam else if (i < ed.tabs.cams.items.len) ed.tabs.cams.items[i] else null;
        const placed3d: ?cam3.Cam = if (ed.view3d.cam_placed) ed.view3d.cam else null;
        const cam3d = if (active) placed3d else if (i < ed.tabs.cams3.items.len) ed.tabs.cams3.items[i] else null;
        t.* = .{
            .path = d.tabPath(i),
            .selection = d.tabSelection(i),
            .cam2 = if (cam2d) |cam| .{ .center = .{ cam.center.x, cam.center.y }, .zoom = cam.zoom } else null,
            .cam3 = if (cam3d) |cam| .{ .eye = .{ cam.eye.x, cam.eye.y, cam.eye.z }, .yaw = cam.yaw, .pitch = cam.pitch, .dist = cam.dist, .speed = cam.speed } else null,
            .preview_camera = if (active) ed.camera_preview.pick else if (i < ed.tabs.picks.items.len) ed.tabs.picks.items[i] else null,
        };
    }
    var closed: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(Editor.Panel)) |p| {
        if (!ed.panels.contains(p)) closed.append(arena, @tagName(p)) catch return ed.console.err("session: out of memory, not saved", .{});
    }
    var folded: std.ArrayList(Folded) = .empty;
    for (d.closed_rows.items) |rows| {
        var sids: std.ArrayList(u32) = .empty;
        const here = d.editable() and std.mem.eql(u8, rows.path, d.activePath());
        for (rows.sids.items) |sid| {
            if (here and d.entity(sid) == null) continue;
            sids.append(arena, sid) catch return ed.console.err("session: out of memory, not saved", .{});
        }
        std.mem.sort(u32, sids.items, {}, std.sort.asc(u32));
        if (sids.items.len > 0) folded.append(arena, .{ .path = rows.path, .closed = sids.items }) catch return ed.console.err("session: out of memory, not saved", .{});
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    const file: File = .{ .version = version, .active = d.activePath(), .closed_panels = closed.items, .game_size = ed.viewport.game_size, .tabs = tabs, .hierarchy = folded.items };
    std.zon.stringify.serialize(file, .{}, &out.writer) catch return ed.console.err("session: out of memory, not saved", .{});
    out.writer.writeByte('\n') catch return ed.console.err("session: out of memory, not saved", .{});
    const text = out.written();
    if (std.mem.eql(u8, text, ws.written.items)) return;
    const full = std.mem.sliceTo(&path, 0);
    fileio.makeParentDirs(full);
    if (!fileio.writeFile(full, text)) return ed.console.err("session: cannot write {s}", .{file_name});
    ws.written.clearRetainingCapacity();
    ws.written.appendSlice(ed.gpa, text) catch ws.written.clearRetainingCapacity();
}

/// Call once per frame with `dt` in seconds. Saves at most every `save_seconds`, and only when the
/// session changed, so a crash loses little.
pub fn autosave(ws: *Workspace, ed: *Editor, dt: f64) void {
    ws.since_save += dt;
    if (ws.since_save < save_seconds) return;
    ws.since_save = 0;
    ws.save(ed);
}

/// Opens the tabs of the saved session after the ones that are open, and gives each its selection and
/// cameras. Each scene file gets its closed Hierarchy rows back, whether a tab holds it or not. The Console names a tab whose file is gone and an entity that no longer exists, and both
/// are skipped. A file that does not parse is named there too and changes nothing.
pub fn restore(ws: *Workspace, ed: *Editor) void {
    const path = ws.path orelse return;
    const bytes = fileio.readFile(std.mem.sliceTo(&path, 0)) orelse return;
    defer fileio.alloc.free(bytes);
    var arena_state = std.heap.ArenaAllocator.init(ed.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source = arena.dupeSentinel(u8, bytes, 0) catch return ed.console.err("session: out of memory, not restored", .{});
    var zd: std.zon.parse.Diagnostics = undefined;
    const saved = std.zon.parse.fromSlice(File, .{ .gpa = ed.gpa, .arena = arena, .source = source, .diagnostics = &zd }) catch |err| switch (err) {
        error.OutOfMemory => return ed.console.err("session: out of memory, not restored", .{}),
        error.ParseZon => return ed.console.warn("session: {s} does not parse, so the editor opens without it", .{file_name}),
    };
    if (saved.version != version) return ed.console.warn("session: {s} has version {d}, this editor reads {d}, so the editor opens without it", .{ file_name, saved.version, version });
    const d = &ed.doc;
    for (saved.hierarchy) |rows| ed.report("session", d.setClosedRows(.{ .path = rows.path, .sids = rows.closed }));
    for (saved.tabs) |t| {
        var open = false;
        for (0..d.tabCount()) |i| open = open or std.mem.eql(u8, d.tabPath(i), t.path);
        if (!open) {
            const there = d.refs().prefabs.source.read(arena, t.path) != null;
            if (!there) {
                ed.console.warn("session: {s} is gone, so its tab is not restored", .{t.path});
                continue;
            }
        }
        ed.tabs.open(ed, t.path);
        if (!std.mem.eql(u8, d.activePath(), t.path)) continue;
        var kept: std.ArrayList(u32) = .empty;
        for (t.selection) |sid| {
            if (d.entity(sid) == null) {
                ed.console.warn("session: {s} has no entity #{d} any more, so it is not selected", .{ t.path, sid });
                continue;
            }
            kept.append(arena, sid) catch return ed.console.err("session: out of memory, not restored", .{});
        }
        ed.report("select", d.selectMany(.{ .ids = kept.items }));
        ed.camera_preview.pick = t.preview_camera;
        if (t.cam2) |cam| if (cam.zoom > 0) {
            ed.viewport.cam_move.cancel();
            ed.viewport.cam = .{ .center = .{ .x = cam.center[0], .y = cam.center[1] }, .zoom = cam.zoom };
            ed.viewport.cam_placed = true;
        };
        if (t.cam3) |cam| if (cam.dist > 0) {
            ed.view3d.cam_move.cancel();
            ed.view3d.focus_wait = null;
            ed.view3d.cam.eye = .{ .x = cam.eye[0], .y = cam.eye[1], .z = cam.eye[2] };
            ed.view3d.cam.yaw = cam.yaw;
            ed.view3d.cam.pitch = cam.pitch;
            ed.view3d.cam.dist = cam.dist;
            ed.view3d.cam.speed = std.math.clamp(cam.speed, cam3.min_speed, cam3.max_speed);
            ed.view3d.cam_placed = true;
        };
    }
    for (0..d.tabCount()) |i| {
        if (std.mem.eql(u8, d.tabPath(i), saved.active)) ed.tabs.switchTo(ed, i);
    }
    ed.panels = .full;
    for (saved.closed_panels) |name| {
        if (std.meta.stringToEnum(Editor.Panel, name)) |p| ed.panels.remove(p);
    }
    ed.viewport.game_size = saved.game_size;
}
