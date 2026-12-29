//! Prefab files: read once, merged along their `.prefab` chain, kept as byte values ready to copy into
//! entities. A prefab is a tree of nodes (one root and its children); a prefab that names another
//! prefab (a variant) starts from that prefab's nodes and changes them.
//!
//! File format. One entity:
//!
//!     .{ .version = 1, .components = .{ .Sprite = .{ ... } } }
//!
//! A tree: `.entities` lists the nodes, the first one is the root. `.local` is the id of a node inside
//! this file. Entity fields of components (a `ChildOf.parent`) name other nodes by their local id:
//!
//!     .{
//!         .version = 1,
//!         .entities = .{
//!             .{ .local = 1, .components = .{ .Transform2D = .{}, .Checkpoint = .{ .light = 2 } } },
//!             .{ .local = 2, .name = "light", .prefab = "prefabs/light_warm.scene", .components = .{
//!                 .ChildOf = .{ .parent = 1, .offset = .{ 0, -20 } },
//!             } },
//!         },
//!     }
//!
//! A tree may also say `.next_local = 9`: no node of this file has had, or will get, a local id of 9 or
//! more. The editor writes it when it deletes the node with the highest id, so a later new node does not
//! take over an id that scenes may still have overrides for. Without it the next id is the highest plus one.
//!
//! A node (or the single entity of a one-entity file) may have:
//!
//!     .prefab = "prefabs/base.scene"       // start from that prefab: its root, and its children
//!     .name = "text"
//!     .components = .{ ... }             // set fields of components the chain has, add components it lacks
//!     .remove = .{ .Collider2D, .Bob }   // components of the chain to take away (must exist)
//!     .children = .{                     // change nodes of the base prefab, addressed by their local id
//!         .{ .local = 2, .components = .{ ... }, .remove = .{ ... }, .name = "x" },
//!         .{ .local = .{ 2, 5 }, ... },  // a node of a prefab that the base prefab itself contains
//!     },
//!
//! Layers apply in order, base first; the last one that sets a field wins. A component is removed
//! after the layers below it and may be added again by a layer above.
//!
//! Local ids: a node of this file has the key `{local}`. A node that comes from a nested prefab at
//! local id L has the key `{L} ++ key-in-that-prefab`. Scenes and variants address nodes by these keys.
const builtin = @import("builtin.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fixed_text = @import("../fixed_text.zig");
const parse = @import("parse.zig");
const reflect = @import("reflect.zig");
const reg_mod = @import("registry.zig");
const Source = @import("source.zig").Source;
const std = @import("std");

const Allocator = std.mem.Allocator;
const Zoir = std.zig.Zoir;
const Registry = reg_mod.Registry;
const Mask = ecs.Mask;
const Diag = reflect.Diag;
const Pairs = parse.Pairs;
pub const LoadError = parse.LoadError;

/// A `.removed_children` entry of the block with local id `block`: a key relative to the block's prefab.
pub const Removed = struct { block: u32, key: []const u32 };

/// A set of registry entries (component types).
pub const EntrySet = struct {
    words: [reg_mod.max_types / 64]u64 = @splat(0),

    pub fn has(s: EntrySet, i: usize) bool {
        return (s.words[i >> 6] >> @as(u6, @truncate(i))) & 1 != 0;
    }

    pub fn set(s: *EntrySet, i: usize) void {
        s.words[i >> 6] |= @as(u64, 1) << @as(u6, @truncate(i));
    }

    pub fn unset(s: *EntrySet, i: usize) void {
        s.words[i >> 6] &= ~(@as(u64, 1) << @as(u6, @truncate(i)));
    }

    pub fn any(s: EntrySet) bool {
        for (s.words) |w| if (w != 0) return true;
        return false;
    }
};

/// A block a prefab file (`source` indexes the node's `sources`) holds for a node and a load with
/// `Prefabs.keep_unknown` did not read.
pub const UnreadLayer = struct { source: u16, block: comps.Unread.Block };

pub const Problems = struct {
    gpa: Allocator,
    arena: Allocator,
    lines: std.ArrayList([]const u8) = .empty,

    pub fn deinit(p: *Problems) void {
        p.lines.deinit(p.gpa);
    }

    pub fn add(p: *Problems, line: []const u8) Allocator.Error!void {
        for (p.lines.items) |have| if (std.mem.eql(u8, have, line)) return;
        try p.lines.append(p.gpa, line);
    }

    /// Moves the error line in `diag` to the list, once, and returns it.
    pub fn take(p: *Problems, diag: *Diag) Allocator.Error![]const u8 {
        const line = try p.arena.dupe(u8, diag.message());
        diag.reset();
        try p.add(line);
        return line;
    }

    /// The text of an error line after its `file:line:col: error: `.
    pub fn messageOf(line: []const u8) []const u8 {
        const mark = ": error: ";
        return if (std.mem.find(u8, line, mark)) |at| line[at + mark.len ..] else line;
    }

    /// The block for an entry of `.components` (with its value `node`) or of `.remove` that did not
    /// read. `failed` is the error whose line `ctx.diag` holds.
    pub fn block(p: *Problems, o: struct { ctx: *reflect.ReadCtx, failed: LoadError, kind: comps.Unread.Kind, name: []const u8, node: ?Zoir.Node.Index }) LoadError!comps.Unread.Block {
        if (o.failed != error.InvalidScene) return o.failed;
        return .{
            .kind = o.kind,
            .name = try p.arena.dupe(u8, o.name),
            .text = if (o.node) |n| try p.arena.dupe(u8, o.ctx.doc.text(n)) else "",
            .why = messageOf(try p.take(o.ctx.diag)),
        };
    }
};

pub const TemplateComp = struct {
    /// Index into the registry.
    entry: u16,
    data: []align(64) u8,
};

/// An entity field of a component that points at another node of the prefab. `save` and `instantiate`
/// write the spawned entity of node `target` at `offset` of the component's bytes.
pub const NodeFixup = struct { entry: u16, offset: u32, target: u32 };

/// The value one prefab file (`source` indexes the node's `sources`) gave a component. The last layer
/// of a component is the component's value in the template.
pub const Layer = struct { entry: u16, source: u16, data: []align(64) u8 };

/// One entity of a prefab, after the whole chain was applied.
pub const TemplateNode = struct {
    /// Local id path (see the file comment): `{ local }` for a node of the file itself, `{ local of the
    /// nested prefab, ...key inside it }` for a node of a nested prefab. The root's is its own local id.
    key: []const u32,
    name: ?[]const u8,
    comps: []const TemplateComp,
    /// Ids of the components and of what they derive.
    mask: Mask,
    has: EntrySet,
    fixups: []const NodeFixup,
    /// Every value every layer gave to every component, base first. For `originOf`.
    layers: []const Layer,
    /// The prefab files that shaped this node, base first. The last one is the prefab it belongs to.
    sources: []const []const u8,
    /// What the files of `sources` hold for this node and a load with `Prefabs.keep_unknown` did not read,
    /// base first. `savePrefab` writes back the blocks of the file it writes.
    unread: []const UnreadLayer = &.{},

    pub fn hasEntry(n: *const TemplateNode, entry: usize) bool {
        return n.has.has(entry);
    }

    pub fn find(n: *const TemplateNode, entry: usize) ?[]const u8 {
        for (n.comps) |c| if (c.entry == entry) return c.data;
        return null;
    }

    pub fn hasFixup(n: *const TemplateNode, entry: usize) bool {
        for (n.fixups) |f| if (f.entry == entry) return true;
        return false;
    }
};

/// A prefab read once: its nodes in spawn order, `nodes[0]` the root.
pub const Template = struct {
    path: []const u8,
    nodes: []const TemplateNode,
    /// The file lists its nodes under `.entities`. A one-entity file is a variant of its base as a
    /// whole: its nodes keep the base's keys.
    tree: bool = true,
    /// Hash of the file's bytes when it was read, to notice a change on disk (`Prefabs.isStale`).
    hash: u64 = 0,
    /// The nodes the file's own blocks delete with `.removed_children`, as written.
    removed: []const Removed = &.{},
    /// `.next_local` of a tree: ids below it are taken, whether a node has them now or not. 0 for none.
    next_local: u32 = 0,
    /// The error line of each `unread` block of the nodes, from this file and the files below it.
    problems: []const []const u8 = &.{},

    pub fn root(t: *const Template) *const TemplateNode {
        return &t.nodes[0];
    }

    /// Index of the non-root node with this key, or null.
    pub fn findNode(t: *const Template, key: []const u32) ?usize {
        for (t.nodes[1..], 1..) |*n, i| if (std.mem.eql(u32, n.key, key)) return i;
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
    /// The files being read right now, outermost first, to find a prefab that contains itself.
    stack: std.ArrayList([]const u8) = .empty,
    /// Arenas of the caches `refresh` set aside; their strings stay valid until `releaseRetired`.
    retired: std.ArrayList(std.heap.ArenaAllocator) = .empty,
    /// For an editor: `load` keeps what it cannot read instead of failing, in an `Unread` component of
    /// the entity, and lists each error in `LoadResult.problems`. That is a component the registry
    /// lacks or whose value does not read, a `.remove` of a component the registry lacks, and an
    /// instance of a prefab file that is missing or does not load. A prefab file keeps its own such
    /// components and `.remove` entries in `TemplateNode.unread` and still loads. `save` and
    /// `savePrefab` write all of it back as the file had it. With false, a scene or prefab the game
    /// cannot read does not load.
    keep_unknown: bool,

    /// Pass `keep_unknown = ctx.mode == .editor` from a game that hosts the editor, and false from every other caller.
    pub fn init(o: struct { gpa: Allocator, reg: *const Registry, source: Source, keep_unknown: bool }) Prefabs {
        return .{ .gpa = o.gpa, .reg = o.reg, .source = o.source, .arena = .init(o.gpa), .keep_unknown = o.keep_unknown };
    }

    pub fn deinit(p: *Prefabs) void {
        p.releaseRetired();
        p.retired.deinit(p.gpa);
        p.map.deinit(p.gpa);
        p.stack.deinit(p.gpa);
        p.arena.deinit();
    }

    /// Forgets every parsed prefab, so the next use reads the files again (the editor, after a prefab
    /// was edited). Entities already made keep their values.
    pub fn clear(p: *Prefabs) void {
        p.map.clearRetainingCapacity();
        p.stack.clearRetainingCapacity();
        _ = p.arena.reset(.retain_capacity);
    }

    /// Like `clear`, but the strings of the old prefabs stay valid (entities made from them point at
    /// them) until `releaseRetired`. `scene.reload` uses it: save the entities, load them again, then
    /// release.
    pub fn refresh(p: *Prefabs) error{OutOfMemory}!void {
        try p.retired.append(p.gpa, p.arena);
        p.arena = .init(p.gpa);
        p.map.deinit(p.gpa);
        p.map = .empty;
        p.stack.clearRetainingCapacity();
    }

    /// Undoes the last `refresh`: the files are read again on next use, and the strings of the old
    /// prefabs stay valid.
    pub fn rollback(p: *Prefabs) void {
        const old = p.retired.pop() orelse return;
        p.map.clearRetainingCapacity();
        p.stack.clearRetainingCapacity();
        p.arena.deinit();
        p.arena = old;
    }

    /// Frees what `refresh` set aside. Entities that still hold strings of the old prefabs (made by
    /// `instantiate` without an id, not by `load`) must be gone by now.
    pub fn releaseRetired(p: *Prefabs) void {
        for (p.retired.items) |*a| a.deinit();
        p.retired.clearRetainingCapacity();
    }

    /// The prefab at `path`. `error.FileNotFound` leaves `diag` empty (the caller knows where the
    /// reference came from); a file that does not parse fills it.
    pub fn get(p: *Prefabs, path: []const u8, diag: *Diag) LoadError!*const Template {
        if (p.map.get(path)) |t| return t;
        const bytes = p.source.read(p.gpa, path) orelse return error.FileNotFound;
        defer p.gpa.free(bytes);
        const owned = try p.arena.allocator().dupe(u8, path);
        try p.stack.append(p.gpa, owned);
        defer _ = p.stack.pop();
        const t = try p.build(owned, bytes, diag);
        t.hash = std.hash.Wyhash.hash(0, bytes);
        try p.map.put(p.gpa, t.path, t);
        return t;
    }

    /// True when a file that shaped the prefab at `path` (the file itself or a prefab it is layered on)
    /// reads differently from the bytes this cache parsed. Nodes are matched by index between a loaded
    /// prefab and its file, so what was loaded must not be written back over a file that changed.
    pub fn isStale(p: *Prefabs, path: []const u8) bool {
        const t = p.map.get(path) orelse return false;
        if (p.fileChanged(t.path)) return true;
        for (t.nodes) |n| {
            for (n.sources) |sp| {
                if (p.fileChanged(sp)) return true;
            }
        }
        return false;
    }

    fn fileChanged(p: *Prefabs, path: []const u8) bool {
        const t = p.map.get(path) orelse return false;
        const bytes = p.source.read(p.gpa, path) orelse return true;
        defer p.gpa.free(bytes);
        return std.hash.Wyhash.hash(0, bytes) != t.hash;
    }

    fn build(p: *Prefabs, path: []const u8, bytes: [:0]const u8, diag: *Diag) LoadError!*Template {
        const a = p.arena.allocator();
        var parsed = try parse.parse(p.gpa, path, bytes, diag);
        defer parsed.deinit(p.gpa);
        var ctx: reflect.ReadCtx = .{ .arena = a, .doc = parsed.doc(path), .diag = diag, .gpa = p.gpa };
        var b: Builder = .{ .p = p, .ctx = &ctx, .a = a, .gpa = p.gpa, .path = path, .problems = .{ .gpa = p.gpa, .arena = a } };
        defer b.deinit();
        ctx.fixups = &b.tmp;
        if (p.keep_unknown) ctx.unknown_removes = &b.removes;

        const root = try Pairs.of(&ctx, .root, "a prefab");
        try parse.checkVersion(&ctx, root);
        var list_node: ?Zoir.Node.Index = null;
        for (root.names, 0..) |_, i| {
            if (std.mem.eql(u8, root.name(&ctx, i), "entities")) list_node = root.val(i);
        }
        if (list_node) |ln| {
            for (root.names, 0..) |_, i| {
                const key = root.name(&ctx, i);
                if (std.mem.eql(u8, key, "next_local")) {
                    b.next_local = try parse.readNumber(&ctx, root.val(i));
                } else if (!std.mem.eql(u8, key, "version") and !std.mem.eql(u8, key, "entities")) {
                    return ctx.fail(ctx.doc.nameLoc(root.val(i)), "unknown key .{s} in a prefab with .entities (expected .version, .entities and .next_local)", .{key});
                }
            }
            const items: Zoir.Node.Index.Range = switch (ln.get(ctx.doc.zoir)) {
                .array_literal => |r| r,
                else => return ctx.fail(ctx.doc.loc(ln), "expected a list of entities", .{}),
            };
            for (0..items.len) |i| {
                const node = items.at(@intCast(i));
                const pairs = try Pairs.of(&ctx, node, "an entity");
                const blk = try readBlock(.{ .ctx = &ctx, .pairs = pairs, .node = node, .allowed = .{ .local = true, .id = true, .prefab = true, .children = true, .removed_children = true, .expected = ".local (or .id), .name, .prefab, .components, .remove, .children, .removed_children" } });
                if (blk.local != null and blk.id != null) return ctx.fail(ctx.doc.loc(node), "an entity has .local or .id, not both", .{});
                const local: u32 = if (blk.local) |lnode| try parse.readNumber(&ctx, lnode) else blk.id orelse return ctx.fail(ctx.doc.loc(node), "entity without a .local id", .{});
                try b.addBlock(blk, local);
            }
        } else {
            const blk = try readBlock(.{ .ctx = &ctx, .pairs = root, .node = .root, .allowed = .{ .prefab = true, .children = true, .removed_children = true, .expected = ".version, .name, .prefab, .components, .remove, .children, .removed_children, or .entities" }, .skip_version = true });
            b.passthrough = true;
            try b.addBlock(blk, 1);
        }
        return b.finish();
    }
};

// ---------------------------------------------------------------------------- blocks

/// The keys of one entity block, whatever file it is in.
pub const Block = struct {
    node: Zoir.Node.Index,
    id: ?u32 = null,
    local: ?Zoir.Node.Index = null,
    name: ?[]const u8 = null,
    prefab: ?[]const u8 = null,
    prefab_node: Zoir.Node.Index,
    comps: ?Zoir.Node.Index = null,
    remove: ?Zoir.Node.Index = null,
    children: ?Zoir.Node.Index = null,
    removed_children: ?Zoir.Node.Index = null,
};

pub const Allowed = struct {
    removed_children: bool = false,
    id: bool = false,
    local: bool = false,
    prefab: bool = false,
    children: bool = false,
    expected: []const u8,
};

pub fn readBlock(o: struct { ctx: *reflect.ReadCtx, pairs: Pairs, node: Zoir.Node.Index, allowed: Allowed, skip_version: bool = false }) LoadError!Block {
    var blk: Block = .{ .node = o.node, .prefab_node = o.node };
    for (o.pairs.names, 0..) |_, k| {
        const key = o.pairs.name(o.ctx, k);
        const v = o.pairs.val(k);
        if (o.skip_version and std.mem.eql(u8, key, "version")) continue;
        if (o.allowed.id and std.mem.eql(u8, key, "id")) {
            blk.id = try parse.readNumber(o.ctx, v);
        } else if (o.allowed.local and std.mem.eql(u8, key, "local")) {
            blk.local = v;
        } else if (std.mem.eql(u8, key, "name")) {
            blk.name = try parse.readString(o.ctx, v);
        } else if (o.allowed.prefab and std.mem.eql(u8, key, "prefab")) {
            blk.prefab = try parse.readString(o.ctx, v);
            blk.prefab_node = v;
        } else if (std.mem.eql(u8, key, "components")) {
            blk.comps = v;
        } else if (std.mem.eql(u8, key, "remove")) {
            blk.remove = v;
        } else if (o.allowed.children and std.mem.eql(u8, key, "children")) {
            blk.children = v;
        } else if (o.allowed.removed_children and std.mem.eql(u8, key, "removed_children")) {
            blk.removed_children = v;
        } else {
            return o.ctx.fail(o.ctx.doc.nameLoc(v), "unknown key .{s} (expected {s})", .{ key, o.allowed.expected });
        }
    }
    if (blk.removed_children) |rn| {
        if (blk.prefab == null) return o.ctx.fail(o.ctx.doc.nameLoc(rn), ".removed_children deletes nodes of a prefab, so it needs a .prefab", .{});
    }
    if (blk.children) |cn| {
        if (blk.prefab == null) return o.ctx.fail(o.ctx.doc.nameLoc(cn), ".children changes the nodes of a prefab, so it needs a .prefab", .{});
    }
    return blk;
}

/// A local id (`2`) or a path of local ids (`.{ 2, 5 }`).
pub fn readKey(ctx: *reflect.ReadCtx, node: Zoir.Node.Index, a: Allocator) LoadError![]u32 {
    switch (node.get(ctx.doc.zoir)) {
        .array_literal => |r| {
            if (r.len == 0) return ctx.fail(ctx.doc.loc(node), "a local id path needs at least one number", .{});
            const out = try a.alloc(u32, r.len);
            for (out, 0..) |*o, i| o.* = try parse.readNumber(ctx, r.at(@intCast(i)));
            return out;
        },
        else => {
            const out = try a.alloc(u32, 1);
            out[0] = try parse.readNumber(ctx, node);
            return out;
        },
    }
}

/// `"2"` or `"2.5"`, for messages.
pub fn keyText(key: []const u32, buf: []u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    for (key, 0..) |k, i| w.print("{s}{d}", .{ if (i > 0) "." else "", k }) catch break;
    return w.buffered();
}

/// The enum literals of a `.remove` list (`.{ .Collider2D, .Bob }`), as registry entries.
pub fn readRemove(ctx: *reflect.ReadCtx, reg: *const Registry, node: Zoir.Node.Index, has: anytype, out: *EntrySet, where: []const u8) LoadError!void {
    const items: Zoir.Node.Index.Range = switch (node.get(ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => return,
        else => return ctx.fail(ctx.doc.loc(node), "expected a list of component names for .remove", .{}),
    };
    for (0..items.len) |i| {
        const item = items.at(@intCast(i));
        const nm = switch (item.get(ctx.doc.zoir)) {
            .enum_literal => |n| n.get(ctx.doc.zoir),
            .string_literal => |n| return ctx.fail(ctx.doc.loc(item), ".remove names components as enum literals: write .{s} instead of \"{s}\"", .{ n, n }),
            else => return ctx.fail(ctx.doc.loc(item), "expected a component name like .Collider2D in .remove", .{}),
        };
        const idx = reg.find(nm) orelse {
            const kept = ctx.unknown_removes orelse return builtin.unknown(ctx, ctx.doc.loc(item), reg, nm);
            try kept.append(ctx.gpa, item);
            continue;
        };
        if (!has.hasEntry(idx)) {
            if (ctx.stale_ok) continue;
            return ctx.fail(ctx.doc.loc(item), "cannot remove {s}: {s} does not have it", .{ nm, where });
        }
        if (out.has(idx)) return ctx.fail(ctx.doc.loc(item), "{s} is removed twice", .{nm});
        out.set(idx);
    }
}

/// True when the fixup `f` is a `parent` field of a component: the hierarchy link (`ChildOf.parent`).
pub fn isParentRef(reg: *const Registry, f: NodeFixup) bool {
    for (reg.entries[f.entry].fields.fields) |fl| {
        if (fl.offset == f.offset and std.mem.eql(u8, fl.name, "parent")) return true;
    }
    return false;
}

pub fn keyIsPrefix(prefix: []const u32, key: []const u32) bool {
    return key.len > prefix.len and std.mem.eql(u32, prefix, key[0..prefix.len]);
}

/// Marks in `skip` (indexed by node) the nodes the `.removed_children` list `rn` deletes, with their
/// descendants. A node that `.children` also gives changes is an error.
pub fn readRemovedChildren(o: struct { ctx: *reflect.ReadCtx, reg: *const Registry, t: *const Template, rn: Zoir.Node.Index, skip: []bool, changed: []const bool, arena: Allocator, prefab_path: []const u8 }) LoadError!void {
    const items: Zoir.Node.Index.Range = switch (o.rn.get(o.ctx.doc.zoir)) {
        .array_literal => |r| r,
        .empty_literal => return,
        else => return o.ctx.fail(o.ctx.doc.loc(o.rn), "expected a list of children for .removed_children", .{}),
    };
    for (0..items.len) |k| {
        const node = items.at(@intCast(k));
        const key = try readKey(o.ctx, node, o.arena);
        var kb: [64]u8 = undefined;
        const ti = o.t.findNode(key) orelse {
            if (o.ctx.stale_ok) continue;
            return o.ctx.fail(o.ctx.doc.loc(node), "prefab \"{s}\" has no child {s}", .{ o.prefab_path, keyText(key, &kb) });
        };
        if (o.skip[ti]) return o.ctx.fail(o.ctx.doc.loc(node), "child {s} is removed twice", .{keyText(key, &kb)});
        o.skip[ti] = true;
    }
    // Descendants, until nothing new is added.
    var grew = true;
    while (grew) {
        grew = false;
        for (o.t.nodes[1..], 1..) |n, j| {
            if (o.skip[j]) continue;
            var gone = false;
            for (o.t.nodes[1..], 1..) |m, i| {
                if (o.skip[i] and keyIsPrefix(m.key, n.key)) gone = true;
            }
            for (n.fixups) |f| {
                if ((f.target < o.skip.len and o.skip[f.target]) and isParentRef(o.reg, f)) gone = true;
            }
            if (gone) {
                o.skip[j] = true;
                grew = true;
            }
        }
    }
    for (o.changed, 0..) |was_changed, j| {
        if (j == 0 or !o.skip[j]) continue;
        if (was_changed) {
            var kb: [64]u8 = undefined;
            return o.ctx.fail(o.ctx.doc.loc(o.rn), "child {s} is both removed and changed by .children", .{keyText(o.t.nodes[j].key, &kb)});
        }
    }
}

// ---------------------------------------------------------------------------- building

const BNode = struct {
    key: []const u32,
    name: ?[]const u8 = null,
    comps: std.ArrayList(TemplateComp) = .empty,
    layers: std.ArrayList(Layer) = .empty,
    unread: std.ArrayList(UnreadLayer) = .empty,
    sources: []const []const u8,

    fn find(n: *const BNode, entry: usize) ?usize {
        for (n.comps.items, 0..) |c, i| if (c.entry == entry) return i;
        return null;
    }

    pub fn hasEntry(n: *const BNode, entry: usize) bool {
        return n.find(entry) != null;
    }
};

const BFix = struct {
    node: u32,
    entry: u16,
    off: u32,
    /// A node index, or a local id of this file while `unresolved`.
    target: u32,
    unresolved: bool,
    ref: Zoir.Node.Index,
};

const Builder = struct {
    p: *Prefabs,
    ctx: *reflect.ReadCtx,
    a: Allocator,
    gpa: Allocator,
    path: []const u8,
    /// A one-entity file is a variant of its base as a whole: the base's nodes keep their keys.
    /// Otherwise the nested prefab's nodes are addressed through the node that holds it.
    passthrough: bool = false,
    nodes: std.ArrayList(BNode) = .empty,
    fix: std.ArrayList(BFix) = .empty,
    /// Entity references of the component being read.
    tmp: std.ArrayList(reflect.Fixup) = .empty,
    /// Local id of this file's own nodes -> node index.
    locals: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    /// What `.removed_children` lists, per block.
    removed: std.ArrayList(Removed) = .empty,
    next_local: u32 = 0,
    problems: Problems,
    removes: std.ArrayList(Zoir.Node.Index) = .empty,

    fn deinit(b: *Builder) void {
        b.problems.deinit();
        b.removes.deinit(b.gpa);
        for (b.nodes.items) |*n| {
            n.comps.deinit(b.gpa);
            n.layers.deinit(b.gpa);
            n.unread.deinit(b.gpa);
        }
        b.nodes.deinit(b.gpa);
        b.fix.deinit(b.gpa);
        b.tmp.deinit(b.gpa);
        b.locals.deinit(b.gpa);
        b.removed.deinit(b.gpa);
    }

    fn addBlock(b: *Builder, blk: Block, local: u32) LoadError!void {
        const ctx = b.ctx;
        if (b.locals.contains(local)) return ctx.fail(ctx.doc.loc(blk.local orelse blk.node), "duplicate local id {d}", .{local});
        const first: u32 = @intCast(b.nodes.items.len);
        var base: ?*const Template = null;
        if (blk.prefab) |pp| {
            for (b.p.stack.items, 0..) |s, i| {
                if (std.mem.eql(u8, s, pp)) return b.cycle(blk.prefab_node, i, pp);
            }
            base = b.p.get(pp, ctx.diag) catch |err| switch (err) {
                error.FileNotFound => return ctx.fail(ctx.doc.loc(blk.prefab_node), "prefab \"{s}\" not found", .{pp}),
                else => return err,
            };
        }
        if (base) |t| {
            try b.embed(t, local);
        } else {
            const sources = try b.a.alloc([]const u8, 1);
            sources[0] = b.path;
            const key = try b.a.alloc(u32, 1);
            key[0] = local;
            try b.nodes.append(b.gpa, .{ .key = key, .sources = sources });
        }
        try b.locals.put(b.gpa, local, first);
        if (blk.name) |nm| b.nodes.items[first].name = nm;
        try b.applyOverrides(first, blk.comps, blk.remove);

        var touched: std.ArrayList(bool) = .empty;
        defer touched.deinit(b.gpa);
        if (blk.children) |cn| {
            const t = base.?;
            // zlinter-disable-next-line no_literal_args - std.ArrayList.appendNTimes takes the value positionally
            try touched.appendNTimes(b.gpa, false, t.nodes.len);
            const items: Zoir.Node.Index.Range = switch (cn.get(ctx.doc.zoir)) {
                .array_literal => |r| r,
                .empty_literal => .{ .start = cn, .len = 0 },
                else => return ctx.fail(ctx.doc.loc(cn), "expected a list of children", .{}),
            };
            for (0..items.len) |i| {
                const node = items.at(@intCast(i));
                const pairs = try Pairs.of(ctx, node, "a child");
                const cb = try readBlock(.{ .ctx = ctx, .pairs = pairs, .node = node, .allowed = .{ .local = true, .id = true, .expected = ".local, .id, .name, .components, .remove" } });
                const ln = cb.local orelse return ctx.fail(ctx.doc.loc(node), "child without a .local id", .{});
                const key = try readKey(ctx, ln, b.a);
                const ti = t.findNode(key) orelse {
                    var kb: [64]u8 = undefined;
                    return ctx.fail(ctx.doc.loc(ln), "prefab \"{s}\" has no child {s}", .{ t.path, keyText(key, &kb) });
                };
                touched.items[ti] = cb.name != null or cb.comps != null or cb.remove != null;
                const ni = first + @as(u32, @intCast(ti));
                if (cb.name) |nm| b.nodes.items[ni].name = nm;
                try b.applyOverrides(ni, cb.comps, cb.remove);
            }
        }
        if (blk.removed_children) |rn| {
            const t = base.?;
            // zlinter-disable-next-line no_literal_args - std.ArrayList.appendNTimes takes the value positionally
            if (touched.items.len == 0) try touched.appendNTimes(b.gpa, false, t.nodes.len);
            const skip = try b.gpa.alloc(bool, t.nodes.len);
            defer b.gpa.free(skip);
            @memset(skip, false);
            try readRemovedChildren(.{ .ctx = ctx, .reg = b.p.reg, .t = t, .rn = rn, .skip = skip, .changed = touched.items, .arena = b.a, .prefab_path = t.path });
            try b.removeNodes(first, skip, rn, local);
        }
    }

    /// Drops the nodes `skip` marks (indexed from `first`, the first node of the block) and renumbers
    /// the fixups. An entity reference to a dropped node is dropped: the value stays null.
    fn removeNodes(b: *Builder, first: u32, skip: []const bool, rn: Zoir.Node.Index, local: u32) LoadError!void {
        var any = false;
        for (skip) |x| any = any or x;
        if (!any) return;
        const old_len = b.nodes.items.len;
        const map = try b.gpa.alloc(u32, old_len);
        defer b.gpa.free(map);
        const gone = std.math.maxInt(u32);
        var out: usize = 0;
        for (0..old_len) |i| {
            if (i >= first and i - first < skip.len and skip[i - first]) {
                map[i] = gone;
                b.nodes.items[i].comps.deinit(b.gpa);
                b.nodes.items[i].layers.deinit(b.gpa);
                b.nodes.items[i].unread.deinit(b.gpa);
                continue;
            }
            map[i] = @intCast(out);
            b.nodes.items[out] = b.nodes.items[i];
            out += 1;
        }
        b.nodes.items.len = out;
        var k: usize = 0;
        while (k < b.fix.items.len) {
            const f = &b.fix.items[k];
            if (map[f.node] == gone or (!f.unresolved and map[f.target] == gone)) {
                _ = b.fix.orderedRemove(k);
                continue;
            }
            f.node = map[f.node];
            if (!f.unresolved) f.target = map[f.target];
            k += 1;
        }
        // What the file listed, for `savePrefab`.
        const items: Zoir.Node.Index.Range = switch (rn.get(b.ctx.doc.zoir)) {
            .array_literal => |r| r,
            else => return,
        };
        for (0..items.len) |i| {
            const key = try readKey(b.ctx, items.at(@intCast(i)), b.a);
            try b.removed.append(b.gpa, .{ .block = local, .key = key });
        }
    }

    fn cycle(b: *Builder, at: Zoir.Node.Index, from: usize, again: []const u8) LoadError {
        var buf: [1500]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        for (b.p.stack.items[from..]) |s| w.print("{s} -> ", .{s}) catch break;
        fixed_text.print(&w, "{s}", .{again});
        return b.ctx.fail(b.ctx.doc.loc(at), "prefab cycle: {s}", .{w.buffered()});
    }

    /// Copies the nodes of `t` into this prefab, the root as local id `local`.
    fn embed(b: *Builder, t: *const Template, local: u32) LoadError!void {
        const first: u32 = @intCast(b.nodes.items.len);
        for (t.problems) |line| try b.problems.add(line);
        for (t.nodes, 0..) |tn, j| {
            const key = try b.a.alloc(u32, if (j == 0) 1 else if (b.passthrough) tn.key.len else tn.key.len + 1);
            if (j == 0 or !b.passthrough) key[0] = local;
            if (j > 0) @memcpy(if (b.passthrough) key else key[1..], tn.key);
            const sources = try b.a.alloc([]const u8, tn.sources.len + 1);
            @memcpy(sources[0..tn.sources.len], tn.sources);
            sources[tn.sources.len] = b.path;
            var bn: BNode = .{ .key = key, .name = tn.name, .sources = sources };
            try bn.comps.appendSlice(b.gpa, tn.comps);
            try bn.layers.appendSlice(b.gpa, tn.layers);
            try bn.unread.appendSlice(b.gpa, tn.unread);
            try b.nodes.append(b.gpa, bn);
            for (tn.fixups) |f| try b.fix.append(b.gpa, .{ .node = first + @as(u32, @intCast(j)), .entry = f.entry, .off = f.offset, .target = first + f.target, .unresolved = false, .ref = .root });
        }
    }

    fn dropFix(b: *Builder, node: u32, entry: u16, off: ?u32) void {
        var i: usize = 0;
        while (i < b.fix.items.len) {
            const f = b.fix.items[i];
            if (f.node == node and f.entry == entry and (off == null or off.? == f.off)) {
                _ = b.fix.orderedRemove(i);
            } else i += 1;
        }
    }

    fn applyOverrides(b: *Builder, ni: u32, comps_node: ?Zoir.Node.Index, remove_node: ?Zoir.Node.Index) LoadError!void {
        const ctx = b.ctx;
        const reg = b.p.reg;
        const n = &b.nodes.items[ni];
        const src: u16 = @intCast(n.sources.len - 1);

        var removed: EntrySet = .{};
        if (remove_node) |rn| {
            try readRemove(ctx, reg, rn, n, &removed, "the prefab chain of this entity");
            defer b.removes.clearRetainingCapacity();
            for (b.removes.items) |item| {
                const name = item.get(ctx.doc.zoir).enum_literal.get(ctx.doc.zoir);
                try n.unread.append(b.gpa, .{ .source = src, .block = try b.problems.block(.{ .ctx = ctx, .failed = builtin.unknown(ctx, ctx.doc.loc(item), reg, name), .kind = .remove, .name = name, .node = null }) });
            }
            for (0..reg.entries.len) |idx| {
                if (!removed.has(idx)) continue;
                _ = n.comps.orderedRemove(n.find(idx).?);
                var k: usize = 0;
                while (k < n.layers.items.len) {
                    if (n.layers.items[k].entry == idx) _ = n.layers.orderedRemove(k) else k += 1;
                }
                b.dropFix(ni, @intCast(idx), null);
            }
        }

        const cn = comps_node orelse return;
        const cs = try Pairs.of(ctx, cn, "the components");
        for (cs.names, 0..) |_, k| {
            const cname = cs.name(ctx, k);
            const idx = reg.find(cname) orelse {
                const failed = builtin.unknown(ctx, ctx.doc.nameLoc(cs.val(k)), reg, cname);
                if (!b.p.keep_unknown) return failed;
                try n.unread.append(b.gpa, .{ .source = src, .block = try b.problems.block(.{ .ctx = ctx, .failed = failed, .kind = .component, .name = cname, .node = cs.val(k) }) });
                continue;
            };
            if (removed.has(idx)) return ctx.fail(ctx.doc.nameLoc(cs.val(k)), "component {s} is both removed and given", .{cname});
            const e = &reg.entries[idx];
            const existing = n.find(idx);
            const data = try b.a.alignedAlloc(u8, .@"64", @max(e.size, 1));
            if (existing) |ci| @memcpy(data[0..e.size], n.comps.items[ci].data) else e.initDefault(data[0..e.size]);
            e.read(ctx, cs.val(k), data[0..e.size], if (existing != null) .existing else .fresh) catch |err| {
                if (!b.p.keep_unknown) return err;
                b.tmp.clearRetainingCapacity();
                try n.unread.append(b.gpa, .{ .source = src, .block = try b.problems.block(.{ .ctx = ctx, .failed = err, .kind = .component, .name = cname, .node = cs.val(k) }) });
                continue;
            };
            if (existing) |ci| n.comps.items[ci].data = data[0..e.size] else try n.comps.append(b.gpa, .{ .entry = @intCast(idx), .data = data[0..e.size] });
            try n.layers.append(b.gpa, .{ .entry = @intCast(idx), .source = src, .data = data[0..e.size] });
            try b.takeFixups(ni, @intCast(idx), data[0..e.size]);
        }
    }

    /// Entity references the last read found, as fixups of the node's component.
    fn takeFixups(b: *Builder, ni: u32, entry: u16, data: []const u8) LoadError!void {
        defer b.tmp.clearRetainingCapacity();
        const base = @intFromPtr(data.ptr);
        for (b.tmp.items) |fx| {
            const at = @intFromPtr(fx.dest);
            const inside = at >= base and at + @sizeOf(ecs.Entity) <= base + data.len;
            if (!inside) {
                if (fx.id == reflect.Fixup.null_id) continue;
                return b.ctx.fail(b.ctx.doc.loc(fx.node), "an entity reference cannot be inside a list in a prefab", .{});
            }
            const off: u32 = @intCast(at - base);
            b.dropFix(ni, entry, off);
            if (fx.id != reflect.Fixup.null_id) {
                try b.fix.append(b.gpa, .{ .node = ni, .entry = entry, .off = off, .target = fx.id, .unresolved = true, .ref = fx.node });
            }
        }
    }

    fn finish(b: *Builder) LoadError!*Template {
        const a = b.a;
        const reg = b.p.reg;
        const ctx = b.ctx;
        for (b.fix.items) |*f| {
            if (!f.unresolved) continue;
            f.target = b.locals.get(f.target) orelse
                return ctx.fail(ctx.doc.loc(f.ref), "entity reference {d} does not name a node of this prefab", .{f.target});
            f.unresolved = false;
        }
        const nodes = try a.alloc(TemplateNode, b.nodes.items.len);
        for (b.nodes.items, nodes, 0..) |bn, *out, i| {
            var mask: Mask = .{};
            var has: EntrySet = .{};
            for (bn.comps.items) |c| {
                mask.unite(reg.masks[c.entry]);
                has.set(c.entry);
            }
            var fxs: std.ArrayList(NodeFixup) = .empty;
            for (b.fix.items) |f| {
                if (f.node == i) try fxs.append(a, .{ .entry = f.entry, .offset = f.off, .target = f.target });
            }
            out.* = .{
                .key = bn.key,
                .name = bn.name,
                .comps = try a.dupe(TemplateComp, bn.comps.items),
                .mask = mask,
                .has = has,
                .fixups = fxs.items,
                .layers = try a.dupe(Layer, bn.layers.items),
                .sources = bn.sources,
                .unread = try a.dupe(UnreadLayer, bn.unread.items),
            };
        }
        const t = try a.create(Template);
        t.* = .{ .path = b.path, .nodes = nodes, .tree = !b.passthrough, .removed = try a.dupe(Removed, b.removed.items), .next_local = b.next_local, .problems = try a.dupe([]const u8, b.problems.lines.items) };
        return t;
    }
};
