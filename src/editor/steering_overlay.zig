const debug = @import("../debug.zig");
const doc_mod = @import("doc.zig");
const steering = @import("../steering/steering.zig");

pub fn overlay(doc: *doc_mod.Doc) void {
    if (comptime !debug.compiled) return;
    const sid = doc.primary() orelse return;
    const w = doc.world();
    const e = doc.entity(sid) orelse return;
    const d = debug.of(w);
    d.beginSceneView();
    defer d.endSceneView();
    steering.drawAgent(w, d, e);
}
