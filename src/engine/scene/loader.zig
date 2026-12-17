//! Loading, saving and instantiating scene files.
//!
//!     const reg = scene.Registry.init(.{ Transform2D, Enemy });
//!     var prefabs = scene.Prefabs.init(gpa, &reg, source);
//!     var loaded = try scene.load(&world, &prefabs, "scenes/level.zon", .{ .diag = &diag });
//!     defer loaded.deinit();
//!     ...
//!     try scene.save(&world, &prefabs, &writer, .{});
//!
//! File format (one entity per block, ids ascending, components in registration order, fields in
//! declaration order, fields equal to their default or prefab value left out):
//!
//!     .{
//!         .version = 1,
//!         .entities = .{
//!             .{
//!                 .id = 12,
//!                 .name = "rebel_1",
//!                 .prefab = "prefabs/rebel.zon",
//!                 .components = .{
//!                     .Transform2D = .{ .pos = .{ 2256, 480 } },
//!                     .Enemy = .{ .patrol_range = 144 },
//!                 },
//!             },
//!         },
//!     }
//!
//! A prefab file holds one entity: `.{ .version = 1, .components = .{ ... } }`.
//! Entities are spawned in file order, so the order of the file is the order of the world.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const reflect = @import("reflect.zig");
const comps = @import("components.zig");
const reg_mod = @import("registry.zig");

const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const Writer = std.Io.Writer;
const Registry = reg_mod.Registry;
const Entity = ecs.Entity;
const Mask = ecs.Mask;
const Diag = reflect.Diag;
const SceneId = comps.SceneId;
const Name = comps.Name;
const PrefabLink = comps.PrefabLink;

pub const format_version: u32 = 1;

pub const LoadError = error{ InvalidScene, FileNotFound, OutOfMemory };
pub const SaveError = error{ WriteFailed, UnsavedReference, DuplicateId, PrefabNotFound, OutOfMemory };

// ---------------------------------------------------------------------------- sources

/// Where files come from. A scene and its prefabs are found by path through one `Source`, so a
/// shipping build can serve them from `@embedFile` and a debug build from disk.
pub const Source = struct {
    ctx: ?*const anyopaque = null,
    /// Returns the file's bytes, allocated with `gpa` and zero-terminated, or null.
    readFn: *const fn (ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8,

    pub const none: Source = .{ .readFn = struct {
        fn f(_: ?*const anyopaque, _: Allocator, _: []const u8) ?[:0]u8 {
            return null;
        }
    }.f };

    pub fn read(s: Source, gpa: Allocator, path: []const u8) ?[:0]u8 {
        return s.readFn(s.ctx, gpa, path);
    }
};

/// A zero-terminated copy of `bytes`.
pub fn dupeZ(gpa: Allocator, bytes: []const u8) Allocator.Error![:0]u8 {
    const buf = try gpa.allocSentinel(u8, bytes.len, 0);
    @memcpy(buf, bytes);
    return buf;
}

pub const EmbeddedFile = struct { path: []const u8, bytes: [:0]const u8 };

/// Files compiled into the binary: `.{ .path = "prefabs/x.zon", .bytes = @embedFile("prefabs/x.zon") }`.
pub const EmbeddedSource = struct {
    files: []const EmbeddedFile,

    pub fn source(s: *const EmbeddedSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const EmbeddedSource = @ptrCast(@alignCast(ctx.?));
        for (s.files) |f| {
            if (std.mem.eql(u8, f.path, path)) return dupeZ(gpa, f.bytes) catch null;
        }
        return null;
    }
};

/// Files below a directory on disk. Debug builds use it so an edit shows up without a rebuild.
pub const DiskSource = struct {
    root: []const u8,

    pub fn source(s: *const DiskSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const DiskSource = @ptrCast(@alignCast(ctx.?));
        const fileio = @import("../fileio.zig");
        var buf: [1024]u8 = undefined;
        const full = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ s.root, path }, 0) catch return null;
        const data = fileio.readFile(full) orelse return null;
        defer fileio.alloc.free(data);
        return dupeZ(gpa, data) catch null;
    }
};

/// Tries `first`, then `second`.
pub const LayeredSource = struct {
    first: Source,
    second: Source,

    pub fn source(s: *const LayeredSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const LayeredSource = @ptrCast(@alignCast(ctx.?));
        return s.first.read(gpa, path) orelse s.second.read(gpa, path);
    }
};

// ---------------------------------------------------------------------------- parsing

const Parsed = struct {
    ast: Ast,
    zoir: Zoir,

    fn deinit(p: *Parsed, gpa: Allocator) void {
        p.zoir.deinit(gpa);
        p.ast.deinit(gpa);
    }

    fn doc(p: *const Parsed, name: []const u8) reflect.Doc {
        return .{ .name = name, .ast = &p.ast, .zoir = &p.zoir };
    }
};

fn parse(gpa: Allocator, name: []const u8, bytes: [:0]const u8, diag: *Diag) LoadError!Parsed {
    var ast = try Ast.parse(gpa, bytes, .{ .mode = .zon });
    errdefer ast.deinit(gpa);
    var zoir = try std.zig.ZonGen.generate(gpa, ast, .{});
    errdefer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) {
        const e = zoir.compile_errors[0];
        const loc = if (e.token.unwrap()) |tok| blk: {
            var l = ast.tokenLocation(0, tok);
            l.column += e.node_or_offset;
            break :blk l;
        } else ast.tokenLocation(0, ast.nodeMainToken(@fromBackingInt(@intCast(e.node_or_offset))));
        diag.print("{s}:{d}:{d}: error: {s}", .{ name, loc.line + 1, loc.column + 1, e.msg.get(&zoir) });
        return error.InvalidScene;
    }
    return .{ .ast = ast, .zoir = zoir };
}

/// The `.name = value` pairs of a struct literal, or an empty list for `.{}`.
const Pairs = struct {
    names: []const Zoir.NullTerminatedString,
    vals: Zoir.Node.Index.Range,

    fn of(ctx: *reflect.ReadCtx, node: Zoir.Node.Index, what: []const u8) LoadError!Pairs {
        return switch (node.get(ctx.doc.zoir)) {
            .struct_literal => |s| .{ .names = s.names, .vals = s.vals },
            .empty_literal => .{ .names = &.{}, .vals = .{ .start = node, .len = 0 } },
            else => ctx.fail(ctx.doc.loc(node), "expected .{{ ... }} for {s}", .{what}),
        };
    }

    fn name(p: Pairs, ctx: *reflect.ReadCtx, i: usize) []const u8 {
        return p.names[i].get(ctx.doc.zoir);
    }

    fn val(p: Pairs, i: usize) Zoir.Node.Index {
        return p.vals.at(@intCast(i));
    }
};

fn checkVersion(ctx: *reflect.ReadCtx, root: Pairs) LoadError!void {
    for (root.names, 0..) |_, i| {
        if (std.mem.eql(u8, root.name(ctx, i), "version")) {
            const v = try readNumber(ctx, root.val(i));
            if (v != format_version) return ctx.fail(ctx.doc.loc(root.val(i)), "unsupported version {d} (this build reads {d})", .{ v, format_version });
            return;
        }
    }
    return ctx.fail(ctx.doc.loc(.root), "missing .version", .{});
}

fn readNumber(ctx: *reflect.ReadCtx, node: Zoir.Node.Index) LoadError!u32 {
    var v: u32 = 0;
    try reflect.readValue(u32, ctx, node, &v, true);
    return v;
}

fn readString(ctx: *reflect.ReadCtx, node: Zoir.Node.Index) LoadError![]const u8 {
    var s: []const u8 = "";
    try reflect.readValue([]const u8, ctx, node, &s, true);
    return s;
}

// ---------------------------------------------------------------------------- prefabs

pub const TemplateComp = struct {
    /// Index into the registry.
    entry: u16,
    data: []align(64) u8,
};

/// A prefab read once: component values as bytes, ready to copy into an entity.
pub const Template = struct {
    path: []const u8,
    comps: []const TemplateComp,
    /// Ids of the components and of what they derive.
    mask: Mask,
    has: [reg_mod.max_types / 64]u64,

    pub fn hasEntry(t: *const Template, entry: usize) bool {
        return (t.has[entry >> 6] >> @as(u6, @truncate(entry))) & 1 != 0;
    }

    pub fn find(t: *const Template, entry: usize) ?[]const u8 {
        for (t.comps) |c| if (c.entry == entry) return c.data;
        return null;
    }
};

/// Prefab files, parsed on first use and kept. Entities made from them copy the values, so a prefab
/// costs one parse however many instances there are.
pub const Prefabs = struct {
    gpa: Allocator,
    reg: *const Registry,
    source: Source,
    arena: std.heap.ArenaAllocator,
    map: std.StringHashMapUnmanaged(*Template) = .empty,

    pub fn init(gpa: Allocator, reg: *const Registry, source: Source) Prefabs {
        return .{ .gpa = gpa, .reg = reg, .source = source, .arena = .init(gpa) };
    }

    pub fn deinit(p: *Prefabs) void {
        p.map.deinit(p.gpa);
        p.arena.deinit();
    }

    /// Forgets every parsed prefab, so the next use reads the files again (the editor, after a prefab
    /// was edited). Entities already made keep their values.
    pub fn clear(p: *Prefabs) void {
        p.map.clearRetainingCapacity();
        _ = p.arena.reset(.retain_capacity);
    }

    /// The prefab at `path`. `error.FileNotFound` leaves `diag` empty (the caller knows where the
    /// reference came from); a file that does not parse fills it.
    pub fn get(p: *Prefabs, path: []const u8, diag: *Diag) LoadError!*const Template {
        if (p.map.get(path)) |t| return t;
        const bytes = p.source.read(p.gpa, path) orelse return error.FileNotFound;
        defer p.gpa.free(bytes);
        const t = try p.build(path, bytes, diag);
        try p.map.put(p.gpa, t.path, t);
        return t;
    }

    fn build(p: *Prefabs, path: []const u8, bytes: [:0]const u8, diag: *Diag) LoadError!*Template {
        const a = p.arena.allocator();
        var parsed = try parse(p.gpa, path, bytes, diag);
        defer parsed.deinit(p.gpa);
        var ctx: reflect.ReadCtx = .{ .arena = a, .doc = parsed.doc(path), .diag = diag, .gpa = p.gpa };
        const root = try Pairs.of(&ctx, .root, "a prefab");
        try checkVersion(&ctx, root);
        var list: std.ArrayList(TemplateComp) = .empty;
        defer list.deinit(p.gpa);
        const t = try a.create(Template);
        t.* = .{ .path = try a.dupe(u8, path), .comps = &.{}, .mask = .{}, .has = @splat(0) };
        for (root.names, 0..) |_, i| {
            const key = root.name(&ctx, i);
            if (std.mem.eql(u8, key, "version")) continue;
            if (!std.mem.eql(u8, key, "components"))
                return ctx.fail(ctx.doc.nameLoc(root.val(i)), "unknown key .{s} in a prefab (expected .version and .components)", .{key});
            const cs = try Pairs.of(&ctx, root.val(i), "the components");
            for (cs.names, 0..) |_, j| {
                const cname = cs.name(&ctx, j);
                const idx = p.reg.find(cname) orelse
                    return ctx.fail(ctx.doc.nameLoc(cs.val(j)), "unknown component .{s}", .{cname});
                const e = &p.reg.entries[idx];
                const data = try a.alignedAlloc(u8, .@"64", @max(e.size, 1));
                e.initDefault(data[0..e.size]);
                try e.read(&ctx, cs.val(j), data[0..e.size], true);
                try list.append(p.gpa, .{ .entry = @intCast(idx), .data = data[0..e.size] });
                t.mask.unite(p.reg.masks[idx]);
                t.has[idx >> 6] |= @as(u64, 1) << @as(u6, @truncate(idx));
            }
        }
        t.comps = try a.dupe(TemplateComp, list.items);
        return t;
    }
};

// ---------------------------------------------------------------------------- loading

pub const LoadOptions = struct {
    diag: ?*Diag = null,
};

/// The result of `load`. Owns the strings and slices of the loaded components, so keep it for as long
/// as the entities live; `deinit` frees them.
pub const LoadResult = struct {
    arena: std.heap.ArenaAllocator,
    /// The loaded entities, in file order.
    entities: []const Entity,
    /// The scene id of each entity in `entities`.
    ids: []const u32,
    by_id: std.AutoHashMapUnmanaged(u32, Entity),
    /// One more than the largest id: the id the next new entity takes.
    next_id: u32,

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

    /// Destroys every entity of the scene that is still alive.
    pub fn unload(r: *LoadResult, world: *ecs.World) void {
        for (r.entities) |e| world.destroy(e);
    }
};

/// Loads the scene at `path` of the prefab set's source.
pub fn load(world: *ecs.World, prefabs: *Prefabs, path: []const u8, opts: LoadOptions) LoadError!LoadResult {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const bytes = prefabs.source.read(prefabs.gpa, path) orelse {
        diag.print("{s}: error: scene file not found", .{path});
        return error.FileNotFound;
    };
    defer prefabs.gpa.free(bytes);
    return loadBytes(world, prefabs, path, bytes, opts);
}

/// Loads a scene from text. `name` is what error messages call the file.
pub fn loadBytes(world: *ecs.World, prefabs: *Prefabs, name: []const u8, bytes: [:0]const u8, opts: LoadOptions) LoadError!LoadResult {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    diag.reset();
    const gpa = prefabs.gpa;
    const reg = prefabs.reg;

    var parsed = try parse(gpa, name, bytes, diag);
    defer parsed.deinit(gpa);

    var result: LoadResult = .{ .arena = .init(gpa), .entities = &.{}, .ids = &.{}, .by_id = .empty, .next_id = 1 };
    errdefer result.deinit();
    const arena = result.arena.allocator();

    var fixups: std.ArrayList(reflect.Fixup) = .empty;
    defer fixups.deinit(gpa);
    var ctx: reflect.ReadCtx = .{ .arena = arena, .doc = parsed.doc(name), .diag = diag, .fixups = &fixups, .gpa = gpa };

    const root = try Pairs.of(&ctx, .root, "the scene");
    try checkVersion(&ctx, root);
    var list_node: ?Zoir.Node.Index = null;
    for (root.names, 0..) |_, i| {
        const key = root.name(&ctx, i);
        if (std.mem.eql(u8, key, "version")) continue;
        if (!std.mem.eql(u8, key, "entities"))
            return ctx.fail(ctx.doc.nameLoc(root.val(i)), "unknown key .{s} (expected .version and .entities)", .{key});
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

    var last_mask: Mask = .{};
    var last_arch: u32 = std.math.maxInt(u32);

    var i: u32 = 0;
    while (i < items.len) : (i += 1) {
        const node = items.at(i);
        const ent = try Pairs.of(&ctx, node, "an entity");
        var id: ?u32 = null;
        var name_str: ?[]const u8 = null;
        var prefab_path: ?[]const u8 = null;
        var comps_node: ?Zoir.Node.Index = null;
        var prefab_node: Zoir.Node.Index = node;
        for (ent.names, 0..) |_, k| {
            const key = ent.name(&ctx, k);
            const v = ent.val(k);
            if (std.mem.eql(u8, key, "id")) {
                id = try readNumber(&ctx, v);
            } else if (std.mem.eql(u8, key, "name")) {
                name_str = try readString(&ctx, v);
            } else if (std.mem.eql(u8, key, "prefab")) {
                prefab_path = try readString(&ctx, v);
                prefab_node = v;
            } else if (std.mem.eql(u8, key, "components")) {
                comps_node = v;
            } else {
                return ctx.fail(ctx.doc.nameLoc(v), "unknown entity key .{s} (expected .id, .name, .prefab, .components)", .{key});
            }
        }
        const eid = id orelse return ctx.fail(ctx.doc.loc(node), "entity without an .id", .{});
        const slot = result.by_id.getOrPutAssumeCapacity(eid);
        if (slot.found_existing) return ctx.fail(ctx.doc.loc(node), "duplicate entity id {d}", .{eid});

        const tmpl: ?*const Template = if (prefab_path) |pp| prefabs.get(pp, diag) catch |err| switch (err) {
            error.FileNotFound => return ctx.fail(ctx.doc.loc(prefab_node), "prefab \"{s}\" not found", .{pp}),
            else => return err,
        } else null;

        // The component set: the prefab's, the entity's own, what they derive, and the scene's own.
        var mask: Mask = if (tmpl) |t| t.mask else .{};
        mask.set(reg.id_scene_id);
        if (name_str != null) mask.set(reg.id_name);
        if (tmpl != null) mask.set(reg.id_link);
        var own: std.ArrayList(OwnComp) = .empty;
        defer own.deinit(gpa);
        if (comps_node) |cn| {
            const cs = try Pairs.of(&ctx, cn, "the components");
            for (cs.names, 0..) |_, k| {
                const cname = cs.name(&ctx, k);
                const idx = reg.find(cname) orelse
                    return ctx.fail(ctx.doc.nameLoc(cs.val(k)), "unknown component .{s}", .{cname});
                mask.unite(reg.masks[idx]);
                try own.append(gpa, .{ .entry = idx, .node = cs.val(k) });
            }
        }

        if (last_arch == std.math.maxInt(u32) or !mask.eql(last_mask)) {
            last_arch = world.archetypeOf(mask);
            last_mask = mask;
        }
        const e = world.spawnIn(last_arch);
        entities.appendAssumeCapacity(e);
        ids.appendAssumeCapacity(eid);
        slot.value_ptr.* = e;

        try fillEntity(world, reg, &ctx, e, tmpl, own.items);
        world.get(SceneId, e).?.* = .{ .id = eid };
        if (name_str) |s| world.get(Name, e).?.* = .{ .str = s };
        if (tmpl) |t| world.get(PrefabLink, e).?.* = .{ .path = try arena.dupe(u8, t.path) };
        result.next_id = @max(result.next_id, eid +| 1);
    }

    for (fixups.items) |fx| {
        fx.dest.* = result.by_id.get(fx.id) orelse
            return ctx.fail(ctx.doc.loc(fx.node), "entity reference {d} does not name any entity of this scene", .{fx.id});
    }

    result.entities = try arena.dupe(Entity, entities.items);
    result.ids = try arena.dupe(u32, ids.items);
    return result;
}

const OwnComp = struct { entry: usize, node: Zoir.Node.Index };

/// Fills the zeroed components of `e`: defaults, then the prefab's values, then the file's.
fn fillEntity(world: *ecs.World, reg: *const Registry, ctx: ?*reflect.ReadCtx, e: Entity, tmpl: ?*const Template, own: []const OwnComp) LoadError!void {
    if (tmpl) |t| {
        for (t.comps) |c| {
            const entry = &reg.entries[c.entry];
            for (entry.derives, 0..) |d, j| d.initDefault(world.componentBytes(e, reg.derive_ids[c.entry][j]).?);
        }
    }
    for (own) |o| {
        const entry = &reg.entries[o.entry];
        for (entry.derives, 0..) |d, j| d.initDefault(world.componentBytes(e, reg.derive_ids[o.entry][j]).?);
    }
    if (tmpl) |t| {
        for (t.comps) |c| {
            const bytes = world.componentBytes(e, reg.ids[c.entry]).?;
            @memcpy(bytes, c.data);
            reg.entries[c.entry].noteSpawned(world, e);
        }
    }
    for (own) |o| {
        const entry = &reg.entries[o.entry];
        const bytes = world.componentBytes(e, reg.ids[o.entry]).?;
        const in_prefab = if (tmpl) |t| t.hasEntry(o.entry) else false;
        if (!in_prefab) {
            entry.initDefault(bytes);
            entry.noteSpawned(world, e);
        }
        try entry.read(ctx.?, o.node, bytes, !in_prefab);
    }
}

// ---------------------------------------------------------------------------- instantiate

pub const InstanceOptions = struct {
    /// Gives the entity a scene id (and a link to the prefab), so `save` writes it.
    id: ?u32 = null,
    name: ?[]const u8 = null,
    diag: ?*Diag = null,
};

/// Makes one entity from a prefab file. Without `opts.id` it is a runtime entity that `save` ignores.
/// Strings of the prefab's components belong to `prefabs` (they live as long as it does).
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
    var mask = t.mask;
    if (opts.id != null) {
        mask.set(reg.id_scene_id);
        mask.set(reg.id_link);
    }
    if (opts.name != null) mask.set(reg.id_name);
    const e = world.spawnIn(world.archetypeOf(mask));
    try fillEntity(world, reg, null, e, t, &.{});
    if (opts.id) |id| {
        world.get(SceneId, e).?.* = .{ .id = id };
        world.get(PrefabLink, e).?.* = .{ .path = t.path };
    }
    if (opts.name) |n| world.get(Name, e).?.* = .{ .str = n };
    return e;
}

// ---------------------------------------------------------------------------- saving

pub const SaveOptions = struct {
    diag: ?*Diag = null,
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

/// Writes every entity that has a `SceneId`, ids ascending. The entities must have been loaded with
/// the same `prefabs` (or a set that reads the same files), since prefab values are the baseline of
/// what is written.
pub fn save(world: *ecs.World, prefabs: *Prefabs, w: *Writer, opts: SaveOptions) SaveError!void {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const reg = prefabs.reg;
    const gpa = prefabs.gpa;

    var list: std.ArrayList(Saved) = .empty;
    defer list.deinit(gpa);
    var it = world.query(.{SceneId}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(SceneId)) |e, sid| try list.append(gpa, .{ .id = sid.id, .e = e });
    }
    std.mem.sort(Saved, list.items, {}, struct {
        fn lt(_: void, a: Saved, b: Saved) bool {
            return a.id < b.id;
        }
    }.lt);
    if (list.items.len > 1) {
        for (list.items[1..], 0..) |s, i| {
            if (s.id == list.items[i].id) {
                diag.print("error: two entities have the scene id {d}", .{s.id});
                return error.DuplicateId;
            }
        }
    }

    var nctx: NameCtx = .{ .world = world, .diag = diag };
    const names: reflect.EntityNames = .{ .ctx = &nctx, .idOf = NameCtx.idOf };

    // Scratch for a default component value.
    const scratch_buf = try gpa.alignedAlloc(u8, .@"64", @max(reg.max_size, 1));
    defer gpa.free(scratch_buf);

    try w.writeAll(".{\n    .version = 1,\n    .entities = .{\n");
    for (list.items) |s| {
        nctx.current = s.id;
        try w.writeAll("        .{\n");
        try w.print("            .id = {d},\n", .{s.id});
        if (world.get(Name, s.e)) |n| {
            if (n.str.len > 0) try w.print("            .name = \"{f}\",\n", .{std.zig.fmtString(n.str)});
        }
        var tmpl: ?*const Template = null;
        if (world.get(PrefabLink, s.e)) |link| {
            tmpl = prefabs.get(link.path, diag) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    diag.print("error: entity {d} was made from prefab \"{s}\", which cannot be read", .{ s.id, link.path });
                    return error.PrefabNotFound;
                },
            };
            try w.print("            .prefab = \"{f}\",\n", .{std.zig.fmtString(link.path)});
        }
        try w.writeAll("            .components = .{");
        var derived: Mask = .{};
        for (reg.entries, 0..) |_, i| {
            if (world.hasId(s.e, reg.ids[i])) derived.unite(reg.derived_masks[i]);
        }
        var wrote_any = false;
        for (reg.entries, 0..) |*entry, i| {
            const bytes = world.componentBytes(s.e, reg.ids[i]) orelse continue;
            if (derived.has(reg.ids[i])) continue;
            var base: []const u8 = scratch_buf[0..entry.size];
            var from_prefab = false;
            if (tmpl) |t| {
                if (t.find(i)) |tb| {
                    base = tb;
                    from_prefab = true;
                }
            }
            if (!from_prefab) entry.initDefault(scratch_buf[0..entry.size]);
            // The line is built in a small buffer so an omitted component leaves no blank line.
            var line: std.Io.Writer.Allocating = .init(gpa);
            defer line.deinit();
            if (try entry.write(&line.writer, names, bytes, base, from_prefab, "                ")) {
                if (!wrote_any) try w.writeAll("\n");
                wrote_any = true;
                try w.writeAll(line.written());
            }
        }
        try w.writeAll(if (wrote_any) "            },\n" else "},\n");
        try w.writeAll("        },\n");
    }
    try w.writeAll("    },\n}\n");
}
