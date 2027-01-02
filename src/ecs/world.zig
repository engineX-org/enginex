//! The world: entities, archetypes, resources, systems and the worker pool.
const arch_mod = @import("archetype.zig");
const Assets = @import("../Assets.zig");
const cfg = @import("config.zig");
const clock = @import("../clock.zig");
const cmds = @import("commands.zig");
const cpu = @import("../platform/cpu.zig");
const debug = @import("../debug.zig");
const EditMode = @import("time.zig").EditMode;
const events = @import("events.zig");
const gfx = @import("../gfx.zig");
const jobs = @import("jobs.zig");
const prof = @import("prof.zig");
const query_mod = @import("query.zig");
const reflect = @import("../scene/reflect.zig");
const reg = @import("registry.zig");
const scene_comps = @import("../scene/components.zig");
const script = @import("script.zig");
const std = @import("std");
const system = @import("system.zig");
const Time = @import("time.zig").Time;

pub const Entity = cfg.Entity;
const Mask = cfg.Mask;
const Archetype = arch_mod.Archetype;
const none_arch = arch_mod.none_arch;
const none_col = arch_mod.none_col;

pub const Phase = system.Phase;
pub const Set = system.Set;

/// A function the engine runs on a world once per rendered frame, after the frame's tick work and before the
/// game's own `render`. It records what the world shows; it must not change anything a tick reads.
pub const RenderHook = *const fn (w: *World, alpha: f32) void;

/// Where a render hook runs among the hooks of its world, whatever order the modules were installed in: `.views` (the
/// cameras hand `gfx` their views), then `.gather` (lights and occluders), then `.draw` (what records into the canvases).
/// Hooks of one stage run in the order they were added.
pub const RenderStage = enum { views, gather, draw };
const StagedHook = struct { stage: RenderStage, f: RenderHook };

/// What ties a world to the run that draws it, `ctx.run.link`: the worlds the run draws, and what the run owns that
/// their code reaches through them. The app loop runs the render hooks of each world once per frame, in the order
/// the worlds got their first hook. A world names its link in `World.init` and leaves it in `World.deinit`;
/// `RunLink.deinit` detaches any worlds still in it.
pub const RunLink = struct {
    gpa: std.mem.Allocator,
    worlds: std.ArrayList(*World) = .empty,
    /// The debug shapes of the run, which `debug.of` gives to the worlds of this link. Null draws none.
    debug: ?*debug.Shapes = null,
    /// The renderer of the run, which `gfx.Gfx.of` gives to the worlds of this link. Null when nothing draws them.
    gfx: ?*gfx.Gfx = null,
    assets: ?*Assets = null,
    editing: bool = false,

    pub fn deinit(l: *RunLink) void {
        for (l.worlds.items) |w| w.link = null;
        l.worlds.deinit(l.gpa);
    }

    /// `alpha` in [0,1] is how far the frame is between the last two ticks.
    pub fn run(l: *const RunLink, alpha: f32) void {
        for (l.worlds.items) |w| w.runRenderHooks(alpha);
    }
};

/// The worker count of a world with `Config.threads == null`: the performance cores - 1 on a CPU
/// with performance and efficiency cores (the calling thread works too), else the logical cpus - 1.
pub fn defaultWorkers() u32 {
    var reason: [64]u8 = undefined;
    return cpu.defaultWorkers(&reason).workers;
}

const QueryCache = struct { ptr: *anyopaque, free: *const fn (*anyopaque, std.mem.Allocator) void };

/// One row of the entity table.
const Slot = struct {
    arch: u32,
    /// Chunk index while alive; next free slot index while dead.
    chunk: u32,
    row: u32,
    gen: Entity.Gen,
    serial: u32 = 0,
};
const no_slot: u32 = std.math.maxInt(u32);

/// The tuple type with the same field types as `B` but without comptime fields, so equal bundles
/// share one type no matter which literal built them.
pub fn Bundle(B: type) type {
    const info = @typeInfo(B);
    if (info != .@"struct" or !info.@"struct".is_tuple) @compileError("expected a tuple of components, e.g. .{ Position{...}, Velocity{...} }");
    return @Tuple(info.@"struct".field_types);
}

pub const World = struct {
    alloc: std.mem.Allocator,

    slots: std.ArrayList(Slot) = .empty,
    free_head: u32 = no_slot,
    alive: u32 = 0,
    next_serial: u32 = 0,

    archetypes: std.ArrayList(*Archetype) = .empty,
    arch_map: std.HashMapUnmanaged(Mask, u32, cfg.MaskContext, 80) = .empty,
    chunk_pool: arch_mod.ChunkPool,
    /// Bundle type id -> archetype id, so a repeated spawn does no lookup.
    bundle_arch: std.ArrayList(u32) = .empty,

    /// Caches of queries made by `query`, indexed by the query type id.
    query_caches: std.ArrayList(?QueryCache) = .empty,

    resource_ptrs: [cfg.max_resources]?[*]u8 = @splat(null),
    borrowed: std.bit_set.Static(cfg.max_resources) = .empty,
    event_queues: std.ArrayList(*anyopaque) = .empty,
    event_ends: std.ArrayList(*const fn (*anyopaque) void) = .empty,

    pool: *jobs.Pool,
    cmd_bufs: []cmds.CmdBuf,
    cmd_scratch: std.ArrayList(cmds.Span) = .empty,
    cmd_made: std.ArrayList(Entity) = .empty,
    cmd_epoch: u32 = 0,

    systems: [system.phase_count]std.ArrayList(system.System) = @splat(.empty),
    schedules: [system.phase_count]system.Schedule = @splat(.{}),
    set_order: [system.phase_count]system.SetOrder = @splat(.{}),
    next_system_id: u32 = 1,

    render_hooks: std.ArrayList(StagedHook) = .empty,
    render_reg: ?*World = null,
    link: ?*RunLink = null,

    scripts: std.ArrayList(*script.Entry) = .empty,
    script_of: [cfg.max_components]u16 = @splat(none_col),
    destroy_mask: Mask = .{},

    /// The world is paused in this update: set at the start of `updateScaled` from the last `pause` or `unpause`.
    paused: bool = false,
    /// The sets whose systems do not run while the world is paused.
    paused_sets: system.SetMask = .empty,
    pause_request: ?struct { paused: bool, sets: system.SetMask } = null,
    in_update_edit: bool = false,
    /// What the edit systems must leave as it is, which the editor sets before `updateEdit`: an entity with the
    /// component `marker` is not destroyed, and it neither gets nor loses `marker` or a component of `saved`, nor
    /// has one overwritten through `add`. Such a change is dropped and `edit_refused` names the first one.
    edit_keep: ?EditKeep = null,
    edit_refused: ?EditRefused = null,
    sys_running: bool = false,
    exclusive_running: bool = false,
    iter_locks: std.atomic.Value(u32) = .init(0),

    /// `threads` is the number of worker threads: null is `defaultWorkers()`, 0 runs everything on the calling
    /// thread. `link` ties the world to the run that draws it (`&ctx.run.link`), or is null for a world nothing
    /// draws: a test, a headless tool, a scratch world. The world joins the link at its first render hook.
    pub fn init(o: struct { gpa: std.mem.Allocator, threads: ?u32 = null, link: ?*RunLink }) !World {
        const alloc = o.gpa;
        clock.ensure();
        const n_workers: u32 = o.threads orelse defaultWorkers();
        const pool = try jobs.Pool.create(alloc, n_workers);
        errdefer pool.destroy();
        const bufs = try alloc.alloc(cmds.CmdBuf, n_workers + 1);
        errdefer alloc.free(bufs);
        for (bufs) |*b| b.* = .{};
        var w: World = .{
            .alloc = alloc,
            .chunk_pool = .{ .alloc = alloc },
            .pool = pool,
            .cmd_bufs = bufs,
            .link = o.link,
        };
        _ = w.findOrCreateArchetype(.{});
        w.insertResource(Time{});
        w.insertResource(EditMode{});
        return w;
    }

    pub fn deinit(w: *World) void {
        if (w.link) |l| {
            if (w.render_reg) |at| {
                if (std.mem.findScalar(*World, l.worlds.items, at)) |i| _ = l.worlds.orderedRemove(i);
            }
        }
        w.render_hooks.deinit(w.alloc);
        w.pool.destroy();
        for (w.archetypes.items) |a| {
            if (a.has_deinit) {
                for (a.chunks.items, 0..) |ch, ci| {
                    var row: u32 = 0;
                    while (row < ch.count) : (row += 1) a.callDeinits(@intCast(ci), row);
                }
            }
            a.destroy(w.alloc, &w.chunk_pool);
        }
        w.archetypes.deinit(w.alloc);
        w.arch_map.deinit(w.alloc);
        w.chunk_pool.deinit();
        w.bundle_arch.deinit(w.alloc);
        for (w.query_caches.items) |maybe| if (maybe) |c| c.free(c.ptr, w.alloc);
        w.query_caches.deinit(w.alloc);
        w.slots.deinit(w.alloc);
        w.event_queues.deinit(w.alloc);
        w.event_ends.deinit(w.alloc);
        for (w.resource_ptrs, 0..) |maybe, id| {
            const p = maybe orelse continue;
            if (w.borrowed.isSet(id)) continue;
            const info = reg.resources.info(@intCast(id));
            if (info.deinit) |f| f(p);
            if (info.size > 0) w.alloc.rawFree(p[0..info.size], .fromByteUnits(info.alignment), @returnAddress());
        }
        for (&w.systems, 0..) |*list, pi| {
            for (list.items) |s| s.freeState(s.state, w.alloc);
            list.deinit(w.alloc);
            w.schedules[pi].deinit(w.alloc);
        }
        for (w.scripts.items) |s| s.destroy(w.alloc);
        w.scripts.deinit(w.alloc);
        for (w.cmd_bufs) |*b| b.deinit();
        w.alloc.free(w.cmd_bufs);
        w.cmd_scratch.deinit(w.alloc);
        w.cmd_made.deinit(w.alloc);
        w.* = undefined;
    }

    // ------------------------------------------------------------------ checks

    /// True when structural changes (spawn, destroy, add, remove) may be made directly: outside the systems, or in
    /// an exclusive system, one that takes `*World`, and never while a query iterates.
    pub fn structuralChangeAllowed(w: *const World) bool {
        return (!w.sys_running or w.exclusive_running) and w.iter_locks.load(.monotonic) == 0;
    }

    fn assertStructural(w: *const World) void {
        if (@import("builtin").mode.runtimeSafety() and !w.structuralChangeAllowed()) {
            @panic("ecs: direct spawn/destroy/add/remove while systems that share the world or an iteration are running; record it through ecs.Commands, or take *World to make the system exclusive");
        }
    }

    pub fn lockIteration(w: *World) void {
        _ = w.iter_locks.fetchAdd(1, .monotonic);
    }

    pub fn unlockIteration(w: *World) void {
        _ = w.iter_locks.fetchSub(1, .monotonic);
    }

    // ------------------------------------------------------------------ archetypes

    pub fn workerCount(w: *const World) u32 {
        return w.pool.n_workers;
    }

    fn findOrCreateArchetype(w: *World, mask: Mask) u32 {
        if (w.arch_map.get(mask)) |id| return id;
        const id: u32 = @intCast(w.archetypes.items.len);
        const a = Archetype.create(w.alloc, id, mask);
        w.archetypes.append(w.alloc, a) catch @panic("ecs: out of memory (archetype list)");
        w.arch_map.put(w.alloc, mask, id) catch @panic("ecs: out of memory (archetype map)");
        return id;
    }

    fn bundleArchetype(w: *World, B: type) *Archetype {
        const bid = reg.bundles.tryOf(B);
        if (bid != reg.invalid and bid < w.bundle_arch.items.len) {
            const id = w.bundle_arch.items[bid];
            if (id != none_arch) return w.archetypes.items[id];
        }
        var mask: Mask = .{};
        inline for (@typeInfo(B).@"struct".field_types) |T| mask.set(reg.components.of(T));
        const id = w.findOrCreateArchetype(mask);
        if (bid != reg.invalid) {
            if (bid >= w.bundle_arch.items.len) {
                const old = w.bundle_arch.items.len;
                w.bundle_arch.resize(w.alloc, bid + 1) catch @panic("ecs: out of memory");
                @memset(w.bundle_arch.items[old..], none_arch);
            }
            w.bundle_arch.items[bid] = id;
        }
        return w.archetypes.items[id];
    }

    // ------------------------------------------------------------------ entities

    fn newEntity(w: *World) Entity {
        if (w.free_head != no_slot) {
            const idx = w.free_head;
            const s = &w.slots.items[idx];
            w.free_head = s.chunk;
            w.alive += 1;
            s.serial = w.next_serial;
            w.next_serial +%= 1;
            return .{ .index = @intCast(idx), .generation = s.gen };
        }
        const idx = w.slots.items.len;
        if (idx > Entity.max_index) @panic("ecs: entity limit reached");
        w.slots.append(w.alloc, .{ .arch = none_arch, .chunk = 0, .row = 0, .gen = 0, .serial = w.next_serial }) catch @panic("ecs: out of memory (entity table)");
        w.next_serial +%= 1;
        w.alive += 1;
        return .{ .index = @intCast(idx), .generation = 0 };
    }

    /// The place of `e` in the order entities were made in: later entities have larger numbers, whatever slot a freed
    /// entity left behind. It wraps after 2^32 entities. 0 for an entity that is not alive.
    pub fn spawnOrder(w: *const World, e: Entity) u32 {
        if (!w.isAlive(e)) return 0;
        return w.slots.items[e.index].serial;
    }

    /// The entity whose `scene.Name` is `name`: the one a scene or prefab file gave that name. When several have
    /// it, the one made first. Null when none has. Call it from the thread that owns the world, as `query`.
    pub fn findByName(w: *World, name: []const u8) ?Entity {
        var found: ?Entity = null;
        var it = w.query(.{scene_comps.Name}).chunks();
        while (it.next()) |ch| for (ch.entities(), ch.slice(scene_comps.Name)) |e, n| {
            if (!std.mem.eql(u8, n.str, name)) continue;
            if (found) |f| if (w.spawnOrder(f) <= w.spawnOrder(e)) continue;
            found = e;
        };
        return found;
    }

    pub fn isAlive(w: *const World, e: Entity) bool {
        if (e.isNull() or e.index >= w.slots.items.len) return false;
        const s = w.slots.items[e.index];
        return s.gen == e.generation and s.arch != none_arch;
    }

    /// Number of live entities.
    pub fn entityCount(w: *const World) usize {
        return w.alive;
    }

    inline fn slotOf(w: *World, e: Entity) ?*Slot {
        if (e.isNull() or e.index >= w.slots.items.len) return null;
        const s = &w.slots.items[e.index];
        if (s.gen != e.generation or s.arch == none_arch) return null;
        return s;
    }

    /// Spawns an entity with the components of the tuple `comps`. Outside the systems and in an exclusive system;
    /// other systems record it with `Commands.spawn`. As the scene loader does, it adds the
    /// components each one derives (`reflect.derivesOf`) and the tuple lacks, with their defaults, then runs
    /// `sceneDerive` of every component that has one: a `Transform2D` gets its `GlobalTransform2D`, holding
    /// the world transform, and a `Sprite2D` its `PrevTransform2D`.
    pub fn spawn(w: *World, comps: anytype) Entity {
        w.assertStructural();
        return w.spawnUnchecked(comps);
    }

    /// Spawn without the structural-change check; used when applying command buffers.
    pub fn spawnUnchecked(w: *World, comps: anytype) Entity {
        const given = @typeInfo(Bundle(@TypeOf(comps))).@"struct".field_types;
        comptime for (given, 0..) |T, i| {
            for (given[0..i]) |U| if (T == U) @compileError("spawn: duplicate component " ++ @typeName(T));
        };
        const types = comptime blk: {
            var Spawned: []const type = given;
            for (given) |T| {
                derived: for (reflect.derivesOf(T)) |D| {
                    for (Spawned) |U| if (U == D) continue :derived;
                    Spawned = Spawned ++ .{D};
                }
            }
            break :blk Spawned;
        };
        const B = @Tuple(types);
        const a = w.bundleArchetype(B);
        const e = w.newEntity();
        const loc = a.pushRow(w.alloc, &w.chunk_pool, e);
        const s = &w.slots.items[e.index];
        s.arch = a.id;
        s.chunk = loc.chunk;
        s.row = loc.row;
        inline for (types, 0..) |T, i| {
            if (@sizeOf(T) > 0) {
                const col = a.col_slot[reg.components.of(T)];
                const p: *T = @ptrCast(@alignCast(a.cellPtr(loc.chunk, loc.row, col)));
                if (i < given.len) {
                    p.* = comps[i];
                } else {
                    p.* = reflect.zeroed(T);
                    reflect.applyDefaults(T, p);
                }
            }
        }
        inline for (types) |T| {
            if (comptime script.hasHooks(T)) w.noteScript(T, e);
        }
        inline for (types) |T| {
            if (comptime @hasDecl(T, "sceneDerive")) T.sceneDerive(w, &.{e});
        }
        return e;
    }

    // ------------------------------------------------------------------ dynamic access
    //
    // For loaders and editors that learn the component set at run time (see `scene/`). Components are
    // named by their id (`ecs.componentId(T)`). Data columns are zero-filled; the caller writes the bytes.

    /// The archetype with exactly the components of `mask` (created on first use).
    pub fn archetypeOf(w: *World, mask: Mask) u32 {
        return w.findOrCreateArchetype(mask);
    }

    /// Spawns an entity in archetype `arch` (from `archetypeOf`) with zeroed components. Script hooks are
    /// not noted; call `noteSpawned` for each component type that has them.
    pub fn spawnIn(w: *World, arch: u32) Entity {
        w.assertStructural();
        const a = w.archetypes.items[arch];
        const e = w.newEntity();
        const loc = a.pushRow(w.alloc, &w.chunk_pool, e);
        const s = &w.slots.items[e.index];
        s.arch = a.id;
        s.chunk = loc.chunk;
        s.row = loc.row;
        for (a.sizes, 0..) |size, col| @memset(a.cellPtr(loc.chunk, loc.row, col)[0..size], 0);
        return e;
    }

    /// The bytes of component `id` of `e`: null when `e` lacks it, empty for tags. The slice stays valid
    /// until the next structural change of the world.
    pub fn componentBytes(w: *World, e: Entity, id: u16) ?[]u8 {
        const s = w.slotOf(e) orelse return null;
        const a = w.archetypes.items[s.arch];
        if (!a.mask.has(id)) return null;
        const col = a.col_slot[id];
        if (col == none_col) return &.{};
        return a.cellPtr(s.chunk, s.row, col)[0..a.sizes[col]];
    }

    pub fn hasId(w: *World, e: Entity, id: u16) bool {
        const s = w.slotOf(e) orelse return false;
        return w.archetypes.items[s.arch].mask.has(id);
    }

    /// Adds component `id` with the given value bytes, or overwrites it. Returns true when it was new.
    /// As `add`, it also adds what the component derives (`addDerived`).
    pub fn addBytes(w: *World, e: Entity, id: u16, bytes: []const u8) bool {
        w.assertStructural();
        const added = w.addRaw(e, id, bytes);
        if (reg.components.info(id).derive) |f| f(w, e);
        return added;
    }

    /// Removes component `id`; the type's deinit runs.
    pub fn removeId(w: *World, e: Entity, id: u16) void {
        w.assertStructural();
        const s = w.slotOf(e) orelse return;
        const a = w.archetypes.items[s.arch];
        if (!a.mask.has(id) or w.refusedInEdit(e, a, id)) return;
        var dst_id = a.edge_rem[id];
        if (dst_id == none_arch) {
            dst_id = w.findOrCreateArchetype(a.mask.without(id));
            a.edge_rem[id] = dst_id;
            w.archetypes.items[dst_id].edge_add[id] = a.id;
        }
        w.moveEntity(e, s, w.archetypes.items[dst_id]);
    }

    /// Registers the script hooks of `T` for a new entity, as `spawn` does for a bundle.
    pub fn noteSpawned(w: *World, T: type, e: Entity) void {
        if (comptime script.hasHooks(T)) w.noteScript(T, e);
    }

    pub fn destroy(w: *World, e: Entity) void {
        w.assertStructural();
        w.destroyUnchecked(e);
    }

    pub fn destroyUnchecked(w: *World, e: Entity) void {
        const s = w.slotOf(e) orelse return;
        const a = w.archetypes.items[s.arch];
        if (w.refusedInEdit(e, a, null)) return;
        if (a.mask.intersects(w.destroy_mask)) script.runDestroyHooks(w, a, e, s.chunk, s.row);
        if (a.has_deinit) a.callDeinits(s.chunk, s.row);
        if (a.swapRemove(&w.chunk_pool, s.chunk, s.row)) |m| {
            const ms = &w.slots.items[m.index];
            ms.chunk = s.chunk;
            ms.row = s.row;
        }
        s.arch = none_arch;
        s.gen +%= 1;
        s.chunk = w.free_head;
        w.free_head = e.index;
        w.alive -= 1;
    }

    /// Adds `comp` to `e`, or overwrites it. Like `spawn`, it adds the components `comp` derives
    /// (`reflect.derivesOf`) that `e` lacks and runs their `sceneDerive`, and that of `comp`.
    pub fn add(w: *World, e: Entity, comp: anytype) void {
        w.assertStructural();
        w.addUnchecked(e, comp);
    }

    pub fn addUnchecked(w: *World, e: Entity, comp: anytype) void {
        const T = @TypeOf(comp);
        const id = reg.components.of(T);
        const added = w.addRaw(e, id, std.mem.asBytes(&comp));
        if (added) {
            if (comptime script.hasHooks(T)) w.noteScript(T, e);
        }
        w.addDerived(T, e);
    }

    /// Adds to `e` the components of `reflect.derivesOf(T)` it lacks, with their defaults, and runs `sceneDerive`
    /// of `T` and of each of them: what `add` does after it added a `T`.
    pub fn addDerived(w: *World, T: type, e: Entity) void {
        const derives = comptime reflect.derivesOf(T);
        inline for (derives) |D| {
            if (!w.has(D, e)) {
                var v = reflect.zeroed(D);
                reflect.applyDefaults(D, &v);
                if (w.addRaw(e, reg.components.of(D), std.mem.asBytes(&v))) {
                    if (comptime script.hasHooks(D)) w.noteScript(D, e);
                }
            }
        }
        inline for (comptime @as([]const type, &.{T}) ++ derives) |D| {
            if (comptime @hasDecl(D, "sceneDerive")) D.sceneDerive(w, &.{e});
        }
    }

    /// Adds component `id` (value bytes in `bytes`, empty for tags). When the entity already has it
    /// the value is overwritten. Returns true when the component is new to the entity.
    fn addRaw(w: *World, e: Entity, id: u16, bytes: []const u8) bool {
        const s = w.slotOf(e) orelse return false;
        const a = w.archetypes.items[s.arch];
        if (w.refusedInEdit(e, a, id)) return false;
        if (a.mask.has(id)) {
            const col = a.col_slot[id];
            if (col != none_col) {
                const dst = a.cellPtr(s.chunk, s.row, col);
                if (reg.components.info(id).deinit) |f| f(dst);
                @memcpy(dst[0..bytes.len], bytes);
            }
            return false;
        }
        var dst_id = a.edge_add[id];
        if (dst_id == none_arch) {
            dst_id = w.findOrCreateArchetype(a.mask.with(id));
            a.edge_add[id] = dst_id;
            w.archetypes.items[dst_id].edge_rem[id] = a.id;
        }
        const dst = w.archetypes.items[dst_id];
        w.moveEntity(e, s, dst);
        const col = dst.col_slot[id];
        if (col != none_col) @memcpy(dst.cellPtr(s.chunk, s.row, col)[0..bytes.len], bytes);
        return true;
    }

    pub fn remove(w: *World, e: Entity, T: type) void {
        w.assertStructural();
        w.removeUnchecked(e, T);
    }

    pub fn removeUnchecked(w: *World, e: Entity, T: type) void {
        const id = reg.components.of(T);
        const s = w.slotOf(e) orelse return;
        const a = w.archetypes.items[s.arch];
        if (!a.mask.has(id) or w.refusedInEdit(e, a, id)) return;
        var dst_id = a.edge_rem[id];
        if (dst_id == none_arch) {
            dst_id = w.findOrCreateArchetype(a.mask.without(id));
            a.edge_rem[id] = dst_id;
            w.archetypes.items[dst_id].edge_add[id] = a.id;
        }
        w.moveEntity(e, s, w.archetypes.items[dst_id]);
    }

    /// Moves the entity's row to `dst`, copying the columns both archetypes share and running the
    /// deinit of columns that disappear. Updates the entity's slot (and the slot of the entity that
    /// fills the hole).
    fn moveEntity(w: *World, e: Entity, s: *Slot, dst: *Archetype) void {
        const src = w.archetypes.items[s.arch];
        const loc = dst.pushRow(w.alloc, &w.chunk_pool, e);
        for (src.ids, 0..) |id, k| {
            const from = src.cellPtr(s.chunk, s.row, k);
            const dcol = dst.col_slot[id];
            if (dcol != none_col) {
                const size = src.sizes[k];
                @memcpy(dst.cellPtr(loc.chunk, loc.row, dcol)[0..size], from[0..size]);
            } else if (reg.components.info(id).deinit) |f| f(from);
        }
        if (src.swapRemove(&w.chunk_pool, s.chunk, s.row)) |m| {
            const ms = &w.slots.items[m.index];
            ms.chunk = s.chunk;
            ms.row = s.row;
        }
        s.arch = dst.id;
        s.chunk = loc.chunk;
        s.row = loc.row;
    }

    pub fn get(w: *World, T: type, e: Entity) ?*T {
        const s = w.slotOf(e) orelse return null;
        const a = w.archetypes.items[s.arch];
        const id = reg.components.of(T);
        if (!a.mask.has(id)) return null;
        if (@sizeOf(T) == 0) return @ptrFromInt(@alignOf(T));
        return @ptrCast(@alignCast(a.cellPtr(s.chunk, s.row, a.col_slot[id])));
    }

    pub fn has(w: *World, T: type, e: Entity) bool {
        const s = w.slotOf(e) orelse return false;
        return w.archetypes.items[s.arch].mask.has(reg.components.of(T));
    }

    /// A query over this world: `world.query(.{ *Position, Velocity })`. The cache is created on
    /// the first call for that query type and lives as long as the world. Call it from the thread
    /// that owns the world; systems get their queries as parameters.
    pub fn query(w: *World, comptime terms: anytype) query_mod.Query(terms) {
        const Q = query_mod.Query(terms);
        std.debug.assert(jobs.thread_index == 0);
        const id = reg.queries.of(Q);
        if (id >= w.query_caches.items.len) {
            const old = w.query_caches.items.len;
            w.query_caches.resize(w.alloc, id + 1) catch @panic("ecs: out of memory (query)");
            @memset(w.query_caches.items[old..], null);
        }
        if (w.query_caches.items[id]) |c| return .{ .world = w, .state = @ptrCast(@alignCast(c.ptr)) };
        const st = w.alloc.create(Q.State) catch @panic("ecs: out of memory (query)");
        st.* = .{};
        const Free = struct {
            fn run(p: *anyopaque, alloc: std.mem.Allocator) void {
                const s: *Q.State = @ptrCast(@alignCast(p));
                s.deinit(alloc);
                alloc.destroy(s);
            }
        };
        w.query_caches.items[id] = .{ .ptr = st, .free = Free.run };
        return .{ .world = w, .state = st };
    }

    /// Level of the system registered `index`-th in `phase` (0 = runs first). Systems with equal
    /// levels may run in parallel.
    pub fn systemLevel(w: *World, phase: Phase, index: usize) u32 {
        const pi = @backingInt(phase);
        const sched = &w.schedules[pi];
        if (sched.dirty) sched.build(w.alloc, w.systems[pi].items, &w.set_order[pi]);
        var start: u32 = 0;
        for (sched.level_end.items, 0..) |end, lvl| {
            for (sched.order.items[start..end]) |si| if (si == index) return @intCast(lvl);
            start = end;
        }
        unreachable;
    }

    // ------------------------------------------------------------------ resources

    /// Stores (or replaces) the singleton of type `@TypeOf(value)`. It replaces a borrowed resource of the type
    /// without touching the borrowed value.
    pub fn insertResource(w: *World, value: anytype) void {
        const T = @TypeOf(value);
        const id = reg.resources.of(T);
        const info = reg.resources.info(id);
        if (w.borrowed.isSet(id)) {
            w.borrowed.unset(id);
            w.resource_ptrs[id] = null;
        }
        if (w.resource_ptrs[id]) |old| {
            if (info.deinit) |f| f(old);
            if (@sizeOf(T) > 0) @as(*T, @ptrCast(@alignCast(old))).* = value;
            return;
        }
        const p: [*]u8 = if (@sizeOf(T) == 0)
            @ptrFromInt(@alignOf(T))
        else
            w.alloc.rawAlloc(@sizeOf(T), .fromByteUnits(@alignOf(T)), @returnAddress()) orelse @panic("ecs: out of memory (resource)");
        if (@sizeOf(T) > 0) @as(*T, @ptrCast(@alignCast(p))).* = value;
        w.resource_ptrs[id] = p;
        if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "ecs_event_queue")) {
            w.event_queues.append(w.alloc, p) catch @panic("ecs: out of memory (events)");
            w.event_ends.append(w.alloc, T.endUpdate) catch @panic("ecs: out of memory (events)");
        }
    }

    /// Builds the singleton of type `T` in its own slot, which the world keeps for good: the value is
    /// never copied or moved, so it may hand its own address out. `T` declares `CreateArgs` and
    /// `create(o: struct { slot: *T, args: CreateArgs }) void`, which fills `slot`. A resource that is
    /// already there is dropped first.
    pub fn insertCreate(w: *World, T: type, args: T.CreateArgs) void {
        const id = reg.resources.of(T);
        const info = reg.resources.info(id);
        if (w.borrowed.isSet(id)) {
            w.borrowed.unset(id);
            w.resource_ptrs[id] = null;
        }
        const p: [*]u8 = if (w.resource_ptrs[id]) |old| blk: {
            if (info.deinit) |f| f(old);
            break :blk old;
        } else blk: {
            const fresh = w.alloc.rawAlloc(@sizeOf(T), .fromByteUnits(@alignOf(T)), @returnAddress()) orelse @panic("ecs: out of memory (resource)");
            w.resource_ptrs[id] = fresh;
            break :blk fresh;
        };
        T.create(.{ .slot = @ptrCast(@alignCast(p)), .args = args });
    }

    /// Makes `ptr` the singleton of type `T` without copying it: systems reach `ptr.*` through `Res(T)` and
    /// `ResMut(T)`. The world never frees or deinits it, so `ptr` must outlive the world or be replaced first.
    pub fn borrowResource(w: *World, T: type, ptr: *T) void {
        if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "ecs_event_queue")) @compileError("ecs: add an event queue with addEvents");
        const id = reg.resources.of(T);
        if (w.resource_ptrs[id]) |old| {
            if (!w.borrowed.isSet(id)) {
                const info = reg.resources.info(id);
                if (info.deinit) |f| f(old);
                if (info.size > 0) w.alloc.rawFree(old[0..info.size], .fromByteUnits(info.alignment), @returnAddress());
            }
        }
        w.resource_ptrs[id] = @ptrCast(ptr);
        w.borrowed.set(id);
    }

    /// Adds the queue of the events of type `T`, `Events(T)`, which `EventWriter(T)` and `EventReader(T)` reach
    /// (`events.zig`). Adding it again does nothing.
    pub fn addEvents(w: *World, T: type) void {
        if (w.resource(events.Events(T)) != null) return;
        w.insertResource(events.Events(T).init(w.alloc));
    }

    pub fn resource(w: *World, T: type) ?*T {
        const p = w.resource_ptrs[reg.resources.of(T)] orelse return null;
        return @ptrCast(@alignCast(p));
    }

    // ------------------------------------------------------------------ commands and systems

    /// A command recorder for the calling thread. Outside systems its records are applied first
    /// at the next sync.
    pub fn commands(w: *World) cmds.Commands {
        return .{ .world = w, .buf = &w.cmd_bufs[jobs.thread_index], .sys = system.current_sys };
    }

    /// Applies all recorded commands in deterministic order. Runs automatically after each phase.
    pub fn sync(w: *World) void {
        const z = prof.zone("ecs.sync");
        defer z.end();
        std.debug.assert(!w.sys_running);
        cmds.applyAll(w, w.cmd_bufs, &w.cmd_scratch);
    }

    pub fn addSystem(w: *World, comptime phase: Phase, comptime f: anytype) void {
        w.addSystemWith(phase, .{}, f);
    }

    /// `addSystem` with a name: the time the system takes on whatever thread ran it is published to
    /// the profiler after the phase as the zone `sys.<name>` (one call per tick). Parallel systems
    /// overlap, so the zones can add up to more than the phase. Unnamed systems are not timed.
    pub fn addSystemNamed(w: *World, comptime phase: Phase, comptime name: []const u8, comptime f: anytype) void {
        w.addSystemWith(phase, .{ .name = name, .timed = true }, f);
    }

    /// Adds `f` to `phase` in `set`. The set runs where `configureSet` puts it, whenever the system was added. `name` is
    /// what the report of an order cycle calls the system.
    pub fn addSystemIn(w: *World, comptime phase: Phase, comptime set: Set, comptime name: []const u8, comptime f: anytype) void {
        w.addSystemWith(phase, .{ .set = set, .name = name }, f);
    }

    pub const EditKeep = struct { marker: u16, saved: Mask };

    /// A change `edit_keep` refused: the entity, and the component an edit system added or removed, or null when
    /// it destroyed the entity.
    pub const EditRefused = struct { e: Entity, id: ?u16 };

    fn refusedInEdit(w: *World, e: Entity, a: *const Archetype, id: ?u16) bool {
        if (!w.in_update_edit) return false;
        const keep = w.edit_keep orelse return false;
        if (!a.mask.has(keep.marker)) return false;
        if (id) |changed| if (changed != keep.marker and !keep.saved.has(changed)) return false;
        if (w.edit_refused == null) w.edit_refused = .{ .e = e, .id = id };
        return true;
    }

    pub const SystemOptions = struct {
        set: Set = .game,
        name: []const u8 = "",
        timed: bool = false,
        /// The system also runs in the editor's edit mode (`updateEdit`), every frame, with a `Time.dt` of 0. It is
        /// for a system that makes what the game shows from what the scene holds, such as entities it generates. It
        /// must give the same result when it runs again on a world it has already run on.
        edit: bool = false,
    };

    pub fn addSystemWith(w: *World, comptime phase: Phase, comptime o: SystemOptions, comptime f: anytype) void {
        std.debug.assert(!w.sys_running);
        var s = system.init(w, f);
        s.set = o.set;
        s.name = o.name;
        s.edit = o.edit;
        if (o.timed and prof.enabled) s.zone_id = prof.zoneIdFor("sys." ++ o.name);
        const pi = @backingInt(phase);
        w.systems[pi].append(w.alloc, s) catch @panic("ecs: out of memory (systems)");
        w.schedules[pi].dirty = true;
        w.checkSetCycle(phase);
    }

    /// Declares the order of system sets in `phase`: `set` runs after every set in `after` and before every set in
    /// `before`, in whatever order systems are added. Declaring the same order again does nothing. When the declared
    /// order contradicts itself for two systems, this panics naming both systems and their sets.
    pub fn configureSet(w: *World, comptime phase: Phase, comptime set: Set, comptime o: struct { after: []const Set = &.{}, before: []const Set = &.{} }) void {
        const so = &w.set_order[@backingInt(phase)];
        inline for (o.after) |a| so.add(a, set);
        inline for (o.before) |b| so.add(set, b);
        w.schedules[@backingInt(phase)].dirty = true;
        w.checkSetCycle(phase);
    }

    fn checkSetCycle(w: *World, comptime phase: Phase) void {
        const pi = @backingInt(phase);
        const list = w.systems[pi].items;
        const pair = system.Schedule.findCycle(list, &w.set_order[pi]) orelse return;
        const a = list[pair[0]];
        const b = list[pair[1]];
        std.debug.panic("ecs: the system order in .{s} has a cycle: '{s}' (set .{s}) must run before '{s}' (set .{s}) and after it", .{
            @tagName(phase), if (a.name.len > 0) a.name else "(unnamed)", @tagName(a.set), if (b.name.len > 0) b.name else "(unnamed)", @tagName(b.set),
        });
    }

    fn InstallMark(Marked: type) type {
        return struct {
            // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
            const Key = Marked;
        };
    }

    /// True the first time it is called on this world with `key`, false after. An `install` that must do its work once
    /// per world starts with `if (!w.firstInstall(@This())) return;`.
    pub fn firstInstall(w: *World, Key: type) bool {
        const M = InstallMark(Key);
        if (w.resource(M) != null) return false;
        w.insertResource(M{});
        return true;
    }

    /// True once `firstInstall` has been called on this world with `key`.
    pub fn installed(w: *World, Key: type) bool {
        return w.resource(InstallMark(Key)) != null;
    }

    /// `error.WorldMoved` when this world has render hooks and is not at the address it had when its first hook was
    /// added: the engine would run the hooks on memory that is not the world. `addRenderHook`, `update` and
    /// `runRenderHooks` assert it in Debug and ReleaseSafe builds.
    pub fn checkRenderHooksAddress(w: *const World) error{WorldMoved}!void {
        if (w.render_reg) |at| if (at != w) return error.WorldMoved;
    }

    /// Adds `f` to the functions the engine runs on this world once per rendered frame (see `RenderHook`),
    /// after the ones added before it. Adding the same function again does nothing. The world must stay at
    /// the address it has at its first hook until `deinit`. A module calls this from its `install`.
    pub fn addRenderHook(w: *World, stage: RenderStage, f: RenderHook) void {
        w.checkRenderHooksAddress() catch @panic("ecs: a world with render hooks was moved");
        for (w.render_hooks.items) |h| if (h.f == f) return;
        var at = w.render_hooks.items.len;
        while (at > 0 and @backingInt(w.render_hooks.items[at - 1].stage) > @backingInt(stage)) at -= 1;
        w.render_hooks.insert(w.alloc, at, .{ .stage = stage, .f = f }) catch @panic("ecs: out of memory (render hooks)");
        if (w.render_reg != null) return;
        w.render_reg = w;
        if (w.link) |l| l.worlds.append(l.gpa, w) catch @panic("ecs: out of memory (run link)");
    }

    /// Runs this world's render hooks in stage order; `alpha` is as in `RunLink.run`.
    pub fn runRenderHooks(w: *World, alpha: f32) void {
        if (@import("builtin").mode.runtimeSafety()) w.checkRenderHooksAddress() catch @panic("ecs: a world with render hooks was moved");
        for (w.render_hooks.items) |h| h.f(w, alpha);
    }

    /// Explicit script registration. Optional: a script type is also registered the first time an
    /// entity gets it. Registering in a fixed order fixes the order scripts run in.
    pub fn registerScript(w: *World, T: type) void {
        comptime if (!script.hasHooks(T)) @compileError(@typeName(T) ++ " has none of the script hooks start, update, onDestroy, onCollision*, onTrigger*");
        const id = reg.components.of(T);
        if (w.script_of[id] != none_col) return;
        const entry = script.Entry.create(w.alloc, T, id);
        w.script_of[id] = @intCast(w.scripts.items.len);
        w.scripts.append(w.alloc, entry) catch @panic("ecs: out of memory (scripts)");
        if (entry.destroyFn != null) w.destroy_mask.set(id);
    }

    fn noteScript(w: *World, T: type, e: Entity) void {
        w.registerScript(T);
        if (comptime script.hasStart(T)) {
            const entry = w.scripts.items[w.script_of[reg.components.of(T)]];
            entry.pending.append(w.alloc, e) catch @panic("ecs: out of memory (scripts)");
        }
    }

    /// The time of the tick, the resource `ecs.Time`.
    pub fn time(w: *World) *const Time {
        return w.resource(Time).?;
    }

    /// Runs the systems of `phase` with `dt` as `Time.dt`, then syncs.
    pub fn runPhase(w: *World, comptime phase: Phase, dt: f32) void {
        const z = prof.zone("ecs.phase." ++ @tagName(phase));
        defer z.end();
        w.resource(Time).?.dt = dt;
        const pi = @backingInt(phase);
        const sched = &w.schedules[pi];
        if (sched.dirty) {
            const zb = prof.zone("ecs.schedule_build");
            defer zb.end();
            sched.build(w.alloc, w.systems[pi].items, &w.set_order[pi]);
        }
        for (w.systems[pi].items) |*s| s.refresh(w, s.state);
        w.sys_running = true;
        var start: u32 = 0;
        for (sched.level_end.items) |end| {
            var ctx: system.LevelCtx = .{ .w = w, .systems = w.systems[pi].items, .order = sched.order.items[start..end] };
            const archetypes = w.archetypes.items.len;
            w.pool.run(end - start, &ctx, system.runLevelItem);
            if (w.archetypes.items.len != archetypes) {
                for (w.systems[pi].items) |*s| s.refresh(w, s.state);
            }
            start = end;
        }
        if (phase == .update and !w.in_update_edit and !w.paused_sets.isSet(@backingInt(Set.game))) script.runAll(w);
        w.sys_running = false;
        for (w.systems[pi].items) |*s| {
            if (s.zone_id == system.System.no_zone) continue;
            prof.zoneAdd(s.zone_id, s.ns);
            s.ns = 0;
        }
        w.sync();
    }

    /// Pauses the world from the next update on, until `unpause`: the systems of `sets` do not run, and the scaled
    /// time stops for every system (`dt` and `Time.dt` are 0). `real_dt` and `Time.real_dt` go on, so systems of
    /// the other sets, such as `.ui`, keep running on them. Scripts stop with `.game`. Calling it again replaces
    /// the sets. A world made again starts unpaused.
    pub fn pause(w: *World, sets: []const Set) void {
        var mask: system.SetMask = .empty;
        for (sets) |s| mask.set(@backingInt(s));
        w.pause_request = .{ .paused = true, .sets = mask };
    }

    /// Ends the pause from the next update on.
    pub fn unpause(w: *World) void {
        w.pause_request = .{ .paused = false, .sets = .empty };
    }

    /// Runs every phase in order, with a sync point after each, then drops the events of the update before
    /// (`events.zig`).
    pub fn update(w: *World, dt: f32) void {
        w.updateScaled(dt, dt);
    }

    /// Like `update` for a game that scales its time: `dt` is the scaled delta that moves the game, `real_dt` the
    /// delta before the scale (`app.tick_seconds` in the engine's loop), which is `Time.real_dt` for the systems that read it.
    /// While the world is paused, `dt` counts as 0.
    pub fn updateScaled(w: *World, dt: f32, real_dt: f32) void {
        if (@import("builtin").mode.runtimeSafety()) w.checkRenderHooksAddress() catch @panic("ecs: a world with render hooks was moved");
        if (w.pause_request) |req| {
            w.paused = req.paused;
            w.paused_sets = req.sets;
            w.pause_request = null;
        }
        const game_dt = if (w.paused) 0 else dt;
        w.resource(EditMode).?.on = false;
        const now = w.resource(Time).?;
        now.* = .{ .dt = game_dt, .real_dt = real_dt, .elapsed = now.elapsed + game_dt, .real_elapsed = now.real_elapsed + real_dt, .paused = w.paused };
        inline for (@typeInfo(Phase).@"enum".field_names) |name| w.runPhase(@field(Phase, name), game_dt);
        for (w.event_queues.items, w.event_ends.items) |q, end| end(q);
    }

    /// Whether the editor has the scene of this world in edit mode: in `updateEdit`, and in an `update` of a world
    /// whose run is being edited (`RunLink.editing`), which a game runs when it ticks the world it builds for the
    /// editor. A system that writes a component a scene holds, such as a camera rig, leaves it as it is while
    /// this is true, so `save` writes the scene's own value.
    pub fn editing(w: *World) bool {
        if (w.resource(EditMode).?.on) return true;
        return if (w.link) |link| link.editing else false;
    }

    /// The update of the editor's edit mode: runs every phase in order with a sync point after each, but only the
    /// systems added with `edit = true`, whatever is paused. Scripts do not run. `Time.dt` is 0 and game time
    /// stands still; `real_dt` is the frame's time and `Time.real_elapsed` counts it. The resource `EditMode` is
    /// on until the next `update`.
    pub fn updateEdit(w: *World, real_dt: f32) void {
        if (@import("builtin").mode.runtimeSafety()) w.checkRenderHooksAddress() catch @panic("ecs: a world with render hooks was moved");
        w.in_update_edit = true;
        defer w.in_update_edit = false;
        w.edit_refused = null;
        w.resource(EditMode).?.on = true;
        const now = w.resource(Time).?;
        now.* = .{ .dt = 0, .real_dt = real_dt, .elapsed = now.elapsed, .real_elapsed = now.real_elapsed + real_dt, .paused = w.paused };
        inline for (@typeInfo(Phase).@"enum".field_names) |name| w.runPhase(@field(Phase, name), 0);
        for (w.event_queues.items, w.event_ends.items) |q, end| end(q);
    }
};
