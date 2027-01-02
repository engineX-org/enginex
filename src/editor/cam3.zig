//! The editor camera of the 3D Scene view: a free camera that flies, looks, orbits a pivot, pans and
//! dollies, and moves to a box with a short eased move. It is editor state only, never saved into a
//! scene. Nothing here knows ImGui, so the editor tests drive it.
const cam3d = @import("../camera3d.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;

/// Seconds a move to a box or point takes (the 2D view's, `focus.duration`).
pub const move_seconds: f32 = 0.15;
/// A fit leaves this much room around the bounds.
pub const fit_margin: f32 = 1.2;
/// Anything smaller than this radius is framed as if it had it.
pub const min_radius: f32 = 0.5;
pub const min_speed: f32 = 0.05;
pub const max_speed: f32 = 500;
/// Radians per pixel of mouse look and orbit.
pub const look_sensitivity: f32 = 0.0035;
/// Shift multiplies the fly speed by this much.
pub const fast_factor: f32 = 3;
pub const min_dist: f32 = 0.05;
/// First open: how the scene is seen.
pub const start_yaw: f32 = 0.5;
pub const start_pitch: f32 = -0.45;

pub const Cam = struct {
    eye: Vec3 = .{ .x = 0, .y = 6, .z = 12 },
    /// Radians about +y; 0 looks along -z.
    yaw: f32 = 0,
    /// Radians above the horizon; negative looks down.
    pitch: f32 = -0.4,
    /// Distance from the eye to the point the camera orbits, along the view direction.
    dist: f32 = 12,
    fov: f32 = 1.0471976,
    /// The near plane while the camera draws `far` deep.
    near: f32 = 0.1,
    /// How far the camera draws at least (see `view3d`).
    far: f32 = 600,
    /// The distance from the eye to the far side of the scene, which the view sets each frame. The camera
    /// draws at least this far.
    reach: f32 = 0,
    /// Fly speed in metres per second.
    speed: f32 = 6,

    pub fn rot(c: Cam) Quat {
        return Quat.axisAngle(Vec3.up, c.yaw).mul(Quat.axisAngle(Vec3.right, c.pitch));
    }

    pub fn forward(c: Cam) Vec3 {
        return c.rot().rotate(Vec3.forward);
    }

    pub fn right(c: Cam) Vec3 {
        return c.rot().rotate(Vec3.right);
    }

    pub fn up(c: Cam) Vec3 {
        return c.rot().rotate(Vec3.up);
    }

    pub fn pivot(c: Cam) Vec3 {
        return c.eye.add(c.forward().scale(c.dist));
    }

    /// What the renderer draws from. The far plane is `far` or `reach`, whichever is further, and the near
    /// plane moves out in the same proportion.
    pub fn view3d(c: Cam) cam3d.View3D {
        const deep = @max(c.far, c.reach);
        return .{ .pos = c.eye, .rot = c.rot(), .fov = c.fov, .near = c.near * deep / c.far, .far = deep };
    }

    pub fn viewMatrix(c: Cam) Mat4 {
        return c.view3d().viewMatrix();
    }

    pub fn projection(c: Cam, aspect: f32) Mat4 {
        return c.view3d().projection(aspect);
    }

    /// Mouse look: the eye stays, the view turns.
    pub fn look(c: *Cam, dx: f32, dy: f32) void {
        c.yaw -= dx * look_sensitivity;
        c.pitch = std.math.clamp(c.pitch - dy * look_sensitivity, -1.55, 1.55);
    }

    /// Alt + drag: the eye circles the pivot.
    pub fn orbit(c: *Cam, dx: f32, dy: f32) void {
        const p = c.pivot();
        c.look(dx, dy);
        c.eye = p.sub(c.forward().scale(c.dist));
    }

    /// Middle drag: slides the eye in the view plane so that the point under the cursor follows it;
    /// `dx`, `dy` in pixels of a view `h` pixels tall.
    pub fn pan(c: *Cam, dx: f32, dy: f32, h: f32) void {
        const per_px = 2 * c.dist * @tan(c.fov * 0.5) / @max(h, 1);
        c.eye = c.eye.sub(c.right().scale(dx * per_px)).add(c.up().scale(dy * per_px));
    }

    /// Wheel: moves toward `dir` (the ray under the cursor) by a tenth of the distance per notch.
    pub fn dolly(c: *Cam, dir: Vec3, notches: f32) void {
        const step = c.dist * 0.1 * notches;
        c.eye = c.eye.add(dir.scale(step));
        c.dist = @max(min_dist, c.dist - step * dir.dot(c.forward()));
    }

    /// Right mouse held: WASD along the view, E up and Q down in the world, `fast` for Shift.
    pub fn fly(c: *Cam, o: struct { forward_axis: f32, right_axis: f32, up_axis: f32, fast: bool, dt: f32 }) void {
        const k = c.speed * (if (o.fast) fast_factor else 1) * o.dt;
        const mv = c.forward().scale(o.forward_axis).add(c.right().scale(o.right_axis)).add(Vec3.up.scale(o.up_axis));
        c.eye = c.eye.add(mv.scale(k));
    }

    /// Wheel while flying: faster or slower.
    pub fn scaleSpeed(c: *Cam, notches: f32) void {
        c.speed = std.math.clamp(c.speed * std.math.pow(f32, 1.25, notches), min_speed, max_speed);
    }

    /// The camera that shows the box `box` from the current direction, from far enough to fit it in
    /// a view `aspect` times as wide as it is high.
    pub fn framing(c: Cam, o: struct { box: Aabb, aspect: f32 }) Cam {
        var r = c;
        const radius = @max(o.box.extents().length(), min_radius);
        const half_up = c.fov * 0.5;
        const half_across = std.math.atan(@tan(half_up) * o.aspect);
        r.dist = radius / @sin(@min(half_up, half_across)) * fit_margin;
        r.eye = o.box.center().sub(c.forward().scale(r.dist));
        return r;
    }

    /// The camera that looks at `p` from the same distance and direction.
    pub fn centeredOn(c: Cam, p: Vec3) Cam {
        var r = c;
        r.eye = p.sub(c.forward().scale(c.dist));
        return r;
    }

    /// Turns the camera so that its view matrix is `v` (the view cube hands one back). The distance to
    /// the pivot stays.
    pub fn setView(c: *Cam, v: Mat4) void {
        const w = v.inverseAffine();
        const f = w.transformDir(Vec3.forward).normalized();
        c.eye = w.position();
        c.pitch = std.math.asin(std.math.clamp(f.y, -1, 1));
        c.yaw = std.math.atan2(-f.x, -f.z);
    }
};

/// A move of the camera in progress.
pub const Move = struct {
    from: Cam = .{},
    to: Cam = .{},
    /// 0 at the start, 1 when done.
    t: f32 = 1,

    pub fn active(mv: Move) bool {
        return mv.t < 1;
    }

    pub fn cancel(mv: *Move) void {
        mv.t = 1;
    }

    pub fn start(mv: *Move, from: Cam, to: Cam) void {
        mv.* = .{ .from = from, .to = to, .t = 0 };
    }

    /// Advances by `dt` seconds and puts `cam` where the move is.
    pub fn step(mv: *Move, cam: *Cam, dt: f32) void {
        if (!mv.active()) return;
        mv.t = @min(1, mv.t + dt / move_seconds);
        const k = 1 - std.math.pow(f32, 1 - mv.t, 3);
        cam.eye = mv.from.eye.lerp(mv.to.eye, k);
        cam.dist = mv.from.dist + (mv.to.dist - mv.from.dist) * k;
    }

    /// Jumps to the end.
    pub fn finish(mv: *Move, cam: *Cam) void {
        mv.t = 1;
        cam.eye = mv.to.eye;
        cam.dist = mv.to.dist;
    }
};

/// The camera for a scene seen for the first time: `bounds` framed from the start direction in a
/// view `aspect` times as wide as it is high.
pub fn firstView(o: struct { bounds: ?Aabb, aspect: f32 }) Cam {
    var c = Cam{ .yaw = start_yaw, .pitch = start_pitch };
    if (o.bounds) |b| return c.framing(.{ .box = b, .aspect = o.aspect });
    c.eye = Vec3.zero.sub(c.forward().scale(c.dist));
    return c;
}
