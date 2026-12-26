//! Writes a value of a schema type (a render graph, a material) as ZON in one canonical layout, so
//! that a file the editor saved parses and writes back to the same bytes.
//!
//! Layout rules: the top struct has one field per line. A field whose value is a list of structs
//! (`layers`, `targets`, `passes`, `params`) has one element per line. Everything deeper is on one
//! line. A field equal to its default is left out; fields without a default are always written.
//! A string with a newline in it becomes a multi-line string literal.
const std = @import("std");

pub const Error = std.Io.Writer.Error;

pub fn write(w: *std.Io.Writer, value: anytype) Error!void {
    try w.writeAll(".{\n");
    const T = @TypeOf(value);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, ft, attrs| {
        const v = @field(value, name);
        if (!isDefault(ft, attrs, v)) {
            try w.writeAll("    ." ++ name ++ " =");
            try topValue(w, v);
            try w.writeAll(",\n");
        }
    }
    try w.writeAll("}\n");
}

fn topValue(w: *std.Io.Writer, v: anytype) Error!void {
    const T = @TypeOf(v);
    if (comptime T == []const u8) {
        if (std.mem.findScalar(u8, v, '\n') != null) return multiline(w, v);
    }
    try w.writeAll(" ");
    if (comptime listOfStructs(T)) return listLines(w, v);
    return inlineValue(w, v);
}

/// The text of `value` in a fresh buffer owned by the caller.
pub fn toOwned(gpa: std.mem.Allocator, value: anytype) std.mem.Allocator.Error![]u8 {
    var aw = std.Io.Writer.Allocating.init(gpa);
    errdefer aw.deinit();
    write(&aw.writer, value) catch return error.OutOfMemory;
    return aw.toOwnedSlice();
}

fn listOfStructs(T: type) bool {
    const ti = @typeInfo(T);
    if (ti != .pointer or ti.pointer.size != .slice) return false;
    return @typeInfo(ti.pointer.child) == .@"struct";
}

fn isDefault(FT: type, comptime attrs: std.lang.Type.Struct.FieldAttributes, v: FT) bool {
    if (comptime attrs.defaultValue(FT)) |def| return eqlValue(FT, v, def);
    return false;
}

fn eqlValue(T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (p.size != .slice) return a == b;
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!eqlValue(p.child, x, y)) return false;
            return true;
        },
        .optional => |o| {
            if (a == null or b == null) return a == null and b == null;
            return eqlValue(o.child, a.?, b.?);
        },
        .array => |ar| {
            for (a, b) |x, y| if (!eqlValue(ar.child, x, y)) return false;
            return true;
        },
        .@"struct" => |s| {
            inline for (s.field_names, s.field_types) |name, ft| if (!eqlValue(ft, @field(a, name), @field(b, name))) return false;
            return true;
        },
        .@"union" => return std.meta.eql(a, b),
        else => return a == b,
    }
}

const spaces: [64]u8 = @splat(' ');

fn listLines(w: *std.Io.Writer, items: anytype) Error!void {
    if (items.len == 0) {
        try w.writeAll(".{}");
        return;
    }
    if (items.len == 1) {
        try w.writeAll(".{");
        try inlineValue(w, items[0]);
        try w.writeAll("}");
        return;
    }
    try w.writeAll(".{\n");
    for (items) |it| {
        try w.writeAll(spaces[0..8]);
        try inlineValue(w, it);
        try w.writeAll(",\n");
    }
    try w.writeAll(spaces[0..4] ++ "}");
}

fn multiline(w: *std.Io.Writer, s: []const u8) Error!void {
    try w.writeAll("\n");
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |line| {
        try w.writeAll(spaces[0..8]);
        try w.writeAll("\\\\");
        try w.writeAll(line);
        try w.writeAll("\n");
    }
    try w.writeAll(spaces[0..4]);
}

fn inlineValue(w: *std.Io.Writer, v: anytype) Error!void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(if (v) "true" else "false"),
        .int, .comptime_int => try w.print("{d}", .{v}),
        .float => try float(w, v),
        .@"enum" => try w.print(".{s}", .{@tagName(v)}),
        .optional => if (v) |x| try inlineValue(w, x) else try w.writeAll("null"),
        .pointer => |p| {
            if (p.size != .slice) @compileError("writer: cannot write " ++ @typeName(T));
            if (p.child == u8) {
                try w.print("\"{f}\"", .{std.zig.fmtString(v)});
            } else {
                try list(w, v);
            }
        },
        .array => |a| {
            if (a.child == u8) {
                try w.print("\"{f}\"", .{std.zig.fmtString(&v)});
            } else {
                try list(w, &v);
            }
        },
        .@"struct" => |s| {
            try w.writeAll(".{");
            var first = true;
            inline for (s.field_names, s.field_types, s.field_attrs) |name, ft, attrs| {
                const fv = @field(v, name);
                if (!isDefault(ft, attrs, fv)) {
                    try w.writeAll(if (first) " ." else ", .");
                    first = false;
                    try w.writeAll(name ++ " = ");
                    try inlineValue(w, fv);
                }
            }
            try w.writeAll(if (first) "}" else " }");
        },
        .@"union" => |u| {
            const tag = std.meta.activeTag(v);
            inline for (u.field_names) |name| {
                if (tag == @field(std.meta.Tag(T), name)) {
                    try w.writeAll(".{ ." ++ name ++ " = ");
                    try inlineValue(w, @field(v, name));
                    try w.writeAll(" }");
                }
            }
        },
        else => @compileError("writer: cannot write " ++ @typeName(T)),
    }
}

fn list(w: *std.Io.Writer, items: anytype) Error!void {
    if (items.len == 0) {
        try w.writeAll(".{}");
        return;
    }
    if (items.len == 1) {
        try w.writeAll(".{");
        try inlineValue(w, items[0]);
        try w.writeAll("}");
        return;
    }
    try w.writeAll(".{ ");
    for (items, 0..) |it, i| {
        if (i > 0) try w.writeAll(", ");
        try inlineValue(w, it);
    }
    try w.writeAll(" }");
}

fn float(w: *std.Io.Writer, v: anytype) Error!void {
    if (v == @trunc(v) and @abs(v) < 1e9) {
        try w.print("{d}", .{@as(i64, @intFromFloat(v))});
    } else {
        try w.print("{d}", .{v});
    }
}

test "writer: layout, defaults, round trip of the schema" {
    const schema = @import("schema.zig");
    const src: [:0]const u8 =
        \\.{
        \\    .note =
        \\        \\First line.
        \\        \\Second line.
        \\    ,
        \\    .layers = .{
        \\        .{ .name = "bg" },
        \\        .{ .name = "hud", .per_output = true },
        \\    },
        \\    .targets = .{
        \\        .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } },
        \\        .{ .name = "glow", .format = .rgba16f, .scale = 0.5, .samples = 4 },
        \\    },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .space = .screen, .targets = .{"scene"} } } },
        \\        .{ .name = "down", .enabled = false, .kind = .{ .fullscreen = .{ .effect = "bloom_down", .inputs = .{.{ .slot = "src", .target = "scene" }}, .target = "glow", .set = .{.{ .name = "bright_pass", .value = .{1} }} } } },
        \\        .{ .name = "final", .kind = .{ .present = .{ .material = "m.material", .layers = .{"hud"} } } },
        \\    },
        \\}
        \\
    ;
    var d = schema.Diag{};
    var parsed = try schema.parse(std.testing.allocator, "t.zon", src, &d);
    defer parsed.deinit();
    const out = try toOwned(std.testing.allocator, parsed.graph);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(src, out);
}
