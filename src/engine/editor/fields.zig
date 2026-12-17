//! Working on component bytes through the registry's `Field` tree: find a field by path, copy a
//! value so it owns its strings, and walk the entity references. Nothing here knows ImGui.
//!
//! Layout assumptions: a struct field sits at `Field.offset` in its parent, an array is `len` elements
//! of `elem.size`, and a slice or string is a pointer followed by a length. Optionals and unions are
//! never read by layout: the `Field` has generated accessors (`Field.opt`, `Field.un`).
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");

const Allocator = std.mem.Allocator;
const Field = scene.Field;
const Entity = ecs.Entity;

pub const Located = struct { field: *const Field, offset: usize };

/// The field at dotted `path` below `root` ("" is `root` itself). Only structs are entered.
pub fn locate(root: *const Field, path: []const u8) ?Located {
    var f = root;
    var offset: usize = 0;
    var rest = path;
    while (rest.len > 0) {
        const dot = std.mem.indexOfScalar(u8, rest, '.') orelse rest.len;
        const head = rest[0..dot];
        rest = if (dot < rest.len) rest[dot + 1 ..] else "";
        if (f.kind != .@"struct") return null;
        var found: ?*const Field = null;
        for (f.fields) |*sf| {
            if (std.mem.eql(u8, sf.name, head)) {
                found = sf;
                break;
            }
        }
        const sf = found orelse return null;
        offset += sf.offset;
        f = sf;
    }
    return .{ .field = f, .offset = offset };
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
        else => return null,
    }
}

/// False when the field's `.when` hint hides it: its sibling in `parent` (a struct, with its bytes)
/// has a value the hint does not list. A field with no hint, or a hint whose sibling is not there, is shown.
pub fn shown(parent: *const Field, parent_bytes: []const u8, f: *const Field) bool {
    const w = f.hint.when orelse return true;
    for (parent.fields) |*sib| {
        if (!std.mem.eql(u8, sib.name, w.field)) continue;
        const name = valueName(sib, parent_bytes[sib.offset..][0..sib.size]) orelse return true;
        for (w.values) |v| if (std.mem.eql(u8, v, name)) return true;
        return false;
    }
    return true;
}

fn readUsize(bytes: []const u8) usize {
    return std.mem.readInt(usize, bytes[0..@sizeOf(usize)], .little);
}

fn writeUsize(bytes: []u8, v: usize) void {
    std.mem.writeInt(usize, bytes[0..@sizeOf(usize)], v, .little);
}

/// The bytes of a string or slice value: pointer, then length.
pub fn sliceOf(bytes: []const u8) struct { ptr: [*]u8, len: usize } {
    const p = readUsize(bytes);
    return .{ .ptr = @ptrFromInt(p), .len = readUsize(bytes[@sizeOf(usize)..]) };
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
        .entity, .string, .slice => v.visit(f, bytes[0..f.size]),
        .@"struct" => for (f.fields) |*sf| walk(sf, bytes[sf.offset..][0..sf.size], v),
        .array => {
            const e = f.elem.?;
            for (0..f.len) |i| walk(e, bytes[i * e.size ..][0..e.size], v);
        },
        .optional => if (optionalPresent(f, bytes)) walk(f.elem.?, optionalPayload(f, bytes), v),
        .@"union" => {
            const i = unionIndex(f, bytes);
            walk(&f.fields[i], unionPayload(f, bytes), v);
        },
        else => {},
    }
}

const PoolCopy = struct {
    pool: Allocator,
    failed: bool = false,

    fn visit(s: *PoolCopy, f: *const Field, bytes: []u8) void {
        switch (f.kind) {
            .string => {
                const sl = sliceOf(bytes);
                if (sl.len == 0) return;
                const dup = s.pool.dupe(u8, sl.ptr[0..sl.len]) catch {
                    s.failed = true;
                    return;
                };
                setSlice(bytes, dup.ptr, dup.len);
            },
            .slice => {
                const sl = sliceOf(bytes);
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
            else => {},
        }
    }
};

/// Makes the strings and slices inside `bytes` (a copy of a component) point at memory of `pool`, so the
/// copy stays valid when the scene it came from is unloaded.
pub fn detach(f: *const Field, bytes: []u8, pool: Allocator) bool {
    var s: PoolCopy = .{ .pool = pool };
    walk(f, bytes, &s);
    return !s.failed;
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

/// Calls `cb(ctx, entity)` for every entity reference.
pub fn eachEntity(f: *const Field, bytes: []u8, ctx: anytype, comptime cb: fn (@TypeOf(ctx), Entity) void) void {
    const V = struct {
        c: @TypeOf(ctx),
        fn visit(s: @This(), ff: *const Field, b: []u8) void {
            if (ff.kind != .entity) return;
            const e: *Entity = @ptrCast(@alignCast(b.ptr));
            cb(s.c, e.*);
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

/// Range of an int field of `bits` and sign, as floats for a drag widget.
pub fn intRange(f: *const Field) struct { min: f64, max: f64 } {
    const bits: u32 = @min(f.bits, 62);
    if (f.signed) {
        const half: f64 = @floatFromInt(@as(i64, 1) << @intCast(bits - 1));
        return .{ .min = -half, .max = half - 1 };
    }
    return .{ .min = 0, .max = @floatFromInt((@as(i64, 1) << @intCast(bits)) - 1) };
}
