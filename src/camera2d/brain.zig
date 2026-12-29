//! The camera brain: chooses the live camera of each output, blends between cameras, and keeps the
//! previous and current view for render interpolation.
const comps = @import("components.zig");
const Ease = @import("ease.zig").Ease;
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const Rect = m.Rect;
const Entity = ecs.Entity;

/// What the renderer needs to know about the world view.
pub const View2D = struct {
    /// Where the camera is, in world pixels.
    center: Vec2 = .{},
    /// CameraShake2D offset on top of `center`, in world pixels.
    shake: Vec2 = .{},
    zoom: f32 = 1,
    mask: u32 = comps.all_layers,

    /// The world point at the middle of the screen: `center + shake`.
    pub fn eye(v: View2D) Vec2 {
        return v.center.add(v.shake);
    }

    /// Blend from `a` to `b`. Zoom blends geometrically, so a zoom from 1 to 2 passes 1.41 at the
    /// half. `k == 1` gives `b` exactly.
    pub fn mix(a: View2D, b: View2D, k: f32) View2D {
        if (k >= 1) return b;
        if (k <= 0) return .{ .center = a.center, .shake = a.shake, .zoom = a.zoom, .mask = b.mask };
        const z = if (a.zoom > 0 and b.zoom > 0) a.zoom * m.det.pow(@as(f32, b.zoom / a.zoom), k) else m.lerp(a.zoom, b.zoom, k);
        return .{ .center = a.center.lerp(b.center, k), .shake = a.shake.lerp(b.shake, k), .zoom = z, .mask = b.mask };
    }
};

/// How many outputs (cameras shown at the same time, for split screen) a brain holds.
pub const max_outputs = 4;

/// One output of the brain: one picture, with its own live camera and blend.
pub const Output = struct {
    /// The part of the window this output fills, as a fraction of it (0..1). The renderer of a
    /// split-screen game draws the world once per output into this rectangle.
    viewport: Rect = Rect.r(0, 0, 1, 1),
    /// The size in canvas units of the view this output draws; cameras use it to confine the view. `install` and
    /// `addOutput` set it, and the frame hook keeps it up to date.
    view_size: Vec2 = .{},
    /// The camera shown now (null before the first tick, and when no camera is enabled).
    live: Entity = Entity.null_entity,
    /// The final view of the previous tick and of this tick; the renderer draws between them.
    prev: View2D = .{},
    cur: View2D = .{},
    /// True once `cur` holds a view.
    valid: bool = false,
    blend: Blending = .{},

    pub const Blending = struct {
        active: bool = false,
        from: View2D = .{},
        t: f32 = 0,
        seconds: f32 = 0,
        curve: Ease = .smooth,
    };

    /// Where `prev` and `cur` are placed `alpha` of the way through the tick (0..1): the centre and
    /// zoom are interpolated; the layer mask and the shake are the current tick's.
    pub fn interpolated(o: *const Output, alpha: f32) View2D {
        return .{
            .center = o.prev.center.lerp(o.cur.center, alpha),
            .shake = o.cur.shake,
            .zoom = m.lerp(o.prev.zoom, o.cur.zoom, alpha),
            .mask = o.cur.mask,
        };
    }
};

/// The brain, a resource. Output 0 is the main view; `addOutput` makes more for split screen.
///
/// Adding an output: `const i = brain.addOutput(Rect.r(0.5, 0, 0.5, 1))` for the right half of the
/// window, then give cameras `.output = i`. Each output picks and blends its own cameras, and
/// `camera2d.viewAt(world, i, alpha)` returns its view. The render hook of `camera2d.install` hands `gfx`
/// one output per brain output, and the render graph's passes run once for each.
pub const CameraBrain2D = struct {
    outputs: [max_outputs]Output = @splat(.{}),
    output_count: u8 = 1,
    /// Multiplies every `addTrauma`. 0 turns shake off (an accessibility setting).
    shake_scale: f32 = 1,
    /// Ticks run so far; stamps `Camera2D.rt.enabled_tick`.
    tick: u32 = 0,

    /// The index of the output that shows `cam`: `Camera2D.output`, or the last output when the brain has fewer.
    pub fn outputIndex(b: *const CameraBrain2D, cam: comps.Camera2D) u8 {
        return @min(cam.output, b.output_count - 1);
    }

    /// Returns the index of the new output, or null when all `max_outputs` are in use.
    pub fn addOutput(b: *CameraBrain2D, viewport: Rect) ?u8 {
        if (b.output_count >= max_outputs) return null;
        const i = b.output_count;
        b.outputs[i].viewport = viewport;
        const first = b.outputs[0];
        b.outputs[i].view_size = .{ .x = first.view_size.x / first.viewport.size.x * viewport.size.x, .y = first.view_size.y / first.viewport.size.y * viewport.size.y };
        b.output_count += 1;
        return i;
    }
};
