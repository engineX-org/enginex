const ig = @import("ig.zig");
const std = @import("std");
const widgets = @import("widgets.zig");
const c = ig.c;

const Editor = @import("Editor.zig");
const Unsaved = @This();

pub const Action = union(enum) { close_tab: usize, quit, restart };

const title = "Unsaved changes";

pending: ?Action = null,
opening: bool = false,
buttons: widgets.State = .{},

/// Returns true when `action` may run now. Returns false when it would drop unsaved edits: the
/// dialog opens and `draw` runs `action` after Save or Discard. Returns true at once when
/// `ed.unattended` is set, or for `.quit` when the app already requested quit.
pub fn proceed(u: *Unsaved, ed: *Editor, action: Action) bool {
    if (ed.unattended) return true;
    if (action == .quit) if (ed.app_run) |r| if (r.quit_requested) return true;
    const d = &ed.doc;
    const at_risk = switch (action) {
        .close_tab => |i| d.mode == .edit and i < d.tabCount() and d.tabDirty(i),
        .quit, .restart => any: {
            for (0..d.tabCount()) |i| if (d.tabDirty(i)) break :any true;
            break :any d.anyDataDirty();
        },
    };
    if (!at_risk) return true;
    u.pending = action;
    u.opening = true;
    return false;
}

/// Draws the dialog while an action waits and runs that action on Save or Discard. Call once
/// per frame, after `Tabs.applyRequests` and before any UI that reads the active tab, since
/// Save and close switch tabs.
pub fn draw(u: *Unsaved, ed: *Editor) void {
    u.buttons.begin();
    const action = u.pending orelse return;
    if (u.opening) {
        _ = c.igOpenPopup(title, 0);
        u.opening = false;
    }
    if (!c.igBeginPopupModal(title, null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        u.pending = null;
        return;
    }
    defer c.igEndPopup();
    switch (action) {
        .close_tab => |i| ig.textf("{s} has unsaved changes.", .{std.Io.Dir.path.basename(ed.doc.tabPath(i))}),
        .quit => c.igTextUnformatted("The editor has unsaved changes."),
        .restart => c.igTextUnformatted("The editor has unsaved changes, and it restarts after the build."),
    }
    const save = u.buttons.button("save", .{}, "Save");
    c.igSameLine();
    const discard = u.buttons.button("discard", .{}, "Discard");
    c.igSameLine();
    const cancel = u.buttons.button("cancel", .{}, "Cancel") or c.igIsKeyPressed(c.ImGuiKey_Escape);
    if (!save and !discard and !cancel) return;
    u.pending = null;
    c.igCloseCurrentPopup();
    if (cancel) return;
    if (save) {
        ed.doc.stop();
        for (0..ed.doc.tabCount()) |i| {
            const wanted = switch (action) {
                .close_tab => |t| i == t,
                .quit, .restart => true,
            };
            if (!wanted or !ed.doc.tabDirty(i)) continue;
            ed.tabs.switchTo(ed, i);
            ed.doc.save() catch |err| return ed.report("save", err);
        }
        ed.doc.saveAllData() catch |err| return ed.report("save", err);
    }
    switch (action) {
        .close_tab => |i| ed.tabs.close(ed, i),
        .quit => if (ed.app_run) |r| r.requestQuit(0),
        .restart => ed.restart.start(ed),
    }
}
