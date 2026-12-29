const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const geometry = @import("geometry.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const mesh = @import("mesh.zig");
const navfile = @import("../navfile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const gpa = fileio.uncounted;

pub const Error = mesh.Error || error{
    FileNotFound,
    WriteFailed,
    /// `bakeLevel` or `rebake` on a world that `bakeFrom` was not called for.
    NoBakeSource,
};

pub const stamp_ext = navfile.stamp_ext;

/// The navigation mesh of a level: how to bake it and where a baked file is. Put one on an entity of
/// the scene; a scene has one, the first. The system makes the mesh when the first agent needs it:
///
/// - `asset` names a baked file (`.navmesh2d`) in the asset folder: it is loaded and used as it is.
///   That is the shipping path, the same bytes on every machine.
/// - Without a file, and after `bakeFrom`, the mesh is baked from the static colliders at run
///   time, and baked again whenever a static collider is added, removed or moved (`rebake`).
///   A 2D level bakes in milliseconds, so this is the easy path and the one for levels that change.
pub const NavMesh2D = struct {
    pub const scene_group = "Navigation";
    pub const scene_needs = .{ .install = @import("nav2d.zig"), .call = "nav2d.install" };
    pub const scene_dims = .@"2d";
    /// A baked `.navmesh2d` file in the asset folder, loaded as it is. Empty means the mesh is baked from
    /// the static colliders at run time, once the game called `bakeFrom`.
    asset: []const u8 = "",
    /// The agent is a disc of this radius, in pixels.
    agent_radius: f32 = 8,
    /// Largest gap, in pixels, between a round shape and the polygon that stands for it.
    arc_error: f32 = 0.25,
    /// Bake again when the static colliders change (only without a baked file).
    rebake: bool = true,

    pub const scene_hints = .{
        .asset = .{ .asset = .data, .ext = ".navmesh2d" },
    };

    pub fn sceneNotes(n: *const NavMesh2D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        _ = e;
        const state = w.resource(Nav) orelse return;
        if (firstNavMesh(w) != @constCast(n)) return out.info("not used: a scene has one navigation mesh, the first NavMesh2D", .{});
        resolve(w);
        const triangles = if (state.mesh) |*loaded| loaded.tris.len else 0;
        if (n.asset.len == 0) {
            if (state.mesh == null) return out.info("no mesh: name a file in asset and bake, or call nav2d.bakeFrom", .{});
            return out.info("{d} triangles, baked from the colliders at run time", .{triangles});
        }
        if (!state.from_file) return out.problem("{s} is missing or does not load: bake it", .{n.asset});
        out.info("{d} triangles", .{triangles});
        navfile.staleNote(out, "nav2d", n.asset, levelHash(w), state.stamp);
    }

    pub fn bakeSettings(n: NavMesh2D) mesh.BakeSettings {
        return .{ .agent_radius = n.agent_radius, .arc_error = n.arc_error };
    }
};

pub const Source = struct {
    collect: *const fn (w: *ecs.World, alloc: std.mem.Allocator, out: *std.ArrayList(geometry.Obstacle)) anyerror!void,
};

pub const Nav = struct {
    mesh: ?mesh.Mesh = null,
    queries: []mesh.Query = &.{},
    failed: bool = false,
    from_file: bool = false,
    source: ?Source = null,
    baked_hash: ?u64 = null,
    stamp: ?u64 = null,
    level_hash: ?u64 = null,
    hash_runs: u32 = 0,
    rebakes: u32 = 0,
    bytes: usize = 0,
    debug_draw: bool = false,

    pub fn deinit(n: *Nav) void {
        n.release();
    }

    fn release(n: *Nav) void {
        for (n.queries) |*q| q.deinit();
        if (n.queries.len > 0) gpa.free(n.queries);
        n.queries = &.{};
        if (n.mesh) |*mm| mm.deinit();
        n.mesh = null;
    }

    fn adopt(n: *Nav, w: *ecs.World, new: mesh.Mesh) mesh.Error!void {
        const count = w.pool.n_workers + 1;
        n.release();
        n.mesh = new;
        const qs = gpa.alloc(mesh.Query, count) catch return error.OutOfMemory;
        var made: usize = 0;
        errdefer {
            for (qs[0..made]) |*q| q.deinit();
            gpa.free(qs);
        }
        while (made < count) : (made += 1) qs[made] = mesh.Query.init(gpa, &n.mesh.?) catch return error.OutOfMemory;
        n.queries = qs;
        n.failed = false;
        n.bytes = n.mesh.?.bytes();
        n.from_file = false;
        n.stamp = null;
    }

    pub fn query(n: *Nav) ?*mesh.Query {
        if (n.mesh == null or n.queries.len == 0) return null;
        return &n.queries[@min(ecs.jobs.thread_index, n.queries.len - 1)];
    }
};

pub fn insert(w: *ecs.World) void {
    if (w.resource(Nav) == null) w.insertResource(Nav{});
}

fn navOf(w: *ecs.World) *Nav {
    return w.resource(Nav) orelse @panic("nav2d: not installed (call nav2d.install)");
}

pub fn setBlob(w: *ecs.World, blob: []const u8) mesh.Error!void {
    const loaded = try mesh.Mesh.load(gpa, blob);
    try navOf(w).adopt(w, loaded);
}

/// Uses `new`, which the world owns from now on.
pub fn setMesh(w: *ecs.World, new: mesh.Mesh) mesh.Error!void {
    try navOf(w).adopt(w, new);
}

pub fn load(w: *ecs.World, asset: []const u8) Error!void {
    const files = &(Assets.of(w) orelse return error.FileNotFound).files;
    const bytes = files.read(asset) orelse return error.FileNotFound;
    defer fileio.alloc.free(bytes);
    try setBaked(w, bytes, navfile.readStamp(files, asset));
}

/// Uses `blob` as a baked file whose stamp is `stamp`: the mesh is not baked again at run time.
pub fn setBaked(w: *ecs.World, blob: []const u8, stamp: ?u64) mesh.Error!void {
    try setBlob(w, blob);
    const n = navOf(w);
    n.from_file = true;
    n.stamp = stamp;
}

pub fn loadedStamp(w: *ecs.World) ?u64 {
    return navOf(w).stamp;
}

/// Writes `blob` (from `Mesh.save`) to `path`, a file path and not an asset name.
pub const save = navfile.save;
pub const saveStamp = navfile.saveStamp;
pub const readStamp = navfile.readStamp;

pub fn dataSets() [1]scene.DataSet {
    return .{navfile.dataSet("navmesh2d", ".navmesh2d")};
}

/// Lets the module read the static colliders of the world: `Layer` is the game's collider layer
/// enum. Call it after `install`.
pub fn bakeFrom(w: *ecs.World, Layer: type) void {
    const T = struct {
        fn collect(world: *ecs.World, alloc: std.mem.Allocator, out: *std.ArrayList(geometry.Obstacle)) anyerror!void {
            return geometry.collectStatic(world, Layer, alloc, out);
        }
    };
    navOf(w).source = .{ .collect = T.collect };
}

pub fn firstNavMesh(w: *ecs.World) ?*NavMesh2D {
    var it = w.query(.{*NavMesh2D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(NavMesh2D)) |*n| return n;
    }
    return null;
}

fn levelSettings(w: *ecs.World) mesh.BakeSettings {
    return if (firstNavMesh(w)) |n| n.bakeSettings() else .{};
}

/// Bakes the static colliders of the world (see `geometry.collectStatic`). With `settings` null the
/// first `NavMesh2D` gives them, else the defaults. The caller owns the mesh: `Mesh.save` makes the
/// bytes of the file, `setMesh` hands it to the world.
pub fn bakeWorld(w: *ecs.World, Layer: type, alloc: std.mem.Allocator, settings: ?mesh.BakeSettings) Error!mesh.Mesh {
    var obstacles: std.ArrayList(geometry.Obstacle) = .empty;
    defer obstacles.deinit(alloc);
    geometry.collectStatic(w, Layer, alloc, &obstacles) catch return error.OutOfMemory;
    return mesh.bake(alloc, obstacles.items, null, settings orelse levelSettings(w), null);
}

pub fn bakeLevel(w: *ecs.World, alloc: std.mem.Allocator) Error!mesh.Mesh {
    const src = navOf(w).source orelse return error.NoBakeSource;
    var obstacles: std.ArrayList(geometry.Obstacle) = .empty;
    defer obstacles.deinit(alloc);
    src.collect(w, alloc, &obstacles) catch return error.OutOfMemory;
    return mesh.bake(alloc, obstacles.items, null, levelSettings(w), null);
}

/// `geometry.sourceHash` of the level and the settings `bakeLevel` would bake now. Null when
/// `bakeFrom` was not called. Equal to the stamp of the loaded file while the file is up to date.
/// It reads every static collider on each call: `levelHash` keeps the result.
pub fn sourceHash(w: *ecs.World) ?u64 {
    const n = navOf(w);
    const src = n.source orelse return null;
    var obstacles: std.ArrayList(geometry.Obstacle) = .empty;
    defer obstacles.deinit(gpa);
    src.collect(w, gpa, &obstacles) catch @panic("nav2d: out of memory");
    n.hash_runs += 1;
    const s = levelSettings(w);
    return geometry.sourceHash(obstacles.items, s.agent_radius, s.arc_error);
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

fn bakeFromSource(o: struct { w: *ecs.World, force: bool }) Error!void {
    const n = navOf(o.w);
    const src = n.source orelse return error.NoBakeSource;
    var obstacles: std.ArrayList(geometry.Obstacle) = .empty;
    defer obstacles.deinit(gpa);
    src.collect(o.w, gpa, &obstacles) catch return error.OutOfMemory;
    const s = levelSettings(o.w);
    const h = geometry.sourceHash(obstacles.items, s.agent_radius, s.arc_error);
    if (!o.force and n.baked_hash != null and n.baked_hash.? == h) return;
    n.baked_hash = h;
    const baked = try mesh.bake(gpa, obstacles.items, null, s, null);
    try n.adopt(o.w, baked);
    n.rebakes += 1;
}

/// Bakes the level again now (after `bakeFrom`), even when no collider changed. A world that used a
/// baked file follows the colliders from then on.
pub fn rebake(w: *ecs.World) Error!void {
    return bakeFromSource(.{ .w = w, .force = true });
}

pub fn rebakeCount(w: *ecs.World) u32 {
    return navOf(w).rebakes;
}

/// Makes the mesh the first agent needs: loads the file of the `NavMesh2D`, or bakes the colliders and bakes
/// again when they changed. Cheap when nothing changed (one pass over the static colliders).
pub fn resolve(w: *ecs.World) void {
    const n = navOf(w);
    const comp = firstNavMesh(w) orelse return;
    if (n.mesh == null and !n.failed and comp.asset.len > 0) {
        load(w, comp.asset) catch |err| {
            n.failed = true;
            log.warn("nav2d: warning: cannot load '{s}': {s}\n", .{ comp.asset, @errorName(err) });
        };
    }
    if (n.from_file or n.source == null) return;
    if (n.mesh != null and !comp.rebake) return;
    bakeFromSource(.{ .w = w, .force = false }) catch |err| {
        if (err != error.OutOfMemory) return;
        @panic("nav2d: out of memory");
    };
}

pub fn ready(w: *ecs.World) bool {
    return navOf(w).mesh != null;
}

/// The mesh the world's queries run on, or null. Valid until the next load or bake.
pub fn loadedMesh(w: *ecs.World) ?*const mesh.Mesh {
    const n = navOf(w);
    return if (n.mesh != null) &n.mesh.? else null;
}

pub fn debugDraw(w: *ecs.World) bool {
    return navOf(w).debug_draw;
}

/// The corners of the shortest path from `start` to `end`. Safe to call from jobs of the world's
/// pool: each thread has its own query object. False when the world has no mesh.
pub fn findPath(w: *ecs.World, start: Vec2, end: Vec2, out: *mesh.Path) bool {
    const q = navOf(w).query() orelse return false;
    q.findPath(start, end, out);
    return true;
}

/// The point of the mesh nearest to `p`, or null when there is no mesh.
pub fn nearestPoint(w: *ecs.World, p: Vec2) ?Vec2 {
    const q = navOf(w).query() orelse return null;
    return q.nearestPoint(p);
}

/// Where a straight walk from `from` to `to` over the mesh meets a wall; null when the way is clear
/// (or the world has no mesh).
pub fn raycast(w: *ecs.World, from: Vec2, to: Vec2) ?Vec2 {
    const q = navOf(w).query() orelse return null;
    return q.raycast(from, to);
}
