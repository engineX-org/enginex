//! Loading, saving and instantiating scene files.
//!
//!     const reg = scene.Registry.init(.{ Transform2D, Enemy });
//!     var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = source });
//!     var loaded = try scene.load(&world, &prefabs, "scenes/level.scene", .{ .diag = &diag });
//!     defer loaded.deinit();
//!     ...
//!     try scene.save(&world, &prefabs, &writer, .{});
//!
//! File format (one entity per block, ids ascending, components in registration order, fields in
//! declaration order, fields equal to their default or prefab value left out):
//!
//!     .{
//!         .version = 1,
//!         .next_id = 40,                  // optional: no new entity takes an id below it, so a deleted id stays unused
//!         .entities = .{
//!             .{
//!                 .id = 12,
//!                 .name = "rebel_1",
//!                 .prefab = "prefabs/rebel.scene",
//!                 .remove = .{ .Collider2D },
//!                 .components = .{
//!                     .Transform2D = .{ .pos = .{ 2256, 480 } },
//!                     .Enemy = .{ .patrol_range = 144 },
//!                 },
//!             },
//!             .{
//!                 .id = 20,
//!                 .prefab = "prefabs/lantern.scene", // a prefab with children
//!                 .components = .{ .Transform2D = .{ .pos = .{ 100, 200 } } },
//!                 .children = .{
//!                     .{ .local = 2, .id = 21 },
//!                     .{ .local = 3, .id = 22, .components = .{ .Light = .{ .radius = 90 } }, .remove = .{ .Flicker } },
//!                 },
//!             },
//!         },
//!     }
//!
//! `.remove` names components (enum literals) the prefab chain has and this entity does not.
//! `.children` gives the scene id of each node of the prefab tree (by its local id, see `prefab.zig`)
//! and the changes to it. `.removed_children = .{ 3, .{ 7, 2 } }` deletes nodes of the tree (local id,
//! or a path of local ids through nested prefabs): they and their descendants are not spawned. A
//! descendant is a node of a prefab nested inside the removed one, or one whose `parent` field
//! (`ChildOf.parent`) points at a removed node. Saving writes the nodes whose entity is gone. A prefab
//! file is described in `prefab.zig`.
//!
//! A load keeps what it cannot read in the entity's `Unread` component, logs a `warning:` line for each, and
//! `save` writes it back as the file had it: a component block the registry lacks after the
//! entity's other components, one whose value does not read in the component's place, a `.remove` name
//! after the other names, and the block of an instance whose prefab did not load as a whole.
//!
//! Entities are spawned in file order, so the order of the file is the order of the world. A prefab
//! tree spawns its root first, then its other nodes in the prefab's order.
//!
//! Ids of tree children: every node of an instance keeps the id its `.children` entry gives it, so
//! reordering the prefab does not renumber the scene. A node the prefab gained since the file was
//! saved has no entry and takes a fresh id (above every id of the file, in prefab order) on load;
//! the next `save` writes it. An entry for a node the prefab no longer has is dropped on load with a
//! warning in `LoadResult.warnings`, and its id is free again.
const builtin = @import("builtin.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const parse = @import("parse.zig");
const prefab = @import("prefab.zig");
const reflect = @import("reflect.zig");
const reg_mod = @import("registry.zig");
const src = @import("source.zig");
const std = @import("std");
const transform = @import("../transform.zig");

const Allocator = std.mem.Allocator;
const Zoir = std.zig.Zoir;
const Writer = std.Io.Writer;
const Registry = reg_mod.Registry;
const Entity = ecs.Entity;
const Mask = ecs.Mask;
const Diag = reflect.Diag;
const SceneId = comps.SceneId;
const InScene = comps.InScene;
const Name = comps.Name;
const PrefabLink = comps.PrefabLink;
const PrefabChild = comps.PrefabChild;
const Unread = comps.Unread;
const Pairs = parse.Pairs;

pub const format_version: u32 = parse.format_version;

pub const LoadError = parse.LoadError;
pub const FileKind = parse.FileKind;
pub const SaveError = error{ WriteFailed, UnsavedReference, DuplicateId, PrefabNotFound, OutOfMemory };

pub const Source = src.Source;
pub const dupeZ = src.dupeZ;
pub const EmbeddedFile = src.EmbeddedFile;
pub const EmbeddedSource = src.EmbeddedSource;
pub const DiskSource = src.DiskSource;
pub const LayeredSource = src.LayeredSource;

pub const Prefabs = prefab.Prefabs;
pub const Template = prefab.Template;
pub const TemplateNode = prefab.TemplateNode;
pub const TemplateComp = prefab.TemplateComp;
pub const EntrySet = prefab.EntrySet;
const OwnComp = struct {
    entry: usize,
    node: Zoir.Node.Index,
    staged: ?[]u8 = null,
    fix_lo: usize = 0,
    fix_hi: usize = 0,
};

// ---------------------------------------------------------------------------- loading

pub const LoadOptions = struct {
    diag: ?*Diag = null,
    /// Drop `.remove` entries of components, and `.removed_children` entries of nodes, that the prefab
    /// no longer has, instead of failing. `reload` sets it: a prefab file changed under the scene.
    stale_ok: bool = false,
    /// With no `diag`, a failed load logs its diagnostic (file, line and column) as an error. True keeps it quiet, and keeps this load's lines for `LoadResult.problems` off the log; `Prefabs.quiet` silences a prefab file's lines.
    quiet: bool = false,
    /// The `SceneId.scope` of every entity of the load. `Scenes.load` sets it, one number per call.
    scope: u32 = 0,
};

const ScopeCounter = struct { next: u32 = 1 };

/// A `SceneId.scope` that no load into `world` has used: 1, 2, ... (0 is for entities no load made).
/// `Scenes.load` takes one per call; a direct `load` that should have its own scope passes one in
/// `LoadOptions.scope`.
pub fn newScope(world: *ecs.World) u32 {
    if (world.resource(ScopeCounter) == null) world.insertResource(ScopeCounter{});
    const c = world.resource(ScopeCounter).?;
    const n = c.next;
    c.next += 1;
    return n;
}

/// The result of `load`. Owns the strings and slices of the loaded components, so keep it for as long
/// as the entities live; `deinit` frees them.
pub const LoadResult = struct {
    arena: std.heap.ArenaAllocator,
    scope: u32 = 0,
    /// The loaded entities, in file order. The nodes of a prefab tree follow their root.
    entities: []const Entity,
    /// The scene id of each entity in `entities`.
    ids: []const u32,
    by_id: std.AutoHashMapUnmanaged(u32, Entity),
    /// One more than the largest id: the id the next new entity takes.
    next_id: u32,
    /// `file:line:col: warning: ...` lines for what load fixed up: `.children` entries of nodes the
    /// prefab no longer has.
    warnings: []const []const u8 = &.{},
    /// `file:line:col: error: ...` lines for what the load kept in `Unread` components, and its prefabs in `TemplateNode.unread`, instead of failing. One per error. The load logs its own lines unless `LoadOptions.quiet` or `Prefabs.quiet` is set; a prefab's lines are logged when the prefab is read, unless `Prefabs.quiet` is set.
    problems: []const []const u8 = &.{},

    pub fn deinit(r: *LoadResult) void {
        const gpa = r.arena.child_allocator;
        r.by_id.deinit(gpa);
        r.arena.deinit();
    }

    pub fn find(r: *const LoadResult, id: u32) ?Entity {
        return r.by_id.get(id);
    }

    /// Allocator for strings and slices of components that an editor changes.
    pub fn allocator(r: *LoadResult) Allocator {
        return r.arena.allocator();
    }

    /// Destroys every entity of the scene that is still alive, and every entity whose `InScene` names
    /// `scope`. A result with scope 0, which a `load` without `LoadOptions.scope` has, takes no `InScene`
    /// entity with it.
    pub fn unload(r: *LoadResult, world: *ecs.World) void {
        for (r.entities) |e| world.destroy(e);
        if (r.scope == 0) return;
        const gpa = r.arena.child_allocator;
        var joined: std.ArrayList(Entity) = .empty;
        defer joined.deinit(gpa);
        var it = world.query(.{InScene}).chunks();
        while (it.next()) |ch| for (ch.entities(), ch.slice(InScene)) |e, in| {
            if (in.scope == r.scope) joined.append(gpa, e) catch @panic("scene: out of memory");
        };
        for (joined.items) |e| world.destroy(e);
    }
};

/// Loads the scene at `path` of the prefab set's source.
pub fn load(world: *ecs.World, prefabs: *Prefabs, path: []const u8, opts: LoadOptions) LoadError!LoadResult {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const bytes = prefabs.source.read(prefabs.gpa, path) orelse {
        diag.print("{s}: error: scene file not found", .{path});
        if (opts.diag == null and !opts.quiet) log.err("{s}\n", .{diag.message()});
        return error.FileNotFound;
    };
    defer prefabs.gpa.free(bytes);
    return loadBytes(world, prefabs, path, bytes, opts);
}

/// What a scene file changes on one node of a prefab instance.
const NodeOv = struct {
    id: ?u32 = null,
    name: ?[]const u8 = null,
    comps: ?Zoir.Node.Index = null,
    remove: ?Zoir.Node.Index = null,
};

const Pending = struct { e: Entity, idx: u32 };

/// Per-instance working lists, kept between entities so a load allocates once.
const Work = struct {
    own: std.ArrayList(OwnComp) = .empty,
    ranges: std.ArrayList([2]u32) = .empty,
    removed: std.ArrayList(EntrySet) = .empty,
    ov: std.ArrayList(NodeOv) = .empty,
    ents: std.ArrayList(Entity) = .empty,
    /// Nodes `.removed_children` deletes; empty when the instance deletes none.
    skip: std.ArrayList(bool) = .empty,

    fn deinit(wk: *Work, gpa: Allocator) void {
        wk.skip.deinit(gpa);
        wk.own.deinit(gpa);
        wk.ranges.deinit(gpa);
        wk.removed.deinit(gpa);
        wk.ov.deinit(gpa);
        wk.ents.deinit(gpa);
    }

    fn reset(wk: *Work) void {
        wk.own.clearRetainingCapacity();
        wk.ranges.clearRetainingCapacity();
        wk.removed.clearRetainingCapacity();
        wk.ov.clearRetainingCapacity();
        wk.ents.clearRetainingCapacity();
        wk.skip.clearRetainingCapacity();
    }

    fn skipped(wk: *const Work, j: usize) bool {
        return j < wk.skip.items.len and wk.skip.items[j];
    }
};

const Kept = struct {
    gpa: Allocator,
    problems: prefab.Problems,
    blocks: std.ArrayList(Unread.Block) = .empty,
    removes: std.ArrayList(Zoir.Node.Index) = .empty,
    scratch_component: []align(64) u8 = &.{},
    staged: std.heap.ArenaAllocator,

    fn deinit(k: *Kept) void {
        k.staged.deinit();
        k.problems.deinit();
        k.blocks.deinit(k.gpa);
        k.removes.deinit(k.gpa);
        k.gpa.free(k.scratch_component);
    }

    fn setAside(k: *Kept, o: struct { ctx: *reflect.ReadCtx, failed: LoadError, kind: Unread.Kind, name: []const u8, node: ?Zoir.Node.Index }) LoadError!void {
        try k.blocks.append(k.gpa, try k.problems.block(.{ .ctx = o.ctx, .failed = o.failed, .kind = o.kind, .name = o.name, .node = o.node }));
    }

    fn checkReads(k: *Kept, o: struct { ctx: *reflect.ReadCtx, entry: *const reg_mod.Entry, node: Zoir.Node.Index, base: ?[]const u8 }) LoadError!void {
        const bytes = k.scratch_component[0..o.entry.size];
        if (o.base) |b| @memcpy(bytes, b) else o.entry.initDefault(bytes);
        const fixups = if (o.ctx.fixups) |f| f.items.len else 0;
        defer if (o.ctx.fixups) |f| f.shrinkRetainingCapacity(fixups);
        try o.entry.read(o.ctx, o.node, bytes, if (o.base != null) .existing else .fresh);
    }
};

/// Parses the `.remove` and `.components` of one node and gives the component set the entity needs.
fn prepareNode(o: struct { gpa: Allocator, reg: *const Registry, ctx: *reflect.ReadCtx, tn: ?*const TemplateNode, comps_node: ?Zoir.Node.Index, remove_node: ?Zoir.Node.Index, wk: *Work, kept: *Kept }) LoadError!Mask {
    var removed: EntrySet = .{};
    if (o.remove_node) |rn| {
        const t = o.tn orelse return o.ctx.fail(o.ctx.doc.loc(rn), ".remove takes components from a prefab, and this entity has none", .{});
        try prefab.readRemove(o.ctx, o.reg, rn, t, &removed, "the prefab chain of this entity");
        defer o.kept.removes.clearRetainingCapacity();
        for (o.kept.removes.items) |item| {
            const name = item.get(o.ctx.doc.zoir).enum_literal.get(o.ctx.doc.zoir);
            try o.kept.setAside(.{ .ctx = o.ctx, .failed = builtin.unknown(o.ctx, o.ctx.doc.loc(item), o.reg, name), .kind = .remove, .name = name, .node = null });
        }
    }
    var mask: Mask = .{};
    if (o.tn) |t| {
        if (removed.any()) {
            for (t.comps) |c| {
                if (!removed.has(c.entry)) mask.unite(o.reg.masks[c.entry]);
            }
        } else mask = t.mask;
    }
    const start: u32 = @intCast(o.wk.own.items.len);
    if (o.comps_node) |cn| {
        const cs = try Pairs.of(o.ctx, cn, "the components");
        for (cs.names, 0..) |_, k| {
            const cname = cs.name(o.ctx, k);
            const idx = o.reg.find(cname) orelse {
                try o.kept.setAside(.{ .ctx = o.ctx, .failed = builtin.unknown(o.ctx, o.ctx.doc.nameLoc(cs.val(k)), o.reg, cname), .kind = .component, .name = cname, .node = cs.val(k) });
                continue;
            };
            if (removed.has(idx)) return o.ctx.fail(o.ctx.doc.nameLoc(cs.val(k)), "component {s} is both removed and given", .{cname});
            const entry = &o.reg.entries[idx];
            var own: OwnComp = .{ .entry = idx, .node = cs.val(k) };
            const in_prefab: ?[]const u8 = if (o.tn) |t| t.find(idx) else null;
            if (in_prefab) |base| {
                o.kept.checkReads(.{ .ctx = o.ctx, .entry = entry, .node = cs.val(k), .base = base }) catch |err| {
                    try o.kept.setAside(.{ .ctx = o.ctx, .failed = err, .kind = .component, .name = cname, .node = cs.val(k) });
                    continue;
                };
            } else {
                const fixups = o.ctx.fixups.?;
                const staged = (try o.kept.staged.allocator().alignedAlloc(u8, .@"64", @max(entry.size, 1)))[0..entry.size];
                entry.initDefault(staged);
                own.fix_lo = fixups.items.len;
                entry.read(o.ctx, cs.val(k), staged, .fresh) catch |err| {
                    fixups.shrinkRetainingCapacity(own.fix_lo);
                    try o.kept.setAside(.{ .ctx = o.ctx, .failed = err, .kind = .component, .name = cname, .node = cs.val(k) });
                    continue;
                };
                own.fix_hi = fixups.items.len;
                own.staged = staged;
            }
            mask.unite(o.reg.masks[idx]);
            try o.wk.own.append(o.gpa, own);
        }
    }
    try o.wk.ranges.append(o.gpa, .{ start, @intCast(o.wk.own.items.len) });
    try o.wk.removed.append(o.gpa, removed);
    return mask;
}

/// Loads a scene from text. `name` is what error messages call the file.
pub fn loadBytes(world: *ecs.World, prefabs: *Prefabs, name: []const u8, bytes: [:0]const u8, opts: LoadOptions) LoadError!LoadResult {
    if (opts.diag != null or opts.quiet) return loadBytesWith(world, prefabs, name, bytes, opts);
    var scratch: Diag = .{};
    var own = opts;
    own.diag = &scratch;
    return loadBytesWith(world, prefabs, name, bytes, own) catch |err| {
        if (scratch.len > 0) log.err("{s}\n", .{scratch.message()});
        return err;
    };
}

fn loadBytesWith(world: *ecs.World, prefabs: *Prefabs, name: []const u8, bytes: [:0]const u8, opts: LoadOptions) LoadError!LoadResult {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    diag.reset();
    const gpa = prefabs.gpa;
    const reg = prefabs.reg;

    var parsed = try parse.parse(gpa, name, bytes, diag);
    defer parsed.deinit(gpa);

    var result: LoadResult = .{ .arena = .init(gpa), .scope = opts.scope, .entities = &.{}, .ids = &.{}, .by_id = .empty, .next_id = 1 };
    errdefer result.deinit();
    const arena = result.arena.allocator();

    var fixups: std.ArrayList(reflect.Fixup) = .empty;
    defer fixups.deinit(gpa);
    var keep: Kept = .{ .gpa = gpa, .problems = .{ .gpa = gpa, .arena = arena, .log = !opts.quiet and !prefabs.quiet }, .staged = .init(gpa) };
    defer keep.deinit();
    const kept = &keep;
    kept.scratch_component = try gpa.alignedAlloc(u8, .@"64", @max(reg.max_size, 1));
    var ctx: reflect.ReadCtx = .{ .arena = arena, .doc = parsed.doc(name), .diag = diag, .fixups = &fixups, .gpa = gpa, .stale_ok = opts.stale_ok, .unknown_removes = &kept.removes };

    const root = try Pairs.of(&ctx, .root, "the scene");
    try parse.checkVersion(&ctx, root);
    var list_node: ?Zoir.Node.Index = null;
    var file_next_id: u32 = 0;
    for (root.names, 0..) |_, i| {
        const key = root.name(&ctx, i);
        if (std.mem.eql(u8, key, "version")) continue;
        if (std.mem.eql(u8, key, "next_id")) {
            file_next_id = try parse.readNumber(&ctx, root.val(i));
            continue;
        }
        if (!std.mem.eql(u8, key, "entities")) {
            return ctx.fail(ctx.doc.nameLoc(root.val(i)), "unknown key .{s} (expected .version, .next_id and .entities)", .{key});
        }
        list_node = root.val(i);
    }
    const items: Zoir.Node.Index.Range = if (list_node) |n| switch (n.get(ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => .{ .start = n, .len = 0 },
        else => return ctx.fail(ctx.doc.loc(n), "expected a list of entities", .{}),
    } else .{ .start = .root, .len = 0 };

    var entities: std.ArrayList(Entity) = .empty;
    defer entities.deinit(gpa);
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(gpa);
    try entities.ensureTotalCapacity(gpa, items.len);
    try ids.ensureTotalCapacity(gpa, items.len);
    try result.by_id.ensureTotalCapacity(gpa, items.len);
    // On failure every entity made so far goes again.
    errdefer for (entities.items) |e| world.destroy(e);

    var wk: Work = .{};
    defer wk.deinit(gpa);
    var pending: std.ArrayList(Pending) = .empty;
    defer pending.deinit(gpa);
    var warnings: std.ArrayList([]const u8) = .empty;
    defer warnings.deinit(gpa);
    // Nodes of prefabs that the file's `.children` entries name and the prefab no longer has.
    var dropped: std.ArrayList(Dropped) = .empty;
    defer dropped.deinit(gpa);

    var last_mask: Mask = .{};
    var last_arch: u32 = std.math.maxInt(u32);

    var i: u32 = 0;
    while (i < items.len) : (i += 1) {
        const node = items.at(i);
        const ent = try Pairs.of(&ctx, node, "an entity");
        const blk = try prefab.readBlock(.{ .ctx = &ctx, .pairs = ent, .node = node, .allowed = .{ .id = true, .prefab = true, .children = true, .removed_children = true, .expected = ".id, .name, .prefab, .components, .remove, .children, .removed_children" } });
        const eid = blk.id orelse return ctx.fail(ctx.doc.loc(node), "entity without an .id", .{});
        const slot = try result.by_id.getOrPut(gpa, eid);
        if (slot.found_existing) return ctx.fail(ctx.doc.loc(node), "duplicate entity id {d}", .{eid});

        const tmpl: ?*const Template = if (blk.prefab) |pp| prefabs.get(pp, diag) catch |err| {
            const failed: LoadError = if (err == error.FileNotFound) ctx.fail(ctx.doc.loc(blk.prefab_node), "prefab \"{s}\" not found", .{pp}) else err;
            if (failed != error.InvalidScene) return failed;
            const line = try kept.problems.take(diag);
            const made = try placeholder(.{ .world = world, .reg = reg, .ctx = &ctx, .kept = kept, .blk = blk, .id = eid, .scope = opts.scope, .why = if (err == error.FileNotFound) prefab.Problems.messageOf(line) else line, .by_id = &result.by_id, .entities = &entities, .ids = &ids });
            result.next_id = @max(result.next_id, made.next_id);
            continue;
        } else null;
        if (tmpl) |t| {
            for (t.problems) |line| _ = try kept.problems.add(try arena.dupe(u8, line));
        }
        const n_nodes: usize = if (tmpl) |t| t.nodes.len else 1;

        wk.reset();
        _ = kept.staged.reset(.retain_capacity);
        // What the file changes on each node: the entity itself, then the `.children` entries.
        try wk.ov.append(gpa, .{ .id = eid, .name = blk.name, .comps = blk.comps, .remove = blk.remove });
        if (n_nodes > 1) {
            try wk.ov.appendNTimes(gpa, .{}, n_nodes - 1);
            if (blk.children) |cn| try readChildren(.{ .ctx = &ctx, .gpa = gpa, .t = tmpl.?, .cn = cn, .ov = wk.ov.items, .warnings = &warnings, .dropped = &dropped, .root_id = eid, .arena = arena, .prefab_path = blk.prefab.? });
        } else if (blk.children) |cn| {
            // A prefab that has no children: every entry is stale.
            try readChildren(.{ .ctx = &ctx, .gpa = gpa, .t = tmpl.?, .cn = cn, .ov = wk.ov.items, .warnings = &warnings, .dropped = &dropped, .root_id = eid, .arena = arena, .prefab_path = blk.prefab.? });
        }
        if (blk.removed_children) |rn| {
            const t = tmpl orelse return ctx.fail(ctx.doc.loc(rn), ".removed_children deletes nodes of a prefab, and this entity has none", .{});
            // zlinter-disable-next-line no_literal_args - std.ArrayList.appendNTimes takes the value positionally
            try wk.skip.appendNTimes(gpa, false, n_nodes);
            const changed = try arena.alloc(bool, n_nodes);
            for (wk.ov.items, changed) |o, *c| c.* = o.comps != null or o.remove != null or o.name != null or o.id != null;
            changed[0] = false;
            try prefab.readRemovedChildren(.{ .ctx = &ctx, .reg = reg, .t = t, .rn = rn, .skip = wk.skip.items, .changed = changed, .arena = arena, .prefab_path = blk.prefab.? });
        }

        // Spawn the root, then the other nodes.
        for (0..n_nodes) |j| {
            if (wk.skipped(j)) {
                try wk.ranges.append(gpa, .{ 0, 0 });
                try wk.removed.append(gpa, .{});
                try wk.ents.append(gpa, Entity.null_entity);
                continue;
            }
            const tn: ?*const TemplateNode = if (tmpl) |t| &t.nodes[j] else null;
            const ov = wk.ov.items[j];
            var mask = try prepareNode(.{ .gpa = gpa, .reg = reg, .ctx = &ctx, .tn = tn, .comps_node = ov.comps, .remove_node = ov.remove, .wk = &wk, .kept = kept });
            const unread: []const Unread.Block = if (kept.blocks.items.len > 0) try arena.dupe(Unread.Block, kept.blocks.items) else &.{};
            kept.blocks.clearRetainingCapacity();
            if (unread.len > 0) mask.set(ecs.componentId(Unread));
            mask.set(reg.id_scene_id);
            if (ov.name != null or (tn != null and tn.?.name != null)) mask.set(reg.id_name);
            if (tmpl != null) mask.set(if (j == 0) reg.id_link else reg.idChild());
            if (last_arch == std.math.maxInt(u32) or !mask.eql(last_mask)) {
                last_arch = world.archetypeOf(mask);
                last_mask = mask;
            }
            const e = world.spawnIn(last_arch);
            if (unread.len > 0) world.get(Unread, e).?.* = .{ .blocks = unread };
            try entities.append(gpa, e);
            try wk.ents.append(gpa, e);
            if (j == 0) {
                slot.value_ptr.* = e;
                try ids.append(gpa, eid);
            } else if (ov.id) |cid| {
                const cs = try result.by_id.getOrPut(gpa, cid);
                if (cs.found_existing) return ctx.fail(ctx.doc.loc(blk.children.?), "duplicate entity id {d}", .{cid});
                cs.value_ptr.* = e;
                try ids.append(gpa, cid);
            } else {
                try ids.append(gpa, 0);
                try pending.append(gpa, .{ .e = e, .idx = @intCast(ids.items.len - 1) });
            }
        }

        // The prefab's values first, then the entity references between the nodes, then the file's
        // own changes (which may point somewhere else).
        for (0..n_nodes) |j| {
            if (wk.skipped(j)) continue;
            const tn: ?*const TemplateNode = if (tmpl) |t| &t.nodes[j] else null;
            const r = wk.ranges.items[j];
            fillTemplate(.{ .world = world, .reg = reg, .e = wk.ents.items[j], .tn = tn, .removed = &wk.removed.items[j], .own = wk.own.items[r[0]..r[1]] });
        }
        if (n_nodes > 1) patchFixups(world, reg, tmpl.?, wk.ents.items, wk.removed.items);
        for (0..n_nodes) |j| {
            if (wk.skipped(j)) continue;
            const tn: ?*const TemplateNode = if (tmpl) |t| &t.nodes[j] else null;
            const r = wk.ranges.items[j];
            const e = wk.ents.items[j];
            try fillOwn(.{ .world = world, .reg = reg, .ctx = &ctx, .e = e, .tn = tn, .own = wk.own.items[r[0]..r[1]] });
            const ov = wk.ov.items[j];
            if (j == 0) world.get(SceneId, e).?.* = .{ .id = eid, .scope = opts.scope } else if (ov.id) |cid| world.get(SceneId, e).?.* = .{ .id = cid, .scope = opts.scope };
            const chosen_name = if (tn) |t| t.name else null;
            if (ov.name orelse chosen_name) |s| world.get(Name, e).?.* = .{ .str = s };
            if (j == 0) {
                if (tmpl) |t| world.get(PrefabLink, e).?.* = .{ .path = try arena.dupe(u8, t.path) };
            } else {
                world.get(PrefabChild, e).?.* = .{ .root = wk.ents.items[0], .node = @intCast(j) };
            }
            if (j == 0) result.next_id = @max(result.next_id, eid +| 1) else if (ov.id) |cid| result.next_id = @max(result.next_id, cid +| 1);
        }
    }

    result.next_id = @max(result.next_id, file_next_id);
    // Nodes the file gave no id: fresh ones, above every id of the file.
    for (pending.items) |pd| {
        const id = result.next_id;
        result.next_id += 1;
        world.get(SceneId, pd.e).?.* = .{ .id = id, .scope = opts.scope };
        ids.items[pd.idx] = id;
        try result.by_id.put(gpa, id, pd.e);
    }

    for (fixups.items) |fx| {
        if (fx.id == reflect.Fixup.null_id) continue;
        if (result.by_id.get(fx.id)) |target| {
            fx.dest.* = target;
            continue;
        }
        // A parent link to a node that the prefab lost since the scene was saved: the entity goes under
        // the instance root instead, keeping its local transform, and the load says so.
        for (dropped.items) |dr| {
            if (dr.id != fx.id) continue;
            const inst_root = result.by_id.get(dr.root) orelse continue;
            const holder = holderOf(world, reg, entities.items, ids.items, fx.dest) orelse continue;
            const loc = ctx.doc.loc(fx.node);
            try warnings.append(gpa, try arena.print("{s}:{d}:{d}: warning: entity {d} was a child of node {d}, which prefab \"{s}\" no longer has; it goes under the instance root {d}", .{ ctx.doc.name, loc.line + 1, loc.column + 1, holder, fx.id, dr.path, dr.root }));
            fx.dest.* = inst_root;
            break;
        } else return ctx.fail(ctx.doc.loc(fx.node), "entity reference {d} does not name any entity of this scene", .{fx.id});
    }

    reg.derive(world, entities.items);
    result.entities = try arena.dupe(Entity, entities.items);
    result.ids = try arena.dupe(u32, ids.items);
    if (warnings.items.len > 0) result.warnings = try arena.dupe([]const u8, warnings.items);
    if (keep.problems.lines.items.len > 0) result.problems = try arena.dupe([]const u8, keep.problems.lines.items);
    return result;
}

fn placeholder(o: struct { world: *ecs.World, reg: *const Registry, ctx: *reflect.ReadCtx, kept: *Kept, blk: prefab.Block, id: u32, scope: u32, why: []const u8, by_id: *std.AutoHashMapUnmanaged(u32, Entity), entities: *std.ArrayList(Entity), ids: *std.ArrayList(u32) }) LoadError!struct { next_id: u32 } {
    const ctx = o.ctx;
    const gpa = o.kept.gpa;
    const arena = o.kept.problems.arena;
    var mask: Mask = .{};
    mask.set(o.reg.id_scene_id);
    mask.set(ecs.componentId(Unread));
    if (o.blk.name != null) mask.set(o.reg.id_name);
    var placed: [3]OwnComp = undefined;
    var n_placed: usize = 0;
    if (o.blk.comps) |cn| {
        const cs = try Pairs.of(ctx, cn, "the components");
        for (cs.names, 0..) |_, k| {
            const idx = o.reg.find(cs.name(ctx, k)) orelse continue;
            var places = false;
            inline for (.{ transform.Transform2D, transform.Transform3D, transform.ChildOf }) |T| {
                if (o.reg.indexOf(T)) |at| places = places or at == idx;
            }
            if (!places or n_placed == placed.len) continue;
            o.kept.checkReads(.{ .ctx = ctx, .entry = &o.reg.entries[idx], .node = cs.val(k), .base = null }) catch |err| switch (err) {
                error.InvalidScene => {
                    ctx.diag.reset();
                    continue;
                },
                else => return err,
            };
            mask.unite(o.reg.masks[idx]);
            placed[n_placed] = .{ .entry = idx, .node = cs.val(k) };
            n_placed += 1;
        }
    }
    const e = o.world.spawnIn(o.world.archetypeOf(mask));
    try o.entities.append(gpa, e);
    try o.ids.append(gpa, o.id);
    try o.by_id.put(gpa, o.id, e);
    o.world.get(SceneId, e).?.* = .{ .id = o.id, .scope = o.scope };
    if (o.blk.name) |s| o.world.get(Name, e).?.* = .{ .str = s };
    var held: Unread.Placeholder = .{ .path = try arena.dupe(u8, o.blk.prefab.?), .why = o.why };
    inline for (.{ "remove", "components", "removed_children", "children" }, .{ o.blk.remove, o.blk.comps, o.blk.removed_children, o.blk.children }) |key, node| {
        if (node) |n| @field(held, key) = try arena.dupe(u8, ctx.doc.text(n));
    }
    o.world.get(Unread, e).?.* = .{ .prefab = held };
    const none: EntrySet = .{};
    fillTemplate(.{ .world = o.world, .reg = o.reg, .e = e, .tn = null, .removed = &none, .own = placed[0..n_placed] });
    try fillOwn(.{ .world = o.world, .reg = o.reg, .ctx = ctx, .e = e, .tn = null, .own = placed[0..n_placed] });

    var next_id = o.id +| 1;
    const items: Zoir.Node.Index.Range = if (o.blk.children) |cn| switch (cn.get(ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => .{ .start = cn, .len = 0 },
        else => return ctx.fail(ctx.doc.loc(cn), "expected a list of children", .{}),
    } else .{ .start = .root, .len = 0 };
    var child_mask: Mask = .{};
    child_mask.set(o.reg.id_scene_id);
    child_mask.set(o.reg.idChild());
    for (0..items.len) |k| {
        const node = items.at(@intCast(k));
        const cb = try prefab.readBlock(.{ .ctx = ctx, .pairs = try Pairs.of(ctx, node, "a child"), .node = node, .allowed = .{ .id = true, .local = true, .expected = ".local, .id, .name, .components, .remove" } });
        const cid = cb.id orelse continue;
        const slot = try o.by_id.getOrPut(gpa, cid);
        if (slot.found_existing) return ctx.fail(ctx.doc.loc(node), "duplicate entity id {d}", .{cid});
        const child = o.world.spawnIn(o.world.archetypeOf(child_mask));
        slot.value_ptr.* = child;
        try o.entities.append(gpa, child);
        try o.ids.append(gpa, cid);
        o.world.get(SceneId, child).?.* = .{ .id = cid, .scope = o.scope };
        o.world.get(PrefabChild, child).?.* = .{ .root = e, .node = @intCast(k + 1) };
        next_id = @max(next_id, cid +| 1);
    }
    return .{ .next_id = next_id };
}

/// An entry of `.children` for a node its prefab lost: the scene id it had and the instance it belongs to.
const Dropped = struct { id: u32, root: u32, path: []const u8 };

/// The scene id of the entity whose `parent` field (the hierarchy link) `dest` is, or null when `dest` is
/// any other entity field.
fn holderOf(world: *ecs.World, reg: *const Registry, ents: []const Entity, ids: []const u32, dest: *Entity) ?u32 {
    const at = @intFromPtr(dest);
    for (ents, ids) |e, id| {
        for (reg.entries, 0..) |_, i| {
            const b = world.componentBytes(e, reg.ids[i]) orelse continue;
            const lo = @intFromPtr(b.ptr);
            if (at < lo or at + @sizeOf(Entity) > lo + b.len) continue;
            const f: prefab.NodeFixup = .{ .entry = @intCast(i), .offset = @intCast(at - lo), .target = 0 };
            return if (prefab.isParentRef(reg, f)) id else null;
        }
    }
    return null;
}

/// Reads the `.children` entries of an instance into `ov` (indexed by node). Entries for nodes the
/// prefab does not have become warnings.
fn readChildren(o: struct { ctx: *reflect.ReadCtx, gpa: Allocator, t: *const Template, cn: Zoir.Node.Index, ov: []NodeOv, warnings: *std.ArrayList([]const u8), dropped: *std.ArrayList(Dropped), root_id: u32, arena: Allocator, prefab_path: []const u8 }) LoadError!void {
    const items: Zoir.Node.Index.Range = switch (o.cn.get(o.ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => return,
        else => return o.ctx.fail(o.ctx.doc.loc(o.cn), "expected a list of children", .{}),
    };
    var seen: EntrySet = .{};
    for (0..items.len) |k| {
        const node = items.at(@intCast(k));
        const pairs = try Pairs.of(o.ctx, node, "a child");
        const cb = try prefab.readBlock(.{ .ctx = o.ctx, .pairs = pairs, .node = node, .allowed = .{ .id = true, .local = true, .expected = ".local, .id, .name, .components, .remove" } });
        const ln = cb.local orelse return o.ctx.fail(o.ctx.doc.loc(node), "child without a .local id", .{});
        const key = try prefab.readKey(o.ctx, ln, o.arena);
        var kb: [64]u8 = undefined;
        const ti = o.t.findNode(key) orelse {
            const loc = o.ctx.doc.loc(ln);
            try o.warnings.append(o.gpa, try o.arena.print("{s}:{d}:{d}: warning: prefab \"{s}\" has no child {s} any more; its entry is dropped", .{ o.ctx.doc.name, loc.line + 1, loc.column + 1, o.prefab_path, prefab.keyText(key, &kb) }));
            if (cb.id) |cid| try o.dropped.append(o.gpa, .{ .id = cid, .root = o.root_id, .path = o.prefab_path });
            continue;
        };
        if (seen.has(ti)) return o.ctx.fail(o.ctx.doc.loc(ln), "child {s} is listed twice", .{prefab.keyText(key, &kb)});
        seen.set(ti);
        o.ov[ti] = .{ .id = cb.id, .name = cb.name, .comps = cb.comps, .remove = cb.remove };
    }
}

/// Derived components get their defaults, then the prefab's values go in.
fn fillTemplate(args: struct { world: *ecs.World, reg: *const Registry, e: Entity, tn: ?*const TemplateNode, removed: *const EntrySet, own: []const OwnComp }) void {
    const any_removed = args.removed.any();
    if (args.tn) |t| {
        for (t.comps) |c| {
            if (any_removed and args.removed.has(c.entry)) continue;
            const entry = &args.reg.entries[c.entry];
            for (entry.derives, 0..) |d, j| d.initDefault(args.world.componentBytes(args.e, args.reg.derive_ids[c.entry][j]).?);
        }
    }
    for (args.own) |o| {
        const entry = &args.reg.entries[o.entry];
        for (entry.derives, 0..) |d, j| d.initDefault(args.world.componentBytes(args.e, args.reg.derive_ids[o.entry][j]).?);
    }
    if (args.tn) |t| {
        for (t.comps) |c| {
            if (any_removed and args.removed.has(c.entry)) continue;
            const bytes = args.world.componentBytes(args.e, args.reg.ids[c.entry]).?;
            @memcpy(bytes, c.data);
            args.reg.entries[c.entry].noteSpawned(args.world, args.e);
        }
    }
}

/// Reads the components the file gives the entity itself over the prefab's values.
fn fillOwn(args: struct { world: *ecs.World, reg: *const Registry, ctx: ?*reflect.ReadCtx, e: Entity, tn: ?*const TemplateNode, own: []const OwnComp }) LoadError!void {
    for (args.own) |o| {
        const entry = &args.reg.entries[o.entry];
        const bytes = args.world.componentBytes(args.e, args.reg.ids[o.entry]).?;
        if (o.staged) |staged| {
            @memcpy(bytes, staged);
            entry.noteSpawned(args.world, args.e);
            for (args.ctx.?.fixups.?.items[o.fix_lo..o.fix_hi]) |*fx| {
                const at = @intFromPtr(fx.dest);
                if (at >= @intFromPtr(staged.ptr) and at < @intFromPtr(staged.ptr) + staged.len) fx.dest = @ptrFromInt(@intFromPtr(bytes.ptr) + (at - @intFromPtr(staged.ptr)));
            }
            continue;
        }
        const in_prefab = if (args.tn) |t| t.hasEntry(o.entry) else false;
        if (!in_prefab) {
            entry.initDefault(bytes);
            entry.noteSpawned(args.world, args.e);
        }
        try entry.read(args.ctx.?, o.node, bytes, if (in_prefab) .existing else .fresh);
    }
}

/// Points the entity fields of the template's components at the entities of this instance.
fn patchFixups(world: *ecs.World, reg: *const Registry, t: *const Template, ents: []const Entity, removed: ?[]const EntrySet) void {
    for (t.nodes, 0..) |n, j| {
        if (ents[j].isNull()) continue;
        for (n.fixups) |f| {
            if (removed) |rs| if (rs[j].has(f.entry)) continue;
            const bytes = world.componentBytes(ents[j], reg.ids[f.entry]) orelse continue;
            @memcpy(bytes[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&ents[f.target]));
        }
    }
}

// ---------------------------------------------------------------------------- instantiate

pub const InstanceOptions = struct {
    /// Gives the entity a scene id (and a link to the prefab), so `save` writes it.
    id: ?u32 = null,
    name: ?[]const u8 = null,
    /// For a prefab with children and an `.id`: where the children's scene ids come from. Each child
    /// takes `next_id.*` and advances it.
    next_id: ?*u32 = null,
    /// The `SceneId.scope` of the entities that get an id: that of the scene they join (`LoadResult.scope`).
    scope: u32 = 0,
    diag: ?*Diag = null,
};

/// Makes the entity of a prefab, and the rest of its tree, from a prefab file. Returns the root.
/// Without `opts.id` it is a runtime entity that `save` ignores. Strings of the prefab's components
/// belong to `prefabs` (they live as long as it does).
pub fn instantiate(world: *ecs.World, prefabs: *Prefabs, path: []const u8, opts: InstanceOptions) LoadError!Entity {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const reg = prefabs.reg;
    const t = prefabs.get(path, diag) catch |err| switch (err) {
        error.FileNotFound => {
            diag.print("{s}: error: prefab file not found", .{path});
            return err;
        },
        else => return err,
    };
    if (opts.id != null and t.nodes.len > 1 and opts.next_id == null) {
        diag.print("{s}: error: a prefab with children needs InstanceOptions.next_id when it gets an id", .{path});
        return error.InvalidScene;
    }
    const gpa = prefabs.gpa;
    var small: [16]Entity = undefined;
    const ents: []Entity = if (t.nodes.len <= small.len) small[0..t.nodes.len] else try gpa.alloc(Entity, t.nodes.len);
    defer if (t.nodes.len > small.len) gpa.free(ents);
    const none: EntrySet = .{};
    for (t.nodes, 0..) |*n, j| {
        var mask = n.mask;
        const named = if (j == 0) (opts.name != null or n.name != null) else n.name != null;
        if (opts.id != null) {
            mask.set(reg.id_scene_id);
            mask.set(if (j == 0) reg.id_link else reg.idChild());
        }
        if (named) mask.set(reg.id_name);
        ents[j] = world.spawnIn(world.archetypeOf(mask));
        fillTemplate(.{ .world = world, .reg = reg, .e = ents[j], .tn = n, .removed = &none, .own = &.{} });
    }
    if (t.nodes.len > 1) patchFixups(world, reg, t, ents, null);
    for (t.nodes, 0..) |*n, j| {
        const e = ents[j];
        if (opts.id != null) {
            if (j == 0) {
                world.get(SceneId, e).?.* = .{ .id = opts.id.?, .scope = opts.scope };
                world.get(PrefabLink, e).?.* = .{ .path = t.path };
            } else {
                const nid = opts.next_id.?;
                world.get(SceneId, e).?.* = .{ .id = nid.*, .scope = opts.scope };
                nid.* += 1;
                world.get(PrefabChild, e).?.* = .{ .root = ents[0], .node = @intCast(j) };
            }
        }
        const nm: ?[]const u8 = if (j == 0) (opts.name orelse n.name) else n.name;
        if (nm) |s| world.get(Name, e).?.* = .{ .str = s };
    }
    reg.derive(world, ents);
    return ents[0];
}

// ---------------------------------------------------------------------------- saving

pub const SaveOptions = struct {
    diag: ?*Diag = null,
    /// Writes only the entities of this `SceneId.scope` (`LoadResult.scope`): one scene of several
    /// loaded into the world. null writes every entity that has a scene id.
    scope: ?u32 = null,
    /// The id the next new entity takes (`LoadResult.next_id`). The file records it as `.next_id` when it is
    /// above one more than the highest id written, so a deleted entity's id is not given to a new one.
    next_id: ?u32 = null,
};

const NameCtx = struct {
    world: *ecs.World,
    diag: *Diag,
    current: u32 = 0,

    fn idOf(p: *anyopaque, e: Entity) error{UnsavedReference}!?u32 {
        const self: *NameCtx = @ptrCast(@alignCast(p));
        if (e.isNull() or !self.world.isAlive(e)) return null;
        if (self.world.get(SceneId, e)) |sid| return sid.id;
        self.diag.print("error: entity {d} refers to an entity that has no scene id, so the reference cannot be saved", .{self.current});
        return error.UnsavedReference;
    }
};

const Saved = struct { id: u32, e: Entity };
const Kid = struct { root: u64, node: u32, id: u32, e: Entity };

const SaveState = struct {
    world: *ecs.World,
    prefabs: *Prefabs,
    gpa: Allocator,
    diag: *Diag,
    names: reflect.EntityNames,
    /// Scratch for a default component value, and for a prefab value with its entity fields patched.
    def_buf: []align(64) u8,
    base_buf: []align(64) u8,

    /// Writes `.Name = ...` lines of the components of `e` that differ from the prefab node `tn` (or
    /// from the defaults). `ents` are the entities of the instance, to patch the node's entity fields.
    fn writeComps(s: *SaveState, o: struct { w: *Writer, e: Entity, tn: ?*const TemplateNode, ents: []const Entity, indent: []const u8 }) SaveError!bool {
        const reg = s.prefabs.reg;
        var derived: Mask = .{};
        for (reg.entries, 0..) |_, i| {
            if (s.world.hasId(o.e, reg.ids[i])) derived.unite(reg.derived_masks[i]);
        }
        const unread: Unread = if (s.world.get(Unread, o.e)) |u| u.* else .{};
        var wrote_any = false;
        for (reg.entries, 0..) |*entry, i| {
            if (unread.block(.component, entry.name)) |b| {
                try o.w.print("{s}{s}.{f} = {s},\n", .{ if (wrote_any) "" else "\n", o.indent, std.zig.fmtId(b.name), b.text });
                wrote_any = true;
                continue;
            }
            const bytes = s.world.componentBytes(o.e, reg.ids[i]) orelse continue;
            if (derived.has(reg.ids[i])) continue;
            if (entry.sync) |f| f(bytes, s.world, o.e);
            var base: []const u8 = s.def_buf[0..entry.size];
            var from_prefab = false;
            if (o.tn) |t| {
                if (t.find(i)) |tb| {
                    base = tb;
                    from_prefab = true;
                    if (t.fixups.len > 0 and t.hasFixup(i)) {
                        const b = s.base_buf[0..entry.size];
                        @memcpy(b, tb);
                        for (t.fixups) |f| {
                            if (f.entry != i) continue;
                            const target: Entity = if (f.target < o.ents.len) o.ents[f.target] else Entity.null_entity;
                            @memcpy(b[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&target));
                        }
                        base = b;
                    }
                }
            }
            if (!from_prefab) entry.initDefault(s.def_buf[0..entry.size]);
            // The line is built in a small buffer so an omitted component leaves no blank line.
            var line: std.Io.Writer.Allocating = .init(s.gpa);
            defer line.deinit();
            if (try entry.write(&line.writer, s.names, bytes, base, from_prefab, o.indent)) {
                if (!wrote_any) try o.w.writeAll("\n");
                wrote_any = true;
                try o.w.writeAll(line.written());
            }
        }
        for (unread.blocks) |b| {
            if (b.kind != .component or reg.find(b.name) != null) continue;
            try o.w.print("{s}{s}.{f} = {s},\n", .{ if (wrote_any) "" else "\n", o.indent, std.zig.fmtId(b.name), b.text });
            wrote_any = true;
        }
        return wrote_any;
    }

    /// The `.remove = .{ ... },` line for what the node has and the entity lacks, or nothing.
    fn writeRemove(s: *SaveState, w: *Writer, e: Entity, tn: ?*const TemplateNode, indent: []const u8) SaveError!void {
        const t = tn orelse return;
        const reg = s.prefabs.reg;
        var first = true;
        for (reg.entries, 0..) |*entry, i| {
            if (!t.hasEntry(i) or s.world.hasId(e, reg.ids[i])) continue;
            try w.writeAll(if (first) "" else ", ");
            if (first) try w.print("{s}.remove = .{{ ", .{indent});
            first = false;
            try w.print(".{f}", .{std.zig.fmtId(entry.name)});
        }
        const unread: []const Unread.Block = if (s.world.get(Unread, e)) |u| u.blocks else &.{};
        for (unread) |b| {
            if (b.kind != .remove) continue;
            try w.writeAll(if (first) "" else ", ");
            if (first) try w.print("{s}.remove = .{{ ", .{indent});
            first = false;
            try w.print(".{f}", .{std.zig.fmtId(b.name)});
        }
        if (!first) try w.writeAll(" },\n");
    }
};

fn keyLess(_: void, a: []const u32, b: []const u32) bool {
    return std.mem.order(u32, a, b) == .lt;
}

/// Writes every entity that has a `SceneId`, ids ascending. The entities must have been loaded with
/// the same `prefabs` (or a set that reads the same files), since prefab values are the baseline of
/// what is written. Nodes of prefab trees are written inside their root's `.children`.
pub fn save(world: *ecs.World, prefabs: *Prefabs, w: *Writer, opts: SaveOptions) SaveError!void {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const reg = prefabs.reg;
    const gpa = prefabs.gpa;

    var list: std.ArrayList(Saved) = .empty;
    defer list.deinit(gpa);
    var it = world.query(.{ SceneId, ecs.Without(PrefabChild) }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(SceneId)) |e, sid| {
            if (opts.scope) |sc| if (sid.scope != sc) continue;
            try list.append(gpa, .{ .id = sid.id, .e = e });
        }
    }
    var kids: std.ArrayList(Kid) = .empty;
    defer kids.deinit(gpa);
    var kit = world.query(.{ SceneId, PrefabChild }).chunks();
    while (kit.next()) |ch| {
        for (ch.entities(), ch.slice(SceneId), ch.slice(PrefabChild)) |e, sid, pc| {
            if (opts.scope) |sc| if (sid.scope != sc) continue;
            try kids.append(gpa, .{ .root = pc.root.toBits(), .node = pc.node, .id = sid.id, .e = e });
        }
    }
    std.mem.sort(Saved, list.items, {}, struct {
        fn lt(_: void, a: Saved, b: Saved) bool {
            return a.id < b.id;
        }
    }.lt);
    std.mem.sort(Kid, kids.items, {}, struct {
        fn lt(_: void, a: Kid, b: Kid) bool {
            return if (a.root != b.root) a.root < b.root else a.node < b.node;
        }
    }.lt);
    // Ids are unique across entities and tree nodes.
    if (kids.items.len == 0) {
        if (list.items.len > 1) {
            for (list.items[1..], 0..) |s, i| {
                if (s.id == list.items[i].id) {
                    diag.print("error: two entities have the scene id {d}", .{s.id});
                    return error.DuplicateId;
                }
            }
        }
    } else {
        var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer seen.deinit(gpa);
        for (list.items) |s| {
            if ((try seen.getOrPut(gpa, s.id)).found_existing) {
                diag.print("error: two entities have the scene id {d}", .{s.id});
                return error.DuplicateId;
            }
        }
        for (kids.items) |k| {
            if ((try seen.getOrPut(gpa, k.id)).found_existing) {
                diag.print("error: two entities have the scene id {d}", .{k.id});
                return error.DuplicateId;
            }
        }
    }

    var nctx: NameCtx = .{ .world = world, .diag = diag };
    var st: SaveState = .{
        .world = world,
        .prefabs = prefabs,
        .gpa = gpa,
        .diag = diag,
        .names = .{ .ctx = &nctx, .idOf = NameCtx.idOf },
        .def_buf = try gpa.alignedAlloc(u8, .@"64", @max(reg.max_size, 1)),
        .base_buf = try gpa.alignedAlloc(u8, .@"64", @max(reg.max_size, 1)),
    };
    defer gpa.free(st.def_buf);
    defer gpa.free(st.base_buf);
    var ents: std.ArrayList(Entity) = .empty;
    defer ents.deinit(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);

    try w.writeAll(".{\n    .version = 1,\n");
    if (opts.next_id) |next| {
        var highest: u32 = 0;
        for (list.items) |s| highest = @max(highest, s.id);
        for (kids.items) |k| highest = @max(highest, k.id);
        if (next > highest +| 1) try w.print("    .next_id = {d},\n", .{next});
    }
    try w.writeAll("    .entities = .{\n");
    for (list.items) |s| {
        nctx.current = s.id;
        try w.writeAll("        .{\n");
        try w.print("            .id = {d},\n", .{s.id});
        const held: ?Unread.Placeholder = if (world.get(Unread, s.e)) |u| u.prefab else null;
        if (held) |h| {
            if (world.get(Name, s.e)) |n| {
                if (n.str.len > 0) try w.print("            .name = \"{f}\",\n", .{std.zig.fmtString(n.str)});
            }
            try w.print("            .prefab = \"{f}\",\n", .{std.zig.fmtString(h.path)});
            if (h.remove) |text| try w.print("            .remove = {s},\n", .{text});
            try w.print("            .components = {s},\n", .{h.components orelse ".{}"});
            if (h.removed_children) |text| try w.print("            .removed_children = {s},\n", .{text});
            if (h.children) |text| try w.print("            .children = {s},\n", .{text});
            try w.writeAll("        },\n");
            continue;
        }
        var tmpl: ?*const Template = null;
        var rn: ?*const TemplateNode = null;
        if (world.get(PrefabLink, s.e)) |link| {
            tmpl = prefabs.get(link.path, diag) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    diag.print("error: entity {d} was made from prefab \"{s}\", which cannot be read", .{ s.id, link.path });
                    return error.PrefabNotFound;
                },
            };
            rn = &tmpl.?.nodes[0];
        }
        if (world.get(Name, s.e)) |n| {
            const inherited = if (rn) |r| (if (r.name) |rname| std.mem.eql(u8, rname, n.str) else false) else false;
            if (n.str.len > 0 and !inherited) try w.print("            .name = \"{f}\",\n", .{std.zig.fmtString(n.str)});
        }
        if (tmpl) |_| {
            try w.print("            .prefab = \"{f}\",\n", .{std.zig.fmtString(world.get(PrefabLink, s.e).?.path)});
        }

        // The instance: the root and the entities of its other nodes.
        ents.clearRetainingCapacity();
        try ents.append(gpa, s.e);
        var kid_lo: usize = 0;
        var kid_hi: usize = 0;
        if (tmpl) |t| {
            if (t.nodes.len > 1) {
                const bits: u64 = s.e.toBits();
                kid_lo = std.sort.partitionPoint(Kid, kids.items, bits, struct {
                    fn f(b: u64, k: Kid) bool {
                        return k.root < b;
                    }
                }.f);
                kid_hi = kid_lo;
                while (kid_hi < kids.items.len and kids.items[kid_hi].root == bits) kid_hi += 1;
                try ents.appendNTimes(gpa, Entity.null_entity, t.nodes.len - 1);
                for (kids.items[kid_lo..kid_hi]) |k| {
                    if (k.node < t.nodes.len) ents.items[k.node] = k.e;
                }
            }
        }

        try st.writeRemove(w, s.e, rn, "            ");
        try w.writeAll("            .components = .{");
        const wrote_any = try st.writeComps(.{ .w = w, .e = s.e, .tn = rn, .ents = ents.items, .indent = "                " });
        try w.writeAll(if (wrote_any) "            },\n" else "},\n");

        if (tmpl) |t| {
            if (t.nodes.len > 1) try writeRemovedChildren(w, gpa, reg, t, ents.items);
            if (kid_hi > kid_lo) {
                order.clearRetainingCapacity();
                for (kids.items[kid_lo..kid_hi]) |k| {
                    if (k.node < t.nodes.len) try order.append(gpa, k.node);
                }
                std.mem.sort(u32, order.items, t, struct {
                    fn lt(tt: *const Template, a: u32, b: u32) bool {
                        return keyLess({}, tt.nodes[a].key, tt.nodes[b].key);
                    }
                }.lt);
                try w.writeAll("            .children = .{\n");
                for (order.items) |ni| {
                    const tn = &t.nodes[ni];
                    const ce = ents.items[ni];
                    const cid = world.get(SceneId, ce).?.id;
                    nctx.current = cid;
                    var body: std.Io.Writer.Allocating = .init(gpa);
                    defer body.deinit();
                    if (world.get(Name, ce)) |n| {
                        const inherited = if (tn.name) |tname| std.mem.eql(u8, tname, n.str) else false;
                        if (n.str.len > 0 and !inherited) try body.writer.print("                    .name = \"{f}\",\n", .{std.zig.fmtString(n.str)});
                    }
                    try st.writeRemove(&body.writer, ce, tn, "                    ");
                    var comps_text: std.Io.Writer.Allocating = .init(gpa);
                    defer comps_text.deinit();
                    const any = try st.writeComps(.{ .w = &comps_text.writer, .e = ce, .tn = tn, .ents = ents.items, .indent = "                        " });
                    if (any) {
                        try body.writer.writeAll("                    .components = .{");
                        try body.writer.writeAll(comps_text.written());
                        try body.writer.writeAll("                    },\n");
                    }
                    var kb: [64]u8 = undefined;
                    const key = tn.key;
                    if (body.written().len == 0) {
                        if (key.len == 1) try w.print("                .{{ .local = {d}, .id = {d} }},\n", .{ key[0], cid }) else try w.print("                .{{ .local = .{{ {s} }}, .id = {d} }},\n", .{ keyListText(key, &kb), cid });
                    } else {
                        try w.writeAll("                .{\n");
                        if (key.len == 1) try w.print("                    .local = {d},\n", .{key[0]}) else try w.print("                    .local = .{{ {s} }},\n", .{keyListText(key, &kb)});
                        try w.print("                    .id = {d},\n", .{cid});
                        try w.writeAll(body.written());
                        try w.writeAll("                },\n");
                    }
                }
                try w.writeAll("            },\n");
            }
        }
        try w.writeAll("        },\n");
    }
    try w.writeAll("    },\n}\n");
}

/// `.removed_children = .{ 3, .{ 7, 2 } },` for the nodes of the template whose entity is gone. A
/// node that goes with another one (a node nested in it, or one whose `parent` points at it) is not
/// listed: load removes it with the other.
fn writeRemovedChildren(w: *Writer, gpa: Allocator, reg: *const Registry, t: *const Template, ents: []const Entity) SaveError!void {
    var gone: std.ArrayList(u32) = .empty;
    defer gone.deinit(gpa);
    for (t.nodes[1..], 1..) |_, j| {
        if (ents[j].isNull()) try gone.append(gpa, @intCast(j));
    }
    if (gone.items.len == 0) return;
    var listed: std.ArrayList(u32) = .empty;
    defer listed.deinit(gpa);
    for (gone.items) |j| {
        const n = &t.nodes[j];
        var implied = false;
        for (gone.items) |i| {
            if (prefab.keyIsPrefix(t.nodes[i].key, n.key)) implied = true;
        }
        for (n.fixups) |f| {
            if (ents[f.target].isNull() and f.target != 0 and prefab.isParentRef(reg, f)) implied = true;
        }
        if (!implied) try listed.append(gpa, j);
    }
    std.mem.sort(u32, listed.items, t, struct {
        fn lt(tt: *const Template, a: u32, b: u32) bool {
            return keyLess({}, tt.nodes[a].key, tt.nodes[b].key);
        }
    }.lt);
    try w.writeAll("            .removed_children = .{ ");
    var kb: [64]u8 = undefined;
    for (listed.items, 0..) |j, i| {
        const key = t.nodes[j].key;
        try w.writeAll(if (i > 0) ", " else "");
        if (key.len == 1) try w.print("{d}", .{key[0]}) else try w.print(".{{ {s} }}", .{keyListText(key, &kb)});
    }
    try w.writeAll(" },\n");
}

/// `2, 5` for a path of two local ids.
fn keyListText(key: []const u32, buf: []u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    for (key, 0..) |k, i| w.print("{s}{d}", .{ if (i > 0) ", " else "", k }) catch break;
    return w.buffered();
}

// ---------------------------------------------------------------------------- reloading

pub const ReloadError = LoadError || SaveError;

/// Loads the scene again after prefab files changed, keeping what the scene's entities hold now. Only
/// the entities of `loaded.scope` are saved and replaced, and the new ones get the same scope.
/// The entities are saved to memory (against the prefab values `prefabs` has cached, the old ones, so
/// only what differs from them is kept and a prefab's change reaches every field nobody edited), the
/// cache is refreshed so the files are read again, the text is loaded with `stale_ok` (overrides of
/// things the new prefab lacks are dropped), and the old entities (every entity of the scope with a `SceneId`) are
/// destroyed. `loaded` then describes the new entities: handles from before are dead, find them again
/// with `loaded.find(id)`. When the load fails the old entities are untouched and the error is in
/// `opts.diag`. Nodes are matched by their index in the prefab, so a prefab that gained or lost
/// nodes needs care. Entities made by `instantiate` without an id hold strings of the old cache and
/// must be gone before the next frame uses them.
///
///     // after writing a prefab file (`applyToPrefab`) or after an edit on disk:
///     try scene.reload(&world, &prefabs, &loaded, "scenes/level.scene", .{ .diag = &diag });
pub fn reload(world: *ecs.World, prefabs: *Prefabs, loaded: *LoadResult, name: []const u8, opts: LoadOptions) ReloadError!void {
    const gpa = prefabs.gpa;
    var text: Writer.Allocating = .init(gpa);
    defer text.deinit();
    try save(world, prefabs, &text.writer, .{ .diag = opts.diag, .scope = loaded.scope });
    const bytes = try dupeZ(gpa, text.written());
    defer gpa.free(bytes);
    var old: std.ArrayList(Entity) = .empty;
    defer old.deinit(gpa);
    var it = world.query(.{SceneId}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(SceneId)) |e, sid| if (sid.scope == loaded.scope) try old.append(gpa, e);
    }
    try prefabs.refresh();
    // The strings of the old prefabs are freed once the old entities are gone.
    var o = opts;
    o.stale_ok = true;
    o.scope = loaded.scope;
    const fresh = loadBytes(world, prefabs, name, bytes, o) catch |err| {
        prefabs.rollback();
        return err;
    };
    for (old.items) |e| world.destroy(e);
    prefabs.releaseRetired();
    loaded.deinit();
    loaded.* = fresh;
}
