const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const prof = @import("../ecs/prof.zig");
const fileio = @import("../fileio.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const scene_data = @import("../scene/data.zig");
const geometry = @import("geometry.zig");
const mesh = @import("mesh.zig");

const Vec3 = m3.Vec3;
const gpa = std.heap.c_allocator;

pub const Error = mesh.Error || error{
    FileNotFound,
    WriteFailed,
    /// `bakeLevel` on a world that `bakeFrom` was not called for.
    NoBakeSource,
};

pub const stamp_ext = ".stamp";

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
        .asset = .{ .asset = .data, .ext = ".navmesh" },
    };

    pub fn sceneNotes(n: *const NavMesh, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        _ = e;
        const state = w.resource(Nav) orelse return;
        if (firstNavMesh(w) != @constCast(n)) return out.add(true, "not used: a scene has one navigation mesh, the first NavMesh", .{});
        if (n.asset.len == 0) return out.add(true, "no file: name one in asset, then bake", .{});
        resolve(w);
        const loaded = state.mesh orelse return out.add(false, "{s} is missing or does not load: bake it", .{n.asset});
        out.add(true, "{d} polygons, {d} bytes", .{ loaded.polygonCount(), state.bytes });
        const now = levelHash(w) orelse return out.add(true, "nav.bakeFrom was not called: cannot tell whether the mesh is stale", .{});
        const baked = state.stamp orelse return out.add(true, "no {s}{s}: cannot tell whether the mesh is stale", .{ n.asset, stamp_ext });
        if (now == baked) out.add(true, "up to date with the level", .{}) else out.add(false, "stale: the static colliders or these settings changed since the bake", .{});
    }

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

pub fn load(w: *ecs.World, asset: []const u8) Error!void {
    const bytes = fileio.readAsset(asset) orelse return error.FileNotFound;
    defer fileio.alloc.free(bytes);
    try setBlob(w, bytes);
    navOf(w).stamp = readStamp(asset);
}

/// Writes the stamp of a baked file at `path` plus `stamp_ext`: one line of text with the `sourceHash` of the level
/// the mesh was baked from.
pub fn saveStamp(path: []const u8, hash: u64) Error!void {
    var pb: [600]u8 = undefined;
    var tb: [64]u8 = undefined;
    const full = std.fmt.bufPrintSentinel(&pb, "{s}{s}", .{ path, stamp_ext }, 0) catch return error.WriteFailed;
    const text = std.fmt.bufPrint(&tb, "{s}{x:0>16}\n", .{ stamp_prefix, hash }) catch unreachable;
    if (!fileio.writeFile(full, text)) return error.WriteFailed;
}

const stamp_prefix = "navmesh source ";

/// The stamp of the asset `asset`, or null when it has none or the file is not a stamp.
pub fn readStamp(asset: []const u8) ?u64 {
    var pb: [600]u8 = undefined;
    const name = std.fmt.bufPrint(&pb, "{s}{s}", .{ asset, stamp_ext }) catch return null;
    const text = fileio.readAsset(name) orelse return null;
    defer fileio.alloc.free(text);
    const line = std.mem.trim(u8, text, " \r\n");
    if (!std.mem.startsWith(u8, line, stamp_prefix)) return null;
    return std.fmt.parseInt(u64, line[stamp_prefix.len..], 16) catch null;
}

pub const BakeSource = struct {
    collect: *const fn (w: *ecs.World, g: *geometry.Geometry) geometry.Geometry.Error!void,
    hash: *const fn (w: *ecs.World, settings: mesh.BakeSettings) u64,
};

/// Call it after `install`.
pub fn bakeFrom(w: *ecs.World, comptime Layer: type) void {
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
    const T = struct {
        const fields: scene.Field = .{ .name = "navmesh", .kind = .@"struct", .type_name = "navmesh" };
        var unused: u8 = 0;
        fn get(_: *anyopaque, _: []const u8, _: *scene.Diag) scene_data.Error![]u8 {
            return error.FileNotFound;
        }
        fn reload(_: *anyopaque, _: []const u8, _: *scene.Diag) scene_data.Error!void {}
        fn text(_: *anyopaque, _: []const u8, _: *std.Io.Writer) scene_data.Error!void {
            return error.FileNotFound;
        }
        fn dirty(_: *anyopaque, _: []const u8) bool {
            return false;
        }
        fn setDirty(_: *anyopaque, _: []const u8, _: bool) void {}
        fn eql(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
        fn paths(_: *anyopaque, _: std.mem.Allocator, _: *std.ArrayList([]const u8)) scene_data.Error!void {}
    };
    return .{.{
        .name = "navmesh",
        .ext = ".navmesh",
        .fields = T.fields,
        .edit = false,
        .root = .assets,
        .size = 0,
        .ctx = &T.unused,
        .getFn = T.get,
        .reloadFn = T.reload,
        .textFn = T.text,
        .dirtyFn = T.dirty,
        .setDirtyFn = T.setDirty,
        .eqlFn = T.eql,
        .paths = T.paths,
    }};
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
