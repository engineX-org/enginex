//! Writing prefab files: the canonical text of a prefab, and an instance's values folded back into the
//! prefab it came from.
//!
//!     try scene.savePrefab(&prefabs, "prefabs/lantern.scene", &writer, .{});   // load -> save, same bytes
//!     try scene.applyToPrefab(&world, &prefabs, lantern, &writer, .{});      // the instance's values
//!     try scene.applyTabToPrefab(&world, &prefabs, lantern, &writer, .{});   // the values and the changed tree
//!
//! Both write only what the file itself says: a node written over a base prefab (a variant, or a node
//! with `.prefab`) lists the fields that differ from that base, the components it adds, the ones it
//! takes away with `.remove`, and changes to nodes of the base with `.children`. Components come in
//! registration order, fields in declaration order, so the output is the same for the same values.
//!
//! One entity without a prefab, name, `.remove` or `.children` is written compactly:
//!
//!     .{ .version = 1, .components = .{
//!         .Sprite = .{ .art = "art/props/lantern.png", .scale = 1.3 },
//!     } }
//!
//! Every other file is written with one key per line. A tree lists its nodes under `.entities` with a
//! `.local` id each.
//!
//! After a prefab file changed, entities made from it keep their old values until the scene is
//! reloaded: see `loader.reload`.
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const prefab = @import("prefab.zig");
const reflect = @import("reflect.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Entity = ecs.Entity;
const Mask = ecs.Mask;
const Diag = reflect.Diag;
const Prefabs = prefab.Prefabs;
const Template = prefab.Template;
const TemplateNode = prefab.TemplateNode;

pub const SaveError = error{ WriteFailed, UnsavedReference, PrefabNotFound, MissingNode, StalePrefab, Unsupported, OutOfMemory };

pub const Options = struct {
    diag: ?*Diag = null,
    /// A change to one block the file holds unread (`TemplateNode.unread`), written with the file.
    unread: ?UnreadEdit = null,
};

pub const UnreadEdit = struct {
    /// Index in the template's nodes.
    node: u32,
    /// Index in the node's `unread`. The block must come from the file being written.
    index: usize,
    /// The block's new component name, or null to leave the block out.
    name: ?[]const u8,
};

/// The canonical text of the prefab file at `path`.
pub fn savePrefab(prefabs: *Prefabs, path: []const u8, w: *Writer, opts: Options) SaveError!void {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const t = prefabs.get(path, diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            diag.print("{s}: error: prefab cannot be read", .{path});
            return error.PrefabNotFound;
        },
    };
    return saveTemplate(prefabs, t, w, opts);
}

/// The canonical text of a prefab that was read before (`Prefabs.get`).
pub fn saveTemplate(prefabs: *Prefabs, t: *const Template, w: *Writer, opts: Options) SaveError!void {
    var scratch: Diag = .{};
    return write(.{ .prefabs = prefabs, .t = t, .inst = null, .tab = false, .w = w, .diag = opts.diag orelse &scratch, .unread = opts.unread });
}

/// The text of the prefab file `root` was made from, with the current values of the instance in it:
/// `root` and its `PrefabChild` entities. What the instance changed becomes part of the prefab file
/// (and of every file layered on it, since those list only differences). Fields of the entities that
/// equal the prefab's are left out as usual. An entity that points at an entity outside the instance
/// cannot be written (`error.UnsavedReference`), and a node of the prefab whose entity is gone is
/// `error.MissingNode`: a prefab file cannot delete its own nodes this way. The instance matches the
/// prefab's nodes by index, so when the file (or one it is layered on) changed on disk since `prefabs`
/// read it the answer is `error.StalePrefab`: reload the scene first.
pub fn applyToPrefab(world: *ecs.World, prefabs: *Prefabs, root: Entity, w: *Writer, opts: Options) SaveError!void {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const link = world.get(comps.PrefabLink, root) orelse {
        diag.print("error: the entity was not made from a prefab", .{});
        return error.PrefabNotFound;
    };
    const t = prefabs.get(link.path, diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            diag.print("{s}: error: prefab cannot be read", .{link.path});
            return error.PrefabNotFound;
        },
    };
    if (prefabs.isStale(link.path)) {
        diag.print("{s}: error: the prefab file changed on disk after this scene loaded it; reload the scene before applying", .{link.path});
        return error.StalePrefab;
    }
    const gpa = prefabs.gpa;
    const ents = try gpa.alloc(Entity, t.nodes.len);
    defer gpa.free(ents);
    @memset(ents, Entity.null_entity);
    ents[0] = root;
    var q = world.query(.{comps.PrefabChild}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(comps.PrefabChild)) |ce, pc| {
            if (pc.root.eql(root) and pc.node < ents.len) ents[pc.node] = ce;
        }
    }
    return write(.{ .prefabs = prefabs, .t = t, .inst = .{ .world = world, .ents = ents }, .tab = false, .w = w, .diag = diag });
}

/// The text of the prefab file that a prefab tab edits (`root` is its one instance). Like
/// `applyToPrefab`, and the tab may also have changed the file's tree:
///
/// - An entity of the world that is not part of the instance (it has a `SceneId` and no `PrefabChild`,
///   and is not `root`) becomes a new node, written as a block of `.entities` with a `.local` id above
///   every id the file has. Its parent is its `ChildOf.parent`, written as that node's local id like any
///   entity field. A new prefab instance becomes a block with `.prefab`, with its changes.
/// - A node whose entity is gone is deleted: a node of this file is left out (with its nested nodes),
///   a node of a nested or base prefab is listed in `.removed_children`.
/// - Nodes keep their local ids, so scenes that instance the file still match their overrides by id
///   (`.children`, see `prefab.zig`) after nodes were added or taken away. A new node never takes the id
///   of one that is still in the file.
///
/// A one-entity file with a new node becomes a tree: the old entity is the node `.local = 1`, which is
/// the key it already had. What cannot be written is refused with `error.Unsupported` or
/// `error.UnsavedReference` and a message in `opts.diag`, and nothing is written: a new node in a
/// variant of a prefab that has children (its nodes keep the base's keys, a tree would renumber
/// them), a new instance of a prefab that contains this file, a component that points at an entity
/// outside the file.
pub fn applyTabToPrefab(world: *ecs.World, prefabs: *Prefabs, root: Entity, w: *Writer, opts: Options) SaveError!void {
    var scratch: Diag = .{};
    const diag = opts.diag orelse &scratch;
    const link = world.get(comps.PrefabLink, root) orelse {
        diag.print("error: the entity was not made from a prefab", .{});
        return error.PrefabNotFound;
    };
    const t = prefabs.get(link.path, diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            diag.print("{s}: error: prefab cannot be read", .{link.path});
            return error.PrefabNotFound;
        },
    };
    if (prefabs.isStale(link.path)) {
        diag.print("{s}: error: the prefab file changed on disk after this tab loaded it; reload the files before saving", .{link.path});
        return error.StalePrefab;
    }
    var arena: std.heap.ArenaAllocator = .init(prefabs.gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const own = t.nodes.len;
    var ents: std.ArrayList(Entity) = .empty;
    try ents.appendNTimes(a, Entity.null_entity, own);
    ents.items[0] = root;
    var q = world.query(.{comps.PrefabChild}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(comps.PrefabChild)) |ce, pc| {
            if (pc.root.eql(root) and pc.node < own) ents.items[pc.node] = ce;
        }
    }

    // The entities that are not the instance: new nodes, by scene id.
    const Extra = struct { id: u32, e: Entity };
    var extras: std.ArrayList(Extra) = .empty;
    var eq = world.query(.{ comps.SceneId, ecs.Without(comps.PrefabChild) }).chunks();
    while (eq.next()) |ch| {
        for (ch.entities(), ch.slice(comps.SceneId)) |ce, sid| {
            if (!ce.eql(root)) try extras.append(a, .{ .id = sid.id, .e = ce });
        }
    }
    std.mem.sort(Extra, extras.items, {}, struct {
        fn lt(_: void, x: Extra, y: Extra) bool {
            return x.id < y.id;
        }
    }.lt);
    if (extras.items.len > 0 and !t.tree and own > 1) {
        diag.print("{s}: error: this file is a variant of a prefab that has children, so it has no .entities list to add nodes to; add them to the base prefab instead", .{link.path});
        return error.Unsupported;
    }

    var next_local: u32 = @max(1, t.next_local);
    for (t.nodes) |n| next_local = @max(next_local, n.key[0] + 1);
    for (t.removed) |r| next_local = @max(next_local, r.block + 1);
    var nodes: std.ArrayList(TemplateNode) = .empty;
    try nodes.appendSlice(a, t.nodes);
    for (extras.items) |x| {
        const local = next_local;
        next_local += 1;
        const nested = world.get(comps.PrefabLink, x.e);
        const base: ?*const Template = if (nested) |nl| prefabs.get(nl.path, diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                diag.print("error: prefab \"{s}\" cannot be read", .{nl.path});
                return error.PrefabNotFound;
            },
        } else null;
        if (base) |bt| {
            var cycle = std.mem.eql(u8, bt.path, t.path);
            for (bt.nodes) |bn| {
                for (bn.sources) |sp| cycle = cycle or std.mem.eql(u8, sp, t.path);
            }
            if (cycle) {
                diag.print("error: {s} contains {s}, so {s} cannot hold an instance of it", .{ bt.path, t.path, t.path });
                return error.Unsupported;
            }
            const first = nodes.items.len;
            for (bt.nodes, 0..) |bn, j| {
                const key = try a.alloc(u32, if (j == 0) 1 else bn.key.len + 1);
                key[0] = local;
                if (j > 0) @memcpy(key[1..], bn.key);
                const sources = try a.alloc([]const u8, bn.sources.len + 1);
                @memcpy(sources[0..bn.sources.len], bn.sources);
                sources[bn.sources.len] = t.path;
                try nodes.append(a, .{ .key = key, .name = bn.name, .comps = &.{}, .mask = .{}, .has = .{}, .fixups = &.{}, .layers = &.{}, .sources = sources });
                try ents.append(a, if (j == 0) x.e else Entity.null_entity);
            }
            var cq = world.query(.{comps.PrefabChild}).chunks();
            while (cq.next()) |ch| {
                for (ch.entities(), ch.slice(comps.PrefabChild)) |ce, pc| {
                    if (pc.root.eql(x.e) and pc.node < bt.nodes.len) ents.items[first + pc.node] = ce;
                }
            }
        } else {
            const key = try a.alloc(u32, 1);
            key[0] = local;
            const sources = try a.alloc([]const u8, 1);
            sources[0] = t.path;
            try nodes.append(a, .{ .key = key, .name = null, .comps = &.{}, .mask = .{}, .has = .{}, .fixups = &.{}, .layers = &.{}, .sources = sources });
            try ents.append(a, x.e);
        }
    }

    const tree = t.tree or extras.items.len > 0;
    // Nodes that were deleted. A node of this file leaves with its nested nodes; a node of a prefab
    // below goes into `.removed_children` unless the removal of another node already takes it along.
    var removed: std.ArrayList(prefab.Removed) = .empty;
    const gone = struct {
        fn node(es: []const Entity, j: usize) bool {
            return es[j].isNull();
        }
    };
    for (t.removed) |r| {
        var dead_block = false;
        if (tree) {
            for (t.nodes, 0..) |n, j| {
                if (n.key.len == 1 and n.key[0] == r.block and gone.node(ents.items, j)) dead_block = true;
            }
        }
        if (!dead_block) try removed.append(a, r);
    }
    for (nodes.items[1..], 1..) |n, j| {
        if (!gone.node(ents.items, j)) continue;
        if (tree and n.key.len == 1) continue;
        var implied = false;
        for (nodes.items[1..], 1..) |m, i| {
            if (i != j and gone.node(ents.items, i) and prefab.keyIsPrefix(m.key, n.key)) implied = true;
        }
        for (n.fixups) |f| {
            if (f.target != 0 and gone.node(ents.items, f.target) and prefab.isParentRef(prefabs.reg, f)) implied = true;
        }
        if (implied) continue;
        const block: u32 = if (tree) n.key[0] else t.nodes[0].key[0];
        const rel = if (tree) n.key[1..] else n.key;
        try removed.append(a, .{ .block = block, .key = rel });
    }
    // A surviving node must not sit in a deleted block of this file.
    if (tree) {
        for (t.nodes, 0..) |n, j| {
            if (gone.node(ents.items, j) or n.key.len < 2) continue;
            for (t.nodes, 0..) |m, i| {
                if (m.key.len == 1 and m.key[0] == n.key[0] and gone.node(ents.items, i)) {
                    diag.print("error: node {d} of the prefab is still there, but the node it belongs to was deleted", .{j});
                    return error.Unsupported;
                }
            }
        }
    }

    const tx = try a.create(Template);
    tx.* = .{ .path = t.path, .nodes = nodes.items, .tree = tree, .hash = t.hash, .removed = removed.items, .next_local = next_local };
    return write(.{ .prefabs = prefabs, .t = tx, .inst = .{ .world = world, .ents = ents.items }, .tab = true, .w = w, .diag = diag });
}

const Instance = struct { world: *ecs.World, ents: []const Entity };

/// The node of the base prefab a node was layered on.
const BaseRef = struct { t: *const Template, idx: usize };

const State = struct {
    prefabs: *Prefabs,
    gpa: Allocator,
    t: *const Template,
    inst: ?Instance,
    diag: *Diag,
    cur_buf: []align(64) u8,
    base_buf: []align(64) u8,
    def_buf: []align(64) u8,
    /// Node being written, for messages.
    node: u32 = 0,
    /// Writing a prefab tab (`applyTabToPrefab`): a node whose entity is gone was deleted.
    tab: bool = false,
    unread: ?UnreadEdit = null,

    fn unreadName(s: *State, j: usize, k: usize) ?[]const u8 {
        const n = &s.t.nodes[j];
        const layer = n.unread[k];
        if (layer.source + 1 != n.sources.len) return null;
        if (s.unread) |ed| if (ed.node == j and ed.index == k) return ed.name;
        return layer.block.name;
    }

    fn unreadText(s: *State, j: usize, name: []const u8) ?[]const u8 {
        for (s.t.nodes[j].unread, 0..) |layer, k| {
            if (layer.block.kind != .component) continue;
            if (s.unreadName(j, k)) |as| if (std.mem.eql(u8, as, name)) return layer.block.text;
        }
        return null;
    }

    fn gone(s: *State, j: usize) bool {
        if (!s.tab) return false;
        return s.inst.?.ents[j].isNull();
    }

    fn names(s: *State) reflect.EntityNames {
        return .{ .ctx = s, .idOf = idOf };
    }

    /// Without an instance a node is stood for by an entity whose index is the node's.
    fn entOf(s: *State, j: usize) Entity {
        if (s.inst) |in| return in.ents[j];
        return .{ .index = @intCast(j), .generation = 0 };
    }

    fn nodeOfEntity(s: *State, e: Entity) ?usize {
        if (s.inst) |in| {
            for (in.ents, 0..) |x, j| if (!x.isNull() and x.eql(e)) return j;
            return null;
        }
        return if (e.index < s.t.nodes.len) e.index else null;
    }

    fn idOf(p: *anyopaque, e: Entity) error{UnsavedReference}!?u32 {
        const s: *State = @ptrCast(@alignCast(p));
        if (e.isNull()) return null;
        if (s.inst) |in| if (!in.world.isAlive(e)) return null;
        const j = s.nodeOfEntity(e) orelse {
            s.diag.print("error: a component of node {d} points at an entity outside the prefab, so the reference cannot be saved", .{s.node});
            return error.UnsavedReference;
        };
        const key = s.t.nodes[j].key;
        if (s.t.tree) {
            if (key.len == 1) return key[0];
        } else if (j == 0) return key[0];
        s.diag.print("error: a component of node {d} points at a node that has no local id in this file", .{s.node});
        return error.UnsavedReference;
    }

    fn isBlock(s: *State, j: usize) bool {
        return if (s.t.tree) s.t.nodes[j].key.len == 1 else j == 0;
    }

    /// The key of node `j` as the base prefab of its block knows it.
    fn relKey(s: *State, j: usize) []const u32 {
        const k = s.t.nodes[j].key;
        return if (s.t.tree) k[1..] else k;
    }

    fn blockOf(s: *State, j: usize) usize {
        if (!s.t.tree) return 0;
        const k = s.t.nodes[j].key[0];
        for (s.t.nodes, 0..) |n, i| if (n.key.len == 1 and n.key[0] == k) return i;
        return 0;
    }

    fn baseOf(s: *State, j: usize) SaveError!?BaseRef {
        const n = &s.t.nodes[j];
        if (n.sources.len < 2) return null;
        const bpath = n.sources[n.sources.len - 2];
        const bt = s.prefabs.get(bpath, s.diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                s.diag.print("error: prefab \"{s}\" cannot be read", .{bpath});
                return error.PrefabNotFound;
            },
        };
        const idx: usize = if (s.isBlock(j)) 0 else bt.findNode(s.relKey(j)) orelse return null;
        return .{ .t = bt, .idx = idx };
    }

    /// The node of this file that node `bi` of base `bt` became, for the block of node `j`.
    fn fromBase(s: *State, j: usize, bt: *const Template, bi: usize) ?usize {
        const block = s.blockOf(j);
        if (bi == 0) return block;
        const bk = bt.nodes[bi].key;
        for (s.t.nodes, 0..) |n, i| {
            if (s.t.tree) {
                if (n.key.len == bk.len + 1 and n.key[0] == s.t.nodes[block].key[0] and std.mem.eql(u32, n.key[1..], bk)) return i;
            } else if (std.mem.eql(u32, n.key, bk)) return i;
        }
        return null;
    }

    /// Bytes of the component of the node in this file, for the writer. Entity fields name the
    /// entities of the instance (or their stand-ins).
    fn curBytes(s: *State, j: usize, i: usize, derived: *const Mask) ?[]const u8 {
        const reg = s.prefabs.reg;
        const n = &s.t.nodes[j];
        if (s.inst) |in| {
            if (derived.has(reg.ids[i])) return null;
            const live = in.world.componentBytes(in.ents[j], reg.ids[i]) orelse return null;
            if (reg.entries[i].sync) |f| f(live, in.world, in.ents[j]);
            return live;
        }
        const tb = n.find(i) orelse return null;
        const b = s.cur_buf[0..tb.len];
        @memcpy(b, tb);
        for (n.fixups) |f| {
            if (f.entry != i) continue;
            @memcpy(b[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&s.entOf(f.target)));
        }
        return b;
    }

    fn baseBytes(s: *State, j: usize, base: ?BaseRef, i: usize) ?[]const u8 {
        const bref = base orelse return null;
        const bn = &bref.t.nodes[bref.idx];
        const tb = bn.find(i) orelse return null;
        const b = s.base_buf[0..tb.len];
        @memcpy(b, tb);
        for (bn.fixups) |f| {
            if (f.entry != i) continue;
            const target: Entity = if (s.fromBase(j, bref.t, f.target)) |x| s.entOf(x) else Entity.null_entity;
            @memcpy(b[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&target));
        }
        return b;
    }

    fn curName(s: *State, j: usize) ?[]const u8 {
        if (s.inst) |in| {
            const nm = in.world.get(comps.Name, in.ents[j]) orelse return null;
            return if (nm.str.len > 0) nm.str else null;
        }
        return s.t.nodes[j].name;
    }

    /// The body of node `j` (name, prefab, `.remove`, `.components`, whichever apply) at `indent`.
    /// Returns false when there is nothing to write.
    fn writeBody(s: *State, o: struct { out: *Writer, j: usize, base: ?BaseRef, indent: []const u8, with_prefab: bool, comps_inline: ?*std.ArrayList(u8) }) SaveError!bool {
        s.node = @intCast(o.j);
        const reg = s.prefabs.reg;
        const n = &s.t.nodes[o.j];
        var any = false;
        if (s.inst != null and s.inst.?.ents[o.j].isNull()) {
            s.diag.print("error: node {d} of the prefab has no entity in the instance", .{o.j});
            return error.MissingNode;
        }
        if (s.curName(o.j)) |nm| {
            const same = if (o.base) |b| (if (b.t.nodes[b.idx].name) |bn| std.mem.eql(u8, bn, nm) else false) else false;
            if (!same) {
                try o.out.print("{s}.name = \"{f}\",\n", .{ o.indent, std.zig.fmtString(nm) });
                any = true;
            }
        }
        if (o.with_prefab and n.sources.len >= 2) {
            try o.out.print("{s}.prefab = \"{f}\",\n", .{ o.indent, std.zig.fmtString(n.sources[n.sources.len - 2]) });
            any = true;
        }
        var derived: Mask = .{};
        if (s.inst) |in| {
            for (reg.entries, 0..) |_, i| {
                if (in.world.hasId(in.ents[o.j], reg.ids[i])) derived.unite(reg.derived_masks[i]);
            }
        }
        // `.remove`: the base has it, this node does not.
        var first = true;
        for (reg.entries, 0..) |*entry, i| {
            const in_base = if (o.base) |b| b.t.nodes[b.idx].hasEntry(i) else false;
            if (!in_base) continue;
            const here = if (s.inst) |in| in.world.hasId(in.ents[o.j], reg.ids[i]) else n.hasEntry(i);
            if (here) continue;
            if (first) try o.out.print("{s}.remove = .{{ ", .{o.indent}) else try o.out.writeAll(", ");
            first = false;
            try o.out.print(".{f}", .{std.zig.fmtId(entry.name)});
        }
        for (n.unread, 0..) |layer, k| {
            if (layer.block.kind != .remove) continue;
            const name = s.unreadName(o.j, k) orelse continue;
            if (first) try o.out.print("{s}.remove = .{{ ", .{o.indent}) else try o.out.writeAll(", ");
            first = false;
            try o.out.print(".{f}", .{std.zig.fmtId(name)});
        }
        if (!first) {
            try o.out.writeAll(" },\n");
            any = true;
        }
        // Components, each on one line.
        var lines: std.Io.Writer.Allocating = .init(s.gpa);
        defer lines.deinit();
        var ind2: std.ArrayList(u8) = .empty;
        defer ind2.deinit(s.gpa);
        try ind2.appendSlice(s.gpa, o.indent);
        try ind2.appendSlice(s.gpa, "    ");
        var wrote = false;
        for (reg.entries, 0..) |*entry, i| {
            if (s.unreadText(o.j, entry.name)) |text| {
                try lines.writer.print("{s}.{f} = {s},\n", .{ ind2.items, std.zig.fmtId(entry.name), text });
                wrote = true;
                continue;
            }
            const cur = s.curBytes(o.j, i, &derived) orelse continue;
            var from_prefab = false;
            var bytes: []const u8 = s.def_buf[0..entry.size];
            if (s.baseBytes(o.j, o.base, i)) |b| {
                bytes = b;
                from_prefab = true;
            } else entry.initDefault(s.def_buf[0..entry.size]);
            if (try entry.write(&lines.writer, s.names(), cur, bytes, from_prefab, ind2.items)) wrote = true;
        }
        for (n.unread, 0..) |layer, k| {
            if (layer.block.kind != .component) continue;
            const name = s.unreadName(o.j, k) orelse continue;
            if (reg.find(name) != null) continue;
            try lines.writer.print("{s}.{f} = {s},\n", .{ ind2.items, std.zig.fmtId(name), layer.block.text });
            wrote = true;
        }
        if (o.comps_inline) |ci| {
            try ci.appendSlice(s.gpa, lines.written());
            return any;
        }
        if (wrote) {
            try o.out.print("{s}.components = .{{\n{s}{s}}},\n", .{ o.indent, lines.written(), o.indent });
            any = true;
        }
        return any;
    }

    /// `.removed_children = .{ 3, .{ 7, 2 } },` for the nodes the block with local id `local` deletes.
    fn writeRemoved(s: *State, w: *Writer, local: u32, indent: []const u8) SaveError!void {
        var first = true;
        for (s.t.removed) |r| {
            if (r.block != local) continue;
            if (first) try w.print("{s}.removed_children = .{{ ", .{indent}) else try w.writeAll(", ");
            first = false;
            if (r.key.len == 1) try w.print("{d}", .{r.key[0]}) else {
                try w.writeAll(".{ ");
                for (r.key, 0..) |k, x| try w.print("{s}{d}", .{ if (x > 0) ", " else "", k });
                try w.writeAll(" }");
            }
        }
        if (!first) try w.writeAll(" },\n");
    }

    fn hasRemoved(s: *State) bool {
        return s.t.removed.len > 0;
    }

    fn writeChildren(s: *State, w: *Writer, block: usize, indent: []const u8) SaveError!void {
        var body: std.Io.Writer.Allocating = .init(s.gpa);
        defer body.deinit();
        var inner: std.ArrayList(u8) = .empty;
        defer inner.deinit(s.gpa);
        try inner.appendSlice(s.gpa, indent);
        try inner.appendSlice(s.gpa, "        ");
        var entry: std.Io.Writer.Allocating = .init(s.gpa);
        defer entry.deinit();
        var wrote_any = false;
        for (s.t.nodes, 0..) |n, j| {
            if (s.isBlock(j)) continue;
            if (s.t.tree and (n.key[0] != s.t.nodes[block].key[0])) continue;
            if (s.gone(j)) continue;
            const base = try s.baseOf(j);
            entry.clearRetainingCapacity();
            if (!try s.writeBody(.{ .out = &entry.writer, .j = j, .base = base, .indent = inner.items, .with_prefab = false, .comps_inline = null })) continue;
            if (!wrote_any) try w.print("{s}.children = .{{\n", .{indent});
            wrote_any = true;
            const rk = s.relKey(j);
            try w.print("{s}    .{{\n{s}.local = ", .{ indent, inner.items });
            if (rk.len == 1) try w.print("{d}", .{rk[0]}) else {
                try w.writeAll(".{ ");
                for (rk, 0..) |k, x| try w.print("{s}{d}", .{ if (x > 0) ", " else "", k });
                try w.writeAll(" }");
            }
            try w.writeAll(",\n");
            try w.writeAll(entry.written());
            try w.print("{s}    }},\n", .{indent});
        }
        if (wrote_any) try w.print("{s}}},\n", .{indent});
    }
};

fn write(o: struct { prefabs: *Prefabs, t: *const Template, inst: ?Instance, tab: bool, w: *Writer, diag: *Diag, unread: ?UnreadEdit = null }) SaveError!void {
    const gpa = o.prefabs.gpa;
    const size = @max(o.prefabs.reg.max_size, 1);
    var st: State = .{
        .prefabs = o.prefabs,
        .gpa = gpa,
        .t = o.t,
        .inst = o.inst,
        .tab = o.tab,
        .unread = o.unread,
        .diag = o.diag,
        .cur_buf = try gpa.alignedAlloc(u8, .@"64", size),
        .base_buf = try gpa.alignedAlloc(u8, .@"64", size),
        .def_buf = try gpa.alignedAlloc(u8, .@"64", size),
    };
    defer gpa.free(st.cur_buf);
    defer gpa.free(st.base_buf);
    defer gpa.free(st.def_buf);

    if (!o.t.tree) {
        const base = try st.baseOf(0);
        var body: std.Io.Writer.Allocating = .init(gpa);
        defer body.deinit();
        // The compact form: components only.
        var lines: std.ArrayList(u8) = .empty;
        defer lines.deinit(gpa);
        var head: std.Io.Writer.Allocating = .init(gpa);
        defer head.deinit();
        const other = try st.writeBody(.{ .out = &head.writer, .j = 0, .base = base, .indent = "    ", .with_prefab = true, .comps_inline = &lines });
        var has_children = false;
        for (o.t.nodes, 0..) |_, j| {
            if (j > 0 and (try st.baseOf(j)) != null) has_children = true;
        }
        var kids: std.Io.Writer.Allocating = .init(gpa);
        defer kids.deinit();
        if (has_children) try st.writeChildren(&kids.writer, 0, "    ");
        if (!other and kids.written().len == 0 and !st.hasRemoved()) {
            if (lines.items.len == 0) return o.w.writeAll(".{ .version = 1, .components = .{} }\n") catch error.WriteFailed;
            lines.clearRetainingCapacity();
            head.clearRetainingCapacity();
            _ = try st.writeBody(.{ .out = &head.writer, .j = 0, .base = base, .indent = "", .with_prefab = true, .comps_inline = &lines });
            try o.w.print(".{{ .version = 1, .components = .{{\n{s}}} }}\n", .{lines.items});
            return;
        }
        try o.w.writeAll(".{\n    .version = 1,\n");
        try o.w.writeAll(head.written());
        if (lines.items.len > 0) try o.w.print("    .components = .{{\n{s}    }},\n", .{lines.items});
        try st.writeRemoved(o.w, o.t.nodes[0].key[0], "    ");
        try o.w.writeAll(kids.written());
        try o.w.writeAll("}\n");
        return;
    }

    try o.w.writeAll(".{\n    .version = 1,\n");
    // The next free id, when it is not simply above the highest id written.
    var highest: u32 = 0;
    for (o.t.nodes, 0..) |n, j| {
        if (st.isBlock(j) and !st.gone(j)) highest = @max(highest, n.key[0]);
    }
    if (o.t.next_local > highest + 1) try o.w.print("    .next_local = {d},\n", .{o.t.next_local});
    try o.w.writeAll("    .entities = .{\n");
    for (o.t.nodes, 0..) |n, j| {
        if (!st.isBlock(j)) continue;
        if (st.gone(j)) continue;
        const base = try st.baseOf(j);
        try o.w.print("        .{{\n            .local = {d},\n", .{n.key[0]});
        _ = try st.writeBody(.{ .out = o.w, .j = j, .base = base, .indent = "            ", .with_prefab = true, .comps_inline = null });
        try st.writeRemoved(o.w, n.key[0], "            ");
        try st.writeChildren(o.w, j, "            ");
        try o.w.writeAll("        },\n");
    }
    try o.w.writeAll("    },\n}\n");
}
