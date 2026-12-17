//! Reading `.zon` text for the scene loader: parsing, struct literals as key/value pairs, numbers
//! and strings.
const std = @import("std");
const reflect = @import("reflect.zig");

const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
pub const LoadError = error{ InvalidScene, FileNotFound, OutOfMemory };
pub const format_version: u32 = 1;
const Diag = reflect.Diag;

pub const Parsed = struct {
    ast: Ast,
    zoir: Zoir,

    pub fn deinit(p: *Parsed, gpa: Allocator) void {
        p.zoir.deinit(gpa);
        p.ast.deinit(gpa);
    }

    pub fn doc(p: *const Parsed, name: []const u8) reflect.Doc {
        return .{ .name = name, .ast = &p.ast, .zoir = &p.zoir };
    }
};

pub fn parse(gpa: Allocator, name: []const u8, bytes: [:0]const u8, diag: *Diag) LoadError!Parsed {
    var ast = try Ast.parse(gpa, bytes, .{ .mode = .zon });
    errdefer ast.deinit(gpa);
    var zoir = try std.zig.ZonGen.generate(gpa, ast, .{});
    errdefer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) {
        const e = zoir.compile_errors[0];
        const loc = if (e.token.unwrap()) |tok| blk: {
            var l = ast.tokenLocation(0, tok);
            l.column += e.node_or_offset;
            break :blk l;
        } else ast.tokenLocation(0, ast.nodeMainToken(@fromBackingInt(@intCast(e.node_or_offset))));
        diag.print("{s}:{d}:{d}: error: {s}", .{ name, loc.line + 1, loc.column + 1, e.msg.get(&zoir) });
        return error.InvalidScene;
    }
    return .{ .ast = ast, .zoir = zoir };
}

/// The `.name = value` pairs of a struct literal, or an empty list for `.{}`.
pub const Pairs = struct {
    names: []const Zoir.NullTerminatedString,
    vals: Zoir.Node.Index.Range,

    pub fn of(ctx: *reflect.ReadCtx, node: Zoir.Node.Index, what: []const u8) LoadError!Pairs {
        return switch (node.get(ctx.doc.zoir)) {
            .struct_literal => |s| .{ .names = s.names, .vals = s.vals },
            .empty_literal => .{ .names = &.{}, .vals = .{ .start = node, .len = 0 } },
            else => ctx.fail(ctx.doc.loc(node), "expected .{{ ... }} for {s}", .{what}),
        };
    }

    pub fn name(p: Pairs, ctx: *reflect.ReadCtx, i: usize) []const u8 {
        return p.names[i].get(ctx.doc.zoir);
    }

    pub fn val(p: Pairs, i: usize) Zoir.Node.Index {
        return p.vals.at(@intCast(i));
    }
};

pub fn checkVersion(ctx: *reflect.ReadCtx, root: Pairs) LoadError!void {
    for (root.names, 0..) |_, i| {
        if (std.mem.eql(u8, root.name(ctx, i), "version")) {
            const v = try readNumber(ctx, root.val(i));
            if (v != format_version) return ctx.fail(ctx.doc.loc(root.val(i)), "unsupported version {d} (this build reads {d})", .{ v, format_version });
            return;
        }
    }
    return ctx.fail(ctx.doc.loc(.root), "missing .version", .{});
}

pub fn readNumber(ctx: *reflect.ReadCtx, node: Zoir.Node.Index) LoadError!u32 {
    var v: u32 = 0;
    try reflect.readValue(u32, ctx, node, &v, true);
    return v;
}

pub fn readString(ctx: *reflect.ReadCtx, node: Zoir.Node.Index) LoadError![]const u8 {
    var s: []const u8 = "";
    try reflect.readValue([]const u8, ctx, node, &s, true);
    return s;
}
