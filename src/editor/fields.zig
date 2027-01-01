//! Working on component bytes through the registry's `Field` tree: find a field by path, copy a
//! value so it owns its strings, and walk the entity references. Nothing here knows ImGui.
//!
//! Layout assumptions: a struct field sits at `Field.offset` in its parent, an array is `len` elements
//! of `elem.size`, and a slice or string is a pointer followed by a length. Optionals and unions are
//! never read by layout: the `Field` has generated accessors (`Field.opt`, `Field.un`).
const asset_refs = @import("asset_refs.zig");
const ecs = @import("../ecs/ecs.zig");
const field_docs = @import("field_docs");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Field = scene.Field;
const Entity = ecs.Entity;

pub const Located = scene.Located;
pub const locate = scene.locate;

/// The lines the Inspector draws under component `en` of `e`, when its type has `sceneNotes`.
pub fn notesOf(en: *const scene.Entry, w: *ecs.World, e: Entity, out: *scene.Notes) void {
    if (en.notes) |f| f(w, e, out);
}

/// The doc comment of field `f` of the struct `parent`, empty when it has none. The build reads the
/// comments from the source of the engine and of the game.
pub fn docOf(parent: *const Field, f: *const Field) []const u8 {
    if (parent.struct_name.len == 0) return "";
    for (field_docs.entries) |e| {
        if (std.mem.eql(u8, e.container, parent.struct_name) and std.mem.eql(u8, e.field, f.name)) return e.text;
    }
    return "";
}

/// The name of the value of an enum or bool field, as `Hint.When` lists them; null for other kinds.
fn valueName(f: *const Field, bytes: []const u8) ?[]const u8 {
    switch (f.kind) {
        .bool => return if (bytes[0] != 0) "true" else "false",
        .@"enum" => {
            var v: i64 = 0;
            const n = @min(f.size, 8);
            var i: usize = 0;
            while (i < n) : (i += 1) v |= @as(i64, bytes[i]) << @intCast(8 * i);
            return f.names[enumIndex(f, v) orelse return null];
        },
        .int, .float, .vec2, .vec3, .quat, .color, .rect, .entity, .string, .array, .slice, .list, .optional, .@"struct", .@"union", .void, .dynamic => return null,
    }
}

/// False when the field's `.hidden` hint hides it, or its `.when` hint does: its sibling in `parent` (a struct, with its bytes)
/// has a value the hint does not list. A field with no hint, or a hint whose sibling is not there, is shown.
pub fn shown(parent: *const Field, parent_bytes: []const u8, f: *const Field) bool {
    if (f.hint.hidden) return false;
    const w = f.hint.when orelse return true;
    for (parent.fields) |*sib| {
        if (!std.mem.eql(u8, sib.name, w.field)) continue;
        const name = valueName(sib, parent_bytes[sib.offset..][0..sib.size]) orelse return true;
        for (w.values) |v| if (std.mem.eql(u8, v, name)) return true;
        return false;
    }
    return true;
}

pub fn pickRequest(o: struct { reg: *const scene.Registry, w: *ecs.World, e: Entity, p: scene.Pick, f: *const Field, parent: *const Field, parent_bytes: []const u8 }) scene.pick.Request {
    return .{ .world = o.w, .reg = o.reg, .entity = o.e, .pick = o.p, .field = o.f, .parent = o.parent, .bytes = o.parent_bytes };
}

/// Adds a problem line for what component `en` needs and the game lacks: an install call that has not run on `w`, and
/// each partner component the registry does not hold (`scene_needs`).
pub fn needNotes(o: struct { reg: *const scene.Registry, w: *ecs.World, en: *const scene.Entry, out: *scene.Notes }) void {
    const n = o.en.needs;
    if (n.installed) |installed| {
        if (!installed(o.w)) o.out.problem("needs {s}, which this game has not called", .{n.call});
    }
    for (n.partners) |name| {
        if (o.reg.find(name) == null) o.out.problem("needs a {s}, which this game has not registered", .{name});
    }
}

const NoteWalk = struct {
    reg: *const scene.Registry,
    w: *ecs.World,
    e: Entity,
    out: *scene.Notes,
    path: [160]u8 = undefined,
    len: usize = 0,

    fn push(s: *NoteWalk, comptime fmt: []const u8, args: anytype) usize {
        const old = s.len;
        const t = std.mem.print(s.path[s.len..], fmt, args) catch return old;
        s.len += t.len;
        return old;
    }

    fn where(s: *const NoteWalk) []const u8 {
        return s.path[0..s.len];
    }

    fn walkField(s: *NoteWalk, parent: *const Field, parent_bytes: []u8, f: *const Field, bytes: []u8) void {
        switch (f.kind) {
            .@"struct" => for (f.fields) |*sf| {
                if (!shown(f, bytes, sf)) continue;
                const old = s.push("{s}{s}", .{ if (s.len > 0) "." else "", sf.name });
                defer s.len = old;
                s.walkField(f, bytes, sf, bytes[sf.offset..][0..sf.size]);
            },
            .array, .slice, .list => {
                const el = f.elem.?;
                const n = f.itemCount(bytes);
                if (n == 0) return;
                const base = f.itemBytes(bytes);
                var item = el.*;
                item.hint = f.hint;
                for (0..n) |i| {
                    const old = s.push("[{d}]", .{i});
                    defer s.len = old;
                    s.walkField(parent, parent_bytes, &item, base[i * el.size ..][0..el.size]);
                }
            },
            .optional => if (optionalPresent(f, bytes)) {
                var item = f.elem.?.*;
                item.hint = f.hint;
                s.walkField(parent, parent_bytes, &item, optionalPayload(f, bytes));
            },
            .@"union" => {
                const i = unionIndex(f, bytes);
                if (f.hint.pick) |p| if (!f.hint.reported) s.check(.{ .parent = parent, .parent_bytes = parent_bytes, .f = f, .p = p, .value = f.names[i] });
                s.walkField(parent, parent_bytes, &f.fields[i], unionPayload(f, bytes));
            },
            .string => if (f.hint.pick) |p| {
                if (!f.hint.reported) s.check(.{ .parent = parent, .parent_bytes = parent_bytes, .f = f, .p = p, .value = scene.pick.sliceBytes(bytes) });
            },
            .int => if (f.hint.pick) |p| {
                var nb: [24]u8 = undefined;
                if (!f.hint.reported) s.check(.{ .parent = parent, .parent_bytes = parent_bytes, .f = f, .p = p, .value = std.mem.print(&nb, "{d}", .{readInt(f, bytes)}) catch return });
            },
            .entity => if (f.hint.pick) |p| {
                if (p != .entity_with or f.hint.reported) return;
                const ent = std.mem.bytesToValue(Entity, bytes[0..@sizeOf(Entity)]);
                if (ent.isNull()) return;
                const req = pickRequest(.{ .reg = s.reg, .w = s.w, .e = s.e, .p = p, .f = f, .parent = parent, .parent_bytes = parent_bytes });
                if (!s.w.isAlive(ent)) return s.out.problem("{s}: the entity is gone", .{s.where()});
                if (req.entityAccepted(ent)) return;
                var lb: [24]u8 = undefined;
                const name: []const u8 = if (s.w.get(scene.Name, ent)) |n| n.str else std.mem.print(&lb, "entity {d}", .{ent.toBits()}) catch "the entity";
                if (req.entityComponent()) |ci| {
                    s.out.problem("{s}: {s} has no {s}", .{ s.where(), name, s.reg.entries[ci].name });
                } else s.out.problem("{s}: {s} has no component", .{ s.where(), name });
            },
            .bool, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .void, .dynamic => {},
        }
    }

    fn check(s: *NoteWalk, o: struct { parent: *const Field, parent_bytes: []u8, f: *const Field, p: scene.Pick, value: []const u8 }) void {
        if (o.value.len == 0 or o.p == .entity_with or o.p == .signal) return;
        const req = pickRequest(.{ .reg = s.reg, .w = s.w, .e = s.e, .p = o.p, .f = o.f, .parent = o.parent, .parent_bytes = o.parent_bytes });
        if (req.accepts(o.value) orelse true) return;
        const at = s.where();
        switch (o.p) {
            .field_path => if (o.f.kind == .@"union") s.out.problem("{s}: the field takes no {s}", .{ at, o.value }) else s.out.problem("{s}: '{s}' is not a field that can be animated", .{ at, o.value }),
            .joint => s.out.problem("{s}: the model has no joint '{s}'", .{ at, o.value }),
            .clip => |c| if (c.variant_of.len > 0) s.out.problem("{s}: the clip has no variant '{s}', so it plays without one", .{ at, o.value }) else s.out.problem("{s}: no clip '{s}'", .{ at, o.value }),
            .layer => s.out.problem("{s}: the render graph has no layer '{s}'", .{ at, o.value }),
            .render_pass => |r| if (r.effect.len > 0) s.out.problem("{s}: the render graph has no '{s}' pass called '{s}'", .{ at, r.effect, o.value }) else s.out.problem("{s}: the render graph has no pass '{s}'", .{ at, o.value }),
            .output => s.out.problem("{s}: the camera brain has no output {s}", .{ at, o.value }),
            .component => s.out.problem("{s}: the game has no component '{s}'", .{ at, o.value }),
            .action => s.out.problem("{s}: the game has no input action '{s}'", .{ at, o.value }),
            .anim_event => s.out.problem("{s}: the animations of this entity send no event '{s}'", .{ at, o.value }),
            .collision_layer => |l| s.out.problem("{s}: the {s} of the game has no layer '{s}'", .{ at, l.collider, o.value }),
            .entity_with, .signal => {},
        }
    }
};

/// Adds a line for every field of component `en` of `e` whose value is not in the list its `pick`
/// hint gives (a layer the render graph lacks, an entity without the component). Fields with the
/// `reported` hint, empty values and lists that are not known now add none. `bytes` is the component.
pub fn pickNotes(o: struct { reg: *const scene.Registry, w: *ecs.World, e: Entity, en: *const scene.Entry, bytes: []u8, out: *scene.Notes }) void {
    var s: NoteWalk = .{ .reg = o.reg, .w = o.w, .e = o.e, .out = o.out };
    s.walkField(&o.en.fields, o.bytes, &o.en.fields, o.bytes);
}

fn writeUsize(bytes: []u8, v: usize) void {
    std.mem.writeInt(usize, bytes[0..@sizeOf(usize)], v, .little);
}

pub fn setSlice(bytes: []u8, ptr: [*]const u8, len: usize) void {
    writeUsize(bytes, @intFromPtr(ptr));
    writeUsize(bytes[@sizeOf(usize)..], len);
}

pub fn optionalPresent(f: *const Field, bytes: []const u8) bool {
    return f.opt.?.isSet(bytes);
}

/// Sets or clears an optional. A new payload has its defaults.
pub fn setOptionalPresent(f: *const Field, bytes: []u8, present: bool) void {
    if (present) _ = f.opt.?.payload(bytes) else f.opt.?.setNull(bytes);
}

/// The payload of a set optional (it becomes set when it was null).
pub fn optionalPayload(f: *const Field, bytes: []u8) []u8 {
    return f.opt.?.payload(bytes);
}

/// Index in `f.names` of the active variant of a union.
pub fn unionIndex(f: *const Field, bytes: []const u8) usize {
    return f.un.?.tag(bytes);
}

pub fn setUnionIndex(f: *const Field, bytes: []u8, index: usize) void {
    f.un.?.setTag(bytes, index);
}

/// The memory of the active variant's payload; `f.fields[unionIndex]` describes it.
pub fn unionPayload(f: *const Field, bytes: []u8) []u8 {
    return f.un.?.payload(bytes);
}

/// Index in `f.names` of the enum value `value`, or null for a value no name has.
pub fn enumIndex(f: *const Field, value: i64) ?usize {
    for (f.values, 0..) |v, i| if (v == value) return i;
    return null;
}

/// Calls `v.visit(field, bytes)` for every entity, string and slice value inside `bytes`, which holds
/// a value described by `f`. A slice is visited before its elements, which the visitor walks itself.
pub fn walk(f: *const Field, bytes: []u8, v: anytype) void {
    switch (f.kind) {
        .entity, .string, .slice, .dynamic => v.visit(f, bytes[0..f.size]),
        .@"struct" => for (f.fields) |*sf| walk(sf, bytes[sf.offset..][0..sf.size], v),
        .array => {
            const e = f.elem.?;
            for (0..f.len) |i| walk(e, bytes[i * e.size ..][0..e.size], v);
        },
        .list => {
            const e = f.elem.?;
            const items = f.itemBytes(bytes);
            for (0..f.itemCount(bytes)) |i| walk(e, items[i * e.size ..][0..e.size], v);
        },
        .optional => if (optionalPresent(f, bytes)) walk(f.elem.?, optionalPayload(f, bytes), v),
        .@"union" => {
            const i = unionIndex(f, bytes);
            walk(&f.fields[i], unionPayload(f, bytes), v);
        },
        .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .void => {},
    }
}

/// One copy of each string value given to `keep`.
pub const Strings = struct {
    gpa: Allocator,
    set: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(s: *Strings) void {
        s.set.deinit(s.gpa);
    }

    /// The copy of `text` that `s` holds, made in `pool` the first time. Every call passes the same `pool`,
    /// which outlives `s`.
    pub fn keep(s: *Strings, pool: Allocator, text: []const u8) Allocator.Error![]const u8 {
        if (text.len == 0) return "";
        const slot = try s.set.getOrPut(s.gpa, text);
        if (!slot.found_existing) {
            slot.key_ptr.* = pool.dupe(u8, text) catch |err| {
                s.set.removeByPtr(slot.key_ptr);
                return err;
            };
        }
        return slot.key_ptr.*;
    }
};

const PoolCopy = struct {
    pool: Allocator,
    shared: ?*Strings,
    failed: bool = false,

    fn visit(s: *PoolCopy, f: *const Field, bytes: []u8) void {
        switch (f.kind) {
            .string => {
                const sl = scene.pick.sliceBytes(bytes);
                if (sl.len == 0) return;
                const dup = (if (s.shared) |shared| shared.keep(s.pool, sl) else s.pool.dupe(u8, sl)) catch {
                    s.failed = true;
                    return;
                };
                setSlice(bytes, dup.ptr, dup.len);
            },
            .slice => {
                const sl = scene.pick.sliceBytes(bytes);
                if (sl.len == 0) return;
                const e = f.elem.?;
                const mem = s.pool.alignedAlloc(u8, .@"16", sl.len * e.size) catch {
                    s.failed = true;
                    return;
                };
                @memcpy(mem, sl.ptr[0 .. sl.len * e.size]);
                setSlice(bytes, mem.ptr, sl.len);
                for (0..sl.len) |i| walk(e, mem[i * e.size ..][0..e.size], s);
            },
            .dynamic => {
                const ops = f.dyn.?;
                const i = ops.index(bytes) orelse {
                    const old = (ops.kept orelse return)(bytes) orelse return;
                    const kept = s.pool.create(scene.DynamicOps.Kept) catch {
                        s.failed = true;
                        return;
                    };
                    kept.* = .{
                        .name = s.pool.dupe(u8, old.name) catch {
                            s.failed = true;
                            return;
                        },
                        .text = s.pool.dupe(u8, old.text) catch {
                            s.failed = true;
                            return;
                        },
                    };
                    return ops.keep.?(bytes, kept);
                };
                const held = ops.payload(bytes);
                const mem = (s.pool.rawAlloc(held.len, ops.alignment(i), @returnAddress()) orelse {
                    s.failed = true;
                    return;
                })[0..held.len];
                @memcpy(mem, held);
                ops.set(bytes, i, mem);
                walk(ops.field(i), mem, s);
            },
            .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .array, .list, .optional, .@"struct", .@"union", .void => {},
        }
    }
};

/// Makes the strings and slices inside `bytes` (a copy of a value that `f` describes) point at memory of
/// `pool`, so the copy stays valid when the memory it was copied from is freed. With `shared`, a string
/// is the copy `shared` keeps of its text. False when `pool` is out of memory.
pub fn detach(o: struct { f: *const Field, bytes: []u8, pool: Allocator, shared: ?*Strings = null }) bool {
    var s: PoolCopy = .{ .pool = o.pool, .shared = o.shared };
    walk(o.f, o.bytes, &s);
    return !s.failed;
}

const PathRename = struct {
    pool: Allocator,
    move: asset_refs.Move,
    failed: bool = false,

    fn visit(s: *PathRename, f: *const Field, bytes: []u8) void {
        switch (f.kind) {
            .string => {
                var buf: [1024]u8 = undefined;
                const new = s.move.apply(&buf, scene.pick.sliceBytes(bytes)) orelse return;
                const dup = s.pool.dupe(u8, new) catch {
                    s.failed = true;
                    return;
                };
                setSlice(bytes, dup.ptr, dup.len);
            },
            .slice => {
                const sl = scene.pick.sliceBytes(bytes);
                const e = f.elem.?;
                const mem: [*]u8 = @constCast(sl.ptr);
                for (0..sl.len) |i| walk(e, mem[i * e.size ..][0..e.size], s);
            },
            .dynamic => {
                const ops = f.dyn.?;
                const i = ops.index(bytes) orelse return;
                walk(ops.field(i), @constCast(ops.payload(bytes)), s);
            },
            .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .array, .list, .optional, .@"struct", .@"union", .void => {},
        }
    }
};

/// Gives every string inside `bytes` that names a path `move` changes the new path, the way
/// `asset_refs.rewrite` does for scene text. `bytes` is a copy that `detach` made, so its slices are
/// its own; the new strings come from `pool`. False when `pool` is out of memory.
pub fn renamePaths(o: struct { f: *const Field, bytes: []u8, pool: Allocator, move: asset_refs.Move }) bool {
    var s: PathRename = .{ .pool = o.pool, .move = o.move };
    walk(o.f, o.bytes, &s);
    return !s.failed;
}

/// Copies from `src` to `dst` each field of the struct `parent` whose bytes differ between `before`
/// and `src`, three values of the same struct. It looks inside nested structs, and a vector, quaternion,
/// colour or rectangle field takes only the numbers that differ. A string or slice field is copied as
/// the pointer and length, so `dst` then shares the memory `src` points at.
pub fn copyChanged(parent: *const Field, before: []const u8, src: []const u8, dst: []u8) void {
    for (parent.fields) |*f| {
        const was = before[f.offset..][0..f.size];
        const now = src[f.offset..][0..f.size];
        const to = dst[f.offset..][0..f.size];
        switch (f.kind) {
            .@"struct" => copyChanged(f, was, now, to),
            .vec2, .vec3, .quat, .color, .rect => {
                var at: usize = 0;
                while (at + 4 <= f.size) : (at += 4) {
                    if (!std.mem.eql(u8, was[at..][0..4], now[at..][0..4])) @memcpy(to[at..][0..4], now[at..][0..4]);
                }
            },
            .bool, .int, .float, .@"enum", .entity, .string, .array, .slice, .list, .optional, .@"union", .void, .dynamic => {
                if (!std.mem.eql(u8, was, now)) @memcpy(to, now);
            },
        }
    }
}

/// Replaces every entity reference inside `bytes`.
pub fn mapEntities(f: *const Field, bytes: []u8, ctx: anytype, comptime map: fn (@TypeOf(ctx), Entity) Entity) void {
    const V = struct {
        c: @TypeOf(ctx),
        fn visit(s: @This(), ff: *const Field, b: []u8) void {
            if (ff.kind != .entity) return;
            const e: *Entity = @ptrCast(@alignCast(b.ptr));
            e.* = map(s.c, e.*);
        }
    };
    walk(f, bytes, V{ .c = ctx });
}

/// Integer value of an int or enum field.
pub fn readInt(f: *const Field, bytes: []const u8) i64 {
    const signed = f.kind == .int and f.signed;
    const n = @min(f.size, 8);
    var v: u64 = 0;
    for (0..n) |i| v |= @as(u64, bytes[i]) << @intCast(8 * i);
    if (signed and n < 8 and n > 0 and (v >> @intCast(8 * n - 1)) & 1 == 1) v |= ~@as(u64, 0) << @intCast(8 * n);
    return @bitCast(v);
}

pub fn writeInt(f: *const Field, bytes: []u8, value: i64) void {
    const v: u64 = @bitCast(value);
    const n = @min(f.size, 8);
    for (0..n) |i| bytes[i] = @truncate(v >> @intCast(8 * i));
}

pub fn readFloat(f: *const Field, bytes: []const u8) f64 {
    return if (f.size == 8) @bitCast(std.mem.readInt(u64, bytes[0..8], .little)) else @as(f32, @bitCast(std.mem.readInt(u32, bytes[0..4], .little)));
}

pub fn writeFloat(f: *const Field, bytes: []u8, value: f64) void {
    if (f.size == 8) {
        std.mem.writeInt(u64, bytes[0..8], @bitCast(value), .little);
    } else {
        std.mem.writeInt(u32, bytes[0..4], @bitCast(@as(f32, @floatCast(value))), .little);
    }
}
