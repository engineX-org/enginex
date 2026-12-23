const std = @import("std");
const profile = @import("../profile.zig");
const debug = @import("../debug.zig");
const state = @import("state.zig");

const attach = if (profile.has3d) @import("../render3d/attach.zig") else struct {};

pub const axis_len: f32 = 0.12;
pub const marker_radius: f32 = 0.04;

pub fn overlay(ed: *state.Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return;
    const sid = ed.doc.selected orelse return;
    const e = ed.doc.entity(sid) orelse return;
    const w = ed.doc.world();
    if (w.get(attach.JointAttachment, e) == null) return;
    const jw = attach.jointWorld(w, e) orelse return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    const d = debug.of(w);
    const p = jw.pos;
    const s = jw.scale.x;
    d.sphere(p, marker_radius * s, .{ .depth_test = false, .color = .rgb(1, 0.85, 0.1) });
    d.line(p, p.add(jw.rot.rotate(.{ .x = axis_len * s })), .{ .depth_test = false, .color = .rgb(1, 0.2, 0.2) });
    d.line(p, p.add(jw.rot.rotate(.{ .y = axis_len * s })), .{ .depth_test = false, .color = .rgb(0.2, 1, 0.2) });
    d.line(p, p.add(jw.rot.rotate(.{ .z = axis_len * s })), .{ .depth_test = false, .color = .rgb(0.3, 0.5, 1) });
    if (w.get(@import("../transform.zig").GlobalTransform3D, e)) |g| {
        d.line(p, g.pos, .{ .depth_test = false, .color = .rgb(1, 0.85, 0.1) });
    }
}
