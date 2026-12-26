//! The scene view's camera and how it moves to something: a short eased pan that keeps the zoom, or a
//! pan and zoom that fit a rectangle. Nothing here knows ImGui, so the editor tests drive it.
const m = @import("../math.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const Rect = m.Rect;

pub const Camera = struct {
    center: Vec2 = .{},
    /// Logical points of the panel per world unit.
    zoom: f32 = 0.5,

    pub fn step(cam: *Camera, mv: *Move, dt: f32) void {
        if (!mv.active()) return;
        mv.t = @min(1, mv.t + dt / duration);
        cam.* = (mv.*).at();
    }
};

/// The zoom range of a fit.
pub const min_zoom: f32 = 0.05;
pub const max_zoom: f32 = 6;
/// A fit leaves this much room: the bounds take 1/margin of the view's width or height.
pub const margin: f32 = 1.3;
/// Anything smaller than this many world units across is framed as if it were this big.
pub const min_extent: f32 = 40;
/// Seconds a move takes.
pub const duration: f32 = 0.15;

/// A move of the camera in progress.
pub const Move = struct {
    from: Camera = .{},
    to: Camera = .{},
    /// 0 at the start, 1 when done.
    t: f32 = 1,

    pub fn active(mv: Move) bool {
        return mv.t < 1;
    }

    /// Stops where the camera is (the user took over).
    pub fn cancel(mv: *Move) void {
        mv.t = 1;
    }

    fn at(mv: Move) Camera {
        if (mv.t >= 1) return mv.to;
        const k = 1 - std.math.pow(f32, 1 - mv.t, 3);
        return .{
            .center = mv.from.center.lerp(mv.to.center, k),
            .zoom = mv.from.zoom * std.math.pow(f32, mv.to.zoom / mv.from.zoom, k),
        };
    }
};

/// The zoom at which `b` fits a view of `view` points with room around it, within the zoom range.
pub fn fitZoom(b: Rect, view: Vec2) f32 {
    const w = @max(b.size.x, min_extent) * margin;
    const h = @max(b.size.y, min_extent) * margin;
    return std.math.clamp(@min(view.x / w, view.y / h), min_zoom, max_zoom);
}

/// Starts a pan to `p` that keeps the current zoom.
pub fn centerOn(cam: Camera, mv: *Move, p: Vec2) void {
    mv.* = .{ .from = cam, .to = .{ .center = p, .zoom = cam.zoom }, .t = 0 };
}

/// Starts a pan and zoom that fit `b` in a view of `view` points.
pub fn fit(cam: Camera, mv: *Move, b: Rect, view: Vec2) void {
    mv.* = .{ .from = cam, .to = .{ .center = b.center(), .zoom = fitZoom(b, view) }, .t = 0 };
}

/// Jumps to the end of the move.
pub fn finish(cam: *Camera, mv: *Move) void {
    mv.t = 1;
    cam.* = mv.to;
}
