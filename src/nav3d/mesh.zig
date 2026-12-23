const std = @import("std");
const c = @import("nav_shim");
const m3 = @import("../math3d.zig");
const det = @import("../math.zig").det;
const Geometry = @import("geometry.zig").Geometry;

const Vec3 = m3.Vec3;

pub const Error = error{
    NoGeometry,
    /// A setting is zero or negative where it must not be, or the level is too large for the cell size.
    BadSettings,
    NoWalkable,
    /// The blob is not a navigation mesh: truncated, damaged or from another version.
    BadBlob,
    BuildFailed,
    OutOfMemory,
};

/// What a bake needs to know about the agent and the grid. Lengths are in meters.
pub const BakeSettings = struct {
    cell_size: f32 = 0.2,
    cell_height: f32 = 0.1,
    agent_radius: f32 = 0.4,
    agent_height: f32 = 1.8,
    max_climb: f32 = 0.4,
    /// Steeper floors are not walkable, in degrees from horizontal.
    max_slope_deg: f32 = 45,
    /// Walkable areas smaller than this many cells across are dropped.
    min_region_size: f32 = 8,
    merge_region_size: f32 = 20,
    edge_max_len: f32 = 12,
    /// How far the outline may stray from the sampled edge, in cells.
    edge_max_error: f32 = 1.3,
    /// Spacing of the height samples inside polygons, in cells; 0 turns them off.
    detail_sample_dist: f32 = 6,
    detail_sample_error: f32 = 1,
};

pub const BakeResult = struct {
    /// The bytes to save: `Mesh.load` reads them. Owned by the caller.
    blob: []u8,
    polygons: u32,
};

/// Bakes `geo` into a navigation mesh. The same triangles and settings give the same bytes: nothing
/// in the bake reads the clock, a random number or the machine, and the floating point of Recast is
/// built without fused multiply-add.
pub fn bake(gpa: std.mem.Allocator, geo: *const Geometry, s: BakeSettings) Error!BakeResult {
    var cs: c.NavBakeSettings = .{
        .cell_size = s.cell_size,
        .cell_height = s.cell_height,
        .agent_radius = s.agent_radius,
        .agent_height = s.agent_height,
        .max_climb = s.max_climb,
        .walkable_cos = det.cos(s.max_slope_deg * (std.math.pi / 180.0)),
        .min_region_size = s.min_region_size,
        .merge_region_size = s.merge_region_size,
        .edge_max_len = s.edge_max_len,
        .edge_max_error = s.edge_max_error,
        .detail_sample_dist = s.detail_sample_dist,
        .detail_sample_error = s.detail_sample_error,
    };
    var blob: [*c]u8 = null;
    var size: c_int = 0;
    var polys: c_int = 0;
    const rc = c.nav_bake(geo.verts.items.ptr, @intCast(geo.verts.items.len / 3), geo.tris.items.ptr, @intCast(geo.tris.items.len / 3), &cs, &blob, &size, &polys);
    switch (rc) {
        c.NAV_OK => {},
        c.NAV_ERR_NO_GEOMETRY => return error.NoGeometry,
        c.NAV_ERR_BAD_SETTINGS => return error.BadSettings,
        c.NAV_ERR_NO_WALKABLE => return error.NoWalkable,
        c.NAV_ERR_OUT_OF_MEMORY => return error.OutOfMemory,
        else => return error.BuildFailed,
    }
    defer c.nav_blob_free(blob);
    const out = try gpa.dupe(u8, blob[0..@intCast(size)]);
    return .{ .blob = out, .polygons = @intCast(polys) };
}

pub const PathStatus = enum {
    found,
    /// The end point is not reachable from the start: the path leads to the nearest point that is.
    partial,
    /// A point is too far from the mesh (more than `Query.extents` away), or the search failed.
    none,
};

pub const Path = struct {
    pub const max_corners = 32;
    corners: [max_corners]Vec3 = undefined,
    len: u32 = 0,
    status: PathStatus = .none,

    pub fn slice(p: *const Path) []const Vec3 {
        return p.corners[0..p.len];
    }
};

pub const Polygon = struct {
    pub const max_corners = 6;
    corners: [max_corners]Vec3 = undefined,
    len: u32 = 0,

    pub fn slice(p: *const Polygon) []const Vec3 {
        return p.corners[0..p.len];
    }
};

/// A loaded navigation mesh, shared read-only by any number of threads. Make a `Query` per thread.
pub const Mesh = struct {
    handle: *c.NavMesh3D,

    pub fn load(blob: []const u8) Error!Mesh {
        var err: c_int = 0;
        const h = c.nav_mesh_load(blob.ptr, @intCast(blob.len), &err) orelse return if (err == c.NAV_ERR_OUT_OF_MEMORY) error.OutOfMemory else error.BadBlob;
        return .{ .handle = h };
    }

    pub fn deinit(m: *Mesh) void {
        c.nav_mesh_free(m.handle);
        m.* = undefined;
    }

    pub fn polygonCount(m: Mesh) u32 {
        return @intCast(c.nav_mesh_poly_count(m.handle));
    }

    /// Polygon `index` (below `polygonCount`), or null past the end.
    pub fn polygon(m: Mesh, index: u32) ?Polygon {
        var buf: [Polygon.max_corners * 3]f32 = undefined;
        const n = c.nav_mesh_poly_verts(m.handle, @intCast(index), &buf, Polygon.max_corners);
        if (n <= 0) return null;
        var out: Polygon = .{ .len = @intCast(n) };
        for (0..out.len) |i| out.corners[i] = Vec3.v(buf[i * 3], buf[i * 3 + 1], buf[i * 3 + 2]);
        return out;
    }

    /// A query object for one thread. Free it before the mesh.
    pub fn query(m: Mesh) Error!Query {
        const q = c.nav_query_new(m.handle) orelse return error.OutOfMemory;
        return .{ .handle = q };
    }
};

/// Path searches on a mesh. Detour query objects are not thread-safe: one `Query` serves one thread
/// at a time.
pub const Query = struct {
    handle: *c.NavQuery,
    /// Half sizes of the box around a point in which the nearest mesh polygon is looked for. A
    /// point farther than this from the mesh is off it.
    extents: Vec3 = .{ .x = 1, .y = 2, .z = 1 },

    pub fn deinit(q: *Query) void {
        c.nav_query_free(q.handle);
        q.* = undefined;
    }

    pub fn findPath(q: *Query, start: Vec3, end: Vec3, out: *Path) void {
        const s = [3]f32{ start.x, start.y, start.z };
        const e = [3]f32{ end.x, end.y, end.z };
        const ext = [3]f32{ q.extents.x, q.extents.y, q.extents.z };
        var buf: [Path.max_corners * 3]f32 = undefined;
        var n: c_int = 0;
        const rc = c.nav_find_path(q.handle, &s, &e, &ext, &buf, Path.max_corners, &n);
        out.len = 0;
        out.status = switch (rc) {
            c.NAV_PATH_FOUND => .found,
            c.NAV_PATH_PARTIAL => .partial,
            else => .none,
        };
        if (out.status == .none) return;
        out.len = @intCast(n);
        for (0..out.len) |i| out.corners[i] = Vec3.v(buf[i * 3], buf[i * 3 + 1], buf[i * 3 + 2]);
    }

    /// The point of the mesh nearest to `p`, or null when none is within `extents`.
    pub fn nearestPoint(q: *Query, p: Vec3) ?Vec3 {
        const pt = [3]f32{ p.x, p.y, p.z };
        const ext = [3]f32{ q.extents.x, q.extents.y, q.extents.z };
        var out: [3]f32 = undefined;
        if (c.nav_nearest_point(q.handle, &pt, &ext, &out) == 0) return null;
        return Vec3.v(out[0], out[1], out[2]);
    }

    /// Walks a straight line over the mesh from `from` to `to`. Returns where it leaves the mesh
    /// (an edge: a wall or a drop), or null when the way is clear. A `from` off the mesh counts as
    /// blocked at `from`.
    pub fn raycast(q: *Query, from: Vec3, to: Vec3) ?Vec3 {
        const s = [3]f32{ from.x, from.y, from.z };
        const e = [3]f32{ to.x, to.y, to.z };
        const ext = [3]f32{ q.extents.x, q.extents.y, q.extents.z };
        var hit: [3]f32 = undefined;
        return switch (c.nav_raycast(q.handle, &s, &e, &ext, &hit)) {
            1 => Vec3.v(hit[0], hit[1], hit[2]),
            0 => null,
            else => from,
        };
    }
};
