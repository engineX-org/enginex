const debug = @import("../debug.zig");
const steering = @import("../steering/steering.zig");
const state = @import("state.zig");

const Editor = state.Editor;

pub fn overlay(ed: *Editor) void {
    if (comptime !debug.compiled) return;
    const sid = ed.doc.selected orelse return;
    const w = ed.doc.world();
    const e = ed.doc.entity(sid) orelse return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    steering.drawAgent(w, debug.of(w), e);
}
