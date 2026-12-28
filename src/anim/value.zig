const curve = @import("curve.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Color = m.Color;

/// A value a field can take. `.int` also fills a float field (`5` for `5.0`); the other kinds must
/// match the field's.
pub const Value = union(enum) {
    float: f32,
    int: i64,
    bool: bool,
    vec2: Vec2,
    vec3: Vec3,
    quat: Quat,
    color: Color,

    pub const Kind = std.meta.Tag(Value);

    pub fn kind(v: Value) Kind {
        return v;
    }

    pub fn of(x: anytype) Value {
        const T = @TypeOf(x);
        if (T == Value) return x;
        if (T == Vec2) return .{ .vec2 = x };
        if (T == Vec3) return .{ .vec3 = x };
        if (T == Quat) return .{ .quat = x };
        if (T == Color) return .{ .color = x };
        return switch (@typeInfo(T)) {
            .bool => .{ .bool = x },
            .float, .comptime_float => .{ .float = @floatCast(x) },
            .int, .comptime_int => .{ .int = @intCast(x) },
            else => @compileError("anim: " ++ @typeName(T) ++ " is not an animatable value"),
        };
    }

    /// The value of kind `k` a field starts from when nothing says otherwise: zeros, the identity
    /// rotation, opaque white.
    pub fn zero(k: Kind) Value {
        return switch (k) {
            .float => .{ .float = 0 },
            .int => .{ .int = 0 },
            .bool => .{ .bool = false },
            .vec2 => .{ .vec2 = .{} },
            .vec3 => .{ .vec3 = .{} },
            .quat => .{ .quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 } },
            .color => .{ .color = .white },
        };
    }

    /// The value of this kind that fills a field of kind `k`, or null when it cannot.
    pub fn coerce(v: Value, k: Kind) ?Value {
        if (v.kind() == k) return v;
        if (k == .float and v.kind() == .int) return .{ .float = @floatFromInt(v.int) };
        return null;
    }
};

/// Linear blend of two values of one kind. A bool and an int step at the end.
pub fn mix(a: Value, b: Value, u: f32) Value {
    return switch (a) {
        .float => |x| .{ .float = curve.lerp(x, b.float, u) },
        .int => |x| .{ .int = if (u >= 1) b.int else if (u <= 0) x else blk: {
            const xf: f64 = @floatFromInt(x);
            const yf: f64 = @floatFromInt(b.int);
            break :blk @intFromFloat(@round(xf + (yf - xf) * u));
        } },
        .bool => |x| .{ .bool = if (u >= 1) b.bool else x },
        .vec2 => |x| .{ .vec2 = x.lerp(b.vec2, u) },
        .vec3 => |x| .{ .vec3 = x.lerp(b.vec3, u) },
        .quat => |x| .{ .quat = Quat.slerp(x, b.quat, u) },
        .color => |x| .{ .color = x.lerp(b.color, u) },
    };
}

pub const Slot = struct {
    comp: u16 = 0,
    offset: u32 = 0,
    kind: Value.Kind = .float,
    size: u32 = 0,
    /// Integers: width in bits and sign, so a write stays in range.
    bits: u16 = 0,
    signed: bool = false,

    pub fn read(s: Slot, bytes: []const u8) Value {
        const p = bytes[s.offset..][0..s.size];
        return switch (s.kind) {
            .float => .{ .float = if (s.size == 8) @floatCast(std.mem.bytesAsValue(f64, p[0..8]).*) else std.mem.bytesAsValue(f32, p[0..4]).* },
            .int => .{ .int = readInt(s, p) },
            .bool => .{ .bool = p[0] != 0 },
            .vec2 => .{ .vec2 = std.mem.bytesAsValue(Vec2, p[0..@sizeOf(Vec2)]).* },
            .vec3 => .{ .vec3 = std.mem.bytesAsValue(Vec3, p[0..@sizeOf(Vec3)]).* },
            .quat => .{ .quat = std.mem.bytesAsValue(Quat, p[0..@sizeOf(Quat)]).* },
            .color => .{ .color = std.mem.bytesAsValue(Color, p[0..@sizeOf(Color)]).* },
        };
    }

    /// Writes `v`, which has this slot's kind, into the component `bytes`.
    pub fn write(s: Slot, bytes: []u8, v: Value) void {
        const p = bytes[s.offset..][0..s.size];
        switch (v) {
            .float => |x| if (s.size == 8) {
                const f: f64 = x;
                @memcpy(p[0..8], std.mem.asBytes(&f));
            } else @memcpy(p[0..4], std.mem.asBytes(&x)),
            .int => |x| writeInt(s, p, x),
            .bool => |x| p[0] = @intFromBool(x),
            .vec2 => |x| @memcpy(p[0..@sizeOf(Vec2)], std.mem.asBytes(&x)),
            .vec3 => |x| @memcpy(p[0..@sizeOf(Vec3)], std.mem.asBytes(&x)),
            .quat => |x| @memcpy(p[0..@sizeOf(Quat)], std.mem.asBytes(&x)),
            .color => |x| @memcpy(p[0..@sizeOf(Color)], std.mem.asBytes(&x)),
        }
    }
};

fn readInt(s: Slot, p: []const u8) i64 {
    return switch (s.size) {
        1 => if (s.signed) std.mem.readInt(i8, p[0..1], .little) else std.mem.readInt(u8, p[0..1], .little),
        2 => if (s.signed) std.mem.readInt(i16, p[0..2], .little) else std.mem.readInt(u16, p[0..2], .little),
        4 => if (s.signed) std.mem.readInt(i32, p[0..4], .little) else std.mem.readInt(u32, p[0..4], .little),
        else => if (s.signed) std.mem.readInt(i64, p[0..8], .little) else @bitCast(std.mem.readInt(u64, p[0..8], .little)),
    };
}

fn writeInt(s: Slot, p: []u8, x: i64) void {
    const bits: u7 = @intCast(s.bits);
    var v = x;
    if (s.signed) {
        const hi: i64 = if (bits >= 64) std.math.maxInt(i64) else (@as(i64, 1) << @intCast(bits - 1)) - 1;
        const lo: i64 = if (bits >= 64) std.math.minInt(i64) else -(@as(i64, 1) << @intCast(bits - 1));
        v = std.math.clamp(v, lo, hi);
    } else {
        const hi: i64 = if (bits >= 63) std.math.maxInt(i64) else (@as(i64, 1) << @intCast(bits)) - 1;
        v = std.math.clamp(v, 0, hi);
    }
    switch (s.size) {
        1 => std.mem.writeInt(u8, p[0..1], @truncate(@as(u64, @bitCast(v))), .little),
        2 => std.mem.writeInt(u16, p[0..2], @truncate(@as(u64, @bitCast(v))), .little),
        4 => std.mem.writeInt(u32, p[0..4], @truncate(@as(u64, @bitCast(v))), .little),
        else => std.mem.writeInt(u64, p[0..8], @bitCast(v), .little),
    }
}

pub const ResolveError = error{ UnknownComponent, UnknownField, NotAnimatable };

fn channels(kind: scene.Kind) []const u8 {
    return switch (kind) {
        .vec2 => "xy",
        .vec3 => "xyz",
        .quat => "xyzw",
        .color => "rgba",
        .bool, .int, .float, .@"enum", .rect, .entity, .string, .array, .slice, .list, .optional, .@"struct", .@"union", .void, .dynamic => "",
    };
}

fn channelSlot(comp: u16, offset: usize, index: usize) Slot {
    return .{ .comp = comp, .offset = @intCast(offset + index * 4), .kind = .float, .size = 4 };
}

fn slotOf(f: *const scene.Field, comp: u16, offset: usize) ?Slot {
    const k: Value.Kind = switch (f.kind) {
        .bool => .bool,
        .int => .int,
        .float => .float,
        .vec2 => .vec2,
        .vec3 => .vec3,
        .quat => .quat,
        .color => .color,
        .@"enum", .rect, .entity, .string, .array, .slice, .list, .optional, .@"struct", .@"union", .void, .dynamic => return null,
    };
    if (k == .float and f.size != 4 and f.size != 8) return null;
    if (k == .int and (f.bits == 0 or f.bits > 64 or f.size > 8)) return null;
    return .{ .comp = comp, .offset = @intCast(offset), .kind = k, .size = f.size, .bits = f.bits, .signed = f.signed };
}

/// The slot of `Component.field.path`, as the registry names them. A vector, quaternion or colour
/// field also opens its channels: `Transform3D.pos.y`, `Light.color.a`, and an array opens its elements:
/// `MorphWeights.weights.3`. Failures put a message that
/// names the path and what exists in `diag`.
pub fn resolve(reg: *const scene.Registry, path: []const u8, diag: *scene.Diag) ResolveError!Slot {
    const dot = std.mem.findScalar(u8, path, '.') orelse {
        diag.print("anim: '{s}' needs a component and a field, like Transform2D.pos", .{path});
        return error.UnknownField;
    };
    const cname = path[0..dot];
    const fpath = path[dot + 1 ..];
    const ei = reg.find(cname) orelse {
        diag.print("anim: '{s}': no component is registered as '{s}'", .{ path, cname });
        return error.UnknownComponent;
    };
    const entry = &reg.entries[ei];
    const comp = entry.componentId();
    if (scene.locate(&entry.fields, fpath)) |loc| {
        return slotOf(loc.field, comp, loc.offset) orelse {
            diag.print("anim: '{s}' is a {s} field, which cannot be animated (floats, ints, bools, vectors, quaternions and colours can)", .{ path, @tagName(loc.field.kind) });
            return error.NotAnimatable;
        };
    }
    if (std.mem.findScalarLast(u8, fpath, '.')) |d| {
        if (scene.locate(&entry.fields, fpath[0..d])) |loc| {
            const last = fpath[d + 1 ..];
            if (last.len == 1) if (std.mem.findScalar(u8, channels(loc.field.kind), last[0])) |at| return channelSlot(comp, loc.offset, at);
            if (loc.field.kind == .array) if (loc.field.elem) |el| {
                if (elementIndex(last)) |i| if (i < loc.field.len) if (slotOf(el, comp, loc.offset + @as(usize, i) * el.size)) |sl| return sl;
            };
        }
    }
    var names: [256]u8 = undefined;
    var n: usize = 0;
    for (entry.fields.fields) |f| {
        const need = f.name.len + 2;
        if (n + need > names.len) break;
        if (n > 0) {
            names[n] = ',';
            names[n + 1] = ' ';
            n += 2;
        }
        @memcpy(names[n..][0..f.name.len], f.name);
        n += f.name.len;
    }
    diag.print("anim: '{s}': {s} has no field '{s}' (fields: {s})", .{ path, cname, fpath, names[0..n] });
    return error.UnknownField;
}

fn elementIndex(text: []const u8) ?u32 {
    if (text.len == 0 or (text.len > 1 and text[0] == '0')) return null;
    for (text) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(u32, text, 10) catch null;
}

pub const FieldSink = struct {
    ctx: *anyopaque,
    /// `path` is valid during the call.
    add: *const fn (ctx: *anyopaque, path: []const u8, slot: Slot) void,
};

/// Every path `resolve` accepts for component `entry` of `reg`, with the slot it gives, in the
/// order of the fields: each animatable field, then its channels (`.x`, `.r`) or its elements (`.0`),
/// through nested structs. A path that is not listed is one `resolve` refuses.
pub fn animatableFields(reg: *const scene.Registry, entry: usize, out: FieldSink) void {
    const en = &reg.entries[entry];
    var buf: [256]u8 = undefined;
    if (en.name.len + 1 > buf.len) return;
    @memcpy(buf[0..en.name.len], en.name);
    listFields(.{ .parent = &en.fields, .comp = en.componentId(), .base = 0, .buf = &buf, .len = en.name.len, .out = out });
}

fn listFields(o: struct { parent: *const scene.Field, comp: u16, base: usize, buf: *[256]u8, len: usize, out: FieldSink }) void {
    for (o.parent.fields) |*f| {
        const path = std.mem.print(o.buf[o.len..], ".{s}", .{f.name}) catch continue;
        const n = o.len + path.len;
        const offset = o.base + f.offset;
        if (slotOf(f, o.comp, offset)) |sl| o.out.add(o.out.ctx, o.buf[0..n], sl);
        for (channels(f.kind), 0..) |letter, i| {
            const tail = std.mem.print(o.buf[n..], ".{c}", .{letter}) catch continue;
            o.out.add(o.out.ctx, o.buf[0 .. n + tail.len], channelSlot(o.comp, offset, i));
        }
        if (f.kind == .array) if (f.elem) |el| {
            for (0..f.len) |i| {
                const sl = slotOf(el, o.comp, offset + i * el.size) orelse break;
                const tail = std.mem.print(o.buf[n..], ".{d}", .{i}) catch continue;
                o.out.add(o.out.ctx, o.buf[0 .. n + tail.len], sl);
            }
        };
        if (f.kind == .@"struct") listFields(.{ .parent = f, .comp = o.comp, .base = offset, .buf = o.buf, .len = n, .out = o.out });
    }
}
