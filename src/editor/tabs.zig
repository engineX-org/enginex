//! Open files of the editor: the tab bar over the Scene view asks for changes, these functions make
//! them. Each tab keeps its camera; a file opened for the first time is framed.
const doc_mod = @import("doc.zig");
const focus = @import("focus.zig");
const profile = @import("../profile.zig");
const scene3 = @import("scene3.zig");
const state = @import("state.zig");
const std = @import("std");
const viewport = @import("viewport.zig");

const Editor = state.Editor;

fn rememberCamera(ed: *Editor, tab: usize) void {
    while (ed.tab_cams.items.len <= tab) ed.tab_cams.append(ed.gpa, null) catch return;
    ed.tab_cams.items[tab] = ed.cam;
    while (ed.tab_cams3.items.len <= tab) ed.tab_cams3.append(ed.gpa, null) catch return;
    ed.tab_cams3.items[tab] = if (ed.cam3_placed) ed.cam3 else null;
}

fn afterChange(ed: *Editor, from: usize) void {
    ed.tab_sync = true;
    ed.cam_move.cancel();
    rememberCamera(ed, from);
    const to = ed.doc.active_tab;
    // The new tab's entities are not listed yet: ask the document what kind of view it needs.
    ed.report("list", ed.doc.list(&ed.items));
    ed.is3d = profile.has3d and scene3.is3d(ed);
    ed.cam3_move.cancel();
    ed.cam3_placed = false;
    if (to < ed.tab_cams3.items.len) {
        if (ed.tab_cams3.items[to]) |cam| {
            ed.cam3 = cam;
            ed.cam3_placed = true;
        }
    }
    if (to < ed.tab_cams.items.len) {
        if (ed.tab_cams.items[to]) |cam| {
            ed.cam = cam;
            return;
        }
    }
    if (ed.is3d) {
        if (!ed.cam3_placed and ed.doc.selected != null) {
            ed.cam3_placed = true;
            ed.cam3 = @import("cam3.zig").firstView(null);
            viewport.focusEntity(.{ .ed = ed, .sid = ed.doc.selected.?, .fit = true });
            ed.cam3_move.finish(&ed.cam3);
        }
        return;
    }
    // First time here: a prefab tab shows its one instance, framed; a scene tab starts on what it holds.
    if (ed.doc.selected) |s| {
        viewport.focusEntity(.{ .ed = ed, .sid = s, .fit = true });
        focus.finish(&ed.cam, &ed.cam_move);
    } else ed.cam_placed = false;
}

/// Opens `path` in a tab, or switches to its tab.
pub fn open(ed: *Editor, path: []const u8) void {
    const from = ed.doc.active_tab;
    const idx = ed.doc.openTab(path) catch |err| return ed.report("open", err);
    if (idx != from) afterChange(ed, from);
}

/// Opens a new empty scene in a tab, framed like `open`.
pub fn newScene(ed: *Editor) void {
    const from = ed.doc.active_tab;
    _ = ed.doc.newScene() catch |err| return ed.report("new scene", err);
    if (ed.doc.active_tab != from) afterChange(ed, from);
}

/// Asks for `path` to open in a tab at the start of the next frame. A panel must use this and not
/// `open`: the tab change rebuilds the world and the entity list the panel is drawing from.
pub fn request(ed: *Editor, path: []const u8) void {
    if (path.len > ed.tab_open.len) return ed.report("open", error.BadPath);
    @memcpy(ed.tab_open[0..path.len], path);
    ed.tab_open_len = path.len;
}

pub fn requestNew(ed: *Editor) void {
    ed.tab_new = true;
}

pub fn switchTo(ed: *Editor, i: usize) void {
    const from = ed.doc.active_tab;
    ed.report("switch tab", ed.doc.switchTab(i));
    if (ed.doc.active_tab != from) afterChange(ed, from);
}

pub fn close(ed: *Editor, i: usize) void {
    const from = ed.doc.active_tab;
    ed.report("close tab", ed.doc.closeTab(i));
    if (i < ed.tab_cams.items.len) _ = ed.tab_cams.orderedRemove(i);
    if (i < ed.tab_cams3.items.len) _ = ed.tab_cams3.orderedRemove(i);
    if (ed.doc.active_tab != from or i == from) {
        ed.tab_sync = true;
        if (ed.doc.active_tab < ed.tab_cams.items.len) {
            if (ed.tab_cams.items[ed.doc.active_tab]) |cam| ed.cam = cam;
        }
    }
}

/// The changes the tab bar asked for during the last frame.
pub fn applyRequests(ed: *Editor) void {
    if (ed.tab_close) |i| {
        ed.tab_close = null;
        close(ed, i);
    }
    if (ed.tab_switch) |i| {
        ed.tab_switch = null;
        if (i < ed.doc.tabCount()) switchTo(ed, i);
    }
    if (ed.tab_open_len > 0) {
        var buf: [256]u8 = undefined;
        const n = ed.tab_open_len;
        @memcpy(buf[0..n], ed.tab_open[0..n]);
        ed.tab_open_len = 0;
        open(ed, buf[0..n]);
    }
    if (ed.tab_new) {
        ed.tab_new = false;
        newScene(ed);
    }
}
