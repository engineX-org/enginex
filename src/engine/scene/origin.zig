//! Where the values of an entity made from a prefab come from, for an editor. Nothing is stored per
//! entity: the answers are worked out from the entity's `PrefabLink` / `PrefabChild`, the prefab's
//! layers and the entity's current bytes, with the same rule `save` uses (a value is an override
//! when it differs from the prefab chain's).
//!
//!     const o = try scene.originOf(&world, &prefabs, e, entry_index, "pos.x");
//!     switch (o.kind) {
//!         .inherited => ..., // equals the chain's value; o.prefab / o.depth say which file gave it
//!         .overridden => ..., // differs; o.prefab / o.depth say whose value this entity replaces
//!         .added => ...,      // the chain has no such component (or the entity has no prefab)
//!         .removed => ...,    // the chain has it and the entity does not
//!     }
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const comps = @import("components.zig");
const loader = @import("loader.zig");
const prefab = @import("prefab.zig");
const reflect = @import("reflect.zig");

const Entity = ecs.Entity;
const Template = prefab.Template;
const TemplateNode = prefab.TemplateNode;
const EntrySet = prefab.EntrySet;
const Prefabs = prefab.Prefabs;

pub const OriginKind = enum { inherited, overridden, added, removed };

pub const Origin = struct {
    kind: OriginKind,
    /// How far up the chain the value comes from: 0 is the entity itself (kind `.added`), 1 the
    /// prefab it names, 2 that prefab's base, and so on.
    depth: u16 = 0,
    /// The prefab file at `depth`, or null at depth 0.
    prefab: ?[]const u8 = null,
};

pub const OriginError = error{ NoSuchComponent, UnknownField, PrefabNotFound, OutOfMemory };

/// The prefab node an entity was made from.
pub const NodeRef = struct {
    template: *const Template,
    node: *const TemplateNode,
    /// Index in `template.nodes`; 0 is the root.
    index: u32,
    /// The root entity of the instance (the entity itself for the root).
    root: Entity,
};

/// The node of its prefab that `e` is, or null when `e` was not made from a prefab.
pub fn nodeOf(world: *ecs.World, prefabs: *Prefabs, e: Entity) OriginError!?NodeRef {
    var root = e;
    var index: u32 = 0;
    if (world.get(comps.PrefabChild, e)) |pc| {
        root = pc.root;
        index = pc.node;
    }
    const link = world.get(comps.PrefabLink, root) orelse return null;
    var diag: reflect.Diag = .{};
    const t = prefabs.get(link.path, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.PrefabNotFound,
    };
    if (index >= t.nodes.len) return error.PrefabNotFound;
    return .{ .template = t, .node = &t.nodes[index], .index = index, .root = root };
}

/// The prefab files that shaped the entity's node, base first (the last one is the prefab the
/// instance names). Empty without a prefab. Owned by `prefabs`.
pub fn chainOf(world: *ecs.World, prefabs: *Prefabs, e: Entity) OriginError![]const []const u8 {
    const nr = (try nodeOf(world, prefabs, e)) orelse return &.{};
    return nr.node.sources;
}

/// The components the prefab chain gives the entity's node and the entity does not have.
pub fn removedOf(world: *ecs.World, prefabs: *Prefabs, e: Entity) OriginError!EntrySet {
    var out: EntrySet = .{};
    const nr = (try nodeOf(world, prefabs, e)) orelse return out;
    const reg = prefabs.reg;
    for (0..reg.entries.len) |i| {
        if (nr.node.hasEntry(i) and !world.hasId(e, reg.ids[i])) out.set(i);
    }
    return out;
}

/// Where the value of `field_path` of component `entry` (a registry index) of entity `e` comes from.
/// `field_path` is dotted struct field names (`"pos"`, `"inner.x"`) or empty for the whole component;
/// see `reflect.eqlPath` for how deep it goes. The answer is a function of the entity's bytes, so it
/// is as current as the world.
pub fn originOf(world: *ecs.World, prefabs: *Prefabs, e: Entity, entry: usize, field_path: []const u8) OriginError!Origin {
    const reg = prefabs.reg;
    const en = &reg.entries[entry];
    const bytes = world.componentBytes(e, reg.ids[entry]);
    const nr = try nodeOf(world, prefabs, e);

    if (nr == null or !nr.?.node.hasEntry(entry)) {
        const b = bytes orelse return error.NoSuchComponent;
        if (en.eqlField(b, b, field_path) == null) return error.UnknownField;
        return .{ .kind = .added };
    }
    const node = nr.?.node;
    const final = node.find(entry).?;
    if (en.eqlField(final, final, field_path) == null) return error.UnknownField;

    // The layer whose value the final one is: the last layer that changed the field.
    var from: ?prefab.Layer = null;
    var prev: ?prefab.Layer = null;
    for (node.layers) |l| {
        if (l.entry != entry) continue;
        if (from == null or !(en.eqlField(l.data, prev.?.data, field_path).?)) from = l;
        prev = l;
    }
    const src = from.?;
    const depth: u16 = @intCast(node.sources.len - src.source);
    const prefab_path = node.sources[src.source];

    const b = bytes orelse return .{ .kind = .removed, .depth = depth, .prefab = prefab_path };
    var base = final;
    var patched: ?[]u8 = null;
    defer if (patched) |p| prefabs.gpa.free(p);
    if (node.hasFixup(entry)) {
        const buf = try prefabs.gpa.alloc(u8, final.len);
        patched = buf;
        @memcpy(buf, final);
        const ents = try prefabs.gpa.alloc(Entity, nr.?.template.nodes.len);
        defer prefabs.gpa.free(ents);
        @memset(ents, Entity.null_entity);
        ents[0] = nr.?.root;
        var q = world.query(.{comps.PrefabChild}).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(comps.PrefabChild)) |ce, pc| {
                if (pc.root.eql(nr.?.root) and pc.node < ents.len) ents[pc.node] = ce;
            }
        }
        for (node.fixups) |f| {
            if (f.entry == entry) @memcpy(buf[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&ents[f.target]));
        }
        base = buf;
    }
    const same = en.eqlField(b, base, field_path).?;
    return .{ .kind = if (same) .inherited else .overridden, .depth = depth, .prefab = prefab_path };
}
