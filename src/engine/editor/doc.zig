//! The scene document: what the editor changes, and every command that changes it. Nothing here
//! draws or knows ImGui, so a test (or a script) drives the same calls the panels do.
//!
//! The document is the game's live world. Edits write component bytes in place; commands record
//! them for undo:
//!
//!   * a field edit keeps the entity's scene id, the component and its bytes before and after. A
//!     drag of a widget is one command: while the edit is open, later changes replace `new`.
//!   * a structural change (create, duplicate, delete, instantiate a prefab, add or remove a
//!     component) keeps the whole scene as text before and after. Undo and redo hand the text to
//!     the game, which tears its scene down and builds it again, so entity references, prefab
//!     trees and everything the game derives are right by construction. Scene files are small.
//!   * a rename keeps the old and new name.
//!
//! Bytes in commands own their strings (`detach`) and name entities by scene id, so a command
//! stays valid after the world was rebuilt: undo works across Play and Stop.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const m = @import("../math.zig");
const fileio = @import("../fileio.zig");
const fields = @import("fields.zig");
const console = @import("console.zig");
const host_mod = @import("host.zig");
const sokol_time = @import("sokol").time;

const Allocator = std.mem.Allocator;
const Entity = ecs.Entity;
const Host = host_mod.Host;

pub const Mode = enum { edit, playing, paused };

pub const Error = error{
    NotInEditMode,
    NoSuchEntity,
    NoSuchComponent,
    NoSuchField,
    WrongValueSize,
    HasComponent,
    LacksComponent,
    IsDerived,
    IsTreeChild,
    NoPrefab,
    NothingToRevert,
    SaveFailed,
    OutOfMemory,
    SceneError,
};

pub const Options = struct {
    /// The scene file, relative to the game's source (`"scenes/chapter1.zon"`).
    scene_path: []const u8,
    /// Where `save` writes it: `<source_dir>/<scene_path>`. Debug builds read from the same place.
    source_dir: []const u8,
    /// Components (by name) a new empty entity starts with, when the game registered them.
    new_entity_components: []const []const u8 = &.{"Transform2D"},
};

const Bytes = []align(16) u8;

const FieldCmd = struct { sid: u32, entry: u16, old: Bytes, new: Bytes };
const NameCmd = struct { sid: u32, old: ?[]const u8, new: ?[]const u8 };
const SnapCmd = struct { before: []u8, after: []u8, sel_before: ?u32, sel_after: ?u32 };

pub const Command = struct {
    label: []const u8,
    data: union(enum) { field: FieldCmd, name: NameCmd, snap: SnapCmd },
};

const max_history = 300;

pub const Doc = struct {
    gpa: Allocator,
    /// Strings and slices that edits put into components, and the names of commands. Lives as long
    /// as the document.
    pool: std.heap.ArenaAllocator,
    host: Host,
    reg: *const scene.Registry,
    opts: Options,

    undo_stack: std.ArrayList(Command) = .empty,
    redo_stack: std.ArrayList(Command) = .empty,
    /// The field edit in progress (a drag or typing): later changes of the same component merge in.
    open: ?Command = null,
    rebuild_pending: bool = false,

    selected: ?u32 = null,
    mode: Mode = .edit,
    /// The scene as it was when Play was pressed; Stop builds it again.
    snapshot: ?[]u8 = null,
    dirty: bool = false,
    /// How long the game took to rebuild itself the last time, in ms.
    last_reload_ms: f64 = 0,

    pub fn init(gpa: Allocator, host: Host, opts: Options) Doc {
        return .{
            .gpa = gpa,
            .pool = .init(gpa),
            .host = host,
            .reg = host.scene(host.ctx).prefabs.reg,
            .opts = opts,
        };
    }

    pub fn deinit(d: *Doc) void {
        d.clearStack(&d.undo_stack);
        d.clearStack(&d.redo_stack);
        d.undo_stack.deinit(d.gpa);
        d.redo_stack.deinit(d.gpa);
        if (d.open) |*c| d.freeCommand(c);
        if (d.snapshot) |s| d.gpa.free(s);
        d.pool.deinit();
    }

    // ------------------------------------------------------------------ access

    pub fn world(d: *const Doc) *ecs.World {
        return d.host.world(d.host.ctx);
    }

    pub fn refs(d: *const Doc) host_mod.SceneRefs {
        return d.host.scene(d.host.ctx);
    }

    pub fn entity(d: *const Doc, sid: u32) ?Entity {
        const e = d.refs().loaded.find(sid) orelse return null;
        return if (d.world().isAlive(e)) e else null;
    }

    pub fn sidOf(d: *const Doc, e: Entity) ?u32 {
        const s = d.world().get(scene.SceneId, e) orelse return null;
        return s.id;
    }

    pub fn entryIndex(d: *const Doc, comp: []const u8) ?usize {
        return d.reg.find(comp);
    }

    pub fn selectedEntity(d: *const Doc) ?Entity {
        return if (d.selected) |s| d.entity(s) else null;
    }

    pub fn select(d: *Doc, sid: ?u32) void {
        d.selected = sid;
    }

    pub fn editable(d: *const Doc) bool {
        return d.mode == .edit;
    }

    pub fn canUndo(d: *const Doc) bool {
        return d.mode == .edit and (d.open != null or d.undo_stack.items.len > 0);
    }

    pub fn canRedo(d: *const Doc) bool {
        return d.mode == .edit and d.redo_stack.items.len > 0;
    }

    pub fn undoLabel(d: *const Doc) ?[]const u8 {
        if (d.open) |c| return c.label;
        if (d.undo_stack.items.len == 0) return null;
        return d.undo_stack.items[d.undo_stack.items.len - 1].label;
    }

    pub fn redoLabel(d: *const Doc) ?[]const u8 {
        if (d.redo_stack.items.len == 0) return null;
        return d.redo_stack.items[d.redo_stack.items.len - 1].label;
    }

    /// True while the entity's component `entry` comes from another component's `scene_derives`:
    /// the game fills it in, the file does not hold it.
    pub fn isDerived(d: *const Doc, e: Entity, entry: usize) bool {
        const w = d.world();
        for (d.reg.entries, 0..) |_, i| {
            if (i == entry) continue;
            if (w.hasId(e, d.reg.ids[i]) and d.reg.derived_masks[i].has(d.reg.ids[entry])) return true;
        }
        return false;
    }

    /// The scene as text, the way `save` writes the file.
    pub fn sceneBytes(d: *Doc) Error![]u8 {
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        errdefer out.deinit();
        var diag: scene.Diag = .{};
        const r = d.refs();
        scene.save(d.world(), r.prefabs, &out.writer, .{ .diag = &diag }) catch |err| {
            console.err("cannot write the scene: {s}", .{@errorName(err)});
            console.lines(.err, diag.message());
            return error.SceneError;
        };
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    // ------------------------------------------------------------------ field edits

    /// A copy of the bytes of component `entry` of `e` as they are now, for `commit`.
    pub fn takeBefore(d: *Doc, e: Entity, entry: usize) Error!Bytes {
        const b = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const copy = try d.gpa.alignedAlloc(u8, .@"16", b.len);
        @memcpy(copy, b);
        return copy;
    }

    pub fn freeBytes(d: *Doc, b: Bytes) void {
        d.gpa.free(b);
    }

    /// Records that the live bytes of component `entry` of entity `sid` changed from `before`. With
    /// `merge` the change joins the edit in progress when it is the same component; otherwise it
    /// starts a new one. Calls the game's `finalize`. The caller keeps `before`.
    pub fn commit(d: *Doc, sid: u32, entry: usize, before: []const u8, merge: bool, label: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const now = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const en = &d.reg.entries[entry];
        if (en.size > 0 and en.eql(before, now)) return;
        const joins = merge and if (d.open) |c| c.data == .field and c.data.field.sid == sid and c.data.field.entry == entry else false;
        if (!joins) try d.closeEdit();
        const new = try d.snapshotBytes(entry, now);
        if (joins) {
            d.gpa.free(d.open.?.data.field.new);
            d.open.?.data.field.new = new;
        } else {
            errdefer d.gpa.free(new);
            const old = try d.dupeBytes(entry, before);
            d.open = .{ .label = try d.pool.allocator().dupe(u8, label), .data = .{ .field = .{ .sid = sid, .entry = @intCast(entry), .old = old, .new = new } } };
        }
        d.dirty = true;
        if (d.host.finalize) |f| {
            if (f(d.host.ctx, e) == .scene) d.rebuild_pending = true;
        }
    }

    /// Ends the edit in progress: it becomes one undo step, and a rebuild the edit asked for runs.
    pub fn closeEdit(d: *Doc) Error!void {
        if (d.open) |c| {
            d.open = null;
            try d.pushUndo(c);
        }
        if (d.rebuild_pending) {
            d.rebuild_pending = false;
            try d.rebuild();
        }
    }

    fn dupeBytes(d: *Doc, entry: usize, b: []const u8) Error!Bytes {
        const copy = try d.gpa.alignedAlloc(u8, .@"16", b.len);
        errdefer d.gpa.free(copy);
        @memcpy(copy, b);
        if (!fields.detach(&d.reg.entries[entry].fields, copy, d.pool.allocator())) return error.OutOfMemory;
        fields.mapEntities(&d.reg.entries[entry].fields, copy, d, encodeRef);
        return copy;
    }

    /// Like `dupeBytes` for the live bytes `b`.
    fn snapshotBytes(d: *Doc, entry: usize, b: []const u8) Error!Bytes {
        return d.dupeBytes(entry, b);
    }

    fn encodeRef(d: *Doc, e: Entity) Entity {
        if (e.isNull() or !d.world().isAlive(e)) return Entity.fromBits(0);
        const sid = d.sidOf(e) orelse return Entity.fromBits(0);
        return Entity.fromBits(@intCast(sid + 1));
    }

    fn decodeRef(d: *Doc, e: Entity) Entity {
        const bits = e.toBits();
        if (bits == 0) return Entity.null_entity;
        return d.entity(@intCast(bits - 1)) orelse Entity.null_entity;
    }

    /// Sets `path` (dotted field names, "" for the whole component) of component `comp` of entity
    /// `sid` to `value`: a number, bool, enum, `Vec2`, `Color`, `Rect` or struct of the field's exact
    /// size, or a string for a string field. One undo step.
    pub fn setField(d: *Doc, sid: u32, comp: []const u8, path: []const u8, value: anytype) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        const T = @TypeOf(value);
        const is_text = comptime (@typeInfo(T) == .pointer);
        if (is_text) {
            if (loc.field.kind != .string) return error.WrongValueSize;
            const dup = try d.pool.allocator().dupe(u8, value);
            fields.setSlice(live[loc.offset..][0..loc.field.size], dup.ptr, dup.len);
        } else {
            if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
            @memcpy(live[loc.offset..][0..loc.field.size], std.mem.asBytes(&value));
        }
        try d.commit(sid, entry, before, false, "Edit");
        try d.closeEdit();
    }

    /// Reads `path` of component `comp` of entity `sid` as `T`.
    pub fn getField(d: *Doc, comptime T: type, sid: u32, comp: []const u8, path: []const u8) Error!T {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
        var out: T = undefined;
        @memcpy(std.mem.asBytes(&out), live[loc.offset..][0..loc.field.size]);
        return out;
    }

    /// Reads a string field.
    pub fn getString(d: *Doc, sid: u32, comp: []const u8, path: []const u8) Error![]const u8 {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        if (loc.field.kind != .string) return error.WrongValueSize;
        const sl = fields.sliceOf(live[loc.offset..][0..loc.field.size]);
        return sl.ptr[0..sl.len];
    }

    /// Moves the entity's `Transform2D.pos` (a drag; `merge` joins the edit in progress).
    pub fn setPos(d: *Doc, sid: u32, pos: m.Vec2, merge: bool) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex("Transform2D") orelse return error.NoSuchComponent;
        if (d.isDerived(e, entry)) return error.IsDerived;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, "pos") orelse return error.NoSuchField;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        @memcpy(live[loc.offset..][0..8], std.mem.asBytes(&pos));
        try d.commit(sid, entry, before, merge, "Move");
    }


    fn reloadTimed(d: *Doc, bytes: []const u8) void {
        const t0 = sokol_time.now();
        d.host.reload(d.host.ctx, bytes);
        d.last_reload_ms = sokol_time.ms(sokol_time.since(t0));
        console.info("scene rebuilt in {d:.1} ms", .{d.last_reload_ms});
    }

    /// Rebuilds the game's scene from the scene as it is now: derived state follows the edits.
    pub fn rebuild(d: *Doc) Error!void {
        const bytes = try d.sceneBytes();
        defer d.gpa.free(bytes);
        d.reloadTimed(bytes);
    }

    // ------------------------------------------------------------------ structural edits

    /// Wraps a change of the world: the scene before, `body`, the scene after built again. One undo step.
    fn structural(d: *Doc, label: []const u8, ctx: anytype, comptime body: fn (@TypeOf(ctx), *Doc) Error!?u32) Error!?u32 {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const before = try d.sceneBytes();
        errdefer d.gpa.free(before);
        const sel_before = d.selected;
        const sel_after = body(ctx, d) catch |err| {
            // The world may be half changed: build it again from what it was.
            d.reloadTimed(before);
            return err;
        };
        const after = try d.sceneBytes();
        errdefer d.gpa.free(after);
        d.reloadTimed(after);
        d.selected = sel_after;
        try d.pushUndo(.{ .label = try d.pool.allocator().dupe(u8, label), .data = .{ .snap = .{ .before = before, .after = after, .sel_before = sel_before, .sel_after = sel_after } } });
        d.dirty = true;
        return sel_after;
    }

    /// A new entity with a scene id, a name and the components of `Options.new_entity_components`.
    pub fn createEntity(d: *Doc, name: []const u8) Error!u32 {
        const r = (try d.structural("Create entity", name, struct {
            fn run(nm: []const u8, dd: *Doc) Error!?u32 {
                const loaded = dd.refs().loaded;
                const sid = loaded.next_id;
                loaded.next_id += 1;
                const w = dd.world();
                const e = w.spawn(.{scene.SceneId{ .id = sid }});
                for (dd.opts.new_entity_components) |cn| {
                    if (dd.entryIndex(cn)) |i| dd.reg.entries[i].add(w, e);
                }
                if (nm.len > 0) w.add(e, scene.Name{ .str = try dd.pool.allocator().dupe(u8, nm) });
                return sid;
            }
        }.run)).?;
        return r;
    }

    /// Makes an entity of the prefab file at `path`, with the same tree and overrides of nothing.
    pub fn instantiatePrefab(d: *Doc, path: []const u8, at: ?m.Vec2) Error!u32 {
        const Ctx = struct { path: []const u8, at: ?m.Vec2 };
        const r = (try d.structural("Add prefab", Ctx{ .path = path, .at = at }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const rf = dd.refs();
                const sid = rf.loaded.next_id;
                rf.loaded.next_id += 1;
                var diag: scene.Diag = .{};
                const e = scene.instantiate(dd.world(), rf.prefabs, c.path, .{ .id = sid, .next_id = &rf.loaded.next_id, .diag = &diag }) catch {
                    console.lines(.err, diag.message());
                    return error.SceneError;
                };
                if (c.at) |p| dd.writePos(e, p);
                return sid;
            }
        }.run)).?;
        return r;
    }

    fn writePos(d: *Doc, e: Entity, p: m.Vec2) void {
        const entry = d.entryIndex("Transform2D") orelse return;
        if (d.isDerived(e, entry)) return;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return;
        const loc = fields.locate(&d.reg.entries[entry].fields, "pos") orelse return;
        @memcpy(live[loc.offset..][0..8], std.mem.asBytes(&p));
    }

    /// Entities that go with `e` when it is deleted or duplicated: its prefab tree.
    fn treeOf(d: *Doc, e: Entity, out: *std.ArrayList(Entity)) Error!void {
        try out.append(d.gpa, e);
        var q = d.world().query(.{ scene.PrefabChild, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.PrefabChild)) |ce, pc| {
                if (pc.root.eql(e)) try out.append(d.gpa, ce);
            }
        }
    }

    /// The entities whose `ChildOf.parent` is `e`, below it, in the order found.
    fn descendantsOf(d: *Doc, e: Entity, out: *std.ArrayList(Entity)) Error!void {
        const entry = d.entryIndex("ChildOf") orelse return;
        const loc = fields.locate(&d.reg.entries[entry].fields, "parent") orelse return;
        const w = d.world();
        var i: usize = 0;
        try out.append(d.gpa, e);
        while (i < out.items.len) : (i += 1) {
            const parent = out.items[i];
            var q = w.query(.{scene.SceneId}).chunks();
            while (q.next()) |ch| {
                for (ch.entities()) |ce| {
                    const b = w.componentBytes(ce, d.reg.ids[entry]) orelse continue;
                    const p: *const Entity = @ptrCast(@alignCast(b[loc.offset..].ptr));
                    if (p.eql(parent)) {
                        var seen = false;
                        for (out.items) |o| seen = seen or o.eql(ce);
                        if (!seen) try out.append(d.gpa, ce);
                    }
                }
            }
        }
    }

    /// Deletes the entity, the entities that are children of it (`ChildOf`) and its prefab tree.
    /// A node of a prefab tree cannot be deleted on its own: delete or edit the prefab instead.
    pub fn deleteEntity(d: *Doc, sid: u32) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        if (d.world().has(scene.PrefabChild, e)) {
            console.warn("entity {d} is a node of a prefab tree; delete the whole instance or change the prefab", .{sid});
            return error.IsTreeChild;
        }
        _ = try d.structural("Delete entity", sid, struct {
            fn run(id: u32, dd: *Doc) Error!?u32 {
                const ent = dd.entity(id).?;
                var all: std.ArrayList(Entity) = .empty;
                defer all.deinit(dd.gpa);
                try dd.descendantsOf(ent, &all);
                const n = all.items.len;
                for (0..n) |i| try dd.treeOf(all.items[i], &all);
                for (all.items) |x| if (dd.world().isAlive(x)) dd.world().destroy(x);
                return null;
            }
        }.run);
    }

    /// A copy of the entity, with its prefab tree, next to it and with a fresh scene id. Returns the new id.
    pub fn duplicateEntity(d: *Doc, sid: u32) Error!u32 {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        if (d.world().has(scene.PrefabChild, e)) return error.IsTreeChild;
        const r = (try d.structural("Duplicate entity", sid, struct {
            fn run(id: u32, dd: *Doc) Error!?u32 {
                return dd.duplicateInner(dd.entity(id).?);
            }
        }.run)).?;
        return r;
    }

    const Pair = struct { old: Entity, new: Entity };

    fn pairNew(pairs: []const Pair, e: Entity) Entity {
        for (pairs) |p| if (p.old.eql(e)) return p.new;
        return e;
    }

    fn duplicateInner(d: *Doc, old: Entity) Error!?u32 {
        const w = d.world();
        const rf = d.refs();
        const new_sid = rf.loaded.next_id;
        rf.loaded.next_id += 1;
        var pairs: std.ArrayList(Pair) = .empty;
        defer pairs.deinit(d.gpa);
        var new_root: Entity = undefined;
        if (w.get(scene.PrefabLink, old)) |link| {
            var diag: scene.Diag = .{};
            new_root = scene.instantiate(w, rf.prefabs, link.path, .{ .id = new_sid, .next_id = &rf.loaded.next_id, .diag = &diag }) catch {
                console.lines(.err, diag.message());
                return error.SceneError;
            };
            try pairs.append(d.gpa, .{ .old = old, .new = new_root });
            var q = w.query(.{scene.PrefabChild}).chunks();
            while (q.next()) |ch| {
                for (ch.entities(), ch.slice(scene.PrefabChild)) |oc, opc| {
                    if (!opc.root.eql(old)) continue;
                    var q2 = w.query(.{scene.PrefabChild}).chunks();
                    while (q2.next()) |ch2| {
                        for (ch2.entities(), ch2.slice(scene.PrefabChild)) |nc, npc| {
                            if (npc.root.eql(new_root) and npc.node == opc.node) try pairs.append(d.gpa, .{ .old = oc, .new = nc });
                        }
                    }
                }
            }
        } else {
            new_root = w.spawn(.{scene.SceneId{ .id = new_sid }});
            try pairs.append(d.gpa, .{ .old = old, .new = new_root });
        }
        for (pairs.items) |p| try d.copyComponents(p.old, p.new, pairs.items);
        if (w.get(scene.Name, old)) |nm| {
            const text = try std.fmt.allocPrint(d.pool.allocator(), "{s} copy", .{nm.str});
            if (w.get(scene.Name, new_root)) |nn| nn.str = text else w.add(new_root, scene.Name{ .str = text });
        }
        return new_sid;
    }

    /// Copies the registered components of `old` to `new`, pointing entity references inside the copied
    /// tree at the new entities.
    fn copyComponents(d: *Doc, old: Entity, new: Entity, pairs: []const Pair) Error!void {
        const w = d.world();
        const tmp = try d.gpa.alignedAlloc(u8, .@"16", d.reg.max_size + 16);
        defer d.gpa.free(tmp);
        for (d.reg.entries, 0..) |*en, i| {
            if (d.isDerived(old, i) or d.isDerived(new, i)) continue;
            const src = w.componentBytes(old, d.reg.ids[i]);
            const has_new = w.hasId(new, d.reg.ids[i]);
            if (src == null) {
                if (has_new) en.remove(w, new);
                continue;
            }
            const copy = tmp[0..src.?.len];
            @memcpy(copy, src.?);
            fields.mapEntities(&en.fields, copy, pairs, pairNew);
            if (has_new) {
                @memcpy(w.componentBytes(new, d.reg.ids[i]).?, copy);
            } else {
                _ = w.addBytes(new, d.reg.ids[i], copy);
                en.noteSpawned(w, new);
            }
        }
    }

    /// Adds component `comp` with its default values.
    pub fn addComponent(d: *Doc, sid: u32, comp: []const u8) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        if (d.world().hasId(e, d.reg.ids[i])) return error.HasComponent;
        const Ctx = struct { sid: u32, i: usize };
        _ = try d.structural("Add component", Ctx{ .sid = sid, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                dd.reg.entries[c.i].add(dd.world(), dd.entity(c.sid).?);
                return c.sid;
            }
        }.run);
    }

    /// Removes component `comp`.
    pub fn removeComponent(d: *Doc, sid: u32, comp: []const u8) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        if (!d.world().hasId(e, d.reg.ids[i])) return error.LacksComponent;
        if (d.isDerived(e, i)) return error.IsDerived;
        const Ctx = struct { sid: u32, i: usize };
        _ = try d.structural("Remove component", Ctx{ .sid = sid, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                dd.reg.entries[c.i].remove(dd.world(), dd.entity(c.sid).?);
                return c.sid;
            }
        }.run);
    }

    /// Puts back a component the entity removed from its prefab, with the prefab's values.
    pub fn restoreComponent(d: *Doc, sid: u32, comp: []const u8) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        if (d.world().hasId(e, d.reg.ids[i])) return error.HasComponent;
        const Ctx = struct { sid: u32, i: usize };
        _ = try d.structural("Restore component", Ctx{ .sid = sid, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const ent = dd.entity(c.sid).?;
                dd.reg.entries[c.i].add(dd.world(), ent);
                if (try dd.prefabBytes(ent, c.i)) |pb| @memcpy(dd.world().componentBytes(ent, dd.reg.ids[c.i]).?, pb);
                return c.sid;
            }
        }.run);
    }

    /// What the prefab chain gives component `entry` of `e` (entity references of a tree not patched).
    pub fn prefabBytes(d: *Doc, e: Entity, entry: usize) Error!?[]const u8 {
        const r = d.refs();
        const nr = (scene.nodeOf(d.world(), r.prefabs, e) catch return error.NoPrefab) orelse return null;
        return nr.node.find(entry);
    }

    /// Sets `path` of `comp` back to the prefab's value. One undo step.
    pub fn revert(d: *Doc, sid: u32, comp: []const u8, path: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const pb = (try d.prefabBytes(e, i)) orelse return error.NothingToRevert;
        const live = d.world().componentBytes(e, d.reg.ids[i]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[i].fields, path) orelse return error.NoSuchField;
        const before = try d.takeBefore(e, i);
        defer d.freeBytes(before);
        @memcpy(live[loc.offset..][0..loc.field.size], pb[loc.offset..][0..loc.field.size]);
        try d.commit(sid, i, before, false, "Revert to prefab");
        try d.closeEdit();
    }

    pub fn rename(d: *Doc, sid: u32, name: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        try d.closeEdit();
        const w = d.world();
        const old: ?[]const u8 = if (w.get(scene.Name, e)) |n| try d.pool.allocator().dupe(u8, n.str) else null;
        const new: ?[]const u8 = if (name.len > 0) try d.pool.allocator().dupe(u8, name) else null;
        d.applyName(e, new);
        try d.pushUndo(.{ .label = "Rename", .data = .{ .name = .{ .sid = sid, .old = old, .new = new } } });
        d.dirty = true;
    }

    fn applyName(d: *Doc, e: Entity, name: ?[]const u8) void {
        const w = d.world();
        if (name) |s| {
            if (w.get(scene.Name, e)) |n| n.str = s else w.add(e, scene.Name{ .str = s });
        } else if (w.has(scene.Name, e)) w.remove(e, scene.Name);
    }

    // ------------------------------------------------------------------ history

    fn freeCommand(d: *Doc, c: *Command) void {
        switch (c.data) {
            .field => |f| {
                d.gpa.free(f.old);
                d.gpa.free(f.new);
            },
            .name => {},
            .snap => |s| {
                d.gpa.free(s.before);
                d.gpa.free(s.after);
            },
        }
    }

    fn clearStack(d: *Doc, s: *std.ArrayList(Command)) void {
        for (s.items) |*c| d.freeCommand(c);
        s.clearRetainingCapacity();
    }

    fn pushUndo(d: *Doc, c: Command) Error!void {
        d.clearStack(&d.redo_stack);
        if (d.undo_stack.items.len >= max_history) {
            d.freeCommand(&d.undo_stack.items[0]);
            _ = d.undo_stack.orderedRemove(0);
        }
        d.undo_stack.append(d.gpa, c) catch return error.OutOfMemory;
    }

    pub fn undo(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const c = d.undo_stack.pop() orelse return;
        try d.apply(c, true);
        d.redo_stack.append(d.gpa, c) catch return error.OutOfMemory;
        d.dirty = true;
    }

    pub fn redo(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const c = d.redo_stack.pop() orelse return;
        try d.apply(c, false);
        d.undo_stack.append(d.gpa, c) catch return error.OutOfMemory;
        d.dirty = true;
    }

    fn apply(d: *Doc, c: Command, backwards: bool) Error!void {
        switch (c.data) {
            .field => |f| {
                const e = d.entity(f.sid) orelse return error.NoSuchEntity;
                const live = d.world().componentBytes(e, d.reg.ids[f.entry]) orelse return error.LacksComponent;
                @memcpy(live, if (backwards) f.old else f.new);
                fields.mapEntities(&d.reg.entries[f.entry].fields, live, d, decodeRef);
                if (d.host.finalize) |fin| {
                    if (fin(d.host.ctx, e) == .scene) try d.rebuild();
                }
                d.selected = f.sid;
            },
            .name => |n| {
                const e = d.entity(n.sid) orelse return error.NoSuchEntity;
                d.applyName(e, if (backwards) n.old else n.new);
            },
            .snap => |s| {
                d.reloadTimed(if (backwards) s.before else s.after);
                d.selected = if (backwards) s.sel_before else s.sel_after;
            },
        }
    }

    // ------------------------------------------------------------------ play, stop, save

    /// Plays the scene as it is now. Edits stop until `stop`, which brings the scene back.
    pub fn play(d: *Doc) Error!void {
        if (d.mode != .edit) return;
        try d.closeEdit();
        const snap = try d.sceneBytes();
        if (d.snapshot) |old| d.gpa.free(old);
        d.snapshot = snap;
        d.reloadTimed(snap);
        d.mode = .playing;
        if (d.host.play) |f| f(d.host.ctx);
    }

    pub fn setPaused(d: *Doc, paused: bool) void {
        if (d.mode == .edit) return;
        d.mode = if (paused) .paused else .playing;
    }

    /// Leaves play: everything that happened in the game is gone, the scene is back as it was at Play.
    pub fn stop(d: *Doc) void {
        if (d.mode == .edit) return;
        if (d.snapshot) |snap| {
            d.reloadTimed(snap);
            d.gpa.free(snap);
            d.snapshot = null;
        }
        d.mode = .edit;
    }

    /// Writes the scene file (`source_dir/scene_path`). Only in edit mode.
    pub fn save(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const bytes = try d.sceneBytes();
        defer d.gpa.free(bytes);
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ d.opts.source_dir, d.opts.scene_path }, 0) catch return error.SaveFailed;
        fileio.makeParentDirs(path);
        if (!fileio.writeFile(path, bytes)) {
            console.err("cannot write {s}", .{path});
            return error.SaveFailed;
        }
        d.dirty = false;
        console.info("saved {s} ({d} bytes)", .{ path, bytes.len });
    }

    // ------------------------------------------------------------------ listing

    pub const Item = struct { sid: u32, e: Entity };

    /// Every entity that has a scene id, ascending by id.
    pub fn list(d: *Doc, out: *std.ArrayList(Item)) Error!void {
        out.clearRetainingCapacity();
        var q = d.world().query(.{scene.SceneId}).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.SceneId)) |e, sid| try out.append(d.gpa, .{ .sid = sid.id, .e = e });
        }
        std.mem.sort(Item, out.items, {}, struct {
            fn lt(_: void, a: Item, b: Item) bool {
                return a.sid < b.sid;
            }
        }.lt);
    }

    /// The label of an entity in lists: its name, else its prefab file's name, else "Entity".
    pub fn labelOf(d: *Doc, buf: []u8, e: Entity) []const u8 {
        const w = d.world();
        const sid = d.sidOf(e) orelse 0;
        if (w.get(scene.Name, e)) |n| return std.fmt.bufPrint(buf, "{s}  #{d}", .{ n.str, sid }) catch n.str;
        if (w.get(scene.PrefabLink, e)) |l| {
            const base = std.fs.path.basename(l.path);
            const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base[0..dot] else base;
            return std.fmt.bufPrint(buf, "{s}  #{d}", .{ stem, sid }) catch stem;
        }
        return std.fmt.bufPrint(buf, "Entity  #{d}", .{sid}) catch "Entity";
    }

    /// The `ChildOf.parent` of `e`, when the game registered `ChildOf` and `e` has it.
    pub fn parentOf(d: *Doc, e: Entity) ?Entity {
        const entry = d.entryIndex("ChildOf") orelse return null;
        const loc = fields.locate(&d.reg.entries[entry].fields, "parent") orelse return null;
        const b = d.world().componentBytes(e, d.reg.ids[entry]) orelse return null;
        const p: *const Entity = @ptrCast(@alignCast(b[loc.offset..].ptr));
        if (p.isNull() or !d.world().isAlive(p.*)) return null;
        return p.*;
    }
};
