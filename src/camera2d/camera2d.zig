//! Cameras on the ECS. A virtual camera is an entity; a brain picks
//! the one to show, blends between cameras and gives the renderer the view. Exported as
//! `enginex.camera2d`.
//!
//!     camera2d.install(&world, .{});
//!
//!     const main = world.spawn(.{
//!         Transform2D{ .pos = start },                  // the camera's centre
//!         camera2d.Camera2D{ .blend_in = camera2d.Blend.over(0.8) },
//!         camera2d.CameraFollow2D{ .target = hero, .offset = .{ .y = -150 }, .damping = .{ .lerp_per_second = 6 } },
//!         camera2d.CameraLookAhead2D{ .distance = 90 },
//!         camera2d.CameraConfiner2D{ .regions = &regions, .limits = world_rect },
//!         camera2d.CameraShake2D{},
//!     });
//!     camera2d.snap(&world);                              // place cameras now, cut the view
//!
//!     camera2d.addTrauma(&world, 0.4);                    // a hit: shakes the live camera
//!
//!     // a cutscene camera: higher priority takes over; disable it to hand back
//!     const cine = world.spawn(.{ Transform2D{}, camera2d.Camera2D{ .priority = 10, .blend_in = camera2d.Blend.over(1) },
//!                                 camera2d.CameraPath2D{ .points = &route, .duration = 6, .ease = .smooth } });
//!
//!     // in the game's render callback, to read the view the engine gave `gfx` this frame:
//!     const view = camera2d.viewAt(&world, 0, alpha);
//!
//! Behaviours (all optional, in the order the system applies them, see `systems.zig` for details):
//! `CameraShake2D`, `CameraPath2D`, `CameraFollow2D`, `CameraLookAhead2D`, `CameraDeadZone2D`, `CameraConfiner2D`. A camera without a behaviour
//! stays where its `Transform2D` is, so game code can also move a camera by writing the transform
//! (a pan, a title screen).
//!
//! Where it runs. `install` registers one exclusive system in `.post_update`, in the set `.camera`: after
//! `.physics` and the transform hierarchy, and after every system in `.game` (the systems added with `addSystem`),
//! whatever order they were installed in. Systems that read the view of this tick (particles that follow the
//! camera) join the set `.view` with `addSystemIn`, which runs after it. Plain game code
//! that runs before `world.update` and sets `CameraFollow2D.offset`, `CameraFollow2D.target`, `Facing.dir` or
//! `Camera2D.enabled` takes effect in the same tick.
//!
//! Interpolation. The brain keeps the final view of the previous and of this tick. The render hook that
//! `install` registers gives `gfx` the views at the app loop's render alpha; the centre and the zoom are
//! interpolated, the shake offset is the current tick's. A cut and `snap` do not interpolate.
//!
//! Tie-break between cameras of equal priority: the one enabled most recently wins (the tick the
//! brain first saw it enabled, or saw it enabled again); a tie there goes to the lower entity index.
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const transform = @import("../transform.zig");

pub const ease = @import("ease.zig");

pub const brain = @import("brain.zig");

pub const draw = @import("draw.zig");

const comps = @import("components.zig");
const systems = @import("systems.zig");

pub const Ease = ease.Ease;
pub const Blend = comps.Blend;
pub const Camera2D = comps.Camera2D;
pub const Damping = comps.Damping;
pub const CameraFollow2D = comps.CameraFollow2D;
pub const CameraLookAhead2D = comps.CameraLookAhead2D;
pub const Facing = comps.Facing;
pub const CameraDeadZone2D = comps.CameraDeadZone2D;
pub const Region = comps.Region;
pub const CameraConfiner2D = comps.CameraConfiner2D;
pub const CameraShake2D = comps.CameraShake2D;
pub const CameraPath2D = comps.CameraPath2D;
pub const all_layers = comps.all_layers;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ Camera2D, CameraFollow2D, CameraLookAhead2D, CameraDeadZone2D, CameraConfiner2D, CameraShake2D, CameraPath2D };

pub const View2D = brain.View2D;
pub const Output = brain.Output;
pub const CameraBrain2D = brain.CameraBrain2D;
const max_outputs = brain.max_outputs;

pub const Config = struct {
    /// The canvas size in canvas units until the frame hook reads the real one. null takes the canvas of the
    /// renderer the world is linked to, which before the first frame is the base size of `Options.view`, or the
    /// default base size for a world no run draws.
    view_size: ?m.Vec2 = null,
};

fn listOutputs(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const b = req.world.resource(CameraBrain2D) orelse return .unknown;
    for (0..b.output_count) |i| {
        var buf: [8]u8 = undefined;
        out.put(.{ .name = std.mem.print(&buf, "{d}", .{i}) catch continue, .detail = if (i == 0) "main view" else "" });
    }
    return .listed;
}

/// Creates the `CameraBrain2D` resource, registers the camera system in `.post_update` and a render
/// hook that gives `gfx` the views of the frame, and installs the transform propagation (`transform.install2D`),
/// whose world transforms the camera follows. The camera runs in the set `.camera`, after `.physics` and `.game` and
/// before `.view`, whatever order the modules and the game's systems are added in; a system that reads the view joins
/// `.view`. Calling it again does nothing.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (!w.firstInstall(@This())) return;
    transform.install2D(w);
    var b: CameraBrain2D = .{};
    const base = (gfx.ViewPolicy{}).base;
    b.outputs[0].view_size = cfg.view_size orelse if (gfx.Gfx.of(w)) |gx| gx.frame.canvas else .{ .x = @floatFromInt(base.w), .y = @floatFromInt(base.h) };
    w.insertResource(b);
    @import("../render_picks.zig").register(w);
    scene.pick.Table.of(w).register(.output, "", listOutputs);
    w.configureSet(.post_update, .camera, .{ .after = &.{ .transform, .physics, .game, .react }, .before = &.{.view} });
    w.addSystemWith(.post_update, .{ .set = .camera, .name = "camera2d.update", .edit = true }, systems.update);
    w.addRenderHook(.views, frameHook);
}

/// Places every camera where its behaviours want it right now, without easing, and cuts all
/// outputs to their live camera. Use it after the game teleports a target (a respawn) or when a
/// level starts. It reads each target where its transforms put it now, before the next propagation.
pub fn snap(w: *ecs.World) void {
    systems.snap(w, null);
}

/// Points camera `camera` at the middle of `world_rect` and zooms it so the rectangle, grown by `margin` world
/// units on every side, fills the base size of the view policy (`Options.view`) in the camera's output, so it
/// stays in view at any window size and shape. Call it once, when the level is known, then `snap` to cut to the
/// new view. In a world with no renderer it fits the output's `view_size`.
pub fn fit(o: struct { world: *ecs.World, camera: ecs.Entity, world_rect: m.Rect, margin: f32 = 0 }) void {
    const cam = o.world.get(Camera2D, o.camera) orelse return;
    const t = o.world.get(transform.Transform2D, o.camera) orelse return;
    const out = &systems.brainOf(o.world).outputs[@min(cam.output, max_outputs - 1)];
    const room: m.Vec2 = if (gfx.Gfx.of(o.world)) |gx| .{
        .x = @as(f32, @floatFromInt(gx.view_policy.base.w)) * out.viewport.size.x,
        .y = @as(f32, @floatFromInt(gx.view_policy.base.h)) * out.viewport.size.y,
    } else out.view_size;
    const size = o.world_rect.size.add(.{ .x = 2 * o.margin, .y = 2 * o.margin });
    cam.zoom = @min(room.x / @max(size.x, 1e-6), room.y / @max(size.y, 1e-6));
    t.pos = o.world_rect.center();
}

/// Like `snap`, but moves only camera `e`. The other cameras keep their place.
pub fn snapCamera(w: *ecs.World, e: ecs.Entity) void {
    systems.snap(w, e);
}

/// Adds trauma (0..1, clamped at 1) to the live camera of every output, scaled by
/// `CameraBrain2D.shake_scale`. A camera without `CameraShake2D` ignores it.
pub fn addTrauma(w: *ecs.World, amount: f32) void {
    const b = systems.brainOf(w);
    for (b.outputs[0..b.output_count]) |o| {
        if (!o.live.isNull()) addTraumaTo(w, o.live, amount);
    }
}

/// Adds trauma to camera `e`, whether or not it is live.
pub fn addTraumaTo(w: *ecs.World, e: ecs.Entity, amount: f32) void {
    const s = w.get(CameraShake2D, e) orelse return;
    s.trauma = @min(s.trauma + amount * systems.brainOf(w).shake_scale, 1.0);
}

/// 0 turns every shake off, 1 is full strength. For an accessibility option. Trauma already
/// accumulated still plays out.
pub fn setShakeScale(w: *ecs.World, scale: f32) void {
    systems.brainOf(w).shake_scale = scale;
}

pub const rigPose = systems.rigPose;
pub const rigPlaces = systems.rigPlaces;
pub const drawRig = draw.drawRig;
pub const rigBounds = draw.rigBounds;

/// The brain's state for one output (live camera, blend, views).
pub fn brainOutput(w: *ecs.World, output: u8) *const Output {
    return &systems.brainOf(w).outputs[output];
}

/// The view of output `output` as of the last tick, without interpolation. For game logic that
/// reads where the camera is (audio, fades, particles).
pub fn view(w: *ecs.World, output: u8) View2D {
    return systems.brainOf(w).outputs[output].cur;
}

/// The view of output 0 as of the last tick.
pub fn current(w: *ecs.World) View2D {
    return view(w, 0);
}

/// The view of output `output`, `alpha` (0..1) of the way from the previous tick's view to this
/// tick's. A pure read.
pub fn viewAt(w: *ecs.World, output: u8, alpha: f32) View2D {
    return systems.brainOf(w).outputs[output].interpolated(alpha);
}

fn frameHook(w: *ecs.World, alpha: f32) void {
    const gx = gfx.Gfx.of(w) orelse return;
    const b = systems.brainOf(w);
    var vps: [max_outputs]m.Rect = undefined;
    const n = b.output_count;
    for (b.outputs[0..n], 0..) |*o, i| {
        o.view_size = .{ .x = gx.frame.canvas.x * o.viewport.size.x, .y = gx.frame.canvas.y * o.viewport.size.y };
        vps[i] = o.viewport;
    }
    gx.setOutputs(vps[0..n]);
    for (b.outputs[0..n], 0..) |*o, i| {
        const ov = o.interpolated(alpha);
        gx.setOutputView(@intCast(i), .{ .center = ov.eye(), .zoom = ov.zoom, .mask = ov.mask });
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
