//! `Physics2D`: the resource that owns the Box2D world, plus the queries on it.
const b2 = @import("box2d");
const cfg = @import("../ecs/config.zig");
const ecs = @import("../ecs/ecs.zig");
const events = @import("events.zig");
const fileio = @import("../fileio.zig");
const jobs = @import("../ecs/jobs.zig");
const layers = @import("layers.zig");
const m = @import("../math.zig");
const Shape = @import("components.zig").Shape;
const std = @import("std");

const Vec2 = m.Vec2;
const Entity = cfg.Entity;
const gpa = fileio.uncounted;

/// Per Box2D shape, indexed by the shape's slot: which entity owns it and what it is. A flat array
/// so that a query result or an event maps to an entity without hashing or touching Box2D.
pub const ShapeInfo = struct {
    entity: Entity = Entity.null_entity,
    flags: u8 = 0,
    /// One-way shapes: y of the top edge relative to the body origin (rotation is ignored).
    top: f32 = 0,

    pub const trigger: u8 = 1;
    pub const one_way: u8 = 2;
    /// The shape is on a dynamic body.
    pub const dynamic: u8 = 4;
    /// The shape is a sensor of the trigger tiles of a tile map, one of several on its body.
    pub const tile_sensor: u8 = 8;
    /// Slot in use.
    pub const used: u8 = 128;
};

/// The overlaps of one entity with the sensors of one tile map.
pub const TileTouch = struct {
    /// Sensors of the map the entity overlaps now.
    count: u32 = 0,
    /// The body of the map was built again while the entity was inside, and no step has run since. The
    /// entity gets no second enter when it is still inside after that step, and its exit when it is not.
    carried: bool = false,
};

pub const TileBody = struct {
    body: b2.b2BodyId,
    shapes: std.ArrayList(b2.b2ShapeId) = .empty,
    version: u32,
    generation: u32,
    at: @import("../transform.zig").GlobalTransform2D,
    layer: u8,
};

pub const Hit = struct {
    entity: Entity,
    point: Vec2,
    normal: Vec2,
    /// Fraction of `from -> to` where the ray hit.
    fraction: f32,
};

pub const QueryOptions = struct {
    /// An entity whose colliders are skipped, usually the caster itself.
    ignore: ?Entity = null,
};

pub const Config = struct {
    gravity: Vec2,
    units_per_meter: f32 = 48,
    substeps: u32 = 4,
    /// Box2D threads, the calling thread included, at most the ECS workers plus one. null: 8.
    workers: ?u32 = null,
    masks: [layers.max_layers]u64 = @splat(0),
};

/// Box2D runs its parallel work as tasks. Each one is a one-index job on the ECS worker pool.
const TaskBox = struct {
    task: *const fn (?*anyopaque) callconv(.c) void,
    ctx: ?*anyopaque,
};

pub const TaskRing = struct {
    pool: *jobs.Pool,
    next: std.atomic.Value(u32) = .init(0),
    boxes: [64]TaskBox = undefined,
};

fn runBox(ctx: *anyopaque, _: u32, _: u32) void {
    const box: *TaskBox = @ptrCast(@alignCast(ctx));
    box.task(box.ctx);
}

fn enqueueTask(task: ?*const fn (?*anyopaque) callconv(.c) void, ctx: ?*anyopaque, user: ?*anyopaque) callconv(.c) ?*anyopaque {
    const ring: *TaskRing = @ptrCast(@alignCast(user.?));
    const i = ring.next.fetchAdd(1, .monotonic) % ring.boxes.len;
    const box = &ring.boxes[i];
    box.* = .{ .task = task.?, .ctx = ctx };
    if (ring.pool.spawn(box, runBox)) |t| {
        // The task handle is the slot index plus one (Box2D reads null as "ran inline").
        return @ptrFromInt(@as(usize, t.idx) + 1);
    }
    task.?(ctx);
    return null;
}

fn finishTask(task: ?*anyopaque, user: ?*anyopaque) callconv(.c) void {
    const ring: *TaskRing = @ptrCast(@alignCast(user.?));
    ring.pool.join(.{ .idx = @intCast(@intFromPtr(task.?) - 1) });
}

/// Box2D keeps one worker busy per task during the solve, and the pool holds `max_tasks` open tasks
/// (a step has two more besides the workers').
const max_box2d_workers = jobs.Pool.max_tasks - 4;
/// Threads used when `Config.workers` is null. Box2D scales little past a handful of cores, and
/// every extra thread spins while the step runs.
const default_box2d_workers = 8;

pub const Physics2D = struct {
    id: b2.b2WorldId,
    units_per_meter: f32,
    substeps: i32,
    /// Collision mask of every layer, from the matrix. Box2D mask bits of a shape.
    masks: [layers.max_layers]u64,
    shapes: std.ArrayList(ShapeInfo) = .empty,
    bodies: std.ArrayList(Entity) = .empty,
    /// Number of one-way shapes alive; movers skip the one-way scan when it is 0.
    one_way_count: u32 = 0,
    ring: ?*TaskRing = null,
    /// Events found by movers on worker threads, one list per thread.
    thread_events: []std.ArrayList(events.Event) = &.{},
    tick_events: std.ArrayList(events.Event) = .empty,
    /// Box2D workers used by the step (1 = single threaded).
    box2d_workers: u32 = 1,
    tile_bodies: std.AutoHashMapUnmanaged(u64, TileBody) = .empty,
    /// The sensors of a tile map (the first entity, as bits) that an entity (the second) overlaps, so that
    /// the pair gets one enter and one exit whatever the number of trigger tiles it crosses.
    tile_touches: std.AutoHashMapUnmanaged([2]u64, TileTouch) = .empty,

    pub fn init(pool: *jobs.Pool, c: Config) Physics2D {
        // Process-wide in Box2D: every world in the process shares it.
        b2.b2SetLengthUnitsPerMeter(c.units_per_meter);
        var def = b2.b2DefaultWorldDef();
        def.gravity = .{ .x = c.gravity.x, .y = c.gravity.y };
        var ring: ?*TaskRing = null;
        var workers: u32 = 1;
        if (pool.n_workers > 0 and (c.workers orelse default_box2d_workers) > 1) {
            workers = @max(1, @min(c.workers orelse default_box2d_workers, pool.n_workers + 1, max_box2d_workers));
            const r = gpa.create(TaskRing) catch @panic("physics2d: out of memory");
            r.* = .{ .pool = pool };
            ring = r;
            def.workerCount = @intCast(workers);
            def.enqueueTask = @ptrCast(&enqueueTask);
            def.finishTask = @ptrCast(&finishTask);
            def.userTaskContext = r;
        }
        const lists = gpa.alloc(std.ArrayList(events.Event), pool.n_workers + 1) catch @panic("physics2d: out of memory");
        for (lists) |*l| l.* = .empty;
        return .{
            .id = b2.b2CreateWorld(&def),
            .units_per_meter = c.units_per_meter,
            .substeps = @intCast(c.substeps),
            .masks = c.masks,
            .ring = ring,
            .thread_events = lists,
            .box2d_workers = workers,
        };
    }

    /// Destroys the Box2D world. The ECS world calls it after it dropped every component, so the
    /// bodies are already gone.
    pub fn deinit(p: *Physics2D) void {
        b2.b2DestroyWorld(p.id);
        p.shapes.deinit(gpa);
        p.bodies.deinit(gpa);
        var tiles = p.tile_bodies.valueIterator();
        while (tiles.next()) |t| t.shapes.deinit(gpa);
        p.tile_bodies.deinit(gpa);
        p.tile_touches.deinit(gpa);
        for (p.thread_events) |*l| l.deinit(gpa);
        gpa.free(p.thread_events);
        p.tick_events.deinit(gpa);
        if (p.ring) |r| gpa.destroy(r);
        p.* = undefined;
    }

    // ------------------------------------------------------------------ bookkeeping

    /// Destroys the body of the tile map `map`. The entities inside its sensors keep their place in
    /// `tile_touches` as carried, for the body that replaces it; with `gone`, for a map that is no more,
    /// they are dropped.
    pub fn dropTileBody(p: *Physics2D, o: struct { map: Entity, gone: bool = false }) void {
        var t = (p.tile_bodies.fetchRemove(o.map.toBits()) orelse return).value;
        if (o.gone) p.forgetTouches(.{ .map = o.map }) else {
            var it = p.tile_touches.iterator();
            while (it.next()) |kv| {
                if (kv.key_ptr[0] == o.map.toBits()) kv.value_ptr.* = .{ .carried = true };
            }
        }
        for (t.shapes.items) |s| p.clearShape(s);
        p.clearBody(t.body);
        b2.b2DestroyBody(t.body);
        t.shapes.deinit(gpa);
    }

    /// Drops the counted overlaps of the sensors of `map`, and with `world` those of entities that are gone.
    pub fn forgetTouches(p: *Physics2D, o: struct { map: ?Entity = null, world: ?*ecs.World = null }) void {
        var drop: std.ArrayList([2]u64) = .empty;
        defer drop.deinit(gpa);
        var it = p.tile_touches.keyIterator();
        while (it.next()) |k| {
            const of_map = if (o.map) |e| k[0] == e.toBits() else false;
            const gone = if (o.world) |w| !w.isAlive(Entity.fromBits(@intCast(k[1]))) else false;
            if (of_map or gone) drop.append(gpa, k.*) catch @panic("physics2d: out of memory");
        }
        for (drop.items) |k| _ = p.tile_touches.remove(k);
    }

    pub fn setShape(p: *Physics2D, id: b2.b2ShapeId, info: ShapeInfo) void {
        const i: usize = @intCast(id.index1 - 1);
        if (i >= p.shapes.items.len) {
            const old = p.shapes.items.len;
            p.shapes.resize(gpa, i + 1) catch @panic("physics2d: out of memory");
            @memset(p.shapes.items[old..], .{});
        }
        var v = info;
        v.flags |= ShapeInfo.used;
        p.shapes.items[i] = v;
        if (info.flags & ShapeInfo.one_way != 0) p.one_way_count += 1;
    }

    pub fn setBody(p: *Physics2D, id: b2.b2BodyId, e: Entity) void {
        const i: usize = @intCast(id.index1 - 1);
        if (i >= p.bodies.items.len) {
            const old = p.bodies.items.len;
            p.bodies.resize(gpa, i + 1) catch @panic("physics2d: out of memory");
            @memset(p.bodies.items[old..], Entity.null_entity);
        }
        p.bodies.items[i] = e;
    }

    pub fn clearBody(p: *Physics2D, id: b2.b2BodyId) void {
        const i: usize = @intCast(id.index1 - 1);
        if (i < p.bodies.items.len) p.bodies.items[i] = Entity.null_entity;
    }

    /// The entity whose `Body2D` made the body `id`, or null for a body the engine did not make.
    pub fn entityOfBody(p: *const Physics2D, id: b2.b2BodyId) ?Entity {
        if (id.index1 <= 0) return null;
        const i: usize = @intCast(id.index1 - 1);
        if (i >= p.bodies.items.len or p.bodies.items[i].isNull()) return null;
        return p.bodies.items[i];
    }

    pub fn clearShape(p: *Physics2D, id: b2.b2ShapeId) void {
        const i: usize = @intCast(id.index1 - 1);
        if (i >= p.shapes.items.len) return;
        if (p.shapes.items[i].flags & ShapeInfo.one_way != 0) p.one_way_count -= 1;
        p.shapes.items[i] = .{};
    }

    pub inline fn shapeInfo(p: *const Physics2D, id: b2.b2ShapeId) ?*const ShapeInfo {
        if (id.index1 <= 0) return null;
        const i: usize = @intCast(id.index1 - 1);
        if (i >= p.shapes.items.len) return null;
        const info = &p.shapes.items[i];
        return if (info.flags & ShapeInfo.used != 0) info else null;
    }

    /// The entity whose collider is `id`.
    pub inline fn entityOf(p: *const Physics2D, id: b2.b2ShapeId) ?Entity {
        const info = p.shapeInfo(id) orelse return null;
        return info.entity;
    }

    // ------------------------------------------------------------------ info

    /// Live Box2D bodies. Every entity with `Body2D` and `Collider2D` owns one.
    pub fn bodyCount(p: *const Physics2D) usize {
        return @intCast(b2.b2World_GetCounters(p.id).bodyCount);
    }

    pub fn shapeCount(p: *const Physics2D) usize {
        return @intCast(b2.b2World_GetCounters(p.id).shapeCount);
    }

    /// Bodies Box2D is simulating right now (not asleep).
    pub fn awakeBodyCount(p: *const Physics2D) usize {
        return @intCast(b2.b2World_GetAwakeBodyCount(p.id));
    }

    pub fn setGravity(p: *Physics2D, g: Vec2) void {
        b2.b2World_SetGravity(p.id, .{ .x = g.x, .y = g.y });
    }

    // ------------------------------------------------------------------ queries

    pub fn queryFilter(mask: layers.LayerMask) b2.b2QueryFilter {
        return .{
            .categoryBits = if (mask.triggers) layers.Class.all else layers.Class.solid,
            .maskBits = mask.bits,
        };
    }

    /// The closest collider the segment `from -> to` crosses, among the layers in `mask`. A ray that
    /// starts inside a collider ignores it.
    pub fn raycast(p: *const Physics2D, from: Vec2, to: Vec2, mask: layers.LayerMask, opt: QueryOptions) ?Hit {
        const d = to.sub(from);
        var ctx: RayCtx = .{ .p = p, .ignore = opt.ignore };
        _ = b2.b2World_CastRay(p.id, .{ .x = from.x, .y = from.y }, .{ .x = d.x, .y = d.y }, queryFilter(mask), rayCb, &ctx);
        return ctx.hit;
    }

    const RayCtx = struct {
        p: *const Physics2D,
        ignore: ?Entity,
        hit: ?Hit = null,
    };

    fn rayCb(shape: b2.b2ShapeId, point: b2.b2Pos, normal: b2.b2Vec2, fraction: f32, ctx: ?*anyopaque) callconv(.c) f32 {
        const c: *RayCtx = @ptrCast(@alignCast(ctx.?));
        const e = c.p.entityOf(shape) orelse return -1;
        if (c.ignore) |ig| if (ig.eql(e)) return -1;
        c.hit = .{ .entity = e, .point = .{ .x = point.x, .y = point.y }, .normal = .{ .x = normal.x, .y = normal.y }, .fraction = fraction };
        return fraction;
    }

    const OverlapCtx = struct {
        p: *const Physics2D,
        out: []Entity,
        ignore: ?Entity,
        n: usize = 0,
    };

    fn overlapCb(shape: b2.b2ShapeId, ctx: ?*anyopaque) callconv(.c) bool {
        const c: *OverlapCtx = @ptrCast(@alignCast(ctx.?));
        const e = c.p.entityOf(shape) orelse return true;
        if (c.ignore) |ig| if (ig.eql(e)) return true;
        if (c.n >= c.out.len) return false;
        c.out[c.n] = e;
        c.n += 1;
        return true;
    }

    /// Fills `out` with the entities whose colliders overlap `shape` placed at `pos` and turned by
    /// `rot` radians, in order of entity bits, and returns how many. A box is given by its half
    /// extents, a capsule by its two end points relative to `pos`. Stops when `out` is full.
    pub fn overlap(p: *const Physics2D, o: struct { shape: Shape, pos: Vec2, rot: f32, mask: layers.LayerMask, ignore: ?Entity = null, out: []Entity }) usize {
        var pts: [4]b2.b2Vec2 = undefined;
        var count: c_int = 0;
        var radius: f32 = 0;
        switch (o.shape) {
            .box => |h| {
                pts = .{
                    .{ .x = -h.x, .y = -h.y },
                    .{ .x = h.x, .y = -h.y },
                    .{ .x = h.x, .y = h.y },
                    .{ .x = -h.x, .y = h.y },
                };
                count = 4;
            },
            .circle => |r| {
                pts[0] = .{ .x = 0, .y = 0 };
                count = 1;
                radius = r;
            },
            .capsule => |c| {
                pts[0] = .{ .x = c.a.x, .y = c.a.y };
                pts[1] = .{ .x = c.b.x, .y = c.b.y };
                count = 2;
                radius = c.radius;
            },
        }
        const proxy = b2.b2MakeOffsetProxy(&pts, count, radius, .{ .x = o.pos.x, .y = o.pos.y }, b2.b2MakeRot(o.rot));
        var ctx: OverlapCtx = .{ .p = p, .out = o.out, .ignore = o.ignore };
        _ = b2.b2World_OverlapShape(p.id, .{ .x = 0, .y = 0 }, &proxy, queryFilter(o.mask), overlapCb, &ctx);
        std.mem.sort(Entity, o.out[0..ctx.n], {}, entityLess);
        return ctx.n;
    }

    fn entityLess(_: void, a: Entity, b: Entity) bool {
        return a.toBits() < b.toBits();
    }
};
