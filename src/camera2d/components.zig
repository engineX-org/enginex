//! Components of the camera system. A virtual camera is an entity with `Camera2D` and `Transform2D`
//! (its centre, in pixels, y down) plus any of the behaviours below. See `camera2d.zig` for the order
//! the behaviours run in.
const cfg = @import("../ecs/config.zig");
const Ease = @import("ease.zig").Ease;
const m = @import("../math.zig");
const std = @import("std");

pub const Vec2 = m.Vec2;
pub const Rect = m.Rect;
pub const Entity = cfg.Entity;

/// `Camera2D.mask` that shows everything.
pub const all_layers: u32 = 0xffff_ffff;

/// How the brain moves from the previous camera to this one when this one becomes the live camera.
pub const Blend = union(enum) {
    /// The view jumps. The renderer does not interpolate across it.
    cut,
    /// The view moves from where it was to this camera over `seconds`.
    ease: Timed,

    pub const Timed = struct { seconds: f32, curve: Ease = .smooth };

    /// `Blend.over(1.5)`: an eased blend of 1.5 seconds.
    pub fn over(seconds: f32) Blend {
        return .{ .ease = .{ .seconds = seconds } };
    }
};

/// A virtual camera. The brain shows the enabled camera with the highest `priority`.
pub const Camera2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    /// Higher wins. Equal priorities: the camera that was enabled last (the tick it was first seen
    /// enabled, or switched on again) wins; a tie there goes to the lower entity index.
    priority: i32 = 0,
    /// 1 shows `view_size` world pixels; 2 shows half as much, twice as large.
    zoom: f32 = 1,
    /// A disabled camera is not updated and never chosen.
    enabled: bool = true,
    /// How the view arrives here when this camera becomes the live one.
    blend_in: Blend = .cut,
    /// Which brain output shows this camera (`CameraBrain2D.outputs`). Output 0 is the main view.
    output: u8 = 0,
    /// Bit set of layers this camera shows. Bit `i` is layer `i` of the render graph (the order of
    /// its `layers` list). The brain copies it into the `View2D`; `gfx` skips the canvas passes of
    /// layers that are off.
    mask: u32 = all_layers,
    /// Engine state.
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .output = .{ .pick = .output },
        .mask = .{ .bits = "render_layers" },
    };

    pub const Runtime = struct {
        was_enabled: bool = false,
        enabled_tick: u32 = 0,
    };

    /// Half the width and height of the world this camera shows in an output of `view_size` pixels.
    pub fn viewHalf(cam: Camera2D, view_size: Vec2) Vec2 {
        return view_size.scale(0.5 / cam.zoom);
    }

    /// The world rectangle this camera shows from `center` in an output of `view_size` pixels.
    pub fn viewRect(cam: Camera2D, center: Vec2, view_size: Vec2) Rect {
        const half = cam.viewHalf(view_size);
        return .{ .pos = center.sub(half), .size = half.scale(2) };
    }
};

/// How fast a camera closes the gap to where it wants to be. `dt` is the tick length.
pub const Damping = union(enum) {
    /// The camera is always where it wants to be.
    none,
    /// `pos += (want - pos) * min(k * dt, 1)`. The
    /// result depends on the tick rate; use it to match a hand-written lerp exactly.
    lerp_per_second: f32,
    /// `pos += (want - pos) * (1 - exp(-k * dt))`. The same motion at any tick rate.
    exp_per_second: f32,

    pub fn factor(self: Damping, dt: f32) f32 {
        return switch (self) {
            .none => 1.0,
            .lerp_per_second => |k| std.math.clamp(k * dt, 0.0, 1.0),
            .exp_per_second => |k| 1.0 - m.det.exp(-k * dt),
        };
    }
};

/// The camera moves toward `target`'s `Transform2D.pos + offset`.
pub const CameraFollow2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    pub const scene_hints = .{ .target = .{ .pick = .{ .entity_with = .{ .component = "Transform2D" } } } };
    /// The entity to follow. Its world position is used. With null, or a destroyed entity, the camera
    /// follows nothing.
    target: Entity = Entity.null_entity,
    /// Added to the target's position, in world pixels, y down.
    offset: Vec2 = .{},
    damping: Damping = .{ .exp_per_second = 6 },

    /// Where the camera wants to be for a target at `target_pos`. `offset_scale` is the
    /// `Region.offset_scale` of the region the probe is in, or one outside every region.
    pub fn aim(f: CameraFollow2D, target_pos: Vec2, offset_scale: Vec2) Vec2 {
        return target_pos.add(f.offset.mul(offset_scale));
    }
};

/// Leads the view in the direction the target moves. Needs `CameraFollow2D`; it uses the target of `CameraFollow2D`.
/// The lead is added to the desired x and eased toward `distance` times the facing while the target
/// moves faster than `min_speed`; below it, the lead stays where it is.
///
/// Speed comes from the target's `physics2d.Body2D.velocity`, or, without one, from how far its
/// `Transform2D` moved in the last tick. Direction comes from a `Facing` component on the target,
/// or, without one, from the sign of the horizontal velocity.
pub const CameraLookAhead2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    /// The full lead in pixels, along x in the facing direction.
    distance: f32 = 90,
    /// Horizontal speed in pixels per second the target must exceed before the lead moves.
    min_speed: f32 = 40,
    /// Per second: each tick the lead moves by `1 - exp(-rate * dt)` of the way to its goal.
    rate: f32 = 2.5,
    /// The current lead in pixels (read-only; write it to reset the lead).
    value: f32 = 0,
    rt: Runtime = .{},

    pub const scene_skip = .{ "value", "rt" };

    pub const Runtime = struct { last_pos: Vec2 = .{}, have_last: bool = false };
};

/// Which way the target looks, -1 or 1, for `CameraLookAhead2D`. Game code writes it each tick.
pub const Facing = struct { dir: f32 = 1 };

/// The camera does not move while the target stays within `half_size` of where the camera is
/// aiming (offset included). When the target leaves, the camera moves just enough to keep it on the
/// edge of the zone.
pub const CameraDeadZone2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    /// Half the width and half the height of the zone, in pixels. 0 on an axis means no dead zone
    /// on that axis.
    half_size: Vec2 = .{},

    /// The zone of a camera at `center`, in world pixels.
    pub fn zone(d: CameraDeadZone2D, center: Vec2) Rect {
        return .{ .pos = center.sub(d.half_size), .size = d.half_size.scale(2) };
    }

    /// Where a camera at `center` goes when it aims at `want`: `center` while `want` is in the zone,
    /// else just far enough to bring `want` back to the zone's edge.
    pub fn hold(d: CameraDeadZone2D, center: Vec2, want: Vec2) Vec2 {
        const delta = want.sub(center);
        return center.add(.{ .x = outside(delta.x, d.half_size.x), .y = outside(delta.y, d.half_size.y) });
    }

    fn outside(delta: f32, half: f32) f32 {
        if (@abs(delta) <= half) return 0;
        return delta - m.sign(delta) * half;
    }
};

/// A part of the world the view stays inside while the probe point is in it.
pub const Region = struct {
    pub const scene_dims = .@"2d";
    rect: Rect,
    /// Leave the view free on this axis: no clamp, no centring.
    free_x: bool = false,
    free_y: bool = false,
    /// Scales `CameraFollow2D.offset` while the probe is in the region. A region rule such as a shaft
    /// ("look half as far up") is `.{ .free_y = true, .offset_scale = .{ .x = 1, .y = 0.5 } }`.
    offset_scale: Vec2 = .one,

    pub fn of(rect: Rect) Region {
        return .{ .rect = rect };
    }
};

/// Keeps the view inside the world.
///
/// `regions`: the desired position is clamped so the view stays inside the first region that
/// contains the probe point (`probe`'s position plus `probe_offset`; the `CameraFollow2D` target when
/// `probe` is null). On an axis where the region is not larger than the view, the view is centred
/// on the region instead. `clamp` says whether a region confines the view after damping or the desired
/// position before it. If no region contains the probe, nothing is clamped.
///
/// `limits`: the final position is clamped so the view stays inside this rectangle (same centring
/// rule), after damping. It is the hard edge of the world.
///
/// The slice behind `regions` must outlive the camera.
pub const CameraConfiner2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    /// When the region clamp applies.
    /// - `.view` (default): after damping, to the camera's own
    ///   position. The view never leaves the region, even while easing toward a target outside it.
    /// - `.target`: before damping, to where the camera wants to go. The camera eases toward the
    ///   clamped target, so it can drift past a region edge while catching up.
    /// World `limits` always apply last, to the camera's position.
    clamp: enum { view, target } = .view,
    /// The regions, tested in order. Empty means no region clamp.
    regions: []const Region = &.{},
    /// The world rectangle in pixels. Null means no world limit.
    limits: ?Rect = null,
    /// The entity whose position picks the region. Null uses the `CameraFollow2D` target.
    probe: Entity = Entity.null_entity,
    /// Added to the probe position, in pixels, before the region test.
    probe_offset: Vec2 = .{},

    pub const scene_hints = .{ .probe = .{ .pick = .{ .entity_with = .{ .component = "Transform2D" } } } };

    /// Clamps a view centre so a view of half size `half` stays inside `r`; centres it on an axis
    /// where `r` is smaller than the view.
    pub fn clampInto(r: Rect, p: Vec2, half: Vec2) Vec2 {
        return .{ .x = clampAxis(p.x, r.pos.x, r.pos.x + r.size.x, half.x), .y = clampAxis(p.y, r.pos.y, r.pos.y + r.size.y, half.y) };
    }

    pub fn clampAxis(p: f32, lo_edge: f32, hi_edge: f32, half: f32) f32 {
        const lo = lo_edge + half;
        const hi = hi_edge - half;
        // A region that is not larger than the view (hi - lo <= 0) centres.
        return if (lo >= hi) (lo + hi) * 0.5 else std.math.clamp(p, lo, hi);
    }
};

/// Trauma-based shake. `trauma` (0..1) decays by `decay` per second; the offset is
/// `(sin(phase.x) * amplitude.x, cos(phase.y) * amplitude.y) * trauma^2`, where each phase advances
/// by `frequency` (radians per second) times `dt`. Deterministic: no clock, no random numbers.
/// The offset is added to the final view and is not interpolated between ticks. Add trauma with
/// `camera2d.addTrauma`.
///
/// The defaults: decay 1.6, amplitude (18, 14), frequency (52, 68).
pub const CameraShake2D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"2d";
    /// Runtime state is not saved in scene files.
    pub const scene_skip = .{ "trauma", "offset", "phase" };
    trauma: f32 = 0,
    /// Trauma lost per second. Trauma 1 at decay 1.6 dies out in 0.625 seconds.
    decay: f32 = 1.6,
    /// The largest offset on each axis, in pixels, reached at trauma 1.
    amplitude: Vec2 = .{ .x = 18, .y = 14 },
    /// How fast the shake oscillates on each axis, in radians per second.
    frequency: Vec2 = .{ .x = 52, .y = 68 },
    /// The offset of the last tick (read-only).
    offset: Vec2 = .{},
    phase: Vec2 = .{},
};

/// A cinematic move along a polyline at constant speed, over `duration` seconds. While `playing`,
/// the path sets the camera position directly and `CameraFollow2D`, `CameraLookAhead2D`, `CameraDeadZone2D`, the `CameraConfiner2D`
/// and damping are skipped; `CameraShake2D` still applies. A `once` path stops at its last point at
/// `t == duration` and sets `playing = false`; set `t = 0` and `playing = true` to play it again.
pub const CameraPath2D = struct {
    pub const scene_group = "Camera";
    /// The polyline in world pixels. Empty means the path does nothing.
    points: []const Vec2 = &.{},
    /// Seconds to travel from the first point to the last. 0 or less puts the camera on the last
    /// point at once.
    duration: f32 = 1,
    /// Seconds played so far.
    t: f32 = 0,
    /// What happens at the end: `once` stops, `loop` starts again from the first point and
    /// `pingpong` travels back, taking `duration` each way.
    mode: Mode = .once,
    /// The easing curve applied to progress along the path. `pingpong` applies it in both directions.
    ease: Ease = .linear,
    /// While true and `points` is not empty, the path moves the camera.
    playing: bool = true,

    pub const Mode = enum { once, loop, pingpong };

    /// The point at progress `u` (0..1 of the path's length).
    pub fn pointAt(points: []const Vec2, u: f32) Vec2 {
        if (points.len == 0) return .{};
        if (points.len == 1 or u <= 0) return points[0];
        if (u >= 1) return points[points.len - 1];
        var total: f32 = 0;
        for (points[1..], 0..) |p, i| total += p.dist(points[i]);
        if (total <= 0) return points[0];
        var left = u * total;
        for (points[1..], 0..) |p, i| {
            const seg = p.dist(points[i]);
            if (left <= seg) return points[i].lerp(p, if (seg > 0) left / seg else 0);
            left -= seg;
        }
        return points[points.len - 1];
    }
};
