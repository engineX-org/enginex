//! Cameras on the ECS, in the style of Cinemachine. A virtual camera is an entity; a brain picks
//! the one to show, blends between cameras and gives the renderer the view. Exported as
//! `enginex.camera`.
//!
//!     camera.install(&world, .{});                      // after physics.install
//!
//!     const main = world.spawn(.{
//!         Transform2D{ .pos = start },                  // the camera's centre
//!         camera.Camera2D{ .blend_in = camera.Blend.over(0.8) },
//!         camera.Follow{ .target = hero, .offset = .{ .y = -150 }, .damping = .{ .lerp_per_second = 6 } },
//!         camera.LookAhead{ .distance = 90 },
//!         camera.Confiner{ .regions = &regions, .limits = world_rect },
//!         camera.Shake{},
//!     });
//!     camera.snap(&world);                              // place cameras now, cut the view
//!
//!     camera.addTrauma(&world, 0.4);                    // a hit: shakes the live camera
//!
//!     // a cutscene camera: higher priority takes over; disable it to hand back
//!     const cine = world.spawn(.{ Transform2D{}, camera.Camera2D{ .priority = 10, .blend_in = camera.Blend.over(1) },
//!                                 camera.Path{ .points = &route, .duration = 6, .ease = .smooth } });
//!
//!     // in the game's render callback, to read the view the engine gave `gfx` this frame:
//!     const view = camera.viewFor(&world, 0, alpha);
//!
//! Behaviours (all optional, in the order the system applies them, see `systems.zig` for details):
//! `Shake`, `Path`, `Follow`, `LookAhead`, `DeadZone`, `Confiner`. A camera without a behaviour
//! stays where its `Transform2D` is, so game code can also move a camera by writing the transform
//! (a pan, a title screen).
//!
//! Where it runs. `install` registers one exclusive system in `.post_update`. Register it after
//! `physics.install` (the physics systems and the transform hierarchy have then moved the targets)
//! and after the game systems that move camera targets in `.post_update`. Systems that read the
//! view of this tick (particles that follow the camera) are registered after it. Plain game code
//! that runs before `world.update` and sets `Follow.offset`, `Follow.target`, `Facing.dir` or
//! `Camera2D.enabled` takes effect in the same tick.
//!
//! Interpolation. The brain keeps the final view of the previous and of this tick. Call
//! `install` registers a render hook that gives `gfx` the views at the app loop's render alpha; the centre and the zoom are
//! interpolated, the shake offset is the current tick's. A cut and `snap` do not interpolate.
//!
//! Tie-break between cameras of equal priority: the one enabled most recently wins (the tick the
//! brain first saw it enabled, or saw it enabled again); a tie there goes to the lower entity index.
//!
//! 3D later: `Camera3D` would be another component with its own behaviours next to `Camera2D`; the
//! brain's `View` would gain an orientation and field of view, and `Blend`, priority and the tie-break
//! carry over unchanged.
const std = @import("std");
const scene = @import("../scene/scene.zig");
const m = @import("../math.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");

const comps = @import("components.zig");
pub const ease = @import("ease.zig");
pub const brain = @import("brain.zig");
const systems = @import("systems.zig");

pub const Ease = ease.Ease;
pub const Blend = comps.Blend;
pub const Camera2D = comps.Camera2D;
pub const Damping = comps.Damping;
pub const Follow = comps.Follow;
pub const LookAhead = comps.LookAhead;
pub const Facing = comps.Facing;
pub const DeadZone = comps.DeadZone;
pub const Region = comps.Region;
pub const Confiner = comps.Confiner;
pub const Shake = comps.Shake;
pub const Path = comps.Path;
pub const all_layers = comps.all_layers;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ Camera2D, Follow, LookAhead, DeadZone, Confiner, Shake, Path };

pub const View = brain.View;
pub const Output = brain.Output;
pub const CameraBrain = brain.CameraBrain;
const max_outputs = brain.max_outputs;

pub const Config = struct {
    /// Logical canvas size in pixels until the frame hook reads the real one.
    view_size: m.Vec2 = .{ .x = 1280, .y = 720 },
};

fn listOutputs(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const b = req.world.resource(CameraBrain) orelse return .unknown;
    for (0..b.output_count) |i| {
        var buf: [8]u8 = undefined;
        out.put(.{ .name = std.fmt.bufPrint(&buf, "{d}", .{i}) catch continue, .detail = if (i == 0) "main view" else "" });
    }
    return .listed;
}

/// Creates the `CameraBrain` resource, registers the camera system in `.post_update` and a render
/// hook that gives `gfx` the views of the frame. Call it once, after `physics.install`.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (w.resource(CameraBrain) != null) @panic("camera: install was called twice on one world");
    var b: CameraBrain = .{};
    b.outputs[0].view_size = cfg.view_size;
    w.insertResource(b);
    @import("../render_picks.zig").register();
    scene.pick.register(.output, "", listOutputs);
    w.addSystem(.post_update, systems.update);
    w.addRenderHook(frameHook);
}

/// Places every camera where its behaviours want it right now, without easing, and cuts all
/// outputs to their live camera. Use it after the game teleports a target (a respawn) or when a
/// level starts.
pub fn snap(w: *ecs.World) void {
    systems.snap(w, null);
}

/// Like `snap`, but moves only camera `e`. The other cameras keep their place.
pub fn snapCamera(w: *ecs.World, e: ecs.Entity) void {
    systems.snap(w, e);
}

/// Adds trauma (0..1, clamped at 1) to the live camera of every output, scaled by
/// `CameraBrain.shake_scale`. A camera without `Shake` ignores it.
pub fn addTrauma(w: *ecs.World, amount: f32) void {
    const b = systems.brainOf(w);
    for (b.outputs[0..b.output_count]) |o| {
        if (!o.live.isNull()) addTraumaTo(w, o.live, amount);
    }
}

/// Adds trauma to camera `e`, whether or not it is live.
pub fn addTraumaTo(w: *ecs.World, e: ecs.Entity, amount: f32) void {
    const s = w.get(Shake, e) orelse return;
    s.trauma = @min(s.trauma + amount * systems.brainOf(w).shake_scale, 1.0);
}

/// 0 turns every shake off, 1 is full strength. For an accessibility option. Trauma already
/// accumulated still plays out.
pub fn setShakeScale(w: *ecs.World, scale: f32) void {
    systems.brainOf(w).shake_scale = scale;
}

/// The brain's state for one output (live camera, blend, views).
pub fn brainOutput(w: *ecs.World, output: u8) *const Output {
    return &systems.brainOf(w).outputs[output];
}

/// The view of output `output` as of the last tick, without interpolation. For game logic that
/// reads where the camera is (audio, fades, particles).
pub fn view(w: *ecs.World, output: u8) View {
    return systems.brainOf(w).outputs[output].cur;
}

/// The view of output 0 as of the last tick.
pub fn current(w: *ecs.World) View {
    return view(w, 0);
}

/// The view of output `output`, `alpha` (0..1) of the way from the previous tick's view to this
/// tick's. A pure read.
pub fn viewFor(w: *ecs.World, output: u8, alpha: f32) View {
    return systems.brainOf(w).outputs[output].interpolated(alpha);
}

fn frameHook(w: *ecs.World, alpha: f32) void {
    const b = systems.brainOf(w);
    var vps: [max_outputs]m.Rect = undefined;
    const n = b.output_count;
    for (b.outputs[0..n], 0..) |*o, i| {
        o.view_size = .{ .x = gfx.view_w * o.viewport.size.x, .y = gfx.view_h * o.viewport.size.y };
        vps[i] = o.viewport;
    }
    gfx.setOutputs(vps[0..n]);
    for (b.outputs[0..n], 0..) |*o, i| {
        const ov = o.interpolated(alpha);
        gfx.setOutputView(@intCast(i), .{ .center = ov.eye(), .zoom = ov.zoom, .layer_mask = ov.layer_mask });
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
