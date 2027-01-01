//! Open files of the editor: the tab bar over the Scene view asks for changes, these functions make
//! them. Each tab keeps its camera; a file opened for the first time is framed.
const cam3 = @import("cam3.zig");
const focus = @import("focus.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const scene3 = @import("scene3.zig");
const shortcuts = @import("shortcuts.zig");
const state = @import("state.zig");
const std = @import("std");
const c = ig.c;

const Editor = @import("Editor.zig");
const Tabs = @This();

/// Tab changes the tab bar asked for; they run at the start of the next frame.
want_switch: ?usize = null,
want_close: ?usize = null,
/// A file to open and a new scene to start, asked for from inside a panel (`request`).
want_open: [256]u8 = undefined,
want_open_len: usize = 0,
want_new: bool = false,
/// The active tab changed from outside the bar: the bar selects it once.
sync: bool = false,
/// Indexed by tab; null until the tab is left (cams3: or while its 3D camera is unplaced).
cams: std.ArrayList(?state.Camera) = .empty,
cams3: std.ArrayList(?cam3.Cam) = .empty,

pub fn deinit(t: *Tabs, gpa: std.mem.Allocator) void {
    t.cams.deinit(gpa);
    t.cams3.deinit(gpa);
}

fn rememberCamera(t: *Tabs, ed: *const Editor, tab: usize) void {
    while (t.cams.items.len <= tab) t.cams.append(ed.gpa, null) catch return;
    t.cams.items[tab] = ed.viewport.cam;
    while (t.cams3.items.len <= tab) t.cams3.append(ed.gpa, null) catch return;
    t.cams3.items[tab] = if (ed.view3d.cam_placed) ed.view3d.cam else null;
}

fn afterChange(t: *Tabs, ed: *Editor, from: usize) void {
    t.sync = true;
    ed.viewport.cam_move.cancel();
    t.rememberCamera(ed, from);
    const to = ed.doc.active_tab;
    // The new tab's entities are not listed yet: ask the document what kind of view it needs.
    ed.report("list", ed.doc.list(&ed.items));
    ed.is3d = profile.has3d and scene3.is3d(&ed.doc, ed.items.items);
    ed.view3d.cam_move.cancel();
    ed.view3d.cam_placed = false;
    if (to < t.cams3.items.len) {
        if (t.cams3.items[to]) |cam| {
            ed.view3d.cam = cam;
            ed.view3d.cam_placed = true;
        }
    }
    if (to < t.cams.items.len) {
        if (t.cams.items[to]) |cam| {
            ed.viewport.cam = cam;
            return;
        }
    }
    if (ed.is3d) {
        if (!ed.view3d.cam_placed and ed.doc.primary() != null) {
            ed.view3d.cam_placed = true;
            ed.view3d.cam = cam3.firstView(null);
            ed.viewport.focusEntity(.{ .ed = ed, .sid = ed.doc.primary().?, .fit = true });
            ed.view3d.cam_move.finish(&ed.view3d.cam);
        }
        return;
    }
    // First time here: a prefab tab shows its one instance, framed; a scene tab starts on what it holds.
    if (ed.doc.primary()) |s| {
        ed.viewport.focusEntity(.{ .ed = ed, .sid = s, .fit = true });
        focus.finish(&ed.viewport.cam, &ed.viewport.cam_move);
    } else ed.viewport.cam_placed = false;
}

/// Opens `path` in a tab, or switches to its tab.
pub fn open(t: *Tabs, ed: *Editor, path: []const u8) void {
    const from = ed.doc.active_tab;
    const idx = ed.doc.openTab(path) catch |err| return ed.report("open", err);
    ed.rememberScene(ed.doc.tabPath(idx));
    if (idx != from) t.afterChange(ed, from);
}

/// Opens a new empty scene in a tab, framed like `open`.
pub fn newScene(t: *Tabs, ed: *Editor) void {
    const from = ed.doc.active_tab;
    _ = ed.doc.newScene() catch |err| return ed.report("new scene", err);
    if (ed.doc.active_tab != from) t.afterChange(ed, from);
}

/// Asks for `path` to open in a tab at the start of the next frame. A panel must use this and not
/// `open`: the tab change rebuilds the world and the entity list the panel is drawing from.
pub fn request(t: *Tabs, ed: *Editor, path: []const u8) void {
    if (path.len > t.want_open.len) return ed.report("open", error.BadPath);
    @memcpy(t.want_open[0..path.len], path);
    t.want_open_len = path.len;
}

pub fn requestNew(t: *Tabs) void {
    t.want_new = true;
}

pub fn switchTo(t: *Tabs, ed: *Editor, i: usize) void {
    const from = ed.doc.active_tab;
    ed.report("switch tab", ed.doc.switchTab(i));
    if (ed.doc.active_tab != from) t.afterChange(ed, from);
}

pub fn close(t: *Tabs, ed: *Editor, i: usize) void {
    const from = ed.doc.active_tab;
    ed.report("close tab", ed.doc.closeTab(i));
    if (i < t.cams.items.len) _ = t.cams.orderedRemove(i);
    if (i < t.cams3.items.len) _ = t.cams3.orderedRemove(i);
    if (ed.doc.active_tab != from or i == from) {
        t.sync = true;
        if (ed.doc.active_tab < t.cams.items.len) {
            if (t.cams.items[ed.doc.active_tab]) |cam| ed.viewport.cam = cam;
        }
    }
}

pub fn applyRequests(t: *Tabs, ed: *Editor) void {
    if (t.want_close) |i| {
        t.want_close = null;
        if (ed.unsaved.proceed(ed, .{ .close_tab = i })) t.close(ed, i);
    }
    if (t.want_switch) |i| {
        t.want_switch = null;
        if (i < ed.doc.tabCount()) t.switchTo(ed, i);
    }
    if (t.want_open_len > 0) {
        var buf: [256]u8 = undefined;
        const n = t.want_open_len;
        @memcpy(buf[0..n], t.want_open[0..n]);
        t.want_open_len = 0;
        t.open(ed, buf[0..n]);
    }
    if (t.want_new) {
        t.want_new = false;
        t.newScene(ed);
    }
}

/// The tabs over the Scene view: one per open file. Clicking one switches to it (next frame), the
/// cross closes a prefab or scene tab.
pub fn bar(t: *Tabs, ed: *Editor) void {
    const doc = &ed.doc;
    if (!c.igBeginTabBar("##scene_tabs", c.ImGuiTabBarFlags_AutoSelectNewTabs | c.ImGuiTabBarFlags_FittingPolicyScroll)) return;
    defer c.igEndTabBar();
    const n = doc.tabCount();
    for (0..n) |i| {
        var lb: [200]u8 = undefined;
        const path = doc.tabPath(i);
        const label = ig.labelf(&lb, "{s}{s}###tab{d}", .{ std.Io.Dir.path.basename(path), if (doc.tabDirty(i) or (i == doc.active_tab and doc.graphUnsaved())) "*" else "", i });
        var keep_open = true;
        var flags: c.ImGuiTabItemFlags = 0;
        if (t.sync and i == doc.active_tab) flags |= c.ImGuiTabItemFlags_SetSelected;
        const close_flag = if (i == 0) null else &keep_open;
        if (c.igBeginTabItem(label.ptr, close_flag, flags)) {
            if (i != doc.active_tab and !t.sync) t.want_switch = i;
            c.igEndTabItem();
        }
        if (c.igIsItemHovered(0)) {
            var tb: [240]u8 = undefined;
            var sb: [32]u8 = undefined;
            const tip = if (doc.tabKind(i) == .prefab)
                ig.labelf(&tb, "{s}  (scene file: one instance, {s} writes the file)", .{ path, shortcuts.Shortcut.save.label(&sb) })
            else
                ig.labelf(&tb, "{s}", .{path});
            c.igSetTooltip(tip.ptr);
        }
        if (!keep_open) t.want_close = i;
    }
    t.sync = false;
}
