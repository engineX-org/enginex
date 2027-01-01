//! The list of component types a game can load and save, and the code generated for each.
//!
//!     const reg = scene.Registry.init(.{ Transform2D, Body2D, Enemy, Sprite });
//!
//! The order is the order components are written in. A component type must be a struct whose fields
//! `reflect.zig` can handle; a field of another type must be named in the struct's `scene_skip`.
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const profile = @import("../profile.zig");
const reflect = @import("reflect.zig");
const std = @import("std");

pub const Field = reflect.Field;
pub const max_types = 128;
pub const max_derives = 8;

pub const DeriveInfo = struct {
    componentId: *const fn () u16,
    /// Puts the default value (or zeros, when a field has no default) into the component's bytes.
    initDefault: *const fn ([]u8) void,
};

/// One line a component adds under its fields in the Inspector: `ok` false draws it as a problem.
pub const Note = struct {
    ok: bool = true,
    len: u8 = 0,
    text: [159]u8 = undefined,

    pub fn message(n: *const Note) []const u8 {
        return n.text[0..n.len];
    }
};

/// The lines of `sceneNotes` of one component. Fixed size; lines past the end are dropped.
pub const Notes = struct {
    rows: [32]Note = undefined,
    len: usize = 0,

    pub fn all(n: *const Notes) []const Note {
        return n.rows[0..n.len];
    }

    pub fn info(n: *Notes, comptime fmt: []const u8, args: anytype) void {
        _ = n.next(fmt, args);
    }

    pub fn problem(n: *Notes, comptime fmt: []const u8, args: anytype) void {
        if (n.next(fmt, args)) |row| row.ok = false;
    }

    fn next(n: *Notes, comptime fmt: []const u8, args: anytype) ?*Note {
        if (n.len == n.rows.len) return null;
        const row = &n.rows[n.len];
        const s = std.mem.print(&row.text, fmt, args) catch row.text[0..row.text.len];
        row.ok = true;
        row.len = @intCast(s.len);
        n.len += 1;
        return row;
    }
};

/// The `Entry.group` of a type that sets no `scene_group`.
pub const own_group = "Game";
/// What a component needs from the game before it does anything, from its `scene_needs`.
pub const Needs = struct {
    /// True when the install call the component needs has run on the world. Null when it needs none.
    installed: ?*const fn (world: *ecs.World) bool = null,
    /// The call to name when `installed` says false, such as `anim.install`.
    call: []const u8 = "",
    /// Names of components the game must register for this one to work.
    partners: []const []const u8 = &.{},
};

/// What the engine knows about one registered type. All function pointers are generated.
pub const Entry = struct {
    name: []const u8,
    type_name: []const u8,
    size: u32,
    alignment: u32,
    /// True when no field lacks a default, so `T{}` is a whole value.
    complete_default: bool,
    /// The inspector description: a struct whose `fields` are the component's fields.
    fields: Field,
    /// Components the loader, `World.spawn` and `World.add` add next to this one (`reflect.derivesOf`, the closure
    /// of `scene_derives`); they are not saved.
    derives: []const DeriveInfo,
    /// `scene_dims` of the type: the profiles whose editor offers it in Add component.
    dims: profile.Dims,
    /// `scene_group` of the type: the heading of its list in Add component. A type without one is the game's own and is in `own_group`.
    group: []const u8,
    /// The tags of the `LayerType` of a collider type, the enum the game makes it with, in the order of the enum.
    /// Empty for every other type.
    collision_layers: []const []const u8,
    needs: Needs,

    componentId: *const fn () u16,
    initDefault: *const fn ([]u8) void,
    read: *const fn (ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8, into: reflect.ReadInto) reflect.ReadError!void,
    /// Writes `.Name = .{ ... },` when the value differs from `base`; returns whether it wrote.
    // zlinter-disable-next-line max_positional_args - the entry table holds this function by pointer, so both signatures stay the same
    write: *const fn (w: *std.Io.Writer, names: reflect.EntityNames, cur: []const u8, base: []const u8, base_is_prefab: bool, indent: []const u8) reflect.WriteError!bool,
    eql: *const fn (a: []const u8, b: []const u8) bool,
    /// Compares one field (see `reflect.eqlPath`); null when `path` names no field.
    eqlField: *const fn (a: []const u8, b: []const u8, path: []const u8) ?bool,
    noteSpawned: *const fn (world: *ecs.World, e: ecs.Entity) void,
    /// For a component with `scene_runtime` fields (`reflect.zig`), else null. `toFile` makes the `_deg` fields
    /// agree with the runtime fields, as a save sees them; `fromFile` sets the runtime fields from the `_deg`
    /// fields, after the editor changed one. Both take the component's bytes.
    toFile: ?*const fn (bytes: []u8) void,
    fromFile: ?*const fn (bytes: []u8) void,
    /// From `pub fn sceneSync(self: *T, world: *ecs.World, e: ecs.Entity) void`: brings the fields the file holds
    /// up to date with state the world keeps for the component of `e`. `scene.save`, and the editor before it
    /// copies a component, call it on the live component. Null without it.
    sync: ?*const fn (bytes: []u8, world: *ecs.World, e: ecs.Entity) void,
    /// From `pub fn sceneNotes(self: *const T, world: *ecs.World, e: ecs.Entity, out: *Notes) void`: lines the
    /// Inspector shows under the component's fields, from state the fields do not hold. Null without it.
    notes: ?*const fn (world: *ecs.World, e: ecs.Entity, out: *Notes) void,
    add: *const fn (world: *ecs.World, e: ecs.Entity) void,
    remove: *const fn (world: *ecs.World, e: ecs.Entity) void,
};

pub fn nameOf(T: type) []const u8 {
    return if (@hasDecl(T, "scene_name")) T.scene_name else reflect.shortTypeName(T);
}

fn Thunks(T: type) type {
    return struct {
        fn id() u16 {
            return ecs.componentId(T);
        }
        fn initDefault(bytes: []u8) void {
            if (@sizeOf(T) == 0) return;
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            p.* = reflect.zeroed(T);
            reflect.applyDefaults(T, p);
        }
        fn read(ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8, into: reflect.ReadInto) reflect.ReadError!void {
            if (@sizeOf(T) == 0) {
                // A tag: `.{}` is the only value.
                switch (node.get(ctx.doc.zoir)) {
                    .empty_literal => return,
                    else => return ctx.fail(ctx.doc.loc(node), "{s} has no fields; write .{{}}", .{comptime nameOf(T)}),
                }
            }
            const p: *T = @ptrCast(@alignCast(bytes.ptr));
            try reflect.readValue(T, .{ .ctx = ctx, .node = node, .out = p, .into = into });
        }
        // zlinter-disable-next-line max_positional_args - the entry table holds this function by pointer, so its signature stays the one of the table
        fn write(w: *std.Io.Writer, names: reflect.EntityNames, cur: []const u8, base: []const u8, base_is_prefab: bool, indent: []const u8) reflect.WriteError!bool {
            if (@sizeOf(T) == 0) {
                if (base_is_prefab) return false;
                try w.print("{s}.{f} = .{{}},\n", .{ indent, std.zig.fmtId(comptime nameOf(T)) });
                return true;
            }
            const v: *const T = @ptrCast(@alignCast(cur.ptr));
            const b: *const T = @ptrCast(@alignCast(base.ptr));
            if (base_is_prefab and reflect.eql(T, v, b)) return false;
            try w.print("{s}.{f} = ", .{ indent, std.zig.fmtId(comptime nameOf(T)) });
            try reflect.writeStruct(T, .{ .w = w, .names = names, .v = v, .base = b, .meaningful = base_is_prefab });
            try w.writeAll(",\n");
            return true;
        }
        fn eql(a: []const u8, b: []const u8) bool {
            if (@sizeOf(T) == 0) return true;
            return reflect.eql(T, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)));
        }
        fn eqlField(a: []const u8, b: []const u8, path: []const u8) ?bool {
            if (@sizeOf(T) == 0) return path.len == 0;
            return reflect.eqlPath(T, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)), path);
        }
        fn toFile(bytes: []u8) void {
            reflect.toFile(T, @ptrCast(@alignCast(bytes.ptr)));
        }
        fn fromFile(bytes: []u8) void {
            reflect.fromFile(T, @ptrCast(@alignCast(bytes.ptr)));
        }
        fn sync(bytes: []u8, world: *ecs.World, e: ecs.Entity) void {
            T.sceneSync(@ptrCast(@alignCast(bytes.ptr)), world, e);
        }
        fn notes(world: *ecs.World, e: ecs.Entity, out: *Notes) void {
            const v = world.get(T, e) orelse return;
            T.sceneNotes(v, world, e, out);
        }
        fn noteSpawned(world: *ecs.World, e: ecs.Entity) void {
            world.noteSpawned(T, e);
        }
        fn add(world: *ecs.World, e: ecs.Entity) void {
            var v = reflect.zeroed(T);
            if (@sizeOf(T) > 0) reflect.applyDefaults(T, &v);
            _ = world.addBytes(e, ecs.componentId(T), std.mem.asBytes(&v));
            noteSpawned(world, e);
        }
        fn remove(world: *ecs.World, e: ecs.Entity) void {
            world.removeId(e, ecs.componentId(T));
        }
    };
}

fn deriveList(T: type) []const DeriveInfo {
    comptime {
        const All = reflect.derivesOf(T);
        if (All.len > max_derives) @compileError("scene: " ++ @typeName(T) ++ " derives more than " ++ std.fmt.comptimePrint("{d}", .{max_derives}) ++ " types, counting what they derive");
        var out: [All.len]DeriveInfo = undefined;
        for (All, 0..) |D, i| out[i] = .{ .componentId = Thunks(D).id, .initDefault = Thunks(D).initDefault };
        const fin = out;
        return &fin;
    }
}

fn needsOf(T: type) Needs {
    comptime {
        if (!@hasDecl(T, "scene_needs")) return .{};
        const d = T.scene_needs;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a comptime `if`, so it reads the TitleCase type name as a constant
        const Key = if (@hasField(@TypeOf(d), "install")) d.install else void;
        const partners: []const []const u8 = if (@hasField(@TypeOf(d), "partners")) &d.partners else &.{};
        if (Key != void and !@hasField(@TypeOf(d), "call")) @compileError("scene: " ++ @typeName(T) ++ ".scene_needs has `install` and needs a `call`, the name of the call to show");
        const S = struct {
            fn installed(world: *ecs.World) bool {
                return world.installed(Key);
            }
        };
        return .{
            .installed = if (Key != void) S.installed else null,
            .call = if (@hasField(@TypeOf(d), "call")) d.call else "",
            .partners = partners,
        };
    }
}

fn makeEntry(T: type) Entry {
    comptime {
        @setEvalBranchQuota(100_000);
        if (@typeInfo(T) != .@"struct") @compileError("scene: component " ++ @typeName(T) ++ " must be a struct");
        reflect.validate(T, reflect.shortTypeName(T));
        const th = Thunks(T);
        var fields = reflect.describe(T, nameOf(T), .{});
        fields.name = nameOf(T);
        return .{
            .name = nameOf(T),
            .type_name = @typeName(T),
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .complete_default = reflect.allDefaults(T),
            .fields = fields,
            .derives = deriveList(T),
            .dims = if (@hasDecl(T, "scene_dims")) T.scene_dims else .any,
            .group = if (@hasDecl(T, "scene_group")) T.scene_group else own_group,
            .collision_layers = if (@hasDecl(T, "LayerType")) @typeInfo(T.LayerType).@"enum".field_names else &.{},
            .needs = needsOf(T),
            .componentId = th.id,
            .initDefault = th.initDefault,
            .read = th.read,
            .write = th.write,
            .eql = th.eql,
            .eqlField = th.eqlField,
            .noteSpawned = th.noteSpawned,
            .toFile = if (reflect.hasRuntime(T)) th.toFile else null,
            .fromFile = if (reflect.hasRuntime(T)) th.fromFile else null,
            .sync = if (@hasDecl(T, "sceneSync")) th.sync else null,
            .notes = if (@hasDecl(T, "sceneNotes")) th.notes else null,
            .add = th.add,
            .remove = th.remove,
        };
    }
}

pub const Registry = struct {
    entries: []const Entry,
    /// ECS component id of each entry.
    ids: [max_types]u16 = undefined,
    /// Entry plus its derived components, as a mask: what an entity with this component carries.
    masks: [max_types]ecs.Mask = undefined,
    /// Derived component ids of each entry.
    derive_ids: [max_types][max_derives]u16 = undefined,
    /// Entries a component derives, as a mask, for `save` to skip them.
    derived_masks: [max_types]ecs.Mask = undefined,
    findFn: *const fn ([]const u8) ?u16,
    deriveFns: []const *const fn (world: *ecs.World, ents: []const ecs.Entity) void,
    /// The largest component, for scratch buffers.
    max_size: usize,
    id_scene_id: u16,
    id_name: u16,
    id_link: u16,

    /// Registers `listed`, a tuple of component types, and after them the components of
    /// `components.all` that `listed` leaves out, so every registry reads and writes those. Call once at
    /// startup, after the world's types exist (ids are assigned on first use).
    pub fn init(comptime listed: anytype) Registry {
        const types = comptime blk: {
            var All: []const type = &.{};
            for (listed) |T| All = All ++ .{T};
            next: for (comps.all) |T| {
                for (listed) |L| if (L == T) continue :next;
                All = All ++ .{T};
            }
            break :blk All;
        };
        const n = types.len;
        if (n > max_types) @compileError("scene: too many component types");
        const table = comptime blk: {
            @setEvalBranchQuota(100_000);
            var es: [n]Entry = undefined;
            for (types, 0..) |T, i| {
                es[i] = makeEntry(T);
                for (es[0..i]) |prev| {
                    if (std.mem.eql(u8, prev.name, es[i].name)) {
                        @compileError("scene: two component types are called " ++ prev.name ++ "; give one a `scene_name`");
                    }
                }
            }
            const fin = es;
            break :blk fin;
        };
        const lookup = comptime blk: {
            var kvs: [n]struct { []const u8, u16 } = undefined;
            for (table, 0..) |e, i| kvs[i] = .{ e.name, @intCast(i) };
            break :blk std.StaticStringMap(u16).initComptime(kvs);
        };
        const Finder = struct {
            fn find(name: []const u8) ?u16 {
                return lookup.get(name);
            }
        };
        const derive_fns = comptime blk: {
            var Seen: []const type = &.{};
            var fns: []const *const fn (world: *ecs.World, ents: []const ecs.Entity) void = &.{};
            for (types) |T| {
                next: for (@as([]const type, &.{T}) ++ reflect.derivesOf(T)) |U| {
                    if (!@hasDecl(U, "sceneDerive")) continue;
                    for (Seen) |X| if (X == U) continue :next;
                    Seen = Seen ++ .{U};
                    fns = fns ++ .{&U.sceneDerive};
                }
            }
            const fin = fns;
            break :blk fin;
        };
        var r: Registry = .{
            .entries = &table,
            .findFn = Finder.find,
            .deriveFns = derive_fns,
            .max_size = comptime blk: {
                var mx: usize = 0;
                for (types) |T| mx = @max(mx, @sizeOf(T));
                break :blk mx;
            },
            .id_scene_id = ecs.componentId(comps.SceneId),
            .id_name = ecs.componentId(comps.Name),
            .id_link = ecs.componentId(comps.PrefabLink),
        };
        for (table, 0..) |e, i| {
            r.ids[i] = e.componentId();
            r.masks[i] = .{};
            r.masks[i].set(r.ids[i]);
            r.derived_masks[i] = .{};
            for (e.derives, 0..) |d, j| {
                const did = d.componentId();
                r.derive_ids[i][j] = did;
                r.masks[i].set(did);
                r.derived_masks[i].set(did);
            }
        }
        return r;
    }

    /// The id of `PrefabChild`. Taken on first use, so a game that has no prefab trees keeps the
    /// component ids it had.
    pub fn idChild(r: *const Registry) u16 {
        _ = r;
        return ecs.componentId(comps.PrefabChild);
    }

    /// Runs `sceneDerive` of every registered type and of every type they derive, once each, on the entities a load
    /// or an instance made, once their entity references point at entities.
    pub fn derive(r: *const Registry, world: *ecs.World, made: []const ecs.Entity) void {
        for (r.deriveFns) |f| f(world, made);
    }

    pub fn count(r: *const Registry) usize {
        return r.entries.len;
    }

    pub fn find(r: *const Registry, name: []const u8) ?usize {
        return if (r.findFn(name)) |i| i else null;
    }

    /// Index of component type `T` in the registry, or null.
    pub fn indexOf(r: *const Registry, T: type) ?usize {
        const id = ecs.componentId(T);
        for (r.ids[0..r.entries.len], 0..) |x, i| if (x == id) return i;
        return null;
    }
};
