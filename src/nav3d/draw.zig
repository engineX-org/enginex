const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const mesh = @import("mesh.zig");
const NavAgent3D = @import("agent.zig").NavAgent3D;
const tr = @import("../transform.zig");
const world = @import("world.zig");

const Vec3 = m3.Vec3;

pub const lift: f32 = 0.06;

pub const mesh_color: m.Color = .{ .r = 0.25, .g = 0.75, .b = 1 };
pub const path_color: m.Color = .{ .r = 1, .g = 0.85, .b = 0.2 };
pub const corner_color: m.Color = .{ .r = 1, .g = 0.35, .b = 0.9 };

/// Returns 0 without a mesh.
pub fn drawMesh(w: *ecs.World, d: debug.Draw, style: debug.Style) u32 {
    const loaded = world.loadedMesh(w) orelse return 0;
    const up = Vec3.v(0, lift, 0);
    const count = loaded.polygonCount();
    for (0..count) |i| {
        var poly = loaded.polygon(@intCast(i)) orelse continue;
        for (poly.corners[0..poly.len]) |*c| c.* = c.add(up);
        d.polyline(.{ .pts = poly.slice(), .closed = true, .s = style });
    }
    return count;
}

/// The agent's fields name where it goes before the game ran: a `target_entity` that is alive, or a
/// `target` other than the default. An agent the game aims at run time has neither.
pub fn hasAuthoredTarget(w: *ecs.World, a: *const NavAgent3D) bool {
    if (!a.target_entity.isNull() and w.isAlive(a.target_entity)) return true;
    const none = (NavAgent3D{}).target;
    return a.target.x != none.x or a.target.y != none.y or a.target.z != none.z;
}

/// The path a `NavAgent3D` on `e` would take now from where it stands to its target (the position of
/// `target_entity` when that is alive, else `target`), without changing the agent. False when the
/// entity has no agent or no `Transform3D`, the agent has no authored target (`hasAuthoredTarget`),
/// or the world has no mesh.
pub fn previewPath(w: *ecs.World, e: ecs.Entity, out: *mesh.Path) bool {
    const a = w.get(NavAgent3D, e) orelse return false;
    if (!hasAuthoredTarget(w, a)) return false;
    const from = (tr.computeWorld3D(w, e) orelse return false).pos;
    var to = a.target;
    if (!a.target_entity.isNull() and w.isAlive(a.target_entity)) {
        if (tr.computeWorld3D(w, a.target_entity)) |g| to = g.pos;
    }
    return world.findPath(w, from, to, out);
}

/// An agent with no path of its own shows `previewPath` when `preview` is set (for a world whose systems do not
/// run, as in an editor). Returns the corner the mark is on, or null when nothing was drawn.
pub fn drawAgentPath(o: struct { w: *ecs.World, d: debug.Draw, e: ecs.Entity, preview: bool }) ?Vec3 {
    const a = o.w.get(NavAgent3D, o.e) orelse return null;
    const here = (tr.computeWorld3D(o.w, o.e) orelse return null).pos;
    var found: mesh.Path = .{};
    var corners: []const Vec3 = &.{};
    if (a.rt.has_path and a.rt.path.status != .none) {
        const all = a.rt.path.slice();
        corners = all[@min(a.rt.corner, all.len)..];
    } else if (o.preview and previewPath(o.w, o.e, &found) and found.status != .none and found.len > 1) {
        corners = found.slice()[1..];
    }
    if (corners.len == 0) return null;
    const up = Vec3.v(0, lift * 2, 0);
    var pts: [mesh.Path.max_corners + 1]Vec3 = undefined;
    pts[0] = here.add(up);
    for (corners, 1..) |c, i| pts[i] = c.add(up);
    const line: debug.Style = .{ .color = path_color, .depth_test = false };
    o.d.polyline(.{ .pts = pts[0 .. corners.len + 1], .closed = false, .s = line });
    o.d.cross(pts[1], 0.5, .{ .color = corner_color, .depth_test = false });
    o.d.circle(pts[corners.len], Vec3.up, 0.3, line);
    return corners[0];
}
