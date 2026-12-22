const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const prof = @import("../ecs/prof.zig");
const fileio = @import("../fileio.zig");
const m3 = @import("../math3d.zig");
const geometry = @import("geometry.zig");
const mesh = @import("mesh.zig");

const Vec3 = m3.Vec3;
const gpa = std.heap.c_allocator;

pub const Error = mesh.Error || error{ FileNotFound, WriteFailed };

/// The navigation mesh of a level: how to bake it and where the baked file is. Put one on an entity
/// of the scene. The nav system loads `asset` when the first agent needs it; `bake` makes the file.
pub const NavMesh = struct {
    pub const scene_dims = .@"3d";
    /// The baked file (`.navmesh`), in the asset folder. Empty: no mesh until the game sets one.
    asset: []const u8 = "",
    agent_radius: f32 = 0.4,
    agent_height: f32 = 1.8,
    /// Steepest floor the agent walks, in degrees.
    max_slope_deg: f32 = 45,
    max_climb: f32 = 0.4,
    cell_size: f32 = 0.2,
    cell_height: f32 = 0.1,

    pub const scene_hints = .{
        .asset = .{ .asset = .other },
    };

    pub fn bakeSettings(n: NavMesh) mesh.BakeSettings {
        return .{
            .cell_size = n.cell_size,
            .cell_height = n.cell_height,
            .agent_radius = n.agent_radius,
            .agent_height = n.agent_height,
            .max_climb = n.max_climb,
            .max_slope_deg = n.max_slope_deg,
        };
    }
};

pub const Nav = struct {
    mesh: ?mesh.Mesh = null,
    queries: []mesh.Query = &.{},
    /// Loading from the `NavMesh` component failed: not tried again.
    failed: bool = false,

    pub fn deinit(n: *Nav) void {
        n.release();
    }

    fn release(n: *Nav) void {
        for (n.queries) |*q| q.deinit();
        if (n.queries.len > 0) gpa.free(n.queries);
        n.queries = &.{};
        if (n.mesh) |*m| m.deinit();
        n.mesh = null;
    }

    pub fn set(n: *Nav, w: *ecs.World, blob: []const u8) mesh.Error!void {
        var m = try mesh.Mesh.load(blob);
        errdefer m.deinit();
        const count = w.pool.n_workers + 1;
        const qs = gpa.alloc(mesh.Query, count) catch return error.OutOfMemory;
        var made: usize = 0;
        errdefer {
            for (qs[0..made]) |*q| q.deinit();
            gpa.free(qs);
        }
        while (made < count) : (made += 1) qs[made] = try m.query();
        n.release();
        n.mesh = m;
        n.queries = qs;
        n.failed = false;
    }

    /// The query object of the calling thread.
    pub fn query(n: *Nav) ?*mesh.Query {
        if (n.mesh == null) return null;
        return &n.queries[prof.thread_index];
    }
};

pub fn insert(w: *ecs.World) void {
    if (w.resource(Nav) == null) w.insertResource(Nav{});
}

fn navOf(w: *ecs.World) *Nav {
    return w.resource(Nav) orelse @panic("nav: not installed (call nav.install)");
}

pub fn setBlob(w: *ecs.World, blob: []const u8) mesh.Error!void {
    try navOf(w).set(w, blob);
}

/// Reads a `.navmesh` file from the asset folder (`fileio.readAsset`) and loads it.
pub fn load(w: *ecs.World, asset: []const u8) Error!void {
    const bytes = fileio.readAsset(asset) orelse return error.FileNotFound;
    defer fileio.alloc.free(bytes);
    try setBlob(w, bytes);
}

/// Writes baked bytes to `path` (a file path, not an asset name).
pub fn save(path: [:0]const u8, blob: []const u8) Error!void {
    fileio.makeParentDirs(path);
    if (!fileio.writeFile(path, blob)) return error.WriteFailed;
}

/// Bakes the static colliders of the world (see `geometry.collectStatic`; run one `update` first).
/// With `settings` null, the first `NavMesh` component gives them, else the defaults. The caller
/// frees `blob`; `setBlob` and `save` take it.
pub fn bakeWorld(w: *ecs.World, comptime Layer: type, alloc: std.mem.Allocator, settings: ?mesh.BakeSettings) mesh.Error!mesh.BakeResult {
    var geo = geometry.Geometry.init(alloc);
    defer geo.deinit();
    try geometry.collectStatic(w, Layer, &geo);
    var s: mesh.BakeSettings = .{};
    if (settings) |given| {
        s = given;
    } else if (firstNavMesh(w)) |n| s = n.bakeSettings();
    return mesh.bake(alloc, &geo, s);
}

pub fn firstNavMesh(w: *ecs.World) ?*NavMesh {
    var it = w.query(.{*NavMesh}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(NavMesh)) |*n| return n;
    }
    return null;
}

pub fn resolve(w: *ecs.World) void {
    const n = navOf(w);
    if (n.mesh != null or n.failed) return;
    const comp = firstNavMesh(w) orelse return;
    if (comp.asset.len == 0) return;
    load(w, comp.asset) catch |err| {
        n.failed = true;
        std.debug.print("nav: warning: cannot load '{s}': {s}\n", .{ comp.asset, @errorName(err) });
    };
}

pub fn ready(w: *ecs.World) bool {
    return navOf(w).mesh != null;
}

/// The corners of the shortest path from `start` to `end`. Safe to call from jobs of the world's
/// pool: each thread has its own query object. False when the world has no mesh.
pub fn findPath(w: *ecs.World, start: Vec3, end: Vec3, out: *mesh.Path) bool {
    const q = navOf(w).query() orelse return false;
    q.findPath(start, end, out);
    return true;
}

/// The point of the mesh nearest to `p`, or null when there is none close by (or no mesh).
pub fn nearestPoint(w: *ecs.World, p: Vec3) ?Vec3 {
    const q = navOf(w).query() orelse return null;
    return q.nearestPoint(p);
}

/// Where a straight walk from `from` to `to` over the mesh meets a wall or a drop; null when the way
/// is clear (or the world has no mesh).
pub fn raycast(w: *ecs.World, from: Vec3, to: Vec3) ?Vec3 {
    const q = navOf(w).query() orelse return null;
    return q.raycast(from, to);
}
