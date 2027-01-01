//! The lists behind fields with the `pick` hint (`reflect.Pick`) and the names of bit sets (`Hint.bits`).
//!
//! The scene core knows the kinds, not the values: the module that owns them registers a function
//! that lists them in the table of the world, in its `install`:
//!
//!     const picks = scene.pick.Table.of(world);
//!     picks.register(.joint, "", listJoints);
//!     picks.register(.clip, "sheet", listSheetClips);
//!
//!     fn listJoints(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
//!         const md = modelOf(req.world, req.entityOf(req.pick.joint.model_of)) orelse return .unknown;
//!         for (md.joints) |j| out.name(j.name);
//!         return .listed;
//!     }
//!
//! The function gets the struct that holds the field and its bytes, so it reads sibling fields of a
//! component and of a struct nested in one (an element of a list) alike. The list is what the runtime
//! accepts: the Inspector notes a value that is not in it.
//!
//! A game names the bits of a mask of its world, for the checkboxes of the fields that carry the group:
//!
//!     scene.pick.Table.of(world).nameBits("light2d", &.{ "world", "player", "ui" });
const ecs = @import("../ecs/ecs.zig");
const own_group = @import("registry.zig").own_group;
const reflect = @import("reflect.zig");
const Registry = @import("registry.zig").Registry;
const std = @import("std");

const Field = reflect.Field;
const Entity = ecs.Entity;

pub const Pick = reflect.Pick;

pub const Choice = struct {
    /// The value the choice writes. The Inspector shows an empty name as None.
    name: []const u8,
    detail: []const u8 = "",
    group: []const u8 = "",
    /// Picking the choice also writes `bytes` over the sibling field `field`, in the same edit. The
    /// bytes are a whole value of the sibling's type without pointers, valid during the call.
    set: ?Set = null,

    pub const Set = struct { field: []const u8, bytes: []const u8 };
};

pub const ChoiceSink = struct {
    ctx: *anyopaque,
    add: *const fn (ctx: *anyopaque, choice: Choice) void,

    pub fn name(s: ChoiceSink, n: []const u8) void {
        s.add(s.ctx, .{ .name = n });
    }

    pub fn put(s: ChoiceSink, choice: Choice) void {
        s.add(s.ctx, choice);
    }
};

/// `listed`: the choices are every value the runtime accepts now. `unknown`: what the list comes
/// from is not there (no model loaded, no render graph), so a value cannot be judged.
pub const Answer = enum { listed, unknown };

pub const Sibling = struct { field: *const Field, bytes: []const u8 };

pub const Request = struct {
    world: *ecs.World,
    reg: *const Registry,
    entity: Entity,
    pick: Pick,
    field: *const Field,
    /// The struct that holds the field, and its bytes: the component, or a struct inside it.
    parent: *const Field,
    bytes: []const u8,

    /// The request for field `path` (dotted names of struct fields) of component `comp` of `e`, as the
    /// Inspector makes it. Null when the entity has no such component, the path names no field or the
    /// field has no `pick` hint.
    pub fn of(reg: *const Registry, world: *ecs.World, e: Entity, comp: []const u8, path: []const u8) ?Request {
        const i = reg.find(comp) orelse return null;
        const bytes = world.componentBytes(e, reg.ids[i]) orelse return null;
        const root = &reg.entries[i].fields;
        const cut = std.mem.findScalarLast(u8, path, '.');
        const parent = reflect.locate(root, if (cut) |d| path[0..d] else "") orelse return null;
        const own = reflect.locate(parent.field, if (cut) |d| path[d + 1 ..] else path) orelse return null;
        const p = own.field.hint.pick orelse return null;
        return .{ .world = world, .reg = reg, .entity = e, .pick = p, .field = own.field, .parent = parent.field, .bytes = bytes[parent.offset..][0..parent.field.size] };
    }

    pub fn sibling(req: *const Request, name: []const u8) ?Sibling {
        if (req.parent.kind != .@"struct") return null;
        for (req.parent.fields) |*f| {
            if (std.mem.eql(u8, f.name, name)) return .{ .field = f, .bytes = req.bytes[f.offset..][0..f.size] };
        }
        return null;
    }

    /// The text of the sibling string field `name`; empty without one.
    pub fn text(req: *const Request, name: []const u8) []const u8 {
        const s = req.sibling(name) orelse return "";
        if (s.field.kind != .string) return "";
        return sliceBytes(s.bytes);
    }

    /// The entity the sibling field `name` holds; the entity of the request for an empty name.
    pub fn entityOf(req: *const Request, name: []const u8) Entity {
        if (name.len == 0) return req.entity;
        const s = req.sibling(name) orelse return Entity.null_entity;
        if (s.field.kind != .entity) return Entity.null_entity;
        return std.mem.bytesToValue(Entity, s.bytes[0..@sizeOf(Entity)]);
    }

    /// The name of the variant the sibling enum field `name` holds; null without one.
    pub fn tagOf(req: *const Request, name: []const u8) ?[]const u8 {
        const s = req.sibling(name) orelse return null;
        if (s.field.kind != .@"enum") return null;
        var v: i64 = 0;
        for (s.bytes[0..@min(s.field.size, 8)], 0..) |byte, i| v |= @as(i64, byte) << @intCast(8 * i);
        for (s.field.values, s.field.names) |value, variant| if (value == v) return variant;
        return null;
    }

    pub fn parentAs(req: *const Request, T: type) ?*const T {
        if (req.parent.size != @sizeOf(T) or !std.mem.eql(u8, req.parent.type_name, comptime reflect.shortTypeName(T))) return null;
        return @ptrCast(@alignCast(req.bytes.ptr));
    }

    /// `unknown` when no module registered the kind, and for a `collision_layer` pick when the game has no
    /// such collider. An `entity_with` pick has no list: see `entityAccepted`.
    pub fn choices(req: *const Request, out: ChoiceSink) Answer {
        const kind: Pick.Kind = req.pick;
        if (kind == .entity_with) return .unknown;
        if (kind == .component) {
            const entries = req.reg.entries;
            for ([_]bool{ true, false }) |own| {
                for (entries, 0..) |first, i| {
                    if (std.mem.eql(u8, first.group, own_group) != own) continue;
                    const seen = for (entries[0..i]) |prev| {
                        if (std.mem.eql(u8, prev.group, first.group)) break true;
                    } else false;
                    if (seen) continue;
                    for (entries[i..]) |en| {
                        if (std.mem.eql(u8, en.group, first.group)) out.put(.{ .name = en.name, .group = en.group });
                    }
                }
            }
            return .listed;
        }
        if (kind == .collision_layer) {
            const want = req.pick.collision_layer;
            const i = req.reg.find(want.collider) orelse return .unknown;
            const layers = req.reg.entries[i].collision_layers;
            if (layers.len == 0) return .unknown;
            if (want.none) out.name("");
            for (layers) |layer| out.name(layer);
            return .listed;
        }
        const set: []const u8 = switch (req.pick) {
            .clip => |c| c.set,
            else => "",
        };
        const t = req.world.resource(Table) orelse return .unknown;
        for (t.slots[0..t.slot_n]) |s| {
            if (s.kind == kind and std.mem.eql(u8, s.set, set)) return s.run(req, out);
        }
        return .unknown;
    }

    /// Whether `value` is in the list of `req`; null while the list is `unknown`.
    pub fn accepts(req: *const Request, value: []const u8) ?bool {
        var f: Finder = .{ .want = value };
        if (req.choices(.{ .ctx = &f, .add = Finder.add }) == .unknown) return null;
        return f.found;
    }

    /// The registry entry an entity must have for the `entity_with` pick of `req`; null when it only
    /// needs some registered component.
    pub fn entityComponent(req: *const Request) ?usize {
        const a = req.pick.entity_with;
        if (a.component.len > 0) return req.reg.find(a.component);
        if (a.named_by.len == 0) return null;
        const t = req.text(a.named_by);
        const dot = std.mem.findScalar(u8, t, '.') orelse t.len;
        return req.reg.find(t[0..dot]);
    }

    pub fn entityAccepted(req: *const Request, candidate: Entity) bool {
        if (candidate.isNull() or !req.world.isAlive(candidate)) return false;
        if (req.entityComponent()) |i| return req.world.hasId(candidate, req.reg.ids[i]);
        for (req.reg.ids[0..req.reg.entries.len]) |id| if (req.world.hasId(candidate, id)) return true;
        return false;
    }
};

/// What the bytes of a slice field (pointer, then length) point at, as bytes of that length. For a
/// string field that is its text. For a slice of larger elements the length is the count of
/// elements, so the caller multiplies by the element size to span them.
pub fn sliceBytes(bytes: []const u8) []const u8 {
    const len = std.mem.readInt(usize, bytes[@sizeOf(usize)..][0..@sizeOf(usize)], .little);
    if (len == 0) return "";
    const ptr: [*]const u8 = @ptrFromInt(std.mem.readInt(usize, bytes[0..@sizeOf(usize)], .little));
    return ptr[0..len];
}

pub const Resolver = *const fn (req: *const Request, out: ChoiceSink) Answer;

pub const BitLister = *const fn (world: *ecs.World, out: ChoiceSink) Answer;

const Slot = struct { kind: Pick.Kind, set: []const u8, run: Resolver };

const Group = struct { name: []const u8, names: []const []const u8 = &.{}, list: ?BitLister = null };

/// The pick lists and the bit names of one world, a resource of it. The modules of the world fill it
/// in their `install`, and `choices` and `bitNames` ask the table of the world they are given.
pub const Table = struct {
    slots: [32]Slot = undefined,
    slot_n: usize = 0,
    groups: [32]Group = undefined,
    group_n: usize = 0,

    /// The table of `w`, made empty the first time.
    pub fn of(w: *ecs.World) *Table {
        if (w.resource(Table)) |t| return t;
        w.insertResource(Table{});
        return w.resource(Table).?;
    }

    /// Makes `run` the list of picks of `kind`. `set` is the clip set it lists (`Pick.Clip.set`) and
    /// empty for the other kinds. Registering a kind and set again replaces the function. `set` must
    /// outlive the world (a literal).
    pub fn register(t: *Table, kind: Pick.Kind, set: []const u8, run: Resolver) void {
        for (t.slots[0..t.slot_n]) |*s| {
            if (s.kind == kind and std.mem.eql(u8, s.set, set)) {
                s.run = run;
                return;
            }
        }
        if (t.slot_n == t.slots.len) @panic("scene: too many pick lists");
        t.slots[t.slot_n] = .{ .kind = kind, .set = set, .run = run };
        t.slot_n += 1;
    }

    fn groupOf(t: *Table, name: []const u8) *Group {
        for (t.groups[0..t.group_n]) |*g| if (std.mem.eql(u8, g.name, name)) return g;
        if (t.group_n == t.groups.len) @panic("scene: too many bit groups");
        t.groups[t.group_n] = .{ .name = name };
        t.group_n += 1;
        return &t.groups[t.group_n - 1];
    }

    /// Names bit 0, 1, ... of the masks of `group` (`Hint.bits`); an empty name leaves a bit with its
    /// number. The slices must outlive the world (literals).
    pub fn nameBits(t: *Table, group: []const u8, names: []const []const u8) void {
        t.groupOf(group).* = .{ .name = group, .names = names };
    }

    /// Makes `list` the names of the bits of `group`, asked every time they are shown: for names that
    /// change while the game runs (the layers of the render graph).
    pub fn registerBits(t: *Table, group: []const u8, list: BitLister) void {
        t.groupOf(group).* = .{ .name = group, .list = list };
    }

    /// The names of the bits of `group` in `world`, bit 0 first. `unknown` when nothing names them.
    pub fn bitNames(world: *ecs.World, group: []const u8, out: ChoiceSink) Answer {
        const t = world.resource(Table) orelse return .unknown;
        for (t.groups[0..t.group_n]) |g| {
            if (!std.mem.eql(u8, g.name, group)) continue;
            if (g.list) |f| return f(world, out);
            for (g.names) |n| out.name(n);
            return .listed;
        }
        return .unknown;
    }
};

const Finder = struct {
    want: []const u8,
    found: bool = false,

    fn add(ctx: *anyopaque, choice: Choice) void {
        const f: *Finder = @ptrCast(@alignCast(ctx));
        if (std.mem.eql(u8, choice.name, f.want)) f.found = true;
    }
};
