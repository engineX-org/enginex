const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const mesh = @import("mesh.zig");
const NavAgent2D = @import("agent.zig").NavAgent2D;
const tr = @import("../transform.zig");
const world = @import("world.zig");

const Vec2 = m.Vec2;

pub const mesh_color: m.Color = .{ .r = 0.25, .g = 0.75, .b = 1 };
pub const path_color: m.Color = .{ .r = 1, .g = 0.85, .b = 0.2 };
pub const corner_color: m.Color = .{ .r = 1, .g = 0.35, .b = 0.9 };

/// The triangles of the mesh. Returns 0 without a mesh.
pub fn drawMesh(w: *ecs.World, d: debug.Draw, style: debug.Style) u32 {
    const loaded = world.loadedMesh(w) orelse return 0;
    for (loaded.tris) |t| {
        const pts = [3]Vec2{ loaded.verts[t.v[0]], loaded.verts[t.v[1]], loaded.verts[t.v[2]] };
        d.polyline2d(.{ .pts = &pts, .closed = true, .s = style });
    }
    return @intCast(loaded.tris.len);
}

/// The agent's fields name where it goes before the game ran: a `target_entity` that is alive, or a
/// `target` other than the default. An agent the game aims at run time has neither.
pub fn hasAuthoredTarget(w: *ecs.World, a: *const NavAgent2D) bool {
    if (!a.target_entity.isNull() and w.isAlive(a.target_entity)) return true;
    const none = (NavAgent2D{}).target;
    return a.target.x != none.x or a.target.y != none.y;
}

/// The path a `NavAgent2D` on `e` would take now from where it stands to its target (the position of
/// `target_entity` when that is alive, else `target`), without changing the agent. False when the
/// entity has no agent or no `Transform2D`, the agent has no authored target (`hasAuthoredTarget`),
/// or the world has no mesh.
pub fn previewPath(w: *ecs.World, e: ecs.Entity, out: *mesh.Path) bool {
    const a = w.get(NavAgent2D, e) orelse return false;
    if (!hasAuthoredTarget(w, a)) return false;
    const from = (w.get(tr.Transform2D, e) orelse return false).pos;
    var to = a.target;
    if (!a.target_entity.isNull() and w.isAlive(a.target_entity)) {
        if (w.get(tr.Transform2D, a.target_entity)) |t| to = t.pos;
    }
    return world.findPath(w, from, to, out);
}

/// The path an agent follows now, from where it stands: a line, a mark on the next corner and a
/// circle at the end. An agent with no path of its own shows `previewPath` when `preview` is set (for
/// a world whose systems do not run, as in an editor). Returns the corner the mark is on, or null
/// when nothing was drawn.
pub fn drawAgentPath(o: struct { w: *ecs.World, d: debug.Draw, e: ecs.Entity, preview: bool }) ?Vec2 {
    const a = o.w.get(NavAgent2D, o.e) orelse return null;
    const here = (o.w.get(tr.Transform2D, o.e) orelse return null).pos;
    var found: mesh.Path = .{};
    var corners: []const Vec2 = &.{};
    if (a.rt.has_path and a.rt.path.status != .none) {
        const all = a.rt.path.slice();
        corners = all[@min(a.rt.corner, all.len)..];
    } else if (o.preview and previewPath(o.w, o.e, &found) and found.status != .none and found.len > 1) {
        corners = found.slice()[1..];
    }
    if (corners.len == 0) return null;
    var pts: [mesh.Path.max_corners + 1]Vec2 = undefined;
    pts[0] = here;
    for (corners, 1..) |c, i| pts[i] = c;
    const line: debug.Style = .{ .color = path_color };
    o.d.polyline2d(.{ .pts = pts[0 .. corners.len + 1], .closed = false, .s = line });
    o.d.cross2d(pts[1], 3, .{ .color = corner_color });
    o.d.circle2d(pts[corners.len], 5, line);
    return corners[0];
}

pub fn drawAll(w: *ecs.World) void {
    const d = debug.of(w);
    _ = drawMesh(w, d, .{ .color = mesh_color });
    var it = w.query(.{NavAgent2D}).chunks();
    while (it.next()) |ch| {
        for (ch.entities()) |e| _ = drawAgentPath(.{ .w = w, .d = d, .e = e, .preview = false });
    }
}
