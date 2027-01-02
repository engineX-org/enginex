//! `Physics3D`: the resource that owns the Jolt physics system, its jobs, the body table and the
//! event bookkeeping, plus the queries on it.
const cfg = @import("../ecs/config.zig");
const components = @import("components.zig");
const events = @import("events.zig");
const fileio = @import("../fileio.zig");
const jc = @import("joltc");
const jobs = @import("../ecs/jobs.zig");
const jobsys = @import("jobsys.zig");
const layers = @import("../physics2d/layers.zig");
const log = @import("../log.zig");
const pose = @import("pose.zig");
const std = @import("std");

const Vec3 = pose.Vec3;
const Quat = pose.Quat;
const Entity = cfg.Entity;
const Shape = components.Shape;
const MeshId = components.MeshId;
const Body3D = components.Body3D;
pub const LayerMask = layers.LayerMask;
const gpa = fileio.uncounted;

/// Jolt object layers are `layer << 2 | trigger << 1 | moving`: the game's layer plus whether the
/// body is a trigger and whether it can move. Static bodies of any layer share one broad phase layer,
/// everything else the other, and two static bodies never collide.
pub const ObjLayer = struct {
    pub const moving_bit: u32 = 1;
    pub const trigger_bit: u32 = 2;
    pub const count: u32 = layers.max_layers * 4;

    pub inline fn make(o: struct { layer: u32, trigger: bool, moving: bool }) u32 {
        return (o.layer << 2) | (@as(u32, @intFromBool(o.trigger)) << 1) | @intFromBool(o.moving);
    }
    pub inline fn game(obj: u32) u32 {
        return obj >> 2;
    }
};

pub const Config = struct {
    gravity: Vec3 = .{ .y = -9.81 },
    masks: [layers.max_layers]u64 = @splat(0),
    max_bodies: u32 = 32768,
    max_body_pairs: u32 = 131072,
    max_contacts: u32 = 65536,
    /// Jolt collision steps per tick; raise it for a tick longer than 1/60 s.
    collision_steps: u32 = 1,
    /// Threads used by the step, the calling thread included, at most the ECS workers plus one.
    /// null: all of them. 1 runs the step on the calling thread only.
    workers: ?u32 = null,
    /// Bytes of the temp allocator of one step. It falls back to malloc when a step needs more.
    temp_bytes: u32 = 64 * 1024 * 1024,
};

/// Result of a ray or shape cast.
pub const Hit = struct {
    entity: Entity,
    point: Vec3,
    /// Surface normal at the hit, pointing away from the body that was hit.
    normal: Vec3,
    /// Fraction of `from -> to` (or of the cast motion) where the hit is.
    fraction: f32,
};

/// Entities a shape cast passes over, asked for each body it meets: `skips` returns true for the
/// entity of a body the cast goes through. It runs during the cast, on the thread that casts.
pub const Skip = struct {
    ctx: *const anyopaque,
    skips: *const fn (ctx: *const anyopaque, e: Entity) bool,
};

pub const QueryOptions = struct {
    /// An entity whose body is skipped, usually the caster itself.
    ignore: ?Entity = null,
};

/// Per Jolt body, indexed by the body's slot: which entity owns it. Written on the thread that owns
/// the ECS world, read by contact callbacks while Jolt steps.
pub const BodyInfo = struct {
    entity: Entity = Entity.null_entity,
    /// The full Jolt body id (slot and sequence number).
    id: u32 = 0,
    flags: u8 = 0,
    /// Jolt is simulating the body (false while it sleeps; static bodies are never awake).
    awake: bool = true,

    pub const trigger: u8 = 1;
    pub const dynamic: u8 = 2;
    pub const used: u8 = 128;
};

/// A contact change seen by a Jolt callback, on any thread. Processed after the step in a fixed order.
pub const RawEvent = struct {
    /// 0: contact added, 1: contact removed.
    kind: u8,
    a: u32,
    b: u32,
    /// Entities of `a` and `b` for an add (a remove looks them up in the pair table).
    ea: Entity,
    eb: Entity,
    /// `a` is a trigger.
    a_trigger: bool,
    /// `b` is a trigger.
    b_trigger: bool,
    /// Reported by a character move (it flickers while the character slides along steps and corners).
    from_char: bool = false,

    pub fn lessThan(_: void, x: RawEvent, y: RawEvent) bool {
        if (x.kind != y.kind) return x.kind < y.kind;
        if (x.a != y.a) return x.a < y.a;
        return x.b < y.b;
    }
};

/// A body that woke up or fell asleep.
pub const ActEvent = struct {
    id: u32,
    ud: u64,
    awake: bool,

    pub fn lessThan(_: void, x: ActEvent, y: ActEvent) bool {
        if (x.id != y.id) return x.id < y.id;
        return @intFromBool(x.awake) < @intFromBool(y.awake);
    }
};

/// Two bodies in contact: how many shape pairs touch, and who they are. A pair whose last contact
/// ended because a body went to sleep is `dormant`: Jolt reports a sleeping body's contacts as removed,
/// but nothing has changed for the game. It ends when both bodies are awake and no contact came back.
pub const PairInfo = struct {
    count: u32,
    ea: Entity,
    eb: Entity,
    ida: u32,
    idb: u32,
    /// One side is a trigger and `ea` is it.
    trigger: bool,
    dormant: bool = false,
    /// The key is in `Physics3D.dormant`.
    listed: bool = false,
    /// A character pair: the exit waits this many ticks for the contact to come back.
    char_pair: bool = false,
    grace: u8 = 0,
    /// A body of the pair was destroyed and no step has run since. The pair gets no second enter when it
    /// still touches after that step, and its exit when it does not.
    carried: bool = false,
};

/// Ticks a character contact may be missing before the exit event is raised.
pub const char_exit_grace: u8 = 6;

pub const PairKey = u64;

pub inline fn pairKey(a: u32, b: u32) PairKey {
    const lo = @min(a, b);
    const hi = @max(a, b);
    return (@as(u64, lo) << 32) | hi;
}

pub inline fn bodyIndex(id: u32) usize {
    return id & 0x7FFFFF;
}

inline fn userData(e: Entity) u64 {
    return @as(u64, e.toBits()) + 1;
}

inline fn entityOfUserData(ud: u64) Entity {
    return Entity.fromBits(@intCast(ud - 1));
}

fn v3(v: Vec3) jc.JPH_Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}
fn fromJ(v: jc.JPH_Vec3) Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}
fn q4(q: Quat) jc.JPH_Quat {
    return .{ .x = q.x, .y = q.y, .z = q.z, .w = q.w };
}
fn fromQ(q: jc.JPH_Quat) Quat {
    return .{ .x = q.x, .y = q.y, .z = q.z, .w = q.w };
}

/// Jolt's allowed degrees of freedom of a body that locks these world axes. Jolt needs at least one.
pub fn allowedDofs(translation: components.AxisLocks, rotation: components.AxisLocks) jc.JPH_AllowedDOFs {
    var dofs: jc.JPH_AllowedDOFs = 0;
    if (!translation.x) dofs |= jc.JPH_AllowedDOFs_TranslationX;
    if (!translation.y) dofs |= jc.JPH_AllowedDOFs_TranslationY;
    if (!translation.z) dofs |= jc.JPH_AllowedDOFs_TranslationZ;
    if (!rotation.x) dofs |= jc.JPH_AllowedDOFs_RotationX;
    if (!rotation.y) dofs |= jc.JPH_AllowedDOFs_RotationY;
    if (!rotation.z) dofs |= jc.JPH_AllowedDOFs_RotationZ;
    return dofs;
}

// ------------------------------------------------------------------ process-wide Jolt state

// zlinter-disable-next-line no_global_vars - Jolt registers its allocator, factory and types once per process: this counts the worlds that need them
var jolt_users: std.atomic.Value(u32) = .init(0);

fn acquireJolt() void {
    if (jolt_users.fetchAdd(1, .seq_cst) != 0) return;
    jc.JPH_RegisterDefaultAllocator();
    jc.JPH_CreateFactory();
    jc.JPH_RegisterTypes();
    jc.JPH_ContactListener_SetProcs(&contact_procs);
    jc.JPH_CharacterContactListener_SetProcs(&char_procs);
    jc.JPH_BodyActivationListener_SetProcs(&activation_procs);
    jc.JPH_ObjectLayerFilter_SetProcs(&objlayer_procs);
    jc.JPH_BodyFilter_SetProcs(&body_procs);
}

fn releaseJolt() void {
    if (jolt_users.fetchSub(1, .seq_cst) != 1) return;
    jc.JPH_UnregisterTypes();
    jc.JPH_DestroyFactory();
}

// ------------------------------------------------------------------ the resource

pub const MeshEntry = struct {
    vertices: []Vec3,
    indices: []u32,
    hull: ?*jc.JPH_Shape = null,
    tris: ?*jc.JPH_Shape = null,
};

const QueryCtx = struct {
    bits: u64 = 0,
    triggers: bool = false,
    ignore: u32 = 0xFFFFFFFF,
    skip: ?Skip = null,
    phys: ?*const Physics3D = null,
    sphere: ?*jc.JPH_Shape = null,
    sphere_r: f32 = 0,
};

pub const Physics3D = struct {
    system: *jc.JPH_PhysicsSystem,
    body_if: *jc.JPH_BodyInterface,
    body_if_nolock: *jc.JPH_BodyInterface,
    lock_if: *const jc.JPH_BodyLockInterface,
    narrow: *const jc.JPH_NarrowPhaseQuery,
    bp_interface: *jc.JPH_BroadPhaseLayerInterface,
    pair_filter: *jc.JPH_ObjectLayerPairFilter,
    bp_filter: *jc.JPH_ObjectVsBroadPhaseLayerFilter,
    contact_listener: *jc.JPH_ContactListener,
    char_listener: *jc.JPH_CharacterContactListener,
    activation_listener: *jc.JPH_BodyActivationListener,
    temp_alloc: *jc.JPH_TempAllocator,
    /// One malloc-backed allocator per thread, for character moves and queries.
    thread_alloc: []*jc.JPH_TempAllocator,
    job_system: *jc.JPH_JobSystem = undefined,
    js: ?*jobsys.Jobs = null,
    pool: *jobs.Pool,
    collision_steps: i32,
    gravity: Vec3,
    masks: [layers.max_layers]u64,
    /// Jolt threads used by the step (1 = the calling thread only).
    workers: u32 = 1,
    nthreads: usize = 1,
    errors_seen: u32 = 0,

    infos: std.ArrayList(BodyInfo) = .empty,
    meshes: std.ArrayList(MeshEntry) = .empty,
    pairs: std.AutoHashMapUnmanaged(PairKey, PairInfo) = .empty,
    /// Pairs that are dormant, checked every tick.
    dormant: std.ArrayList(PairKey) = .empty,
    replaced_by: std.AutoHashMapUnmanaged(u32, ?u32) = .empty,
    /// Contact changes found by Jolt callbacks, one list per thread.
    raw: []std.ArrayList(RawEvent),
    tick_events: std.ArrayList(events.Event) = .empty,
    /// Bodies that woke or fell asleep in the last step, one list per thread.
    acts: []std.ArrayList(ActEvent),
    obj_filters: []*jc.JPH_ObjectLayerFilter,
    body_filters: []*jc.JPH_BodyFilter,
    qctx: []QueryCtx,
    /// The height field bodies of the terrains, by entity bits.
    terrain_bodies: std.AutoHashMapUnmanaged(u64, TerrainBody) = .empty,

    pub const TerrainBody = struct {
        body: u32,
        version: u32,
        pos: Vec3,
        rot: Quat,
        scale: Vec3,
        size: [2]f32,
        layer: u8,
        friction: f32,

        pub fn sameSource(a: TerrainBody, b: TerrainBody) bool {
            inline for (@typeInfo(TerrainBody).@"struct".field_names) |name| {
                if (comptime std.mem.eql(u8, name, "body")) continue;
                if (!std.meta.eql(@field(a, name), @field(b, name))) return false;
            }
            return true;
        }
    };

    pub const CreateArgs = struct { pool: *jobs.Pool, config: Config };

    /// Built by `World.insertCreate` in the slot the world keeps, because the Jolt callbacks hold its address.
    pub fn create(o: struct { slot: *Physics3D, args: CreateArgs }) void {
        const p = o.slot;
        const pool = o.args.pool;
        const c = o.args.config;
        acquireJolt();
        const nthreads: usize = pool.n_workers + 1;

        const n_obj = ObjLayer.count;
        const pair_filter = jc.JPH_ObjectLayerPairFilterTable_Create(n_obj).?;
        const bp_interface = jc.JPH_BroadPhaseLayerInterfaceTable_Create(n_obj, 2).?;
        var obj: u32 = 0;
        while (obj < n_obj) : (obj += 1) {
            jc.JPH_BroadPhaseLayerInterfaceTable_MapObjectToBroadPhaseLayer(bp_interface, obj, @intCast(obj & ObjLayer.moving_bit));
        }
        // Two layers collide when the matrix says so and at least one of them moves.
        var la: u32 = 0;
        while (la < layers.max_layers) : (la += 1) {
            var lb: u32 = 0;
            while (lb < layers.max_layers) : (lb += 1) {
                if ((c.masks[la] >> @as(u6, @intCast(lb))) & 1 == 0) continue;
                for (0..4) |fa| {
                    for (0..4) |fb| {
                        if ((fa | fb) & ObjLayer.moving_bit == 0) continue;
                        jc.JPH_ObjectLayerPairFilterTable_EnableCollision(pair_filter, (la << 2) | @as(u32, @intCast(fa)), (lb << 2) | @as(u32, @intCast(fb)));
                    }
                }
            }
        }
        const bp_filter = jc.JPH_ObjectVsBroadPhaseLayerFilterTable_Create(bp_interface, 2, pair_filter, n_obj).?;

        var ss: jc.JPH_PhysicsSystemSettings = std.mem.zeroes(jc.JPH_PhysicsSystemSettings);
        ss.maxBodies = c.max_bodies;
        ss.maxBodyPairs = c.max_body_pairs;
        ss.maxContactConstraints = c.max_contacts;
        ss.broadPhaseLayerInterface = bp_interface;
        ss.objectLayerPairFilter = pair_filter;
        ss.objectVsBroadPhaseLayerFilter = bp_filter;
        const system = jc.JPH_PhysicsSystem_Create(&ss).?;

        const acts = gpa.alloc(std.ArrayList(ActEvent), nthreads) catch @panic("physics3d: out of memory");
        const raw = gpa.alloc(std.ArrayList(RawEvent), nthreads) catch @panic("physics3d: out of memory");
        for (raw) |*l| l.* = .empty;
        for (acts) |*l| l.* = .empty;
        const talloc = gpa.alloc(*jc.JPH_TempAllocator, nthreads) catch @panic("physics3d: out of memory");
        for (talloc) |*a| a.* = jc.JPH_TempAllocatorMalloc_Create().?;
        const qctx = gpa.alloc(QueryCtx, nthreads) catch @panic("physics3d: out of memory");
        @memset(qctx, .{});
        const ofs = gpa.alloc(*jc.JPH_ObjectLayerFilter, nthreads) catch @panic("physics3d: out of memory");
        const bfs = gpa.alloc(*jc.JPH_BodyFilter, nthreads) catch @panic("physics3d: out of memory");
        for (0..nthreads) |i| {
            ofs[i] = jc.JPH_ObjectLayerFilter_Create(&qctx[i]).?;
            bfs[i] = jc.JPH_BodyFilter_Create(&qctx[i]).?;
        }

        p.* = .{
            .system = system,
            .body_if = jc.JPH_PhysicsSystem_GetBodyInterface(system).?,
            .body_if_nolock = jc.JPH_PhysicsSystem_GetBodyInterfaceNoLock(system).?,
            .lock_if = jc.JPH_PhysicsSystem_GetBodyLockInterface(system).?,
            .narrow = jc.JPH_PhysicsSystem_GetNarrowPhaseQuery(system).?,
            .bp_interface = bp_interface,
            .pair_filter = pair_filter,
            .bp_filter = bp_filter,
            .contact_listener = jc.JPH_ContactListener_Create(p).?,
            .char_listener = jc.JPH_CharacterContactListener_Create(p).?,
            .activation_listener = jc.JPH_BodyActivationListener_Create(p).?,
            .temp_alloc = jc.JPH_TempAllocatorImplWithMallocFallback_Create(c.temp_bytes).?,
            .thread_alloc = talloc,
            .pool = pool,
            .nthreads = nthreads,
            .collision_steps = @intCast(c.collision_steps),
            .gravity = c.gravity,
            .masks = c.masks,
            .raw = raw,
            .acts = acts,
            .obj_filters = ofs,
            .body_filters = bfs,
            .qctx = qctx,
        };
        const g = v3(c.gravity);
        jc.JPH_PhysicsSystem_SetGravity(system, &g);
        jc.JPH_PhysicsSystem_SetContactListener(system, p.contact_listener);
        jc.JPH_PhysicsSystem_SetBodyActivationListener(system, p.activation_listener);

        const want = c.workers orelse pool.n_workers + 1;
        p.workers = @max(1, @min(want, pool.n_workers + 1, jobsys.max_workers + 1));
        const js = jobsys.Jobs.create(.{ .gpa = gpa, .pool = pool, .helpers = p.workers - 1 });
        p.js = js;
        p.job_system = js.jolt;
    }

    /// Destroys the Jolt world. The ECS world calls it after it dropped every component, so the
    /// bodies are already gone.
    pub fn deinit(p: *Physics3D) void {
        const nthreads = p.nthreads;
        if (p.js) |js| js.destroy();
        jc.JPH_PhysicsSystem_SetContactListener(p.system, null);
        jc.JPH_PhysicsSystem_SetBodyActivationListener(p.system, null);
        jc.JPH_PhysicsSystem_Destroy(p.system);
        jc.JPH_ContactListener_Destroy(p.contact_listener);
        jc.JPH_CharacterContactListener_Destroy(p.char_listener);
        jc.JPH_BodyActivationListener_Destroy(p.activation_listener);
        jc.JPH_ObjectVsBroadPhaseLayerFilter_Destroy(p.bp_filter);
        jc.JPH_BroadPhaseLayerInterface_Destroy(p.bp_interface);
        jc.JPH_ObjectLayerPairFilter_Destroy(p.pair_filter);
        jc.JPH_TempAllocator_Destroy(p.temp_alloc);
        for (p.thread_alloc) |a| jc.JPH_TempAllocator_Destroy(a);
        for (0..nthreads) |i| {
            jc.JPH_ObjectLayerFilter_Destroy(p.obj_filters[i]);
            jc.JPH_BodyFilter_Destroy(p.body_filters[i]);
        }
        for (p.qctx) |q| if (q.sphere) |s| jc.JPH_Shape_Destroy(s);
        for (p.meshes.items) |*m| {
            if (m.hull) |s| jc.JPH_Shape_Destroy(s);
            if (m.tris) |s| jc.JPH_Shape_Destroy(s);
            gpa.free(m.vertices);
            gpa.free(m.indices);
        }
        p.meshes.deinit(gpa);
        p.terrain_bodies.deinit(gpa);
        p.infos.deinit(gpa);
        p.pairs.deinit(gpa);
        p.replaced_by.deinit(gpa);
        p.dormant.deinit(gpa);
        p.tick_events.deinit(gpa);
        for (p.raw) |*l| l.deinit(gpa);
        for (p.acts) |*l| l.deinit(gpa);
        gpa.free(p.raw);
        gpa.free(p.acts);
        gpa.free(p.thread_alloc);
        gpa.free(p.obj_filters);
        gpa.free(p.body_filters);
        gpa.free(p.qctx);
        releaseJolt();
        p.* = undefined;
    }

    // ------------------------------------------------------------------ bookkeeping

    fn setInfo(p: *Physics3D, id: u32, info: BodyInfo) void {
        const i = bodyIndex(id);
        if (i >= p.infos.items.len) {
            const old = p.infos.items.len;
            p.infos.resize(gpa, @max(i + 1, old * 2)) catch @panic("physics3d: out of memory");
            @memset(p.infos.items[old..], .{});
        }
        var v = info;
        v.id = id;
        v.flags |= BodyInfo.used;
        p.infos.items[i] = v;
    }

    pub fn clearInfo(p: *Physics3D, id: u32) void {
        const i = bodyIndex(id);
        if (i < p.infos.items.len) p.infos.items[i].flags = 0;
    }

    pub inline fn infoOf(p: *const Physics3D, id: u32) ?*const BodyInfo {
        const i = bodyIndex(id);
        if (i >= p.infos.items.len) return null;
        const info = &p.infos.items[i];
        return if (info.flags & BodyInfo.used != 0) info else null;
    }

    pub inline fn infoMut(p: *Physics3D, id: u32) ?*BodyInfo {
        const i = bodyIndex(id);
        if (i >= p.infos.items.len) return null;
        const info = &p.infos.items[i];
        return if (info.flags & BodyInfo.used != 0) info else null;
    }

    /// The entity whose body is `id`.
    pub inline fn entityOf(p: *const Physics3D, id: u32) ?Entity {
        return (p.infoOf(id) orelse return null).entity;
    }

    // ------------------------------------------------------------------ info

    pub fn bodyCount(p: *const Physics3D) usize {
        return jc.JPH_PhysicsSystem_GetNumBodies(p.system);
    }

    /// Bodies Jolt is simulating right now (not asleep).
    pub fn awakeBodyCount(p: *const Physics3D) usize {
        return jc.JPH_PhysicsSystem_GetNumActiveBodies(p.system, jc.JPH_BodyType_Rigid);
    }

    pub fn setGravity(p: *Physics3D, g: Vec3) void {
        p.gravity = g;
        const gv = v3(g);
        jc.JPH_PhysicsSystem_SetGravity(p.system, &gv);
    }

    // ------------------------------------------------------------------ meshes

    /// Registers triangle data (copied) and returns its id for `Shape.mesh` and `Shape.convex_hull`.
    /// `indices` holds three entries per triangle. Shapes are built when a body first needs them.
    pub fn addMesh(p: *Physics3D, vertices: []const Vec3, indices: []const u32) MeshId {
        std.debug.assert(indices.len % 3 == 0);
        const vs = gpa.dupe(Vec3, vertices) catch @panic("physics3d: out of memory");
        const is = gpa.dupe(u32, indices) catch @panic("physics3d: out of memory");
        p.meshes.append(gpa, .{ .vertices = vs, .indices = is }) catch @panic("physics3d: out of memory");
        return @intCast(p.meshes.items.len - 1);
    }

    // ------------------------------------------------------------------ shapes

    /// A Jolt shape and whether the caller has to release it. Shapes of registered meshes are cached
    /// and owned by the resource, so a body takes its own reference from Jolt and the caller must
    /// not release them.
    pub const Made = struct {
        shape: *jc.JPH_Shape,
        owned: bool,

        pub fn release(m: Made) void {
            if (m.owned) jc.JPH_Shape_Destroy(m.shape);
        }
    };

    /// The shape of `shape` moved by `offset`. Null when the shape is invalid (a hull of coplanar
    /// points, an unknown mesh).
    pub fn makeShape(p: *Physics3D, shape: Shape, offset: Vec3) ?Made {
        var owned = true;
        const inner: *jc.JPH_Shape = switch (shape) {
            .box => |h| blk: {
                const he = v3(h);
                const cr = @min(0.05, @min(h.x, @min(h.y, h.z)));
                break :blk @ptrCast(jc.JPH_BoxShape_Create(&he, cr) orelse return null);
            },
            .sphere => |r| @ptrCast(jc.JPH_SphereShape_Create(r) orelse return null),
            .capsule => |c| @ptrCast(jc.JPH_CapsuleShape_Create(@max(c.half_height, 0.001), c.radius) orelse return null),
            .cylinder => |c| blk: {
                const cr = @min(0.05, @min(c.half_height, c.radius));
                const st = jc.JPH_CylinderShapeSettings_Create(c.half_height, c.radius, cr) orelse return null;
                defer jc.JPH_ShapeSettings_Destroy(@ptrCast(st));
                break :blk @ptrCast(jc.JPH_CylinderShapeSettings_CreateShape(st) orelse return null);
            },
            .convex_hull => |id| blk: {
                if (id >= p.meshes.items.len) return null;
                const m = &p.meshes.items[id];
                if (m.hull == null) {
                    const pts: [*c]const jc.JPH_Vec3 = @ptrCast(m.vertices.ptr);
                    const st = jc.JPH_ConvexHullShapeSettings_Create(pts, @intCast(m.vertices.len), 0.05) orelse return null;
                    defer jc.JPH_ShapeSettings_Destroy(@ptrCast(st));
                    m.hull = @ptrCast(jc.JPH_ConvexHullShapeSettings_CreateShape(st) orelse return null);
                }
                owned = false;
                break :blk m.hull.?;
            },
            .mesh => |id| blk: {
                if (id >= p.meshes.items.len) return null;
                const m = &p.meshes.items[id];
                if (m.tris == null) {
                    const tris = gpa.alloc(jc.JPH_IndexedTriangle, m.indices.len / 3) catch @panic("physics3d: out of memory");
                    defer gpa.free(tris);
                    for (tris, 0..) |*t, i| t.* = .{ .i1 = m.indices[i * 3], .i2 = m.indices[i * 3 + 1], .i3 = m.indices[i * 3 + 2], .materialIndex = 0, .userData = 0 };
                    const pts: [*c]const jc.JPH_Vec3 = @ptrCast(m.vertices.ptr);
                    const st = jc.JPH_MeshShapeSettings_Create2(pts, @intCast(m.vertices.len), tris.ptr, @intCast(tris.len)) orelse return null;
                    defer jc.JPH_ShapeSettings_Destroy(@ptrCast(st));
                    m.tris = @ptrCast(jc.JPH_MeshShapeSettings_CreateShape(st) orelse return null);
                }
                owned = false;
                break :blk m.tris.?;
            },
        };
        if (offset.x == 0 and offset.y == 0 and offset.z == 0) return .{ .shape = inner, .owned = owned };
        const pos = v3(offset);
        const rot = q4(.identity);
        const rt = jc.JPH_RotatedTranslatedShape_Create(&pos, &rot, inner) orelse return null;
        if (owned) jc.JPH_Shape_Destroy(inner);
        return .{ .shape = @ptrCast(rt), .owned = true };
    }

    // ------------------------------------------------------------------ job system and step

    /// Advances the simulation by `dt` seconds. Runs on the world's thread; Jolt's jobs run on the
    /// ECS workers while it waits.
    pub fn step(p: *Physics3D, dt: f32) void {
        if (p.js) |js| js.begin();
        const err = jc.JPH_PhysicsSystem_Update(p.system, dt, p.collision_steps, p.temp_alloc, p.job_system);
        if (p.js) |js| js.end();
        // Jolt drops contacts when one of its fixed caches is full; say so once per kind.
        const new = @as(u32, @intCast(err)) & ~p.errors_seen;
        if (new != 0) {
            p.errors_seen |= new;
            if (new & jc.JPH_PhysicsUpdateError_ManifoldCacheFull != 0) log.warn("physics3d: Jolt's manifold cache is full; some contacts are dropped (raise Config.max_body_pairs)\n", .{});
            if (new & jc.JPH_PhysicsUpdateError_BodyPairCacheFull != 0) log.warn("physics3d: Jolt's body pair cache is full; some pairs are missed (raise Config.max_body_pairs)\n", .{});
            if (new & jc.JPH_PhysicsUpdateError_ContactConstraintsFull != 0) log.warn("physics3d: Jolt's contact constraints are full; some contacts are dropped (raise Config.max_contacts)\n", .{});
        }
    }

    // ------------------------------------------------------------------ bodies

    /// Everything `createBody` needs from the components of one entity.
    pub const BodyDesc = struct {
        kind: components.BodyKind,
        shape: Shape,
        offset: Vec3,
        layer: u8,
        is_trigger: bool,
        friction: f32,
        restitution: f32,
        density: f32,
        pos: Vec3,
        rot: Quat,
        velocity: Vec3,
        angular_velocity: Vec3,
        gravity_scale: f32,
        linear_damping: f32,
        angular_damping: f32,
        lock_rotation: components.AxisLocks,
        lock_translation: components.AxisLocks,
        bullet: bool,
        can_sleep: bool,
    };

    /// Creates the rigid body of a static, kinematic or dynamic entity (or a trigger of any kind). A
    /// dynamic body must leave one axis of `allowedDofs` free.
    pub fn createBody(p: *Physics3D, e: Entity, d: BodyDesc) ?u32 {
        const made = p.makeShape(d.shape, d.offset) orelse return null;
        defer made.release();
        const shape = made.shape;
        const trigger = d.is_trigger;
        const motion: jc.JPH_MotionType = if (trigger) jc.JPH_MotionType_Kinematic else switch (d.kind) {
            .static => jc.JPH_MotionType_Static,
            .kinematic, .character => jc.JPH_MotionType_Kinematic,
            .dynamic => jc.JPH_MotionType_Dynamic,
        };
        const moving = trigger or d.kind != .static;
        const pos = v3(d.pos);
        const rot = q4(d.rot);
        const bcs = jc.JPH_BodyCreationSettings_Create3(shape, &pos, &rot, motion, ObjLayer.make(.{ .layer = d.layer, .trigger = trigger, .moving = moving })).?;
        defer jc.JPH_BodyCreationSettings_Destroy(bcs);
        jc.JPH_BodyCreationSettings_SetUserData(bcs, userData(e));
        jc.JPH_BodyCreationSettings_SetFriction(bcs, d.friction);
        jc.JPH_BodyCreationSettings_SetRestitution(bcs, d.restitution);
        jc.JPH_BodyCreationSettings_SetAllowSleeping(bcs, d.can_sleep);
        if (trigger) {
            // zlinter-disable-next-line no_literal_args - Jolt C function with a positional bool
            jc.JPH_BodyCreationSettings_SetIsSensor(bcs, true);
            // zlinter-disable-next-line no_literal_args - Jolt C function with a positional bool
            jc.JPH_BodyCreationSettings_SetAllowSleeping(bcs, false);
        }
        if (motion == jc.JPH_MotionType_Dynamic) {
            const lv = v3(d.velocity);
            const av = v3(d.angular_velocity);
            jc.JPH_BodyCreationSettings_SetLinearVelocity(bcs, &lv);
            jc.JPH_BodyCreationSettings_SetAngularVelocity(bcs, &av);
            jc.JPH_BodyCreationSettings_SetGravityFactor(bcs, d.gravity_scale);
            jc.JPH_BodyCreationSettings_SetLinearDamping(bcs, d.linear_damping);
            jc.JPH_BodyCreationSettings_SetAngularDamping(bcs, d.angular_damping);
            var mp = std.mem.zeroes(jc.JPH_MassProperties);
            mp.mass = @max(jc.JPH_Shape_GetVolume(shape) * d.density, 0.001);
            jc.JPH_BodyCreationSettings_SetMassPropertiesOverride(bcs, &mp);
            jc.JPH_BodyCreationSettings_SetOverrideMassProperties(bcs, jc.JPH_OverrideMassProperties_CalculateInertia);
            jc.JPH_BodyCreationSettings_SetAllowedDOFs(bcs, allowedDofs(d.lock_translation, d.lock_rotation));
            if (d.bullet) jc.JPH_BodyCreationSettings_SetMotionQuality(bcs, jc.JPH_MotionQuality_LinearCast);
        }
        const id = jc.JPH_BodyInterface_CreateAndAddBody(p.body_if_nolock, bcs, jc.JPH_Activation_Activate);
        var flags: u8 = 0;
        if (trigger) flags |= BodyInfo.trigger;
        if (motion == jc.JPH_MotionType_Dynamic) flags |= BodyInfo.dynamic;
        p.setInfo(id, .{ .entity = e, .flags = flags, .awake = motion != jc.JPH_MotionType_Static });
        return id;
    }

    /// Creates the character of a `.character` entity. `settings` are the `CharacterState3D` values.
    pub fn createCharacter(p: *Physics3D, e: Entity, d: BodyDesc, cs: components.CharacterState3D) ?struct { character: *jc.JPH_CharacterVirtual, inner: u32 } {
        const made = p.makeShape(d.shape, d.offset) orelse return null;
        defer made.release();
        const shape = made.shape;
        // Where the lowest part of the shape starts and how round it is, for the supporting volume.
        var bottom: f32 = d.offset.y;
        var radius: f32 = 0;
        switch (d.shape) {
            .box => |h| {
                bottom -= h.y;
                radius = @min(h.x, h.z);
            },
            .sphere => |r| {
                bottom -= r;
                radius = r;
            },
            .capsule => |c| {
                bottom -= c.half_height + c.radius;
                radius = c.radius;
            },
            .cylinder => |c| {
                bottom -= c.half_height;
                radius = c.radius;
            },
            else => return null,
        }
        var s: jc.JPH_CharacterVirtualSettings = undefined;
        jc.JPH_CharacterVirtualSettings_Init(&s);
        s.base.up = v3(.up);
        s.base.supportingVolume = .{ .normal = v3(.up), .distance = -(bottom + radius) };
        s.base.maxSlopeAngle = std.math.degreesToRadians(cs.max_slope_deg);
        s.base.shape = shape;
        s.mass = cs.mass;
        s.maxStrength = cs.push_strength;
        s.characterPadding = cs.padding;
        s.innerBodyShape = shape;
        s.innerBodyLayer = ObjLayer.make(.{ .layer = d.layer, .trigger = false, .moving = true });
        const pos = v3(d.pos);
        const rot = q4(d.rot);
        const ch = jc.JPH_CharacterVirtual_Create(&s, &pos, &rot, userData(e), p.system) orelse return null;
        jc.JPH_CharacterVirtual_SetListener(ch, p.char_listener);
        const inner = jc.JPH_CharacterVirtual_GetInnerBodyID(ch);
        p.setInfo(inner, .{ .entity = e, .flags = 0 });
        return .{ .character = ch, .inner = inner };
    }

    /// Creates the static height field body of a terrain: `samples` x `samples` heights in metres, row by row along
    /// +z, spread over `size` (x and z) centred on the body, all times `scale`, the body at `pos` turned by `rot`, on
    /// collision layer `layer`. Jolt stores the heights in 16 bits over their range, so the collider is within
    /// (highest - lowest) / 65534 of them. Null when Jolt refuses the grid.
    pub fn createHeightField(p: *Physics3D, o: struct { e: Entity, samples: u32, heights: []const f32, size: [2]f32, pos: Vec3, rot: Quat, scale: Vec3, layer: u8, friction: f32 }) ?u32 {
        const cells: f32 = @floatFromInt(o.samples - 1);
        const offset = v3(.{ .x = -o.size[0] * 0.5 * o.scale.x, .y = 0, .z = -o.size[1] * 0.5 * o.scale.z });
        const scale = v3(.{ .x = o.size[0] / cells * o.scale.x, .y = o.scale.y, .z = o.size[1] / cells * o.scale.z });
        const st = jc.JPH_HeightFieldShapeSettings_Create(o.heights.ptr, &offset, &scale, o.samples, null) orelse return null;
        defer jc.JPH_ShapeSettings_Destroy(@ptrCast(st));
        jc.JPH_HeightFieldShapeSettings_SetBitsPerSample(st, 16);
        const shape: *jc.JPH_Shape = @ptrCast(jc.JPH_HeightFieldShapeSettings_CreateShape(st) orelse return null);
        defer jc.JPH_Shape_Destroy(shape);
        const pos = v3(o.pos);
        const rot = q4(o.rot);
        const bcs = jc.JPH_BodyCreationSettings_Create3(shape, &pos, &rot, jc.JPH_MotionType_Static, ObjLayer.make(.{ .layer = o.layer, .trigger = false, .moving = false })).?;
        defer jc.JPH_BodyCreationSettings_Destroy(bcs);
        jc.JPH_BodyCreationSettings_SetUserData(bcs, userData(o.e));
        jc.JPH_BodyCreationSettings_SetFriction(bcs, o.friction);
        const id = jc.JPH_BodyInterface_CreateAndAddBody(p.body_if_nolock, bcs, jc.JPH_Activation_DontActivate);
        p.setInfo(id, .{ .entity = o.e, .flags = 0, .awake = false });
        return id;
    }

    pub fn destroyHeightField(p: *Physics3D, id: u32) void {
        jc.JPH_BodyInterface_RemoveAndDestroyBody(p.body_if_nolock, id);
        p.clearInfo(id);
        p.replaced_by.put(gpa, id, null) catch @panic("physics3d: out of memory");
    }

    /// The last contact of the pair `key` ended: its exit, unless a body of it sleeps or it is a character's,
    /// which wait to see whether the contact comes back.
    pub fn lastContactEnded(p: *Physics3D, key: PairKey) void {
        const pi = p.pairs.getPtr(key).?;
        if (p.sleeping(pi.*) or pi.char_pair) {
            pi.dormant = true;
            pi.grace = if (pi.char_pair) char_exit_grace else 0;
            if (!pi.listed) {
                pi.listed = true;
                p.dormant.append(gpa, key) catch @panic("physics3d: out of memory");
            }
        } else {
            p.endPair(key);
        }
    }

    /// A dynamic body of the pair sleeps: Jolt says its contacts ended, but they did not.
    pub fn sleeping(p: *const Physics3D, pi: PairInfo) bool {
        inline for (.{ pi.ida, pi.idb }) |id| {
            if (p.infoOf(id)) |info| {
                if (info.flags & BodyInfo.dynamic != 0 and !info.awake) return true;
            }
        }
        return false;
    }

    pub fn endPair(p: *Physics3D, key: PairKey) void {
        const done = p.pairs.fetchRemove(key).?.value;
        if (done.ea.eql(done.eb)) return;
        const lo = done.ea.toBits() < done.eb.toBits();
        const ev: events.Event = if (done.trigger)
            .{ .kind = .trigger_exit, .a = done.ea, .b = done.eb }
        else
            .{ .kind = .collision_exit, .a = if (lo) done.ea else done.eb, .b = if (lo) done.eb else done.ea };
        p.tick_events.append(gpa, ev) catch @panic("physics3d: out of memory");
    }

    /// Removes the Jolt body or character of `rt`. `Body3D.deinit` calls it.
    pub fn destroyBody(p: *Physics3D, rt: *Body3D.Runtime) void {
        if (rt.character) |c| {
            jc.JPH_CharacterBase_Destroy(@ptrCast(c));
            rt.character = null;
        } else {
            jc.JPH_BodyInterface_RemoveAndDestroyBody(p.body_if_nolock, rt.body);
        }
        p.clearInfo(rt.body);
        p.replaced_by.put(gpa, rt.body, null) catch @panic("physics3d: out of memory");
    }

    // ------------------------------------------------------------------ queries

    fn setQuery(p: *const Physics3D, o: struct { mask: LayerMask, opt: QueryOptions, skip: ?Skip = null }) struct { of: *jc.JPH_ObjectLayerFilter, bf: *jc.JPH_BodyFilter } {
        const t = jobs.thread_index;
        const q = &p.qctx[t];
        q.bits = o.mask.bits;
        q.triggers = o.mask.triggers;
        q.skip = o.skip;
        q.phys = p;
        q.ignore = 0xFFFFFFFF;
        if (o.opt.ignore) |ig| q.ignore = p.ignoreIdOf(ig);
        return .{ .of = p.obj_filters[t], .bf = p.body_filters[t] };
    }

    /// Body id of an entity (the inner body of a character), found through the body table.
    fn ignoreIdOf(p: *const Physics3D, e: Entity) u32 {
        for (p.infos.items) |info| {
            if (info.flags & BodyInfo.used != 0 and info.entity.eql(e)) return info.id;
        }
        return 0xFFFFFFFF;
    }

    const RayCtx = struct { best: jc.JPH_RayCastResult = .{ .bodyID = 0, .fraction = 2, .subShapeID2 = 0 }, hit: bool = false };

    fn rayCb(ctx: ?*anyopaque, r: [*c]const jc.JPH_RayCastResult) callconv(.c) f32 {
        const c: *RayCtx = @ptrCast(@alignCast(ctx.?));
        if (!c.hit or r.*.fraction < c.best.fraction) {
            c.best = r.*;
            c.hit = true;
        }
        return c.best.fraction;
    }

    fn surfaceNormal(p: *const Physics3D, id: u32, sub: u32, point: Vec3) Vec3 {
        var lock: jc.JPH_BodyLockRead = undefined;
        jc.JPH_BodyLockInterface_LockRead(p.lock_if, id, &lock);
        defer jc.JPH_BodyLockInterface_UnlockRead(p.lock_if, &lock);
        const body = lock.body orelse return .up;
        const pt = v3(point);
        var n: jc.JPH_Vec3 = undefined;
        jc.JPH_Body_GetWorldSpaceSurfaceNormal(body, sub, &pt, &n);
        return fromJ(n);
    }

    /// The closest collider the segment `from -> to` crosses, among the layers in `mask`. A ray that
    /// starts inside a convex collider hits it at fraction 0.
    pub fn raycast(p: *const Physics3D, from: Vec3, to: Vec3, mask: LayerMask, opt: QueryOptions) ?Hit {
        const f = p.setQuery(.{ .mask = mask, .opt = opt });
        const origin = v3(from);
        const dir = v3(to.sub(from));
        var settings: jc.JPH_RayCastSettings = .{ .backFaceModeTriangles = jc.JPH_BackFaceMode_IgnoreBackFaces, .backFaceModeConvex = jc.JPH_BackFaceMode_IgnoreBackFaces, .treatConvexAsSolid = true };
        var ctx: RayCtx = .{};
        _ = jc.JPH_NarrowPhaseQuery_CastRay2(p.narrow, &origin, &dir, &settings, @ptrCast(&rayCb), &ctx, null, f.of, f.bf, null);
        if (!ctx.hit) return null;
        const e = p.entityOf(ctx.best.bodyID) orelse return null;
        const point = from.add(to.sub(from).scale(ctx.best.fraction));
        return .{ .entity = e, .point = point, .normal = p.surfaceNormal(ctx.best.bodyID, ctx.best.subShapeID2, point), .fraction = ctx.best.fraction };
    }

    const CastCtx = struct { best: jc.JPH_ShapeCastResult = undefined, hit: bool = false };

    fn castCb(ctx: ?*anyopaque, r: [*c]const jc.JPH_ShapeCastResult) callconv(.c) f32 {
        const c: *CastCtx = @ptrCast(@alignCast(ctx.?));
        if (!c.hit or r.*.fraction < c.best.fraction) {
            c.best = r.*;
            c.hit = true;
        }
        return c.best.fraction;
    }

    /// A shape for a query. Spheres (the camera probe) are cached per thread, so a probe every tick
    /// builds nothing; the caller releases the result with `Made.release`.
    fn queryShape(p: *Physics3D, shape: Shape) ?Made {
        if (shape == .sphere) {
            const q = &p.qctx[jobs.thread_index];
            if (q.sphere) |s| {
                if (q.sphere_r == shape.sphere) return .{ .shape = s, .owned = false };
                jc.JPH_Shape_Destroy(s);
                q.sphere = null;
            }
            const m = p.makeShape(shape, .zero) orelse return null;
            q.sphere = m.shape;
            q.sphere_r = shape.sphere;
            return .{ .shape = m.shape, .owned = false };
        }
        return p.makeShape(shape, .zero);
    }

    /// Sweeps `shape` placed at `pos` and `rot` along `motion` and returns the first thing it hits.
    /// `Hit.fraction` is the fraction of `motion` travelled. A shape that starts inside something
    /// reports fraction 0. It passes through the bodies of `ignore` and of the entities `skip` names.
    pub fn shapeCast(p: *Physics3D, o: struct { shape: Shape, pos: Vec3, rot: Quat, motion: Vec3, mask: LayerMask, ignore: ?Entity = null, skip: ?Skip = null }) ?Hit {
        const qs = p.queryShape(o.shape) orelse return null;
        defer qs.release();
        const f = p.setQuery(.{ .mask = o.mask, .opt = .{ .ignore = o.ignore }, .skip = o.skip });
        var m: jc.JPH_RMat4 = undefined;
        const pv = v3(o.pos);
        const rv = q4(o.rot);
        jc.JPH_Mat4_RotationTranslation(&m, &rv, &pv);
        const dir = v3(o.motion);
        var settings: jc.JPH_ShapeCastSettings = undefined;
        jc.JPH_ShapeCastSettings_Init(&settings);
        var base = jc.JPH_RVec3{ .x = 0, .y = 0, .z = 0 };
        var ctx: CastCtx = .{};
        _ = jc.JPH_NarrowPhaseQuery_CastShape(p.narrow, qs.shape, &m, &dir, &settings, &base, @ptrCast(&castCb), &ctx, null, f.of, f.bf, null);
        if (!ctx.hit) return null;
        const e = p.entityOf(ctx.best.bodyID2) orelse return null;
        const n = fromJ(ctx.best.penetrationAxis).normalized().scale(-1);
        return .{ .entity = e, .point = fromJ(ctx.best.contactPointOn2), .normal = n, .fraction = ctx.best.fraction };
    }

    const OverlapCtx = struct {
        p: *const Physics3D,
        out: []Entity,
        n: usize = 0,
    };

    fn overlapCb(ctx: ?*anyopaque, r: [*c]const jc.JPH_CollideShapeResult) callconv(.c) f32 {
        const c: *OverlapCtx = @ptrCast(@alignCast(ctx.?));
        const e = c.p.entityOf(r.*.bodyID2) orelse return 1e9;
        for (c.out[0..c.n]) |x| if (x.eql(e)) return 1e9;
        if (c.n < c.out.len) {
            c.out[c.n] = e;
            c.n += 1;
        }
        return 1e9;
    }

    fn entityLess(_: void, a: Entity, b: Entity) bool {
        return a.toBits() < b.toBits();
    }

    /// Fills `out` with the entities whose colliders overlap `shape` placed at `pos` and `rot`, in
    /// order of entity bits, and returns how many. Stops when `out` is full.
    pub fn overlap(p: *Physics3D, o: struct { shape: Shape, pos: Vec3, rot: Quat, mask: LayerMask, ignore: ?Entity = null, out: []Entity }) usize {
        const qs = p.queryShape(o.shape) orelse return 0;
        defer qs.release();
        const f = p.setQuery(.{ .mask = o.mask, .opt = .{ .ignore = o.ignore } });
        var m: jc.JPH_RMat4 = undefined;
        const pv = v3(o.pos);
        const rv = q4(o.rot);
        jc.JPH_Mat4_RotationTranslation(&m, &rv, &pv);
        const sc = v3(.one);
        var settings: jc.JPH_CollideShapeSettings = undefined;
        jc.JPH_CollideShapeSettings_Init(&settings);
        var base = jc.JPH_RVec3{ .x = 0, .y = 0, .z = 0 };
        var ctx: OverlapCtx = .{ .p = p, .out = o.out };
        _ = jc.JPH_NarrowPhaseQuery_CollideShape(p.narrow, qs.shape, &sc, &m, &settings, &base, @ptrCast(&overlapCb), &ctx, null, f.of, f.bf, null);
        std.mem.sort(Entity, o.out[0..ctx.n], {}, entityLess);
        return ctx.n;
    }
};

// ------------------------------------------------------------------ callbacks (any thread)

fn physOf(ud: ?*anyopaque) *Physics3D {
    return @ptrCast(@alignCast(ud.?));
}

fn pushRaw(p: *Physics3D, ev: RawEvent) void {
    p.raw[jobs.thread_index].append(gpa, ev) catch @panic("physics3d: out of memory");
}

fn onContactAdded(ud: ?*anyopaque, b1: ?*const jc.JPH_Body, b2: ?*const jc.JPH_Body, _: ?*const jc.JPH_ContactManifold, _: [*c]jc.JPH_ContactSettings) callconv(.c) void {
    const p = physOf(ud);
    const t1 = jc.JPH_Body_IsSensor(b1);
    const t2 = jc.JPH_Body_IsSensor(b2);
    if (t1 and t2) return;
    // Collisions need a dynamic body (characters and kinematic bodies against static ones are
    // raised by the character listener); sensors see everything.
    if (!t1 and !t2 and !jc.JPH_Body_IsDynamic(b1) and !jc.JPH_Body_IsDynamic(b2)) return;
    const ud1 = jc.JPH_Body_GetUserData(@constCast(b1));
    const ud2 = jc.JPH_Body_GetUserData(@constCast(b2));
    if (ud1 == 0 or ud2 == 0) return;
    pushRaw(p, .{ .kind = 0, .a = jc.JPH_Body_GetID(b1), .b = jc.JPH_Body_GetID(b2), .ea = entityOfUserData(ud1), .eb = entityOfUserData(ud2), .a_trigger = t1, .b_trigger = t2 });
}

fn onContactRemoved(ud: ?*anyopaque, pair: [*c]const jc.JPH_SubShapeIDPair) callconv(.c) void {
    const p = physOf(ud);
    pushRaw(p, .{ .kind = 1, .a = pair.*.Body1ID, .b = pair.*.Body2ID, .ea = Entity.null_entity, .eb = Entity.null_entity, .a_trigger = false, .b_trigger = false });
}

fn onContactValidate(_: ?*anyopaque, _: ?*const jc.JPH_Body, _: ?*const jc.JPH_Body, _: [*c]const jc.JPH_RVec3, _: [*c]const jc.JPH_CollideShapeResult) callconv(.c) jc.JPH_ValidateResult {
    return jc.JPH_ValidateResult_AcceptAllContactsForThisBodyPair;
}

fn onContactPersisted(_: ?*anyopaque, _: ?*const jc.JPH_Body, _: ?*const jc.JPH_Body, _: ?*const jc.JPH_ContactManifold, _: [*c]jc.JPH_ContactSettings) callconv(.c) void {}

const contact_procs: jc.JPH_ContactListener_Procs = .{
    .OnContactValidate = onContactValidate,
    .OnContactAdded = onContactAdded,
    .OnContactPersisted = onContactPersisted,
    .OnContactRemoved = onContactRemoved,
};

fn onBodyActivated(ud: ?*anyopaque, id: u32, body_ud: u64) callconv(.c) void {
    const p = physOf(ud);
    p.acts[jobs.thread_index].append(gpa, .{ .id = id, .ud = body_ud, .awake = true }) catch @panic("physics3d: out of memory");
}

fn onBodyDeactivated(ud: ?*anyopaque, id: u32, body_ud: u64) callconv(.c) void {
    const p = physOf(ud);
    p.acts[jobs.thread_index].append(gpa, .{ .id = id, .ud = body_ud, .awake = false }) catch @panic("physics3d: out of memory");
}

const activation_procs: jc.JPH_BodyActivationListener_Procs = .{
    .OnBodyActivated = onBodyActivated,
    .OnBodyDeactivated = onBodyDeactivated,
};

fn charAdded(ud: ?*anyopaque, character: ?*const jc.JPH_CharacterVirtual, contact: [*c]const jc.JPH_CharacterContact, _: [*c]jc.JPH_CharacterContactSettings) callconv(.c) void {
    const p = physOf(ud);
    const c = contact.*;
    if (c.isSensorB or c.characterB != null) return;
    // Dynamic bodies are the physics step's business.
    if (c.motionTypeB == jc.JPH_MotionType_Dynamic) return;
    const inner = jc.JPH_CharacterVirtual_GetInnerBodyID(character);
    const ea = p.entityOf(inner) orelse return;
    const eb = p.entityOf(c.bodyB) orelse return;
    pushRaw(p, .{ .kind = 0, .a = inner, .b = c.bodyB, .ea = ea, .eb = eb, .a_trigger = false, .b_trigger = false, .from_char = true });
}

fn charRemoved(ud: ?*anyopaque, character: ?*const jc.JPH_CharacterVirtual, body: u32, _: u32) callconv(.c) void {
    const p = physOf(ud);
    const inner = jc.JPH_CharacterVirtual_GetInnerBodyID(character);
    pushRaw(p, .{ .kind = 1, .a = inner, .b = body, .ea = Entity.null_entity, .eb = Entity.null_entity, .a_trigger = false, .b_trigger = false, .from_char = true });
}

fn charValidate(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: [*c]const jc.JPH_CharacterContact) callconv(.c) bool {
    return true;
}

fn charAdjust(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: ?*const jc.JPH_Body, _: [*c]jc.JPH_Vec3, _: [*c]jc.JPH_Vec3) callconv(.c) void {}

fn charPersisted(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: [*c]const jc.JPH_CharacterContact, _: [*c]jc.JPH_CharacterContactSettings) callconv(.c) void {}

fn charVsCharRemoved(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: u32, _: u32) callconv(.c) void {}

// zlinter-disable-next-line max_positional_args - a C callback has the parameters of its C signature
fn charSolve(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: u32, _: u32, _: [*c]const jc.JPH_RVec3, _: [*c]const jc.JPH_Vec3, _: [*c]const jc.JPH_Vec3, _: ?*const jc.JPH_PhysicsMaterial, _: [*c]const jc.JPH_Vec3, _: [*c]jc.JPH_Vec3) callconv(.c) void {}

// zlinter-disable-next-line max_positional_args - a C callback has the parameters of its C signature
fn charVsCharSolve(_: ?*anyopaque, _: ?*const jc.JPH_CharacterVirtual, _: ?*const jc.JPH_CharacterVirtual, _: u32, _: [*c]const jc.JPH_RVec3, _: [*c]const jc.JPH_Vec3, _: [*c]const jc.JPH_Vec3, _: ?*const jc.JPH_PhysicsMaterial, _: [*c]const jc.JPH_Vec3, _: [*c]jc.JPH_Vec3) callconv(.c) void {}

const char_procs: jc.JPH_CharacterContactListener_Procs = .{
    .OnAdjustBodyVelocity = charAdjust,
    .OnContactValidate = charValidate,
    .OnCharacterContactValidate = charValidate,
    .OnContactAdded = charAdded,
    .OnContactPersisted = charPersisted,
    .OnContactRemoved = charRemoved,
    .OnCharacterContactAdded = charPersisted,
    .OnCharacterContactPersisted = charPersisted,
    .OnCharacterContactRemoved = charVsCharRemoved,
    .OnContactSolve = charSolve,
    .OnCharacterContactSolve = charVsCharSolve,
};

fn objLayerShould(ud: ?*anyopaque, layer: u32) callconv(.c) bool {
    const q: *const QueryCtx = @ptrCast(@alignCast(ud.?));
    const game = ObjLayer.game(layer);
    if ((q.bits >> @as(u6, @intCast(game))) & 1 == 0) return false;
    if (layer & ObjLayer.trigger_bit != 0 and !q.triggers) return false;
    return true;
}

const objlayer_procs: jc.JPH_ObjectLayerFilter_Procs = .{ .ShouldCollide = objLayerShould };

fn bodyShould(ud: ?*anyopaque, id: u32) callconv(.c) bool {
    const q: *const QueryCtx = @ptrCast(@alignCast(ud.?));
    if (id == q.ignore) return false;
    const skip = q.skip orelse return true;
    const e = q.phys.?.entityOf(id) orelse return true;
    return !skip.skips(skip.ctx, e);
}

fn bodyShouldLocked(_: ?*anyopaque, _: ?*const jc.JPH_Body) callconv(.c) bool {
    return true;
}

const body_procs: jc.JPH_BodyFilter_Procs = .{ .ShouldCollide = bodyShould, .ShouldCollideLocked = bodyShouldLocked };
