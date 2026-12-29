const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const geometry = @import("geometry.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const mesh = @import("mesh.zig");
const navfile = @import("../navfile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Vec3 = m3.Vec3;
const gpa = fileio.uncounted;

pub const Error = mesh.Error || error{
    FileNotFound,
    WriteFailed,
    /// `bakeLevel` on a world that `bakeFrom` was not called for.
    NoBakeSource,
};

pub const stamp_ext = navfile.stamp_ext;

/// The navigation mesh of a level: how to bake it and where the baked file is. Put one on an entity
/// of the scene. The nav system loads `asset` when the first agent needs it; `bake` makes the file.
pub const NavMesh3D = struct {
    pub const scene_group = "Navigation";
    pub const scene_needs = .{ .install = @import("nav3d.zig"), .call = "nav3d.install" };
    pub const scene_dims = .@"3d";
    /// The baked file (`.navmesh`), in the asset folder. Empty: no mesh until the game sets one.
    asset: []const u8 = "",
    /// Radius of the agent, in meters. The bake keeps the mesh this far from walls, rounded up to whole
    /// `cell_size` cells.
    agent_radius: f32 = 0.4,
    /// Height of the agent, in meters. The bake leaves out floor with less headroom than this.
    agent_height: f32 = 1.8,
    /// Steepest floor the agent walks, in degrees.
    max_slope_deg: f32 = 45,
    /// Tallest step the agent walks up, in meters. The bake rounds it down to whole `cell_height` cells.
    max_climb: f32 = 0.4,
    /// Width of a cell of the bake's grid, in meters. Smaller cells follow the level closer and take longer
    /// to bake.
    cell_size: f32 = 0.2,
    /// Height of a cell of the bake's grid, in meters. `agent_height` and `max_climb` are counted in
    /// these cells.
    cell_height: f32 = 0.1,

    pub const scene_hints = .{
        .asset = .{ .asset = .data, .ext = ".navmesh" },
    };

    pub fn sceneNotes(n: *const NavMesh3D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        _ = e;
        const state = w.resource(Nav) orelse return;
        if (firstNavMesh(w) != @constCast(n)) return out.info("not used: a scene has one navigation mesh, the first NavMesh3D", .{});
        if (n.asset.len == 0) return out.info("no file: name one in asset, then bake", .{});
        resolve(w);
        const loaded = state.mesh orelse return out.problem("{s} is missing or does not load: bake it", .{n.asset});
        out.info("{d} polygons, {d} bytes", .{ loaded.polygonCount(), state.bytes });
        navfile.staleNote(out, "nav3d", n.asset, levelHash(w), state.stamp);
    }

    pub fn bakeSettings(n: NavMesh3D) mesh.BakeSettings {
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
    /// Loading from the `NavMesh3D` component failed: not tried again.
    failed: bool = false,
    bytes: usize = 0,
    /// The `sourceHash` the loaded mesh was baked from, when its file has a stamp.
    stamp: ?u64 = null,
    source: ?BakeSource = null,
    /// `sourceHash` as `levelHash` last computed it; null after `levelChanged`.
    level_hash: ?u64 = null,
    hash_runs: u32 = 0,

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
        n.bytes = blob.len;
        n.stamp = null;
    }

    /// The query object of the calling thread.
    pub fn query(n: *Nav) ?*mesh.Query {
        if (n.mesh == null) return null;
        return &n.queries[ecs.jobs.thread_index];
    }
};

pub fn insert(w: *ecs.World) void {
    if (w.resource(Nav) == null) w.insertResource(Nav{});
}

fn navOf(w: *ecs.World) *Nav {
    return w.resource(Nav) orelse @panic("nav3d: not installed (call nav3d.install)");
}

pub fn setBlob(w: *ecs.World, blob: []const u8) mesh.Error!void {
    try navOf(w).set(w, blob);
}

pub fn load(w: *ecs.World, asset: []const u8) Error!void {
    const files = &(Assets.of(w) orelse return error.FileNotFound).files;
    const bytes = files.read(asset) orelse return error.FileNotFound;
    defer fileio.alloc.free(bytes);
    try setBlob(w, bytes);
    navOf(w).stamp = readStamp(files, asset);
}

pub const saveStamp = navfile.saveStamp;
pub const readStamp = navfile.readStamp;

pub const BakeSource = struct {
    collect: *const fn (w: *ecs.World, g: *geometry.Geometry) geometry.Geometry.Error!void,
    hash: *const fn (w: *ecs.World, settings: mesh.BakeSettings) u64,
};

/// Call it after `install`.
pub fn bakeFrom(w: *ecs.World, Layer: type) void {
    const T = struct {
        fn collect(world: *ecs.World, g: *geometry.Geometry) geometry.Geometry.Error!void {
            return geometry.collectStatic(world, Layer, g);
        }
        fn hash(world: *ecs.World, settings: mesh.BakeSettings) u64 {
            return geometry.sourceHash(world, Layer, settings);
        }
    };
    navOf(w).source = .{ .collect = T.collect, .hash = T.hash };
}

pub fn bakeLevel(w: *ecs.World, alloc: std.mem.Allocator) Error!mesh.BakeResult {
    const src = navOf(w).source orelse return error.NoBakeSource;
    var geo = geometry.Geometry.init(alloc);
    defer geo.deinit();
    try src.collect(w, &geo);
    return mesh.bake(alloc, &geo, levelSettings(w));
}

fn levelSettings(w: *ecs.World) mesh.BakeSettings {
    return if (firstNavMesh(w)) |n| n.bakeSettings() else .{};
}

/// `geometry.sourceHash` of the level and the settings `bakeLevel` would bake now; null when
/// `bakeFrom` was not called. Equal to the stamp of the loaded mesh while the mesh is up to date.
/// It reads every static collider on each call: `levelHash` keeps the result.
pub fn sourceHash(w: *ecs.World) ?u64 {
    const n = navOf(w);
    const src = n.source orelse return null;
    n.hash_runs += 1;
    return src.hash(w, levelSettings(w));
}

/// `sourceHash`, computed on the first call and again only after `levelChanged`. The Inspector's
/// stale note reads this one, so an editor calls `levelChanged` when an edit changed the world.
pub fn levelHash(w: *ecs.World) ?u64 {
    const n = navOf(w);
    if (n.level_hash == null) n.level_hash = sourceHash(w);
    return n.level_hash;
}

pub fn levelChanged(w: *ecs.World) void {
    navOf(w).level_hash = null;
}

pub fn sourceHashRuns(w: *ecs.World) u32 {
    return navOf(w).hash_runs;
}

pub fn setBaked(w: *ecs.World, blob: []const u8, stamp: u64) mesh.Error!void {
    try setBlob(w, blob);
    navOf(w).stamp = stamp;
}

pub fn loadedStamp(w: *ecs.World) ?u64 {
    return navOf(w).stamp;
}

/// The mesh the world's queries run on, or null. Valid until the next `load` or `setBlob`.
pub fn loadedMesh(w: *ecs.World) ?mesh.Mesh {
    return navOf(w).mesh;
}

pub fn dataSets() [1]scene.DataSet {
    return .{navfile.dataSet("navmesh", ".navmesh")};
}

pub const save = navfile.save;

/// Bakes the static colliders of the world (see `geometry.collectStatic`; run one `update` first).
/// With `settings` null, the first `NavMesh3D` component gives them, else the defaults. The caller
/// frees `blob`; `setBlob` and `save` take it.
pub fn bakeWorld(w: *ecs.World, Layer: type, alloc: std.mem.Allocator, settings: ?mesh.BakeSettings) mesh.Error!mesh.BakeResult {
    var geo = geometry.Geometry.init(alloc);
    defer geo.deinit();
    try geometry.collectStatic(w, Layer, &geo);
    var s: mesh.BakeSettings = .{};
    if (settings) |given| {
        s = given;
    } else if (firstNavMesh(w)) |n| s = n.bakeSettings();
    return mesh.bake(alloc, &geo, s);
}

pub fn firstNavMesh(w: *ecs.World) ?*NavMesh3D {
    var it = w.query(.{*NavMesh3D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(NavMesh3D)) |*n| return n;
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
        log.warn("nav3d: warning: cannot load '{s}': {s}\n", .{ comp.asset, @errorName(err) });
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
