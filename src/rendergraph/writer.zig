//! Writes a value of a schema type (a render graph, a material) as ZON in one canonical layout, so
//! that a file the editor saved parses and writes back to the same bytes.
//!
//! Layout rules: the top struct has one field per line. A field whose value is a list of structs
//! (`layers`, `targets`, `passes`, `params`) has one element per line when it has more than one
//! element or holds a comment; otherwise it follows the rule below. Any other struct, union or
//! list stays on one line when that line, with its trailing comma, fits in `line_limit` columns.
//! When it does not, a struct has one field per line and a list one element per line, each indented
//! by 4 with a trailing comma, and a union keeps its tag on the line it opens: `.{ .tag = .{`. A
//! field equal to its default is left out; fields without a default are always written. A string
//! with a newline in it, in a top field, becomes a multi-line string literal.
//!
//! The `//` comments of the file come back on lines of their own next to what they were written
//! with (`Comments`): above the top field or the list element they are in or before, or above the
//! closing brace they come before. A comment inside an element, or at the end of its line, goes
//! above the element.
const std = @import("std");

pub const Error = std.Io.Writer.Error;

pub const line_limit = 100;

pub const Comments = struct {
    lines: []const Line = &.{},

    pub const Place = enum { head, field, item, list_end, top_end, tail };

    pub const Line = struct {
        place: Place,
        /// The top field the comment is in or before. Empty for `head`, `top_end` and `tail`.
        field: []const u8 = "",
        /// For `item`: the `name` of the list element, or empty when it has none.
        item: []const u8 = "",
        /// For `item`: the position of the element in its list.
        index: usize = 0,
        /// The comment from `//` to the end of its line.
        text: []const u8,

        fn isAt(l: Line, name: []const u8, index: usize) bool {
            if (l.item.len > 0) return std.mem.eql(u8, l.item, name);
            return l.index == index;
        }
    };

    /// Finds the comments of `source`. The lines point into `source`, the list is allocated with
    /// `arena`. A source that is not valid ZON still gives every comment a place.
    pub fn collect(arena: std.mem.Allocator, source: [:0]const u8) std.mem.Allocator.Error!Comments {
        const Name = struct { field: []const u8, index: usize, name: []const u8 };
        var lines: std.ArrayList(Line) = .empty;
        var names: std.ArrayList(Name) = .empty;
        var tok = std.zig.Tokenizer.init(source);
        var prev: [3]std.zig.Token = @splat(.{ .tag = .eof, .loc = .{ .start = 0, .end = 0 } });
        var seen_token = false;
        var depth: usize = 0;
        var closed = false;
        var field: []const u8 = "";
        var index: usize = 0;
        var waiting: usize = 0;
        while (true) {
            const t = tok.next();
            var gap = std.mem.splitScalar(u8, source[prev[0].loc.end..t.loc.start], '\n');
            var first = true;
            while (gap.next()) |raw| : (first = false) {
                const text = std.mem.trim(u8, raw, " \t\r");
                if (!std.mem.startsWith(u8, text, "//")) continue;
                const trailing = first and seen_token;
                const line: Line = switch (depth) {
                    0 => .{ .place = if (closed) .tail else .head, .text = text },
                    1 => if (trailing and field.len > 0)
                        .{ .place = .field, .field = field, .text = text }
                    else if (t.tag == .r_brace)
                        .{ .place = .top_end, .text = text }
                    else
                        .{ .place = .field, .text = text },
                    2 => if (trailing and index > 0)
                        .{ .place = .item, .field = field, .index = index - 1, .text = text }
                    else if (t.tag == .r_brace)
                        .{ .place = .list_end, .field = field, .text = text }
                    else
                        .{ .place = .item, .field = field, .index = index, .text = text },
                    else => .{ .place = .item, .field = field, .index = index -| 1, .text = text },
                };
                try lines.append(arena, line);
            }
            if (t.tag == .eof) break;
            switch (t.tag) {
                .l_brace => {
                    depth += 1;
                    if (depth == 3) index += 1;
                },
                .r_brace => {
                    depth -|= 1;
                    if (depth == 0) closed = true;
                },
                .identifier => if (depth == 1 and prev[0].tag == .period) {
                    field = source[t.loc.start..t.loc.end];
                    index = 0;
                    for (lines.items[waiting..]) |*l| {
                        if (l.place == .field and l.field.len == 0) l.field = field;
                    }
                    waiting = lines.items.len;
                },
                .string_literal => if (depth == 3 and prev[0].tag == .equal and prev[1].tag == .identifier and prev[2].tag == .period and
                    std.mem.eql(u8, source[prev[1].loc.start..prev[1].loc.end], "name"))
                {
                    const name = std.zig.string_literal.parseAlloc(arena, source[t.loc.start..t.loc.end]) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.InvalidLiteral => "",
                    };
                    try names.append(arena, .{ .field = field, .index = index - 1, .name = name });
                },
                else => {},
            }
            prev = .{ t, prev[0], prev[1] };
            seen_token = true;
        }
        for (lines.items) |*l| {
            if (l.place != .item) continue;
            for (names.items) |n| {
                if (n.index == l.index and std.mem.eql(u8, n.field, l.field)) l.item = n.name;
            }
        }
        return .{ .lines = lines.items };
    }

    fn print(c: Comments, o: struct { w: *std.Io.Writer, place: Place, field: []const u8 = "", indent: usize }) Error!void {
        for (c.lines) |l| {
            if (l.place != o.place or !std.mem.eql(u8, l.field, o.field)) continue;
            try o.w.writeAll(spaces[0..o.indent]);
            try o.w.writeAll(l.text);
            try o.w.writeAll("\n");
        }
    }

    fn inList(c: Comments, field: []const u8) bool {
        for (c.lines) |l| {
            if ((l.place == .item or l.place == .list_end) and std.mem.eql(u8, l.field, field)) return true;
        }
        return false;
    }
};

pub fn write(w: *std.Io.Writer, value: anytype, comments: Comments) Error!void {
    try comments.print(.{ .w = w, .place = .head, .indent = 0 });
    try w.writeAll(".{\n");
    const T = @TypeOf(value);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, ft, attrs| {
        const v = @field(value, name);
        const written = !isDefault(ft, attrs, v);
        try comments.print(.{ .w = w, .place = .field, .field = name, .indent = 4 });
        if (!written or !comptime listOfStructs(ft)) {
            try comments.print(.{ .w = w, .place = .item, .field = name, .indent = 4 });
            try comments.print(.{ .w = w, .place = .list_end, .field = name, .indent = 4 });
        }
        if (written) {
            try w.writeAll("    ." ++ name ++ " =");
            try topValue(w, v, comments, name);
            try w.writeAll(",\n");
        }
    }
    for (comments.lines) |l| {
        if (l.place == .head or l.place == .top_end or l.place == .tail) continue;
        const known = inline for (info.field_names) |name| {
            if (std.mem.eql(u8, l.field, name)) break true;
        } else false;
        if (known) continue;
        try w.writeAll(spaces[0..4]);
        try w.writeAll(l.text);
        try w.writeAll("\n");
    }
    try comments.print(.{ .w = w, .place = .top_end, .indent = 4 });
    try w.writeAll("}\n");
    try comments.print(.{ .w = w, .place = .tail, .indent = 0 });
}

fn topValue(w: *std.Io.Writer, v: anytype, comments: Comments, field: []const u8) Error!void {
    const T = @TypeOf(v);
    if (comptime T == []const u8) {
        if (std.mem.findScalar(u8, v, '\n') != null) return multiline(w, v);
    }
    try w.writeAll(" ");
    if (comptime listOfStructs(T)) return listLines(w, v, comments, field);
    return writeValue(w, v, .{ .wrap = true, .line_indent = 4, .start_column = field.len + 8 });
}

/// The text of `value` in a fresh buffer owned by the caller.
pub fn toOwned(gpa: std.mem.Allocator, value: anytype, comments: Comments) std.mem.Allocator.Error![]u8 {
    var aw = std.Io.Writer.Allocating.init(gpa);
    errdefer aw.deinit();
    write(&aw.writer, value, comments) catch return error.OutOfMemory;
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

fn listLines(w: *std.Io.Writer, items: anytype, comments: Comments, field: []const u8) Error!void {
    if (items.len <= 1 and !comments.inList(field)) return writeValue(w, items, .{ .wrap = true, .line_indent = 4, .start_column = field.len + 8 });
    const Item = @typeInfo(@TypeOf(items)).pointer.child;
    try w.writeAll(".{\n");
    for (items, 0..) |it, i| {
        const name: []const u8 = if (@hasField(Item, "name")) it.name else "";
        for (comments.lines) |l| {
            if (l.place != .item or !std.mem.eql(u8, l.field, field) or !l.isAt(name, i)) continue;
            try w.writeAll(spaces[0..8]);
            try w.writeAll(l.text);
            try w.writeAll("\n");
        }
        try w.writeAll(spaces[0..8]);
        try writeValue(w, it, .{ .wrap = true, .line_indent = 8, .start_column = 8 });
        try w.writeAll(",\n");
    }
    for (comments.lines) |l| {
        if (l.place != .item or !std.mem.eql(u8, l.field, field)) continue;
        const placed = for (items, 0..) |it, i| {
            const name: []const u8 = if (@hasField(Item, "name")) it.name else "";
            if (l.isAt(name, i)) break true;
        } else false;
        if (placed) continue;
        try w.writeAll(spaces[0..8]);
        try w.writeAll(l.text);
        try w.writeAll("\n");
    }
    try comments.print(.{ .w = w, .place = .list_end, .field = field, .indent = 8 });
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

fn writeValue(w: *std.Io.Writer, v: anytype, o: struct { wrap: bool = false, line_indent: usize = 0, start_column: usize = 0, after: usize = 0 }) Error!void {
    const T = @TypeOf(v);
    if (@typeInfo(T) == .array) return writeValue(w, @as([]const @typeInfo(T).array.child, &v), o);
    if (o.wrap) {
        var count = std.Io.Writer.Discarding.init(&.{});
        try writeValue(&count.writer, v, .{});
        if (o.start_column + count.fullCount() + o.after + 1 <= line_limit) return writeValue(w, v, .{});
    }
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(if (v) "true" else "false"),
        .int, .comptime_int => try w.print("{d}", .{v}),
        .float => try float(w, v),
        .@"enum" => try w.print(".{s}", .{@tagName(v)}),
        .optional => if (v) |x| try writeValue(w, x, o) else try w.writeAll("null"),
        .pointer => |p| {
            if (p.size != .slice) @compileError("writer: cannot write " ++ @typeName(T));
            if (p.child == u8) return w.print("\"{f}\"", .{std.zig.fmtString(v)});
            if (v.len == 0) return w.writeAll(".{}");
            if (o.wrap) {
                try w.writeAll(".{\n");
                for (v) |it| {
                    try w.splatByteAll(' ', o.line_indent + 4);
                    try writeValue(w, it, .{ .wrap = true, .line_indent = o.line_indent + 4, .start_column = o.line_indent + 4 });
                    try w.writeAll(",\n");
                }
                try w.splatByteAll(' ', o.line_indent);
                return w.writeAll("}");
            }
            if (v.len == 1) {
                try w.writeAll(".{");
                try writeValue(w, v[0], .{});
                return w.writeAll("}");
            }
            try w.writeAll(".{ ");
            for (v, 0..) |it, i| {
                if (i > 0) try w.writeAll(", ");
                try writeValue(w, it, .{});
            }
            try w.writeAll(" }");
        },
        .@"struct" => |s| {
            try w.writeAll(if (o.wrap) ".{\n" else ".{");
            var first = true;
            inline for (s.field_names, s.field_types, s.field_attrs) |name, ft, attrs| {
                const fv = @field(v, name);
                if (!isDefault(ft, attrs, fv)) {
                    if (o.wrap) {
                        try w.splatByteAll(' ', o.line_indent + 4);
                        try w.writeAll("." ++ name ++ " = ");
                        try writeValue(w, fv, .{ .wrap = true, .line_indent = o.line_indent + 4, .start_column = o.line_indent + name.len + 8 });
                        try w.writeAll(",\n");
                    } else {
                        try w.writeAll(if (first) " ." else ", .");
                        try w.writeAll(name ++ " = ");
                        try writeValue(w, fv, .{});
                    }
                    first = false;
                }
            }
            if (o.wrap) {
                try w.splatByteAll(' ', o.line_indent);
                try w.writeAll("}");
            } else {
                try w.writeAll(if (first) "}" else " }");
            }
        },
        .@"union" => |u| {
            const tag = std.meta.activeTag(v);
            inline for (u.field_names) |name| {
                if (tag == @field(std.meta.Tag(T), name)) {
                    try w.writeAll(".{ ." ++ name ++ " = ");
                    try writeValue(w, @field(v, name), .{ .wrap = o.wrap, .line_indent = o.line_indent, .start_column = o.start_column + name.len + 7, .after = o.after + 2 });
                    try w.writeAll(" }");
                }
            }
        },
        else => @compileError("writer: cannot write " ++ @typeName(T)),
    }
}

fn float(w: *std.Io.Writer, v: anytype) Error!void {
    if (v == @trunc(v) and @abs(v) < 1e9) {
        try w.print("{d}", .{@as(i64, @intFromFloat(v))});
    } else {
        try w.print("{d}", .{v});
    }
}

test "writer: layout, wrapping, defaults, round trip of the schema" {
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
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .targets = .{"scene"} } } },
        \\        .{
        \\            .name = "down",
        \\            .enabled = false,
        \\            .kind = .{ .fullscreen = .{
        \\                .effect = "builtin:bloom_down",
        \\                .inputs = .{.{ .slot = "src", .target = "scene" }},
        \\                .target = "glow",
        \\                .set = .{.{ .name = "bright_pass", .value = .{1} }},
        \\            } },
        \\        },
        \\        .{
        \\            .name = "final",
        \\            .kind = .{ .present = .{ .material = "m.material", .layers = .{"hud"} } },
        \\        },
        \\    },
        \\}
        \\
    ;
    var d = schema.Diag{};
    var parsed = try schema.parse(std.testing.allocator, "t.zon", src, &d);
    defer parsed.deinit();
    const out = try toOwned(std.testing.allocator, parsed.graph, .{});
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(src, out);
}
