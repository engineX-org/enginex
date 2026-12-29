const gizmo = @import("gizmo.zig");
const ig = @import("ig.zig");
const state = @import("state.zig");
const c = ig.c;

pub const axis_pt: f32 = 56;
pub const ring_pt: f32 = 48;
pub const grab_pt: f32 = 6;
pub const inner_pt: f32 = 12;
pub const centre_pt: f32 = 6;

pub const snap_rotate_deg: f32 = 15;
pub const snap_scale_step: f32 = 0.1;

const col_x = ig.col32(235, 80, 80, 255);
const col_y = ig.col32(90, 200, 90, 255);
const col_ring = ig.col32(90, 150, 255, 255);
const col_hot = ig.col32(255, 255, 255, 255);

/// The handles of tool `op` on the primary entity. `origin` is the entity's position in window points.
/// `rot` turns the axes, in radians: zero for the move tool, the entity's world angle for the scale tool.
pub const Layout = struct {
    op: gizmo.Op,
    origin: ig.ImVec2,
    rot: f32 = 0,

    fn along(l: Layout, grip: state.Grip, px: f32) ig.ImVec2 {
        const cs = @cos(l.rot);
        const sn = @sin(l.rot);
        return switch (grip) {
            .move_y, .scale_y => .{ .x = l.origin.x - sn * px, .y = l.origin.y + cs * px },
            .body, .move_x, .turn, .scale_x, .scale_both => .{ .x = l.origin.x + cs * px, .y = l.origin.y + sn * px },
        };
    }

    /// `mp` is in window points. Returns null when the pointer is on no handle.
    pub fn gripAt(l: Layout, mp: ig.ImVec2) ?state.Grip {
        const dx = mp.x - l.origin.x;
        const dy = mp.y - l.origin.y;
        if (l.op == .rotate) return if (@abs(@sqrt(dx * dx + dy * dy) - ring_pt) <= grab_pt) .turn else null;
        if (l.op == .scale and @abs(dx) <= centre_pt and @abs(dy) <= centre_pt) return .scale_both;
        const cs = @cos(l.rot);
        const sn = @sin(l.rot);
        const ax = dx * cs + dy * sn;
        const ay = -dx * sn + dy * cs;
        if (ax >= inner_pt and ax <= axis_pt + grab_pt and @abs(ay) <= grab_pt) return if (l.op == .scale) .scale_x else .move_x;
        if (ay >= inner_pt and ay <= axis_pt + grab_pt and @abs(ax) <= grab_pt) return if (l.op == .scale) .scale_y else .move_y;
        return null;
    }

    pub fn draw(l: Layout, dl: *c.ImDrawList, hot: ?state.Grip) void {
        if (l.op == .rotate) {
            c.ImDrawList_AddCircleEx(dl, l.origin, ring_pt, if (hot == .turn) col_hot else col_ring, 64, 2);
            c.ImDrawList_AddCircleFilled(dl, l.origin, 2.5, col_ring, 8);
            return;
        }
        const grips: [2]state.Grip = if (l.op == .scale) .{ .scale_x, .scale_y } else .{ .move_x, .move_y };
        for (grips, [2]u32{ col_x, col_y }) |grip, base| {
            const col = if (hot == grip) col_hot else base;
            const tip = l.along(grip, axis_pt);
            c.ImDrawList_AddLineEx(dl, l.along(grip, inner_pt), tip, col, 2);
            if (l.op == .scale) {
                c.ImDrawList_AddRectFilled(dl, ig.v2(tip.x - 4, tip.y - 4), ig.v2(tip.x + 4, tip.y + 4), col);
            } else {
                const back = l.along(grip, axis_pt - 10);
                const side = ig.v2((tip.y - back.y) * 0.45, (back.x - tip.x) * 0.45);
                c.ImDrawList_AddTriangleFilled(dl, tip, ig.v2(back.x + side.x, back.y + side.y), ig.v2(back.x - side.x, back.y - side.y), col);
            }
        }
        if (l.op == .scale) c.ImDrawList_AddRectFilled(dl, ig.v2(l.origin.x - centre_pt, l.origin.y - centre_pt), ig.v2(l.origin.x + centre_pt, l.origin.y + centre_pt), if (hot == .scale_both) col_hot else col_ring);
    }
};
