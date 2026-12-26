const debug = @import("../debug.zig");
const doc_mod = @import("doc.zig");
const steering = @import("../steering/steering.zig");

pub fn overlay(doc: *doc_mod.Doc) void {
    if (comptime !debug.compiled) return;
    const sid = doc.selected orelse return;
    const w = doc.world();
    const e = doc.entity(sid) orelse return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    steering.drawAgent(w, debug.of(w), e);
}
