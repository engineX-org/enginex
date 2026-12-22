const ecs = @import("../ecs/ecs.zig");
const debug = @import("../debug.zig");
const m = @import("../math.zig");
const tr = @import("../transform.zig");
const mesh = @import("mesh.zig");
const world = @import("world.zig");
const NavAgent2D = @import("agent.zig").NavAgent2D;

const Vec2 = m.Vec2;

pub const mesh_color: m.Color = .{ .r = 0.25, .g = 0.75, .b = 1 };
pub const path_color: m.Color = .{ .r = 1, .g = 0.85, .b = 0.2 };
pub const corner_color: m.Color = .{ .r = 1, .g = 0.35, .b = 0.9 };

/// The triangles of the mesh. Returns 0 without a mesh.
pub fn drawMesh(w: *ecs.World, d: debug.Draw, style: debug.Style) u32 {
    const loaded = world.loadedMesh(w) orelse return 0;
    for (loaded.tris) |t| {
        const pts = [3]Vec2{ loaded.verts[t.v[0]], loaded.verts[t.v[1]], loaded.verts[t.v[2]] };
        d.polyline2d(&pts, true, style);
    }
    return @intCast(loaded.tris.len);
}

/// The path an agent follows now, from where it stands: a line, a mark on the next corner and a
/// circle at the end. Returns the next corner, or null when the agent has no path.
pub fn drawAgentPath(w: *ecs.World, d: debug.Draw, e: ecs.Entity) ?Vec2 {
    const a = w.get(NavAgent2D, e) orelse return null;
    const here = (w.get(tr.Transform2D, e) orelse return null).pos;
    if (!a.rt.has_path or a.rt.path.status == .none) return null;
    const all = a.rt.path.slice();
    const corners = all[@min(a.rt.corner, all.len)..];
    if (corners.len == 0) return null;
    var pts: [mesh.Path.max_corners + 1]Vec2 = undefined;
    pts[0] = here;
    for (corners, 1..) |c, i| pts[i] = c;
    const line: debug.Style = .{ .color = path_color };
    d.polyline2d(pts[0 .. corners.len + 1], false, line);
    d.cross2d(pts[1], 3, .{ .color = corner_color });
    d.circle2d(pts[corners.len], 5, line);
    return corners[0];
}

pub fn drawAll(w: *ecs.World) void {
    const d = debug.of(w);
    _ = drawMesh(w, d, .{ .color = mesh_color });
    var it = w.query(.{NavAgent2D}).chunks();
    while (it.next()) |ch| {
        for (ch.entities()) |e| _ = drawAgentPath(w, d, e);
    }
}
