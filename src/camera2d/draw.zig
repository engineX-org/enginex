const brain_mod = @import("brain.zig");
const comps = @import("components.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const systems = @import("systems.zig");

pub const view_color: m.Color = .{ .r = 1, .g = 1, .b = 1 };
pub const dead_zone_color: m.Color = .{ .r = 1, .g = 0.85, .b = 0.2 };
pub const limits_color: m.Color = .{ .r = 1, .g = 0.3, .b = 0.3 };
pub const region_color: m.Color = .{ .r = 1, .g = 0.55, .b = 0.15 };
pub const follow_color: m.Color = .{ .r = 0.3, .g = 0.9, .b = 1 };

/// The width of the cross on the point a `CameraFollow2D` aims at, in world pixels.
pub const aim_size: f32 = 16;

const Rig = struct {
    pos: m.Vec2,
    view: m.Rect,
    dead: ?m.Rect,
    conf: ?*const comps.CameraConfiner2D,
    target: ?m.Vec2,
    aim: ?m.Vec2,

    fn of(w: *ecs.World, e: ecs.Entity) ?Rig {
        const brain = w.resource(brain_mod.CameraBrain2D) orelse return null;
        const cam = w.get(comps.Camera2D, e) orelse return null;
        const placed = systems.posOf(w, e, .propagated) orelse return null;
        const pos = if (w.editing()) systems.rigPose(w, e) orelse placed else placed;
        const follow = w.get(comps.CameraFollow2D, e);
        const target: ecs.Entity = if (follow) |f| f.target else .null_entity;
        const conf = w.get(comps.CameraConfiner2D, e);
        const region = if (conf) |c| systems.regionOf(w, c, target, .propagated) else null;
        const target_pos = systems.posOf(w, target, .propagated);
        return .{
            .pos = pos,
            .view = cam.viewRect(pos, brain.outputs[brain.outputIndex(cam.*)].view_size),
            .dead = if (w.get(comps.CameraDeadZone2D, e)) |d| d.zone(pos) else null,
            .conf = conf,
            .target = target_pos,
            .aim = if (target_pos) |tp| follow.?.aim(tp, if (region) |r| r.offset_scale else .one) else null,
        };
    }
};

/// The rectangle that holds everything `drawRig` draws for camera `e` except the line to its follow
/// target: the view, the dead zone, the `limits`, the regions and the aim cross. Null when `drawRig`
/// would draw nothing.
pub fn rigBounds(w: *ecs.World, e: ecs.Entity) ?m.Rect {
    const rig = Rig.of(w, e) orelse return null;
    var lo = rig.view.pos;
    var hi = rig.view.end();
    for ([_]?m.Rect{
        rig.dead,
        if (rig.conf) |c| c.limits else null,
        if (rig.aim) |a| .{ .pos = a.sub(.{ .x = aim_size / 2, .y = aim_size / 2 }), .size = .{ .x = aim_size, .y = aim_size } } else null,
    }) |part| {
        const r = part orelse continue;
        lo = .{ .x = @min(lo.x, r.pos.x), .y = @min(lo.y, r.pos.y) };
        hi = .{ .x = @max(hi.x, r.end().x), .y = @max(hi.y, r.end().y) };
    }
    if (rig.conf) |c| for (c.regions) |r| {
        lo = .{ .x = @min(lo.x, r.rect.pos.x), .y = @min(lo.y, r.rect.pos.y) };
        hi = .{ .x = @max(hi.x, r.rect.end().x), .y = @max(hi.y, r.rect.end().y) };
    };
    return .{ .pos = lo, .size = hi.sub(lo) };
}

/// The rig of camera `e`, in world pixels, from the values the camera system steps it with: the
/// rectangle its output shows from where the camera is, the `CameraDeadZone2D` zone around it, the
/// `limits` and every region of its `CameraConfiner2D`, and for a `CameraFollow2D` with a target a line
/// to the target and a cross on the point the camera aims at. Returns false, drawing nothing, when `e`
/// is not a camera with a `Transform2D` or the world has no `CameraBrain2D`.
pub fn drawRig(o: struct { w: *ecs.World, d: debug.Draw, e: ecs.Entity }) bool {
    const rig = Rig.of(o.w, o.e) orelse return false;
    o.d.rect2d(rig.view, .{ .color = view_color });
    if (rig.dead) |zone| o.d.rect2d(zone, .{ .color = dead_zone_color });
    if (rig.conf) |conf| {
        for (conf.regions) |r| o.d.rect2d(r.rect, .{ .color = region_color });
        if (conf.limits) |lim| o.d.rect2d(lim, .{ .color = limits_color });
    }
    if (rig.target) |tp| o.d.line2d(rig.pos, tp, .{ .color = follow_color });
    if (rig.aim) |a| o.d.cross2d(a, aim_size, .{ .color = follow_color });
    return true;
}
