//! The doc comments of struct fields, read from Zig source. Comptime reflection does not expose
//! them, so the reference page of the components (`tools/docs_gen`) and the editor's Inspector
//! (`field_docs_gen.zig`, run by the build) both take their text from `collect`.
const std = @import("std");

const Ast = std.zig.Ast;

/// The doc comment of field `field` of the struct `container`, or of the declaration of `container`
/// when `field` is empty. `container` is `@typeName` of the struct, as `main.Lamp` or `audio.AudioSource`.
pub const Entry = struct {
    container: []const u8,
    field: []const u8,
    text: []const u8,
};

pub const Roots = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Root source files of modules. A file reached through `@import("x.zig")` from a root is named like
    /// `@typeName` names it: its path from the folder of the root, without `.zig`, joined with dots. The
    /// root itself is named by its file name.
    roots: []const []const u8,
    /// Also keep the doc comment of each struct declaration, under an empty field name.
    decls: bool = false,
    /// Receives the path of every file read.
    read: ?*std.ArrayList([]const u8) = null,
};

pub fn collect(o: Roots) !std.StringHashMapUnmanaged([]const u8) {
    var c: Collector = .{ .o = o };
    for (o.roots) |root| {
        const dir = std.Io.Dir.path.dirname(root) orelse ".";
        try c.visit(.{ .base = dir, .rel = std.Io.Dir.path.basename(root) });
    }
    return c.found;
}

/// The key of `Entry` in the table `collect` returns.
pub fn key(gpa: std.mem.Allocator, container: []const u8, field: []const u8) ![]const u8 {
    return std.mem.concat(gpa, u8, &.{ container, "\x00", field });
}

const Collector = struct {
    o: Roots,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    found: std.StringHashMapUnmanaged([]const u8) = .empty,

    const File = struct { base: []const u8, rel: []const u8 };

    fn visit(c: *Collector, file: File) !void {
        const gpa = c.o.gpa;
        const path = try std.Io.Dir.path.join(gpa, &.{ file.base, file.rel });
        if ((try c.seen.getOrPut(gpa, path)).found_existing) return;
        const text = std.Io.Dir.cwd().readFileAllocOptions(c.o.io, path, gpa, .limited(1 << 24), .of(u8), 0) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        if (c.o.read) |list| try list.append(gpa, path);
        const t = try Ast.parse(gpa, text, .{});
        const name = try moduleName(gpa, file.rel);
        try c.walk(&t, t.rootDecls(), name);
        var i: Ast.TokenIndex = 0;
        while (i + 2 < t.tokens.len) : (i += 1) {
            if (t.tokenTag(i) != .builtin or !std.mem.eql(u8, t.tokenSlice(i), "@import")) continue;
            if (t.tokenTag(i + 1) != .l_paren or t.tokenTag(i + 2) != .string_literal) continue;
            const quoted = t.tokenSlice(i + 2);
            const spec = quoted[1 .. quoted.len - 1];
            if (!std.mem.endsWith(u8, spec, ".zig")) continue;
            const rel = try resolveUnderRoot(gpa, std.Io.Dir.path.dirname(file.rel) orelse "", spec) orelse continue;
            try c.visit(.{ .base = file.base, .rel = rel });
        }
    }

    fn walk(c: *Collector, t: *const Ast, members: []const Ast.Node.Index, name: []const u8) !void {
        const gpa = c.o.gpa;
        for (members) |member| {
            if (t.fullContainerField(member)) |cf| {
                const text = try docBefore(gpa, t, cf.firstToken());
                if (text.len > 0) try c.add(name, identName(t.tokenSlice(cf.ast.main_token)), text);
                continue;
            }
            const vd = t.fullVarDecl(member) orelse continue;
            var buf: [2]Ast.Node.Index = undefined;
            const init_node = vd.ast.init_node.unwrap() orelse continue;
            const container = t.fullContainerDecl(&buf, init_node) orelse continue;
            if (t.tokenTag(container.ast.main_token) != .keyword_struct) continue;
            const child = try std.mem.concat(gpa, u8, &.{ name, ".", identName(t.tokenSlice(vd.ast.mut_token + 1)) });
            if (c.o.decls) {
                const text = try docBefore(gpa, t, vd.firstToken());
                if (text.len > 0) try c.add(child, "", text);
            }
            try c.walk(t, container.ast.members, child);
        }
    }

    fn add(c: *Collector, container: []const u8, field: []const u8, text: []const u8) !void {
        const gop = try c.found.getOrPut(c.o.gpa, try key(c.o.gpa, container, field));
        if (!gop.found_existing) gop.value_ptr.* = text;
    }
};

fn moduleName(gpa: std.mem.Allocator, rel: []const u8) ![]const u8 {
    const name = try gpa.dupe(u8, rel[0 .. rel.len - ".zig".len]);
    std.mem.replaceScalar(u8, name, '/', '.');
    return name;
}

fn resolveUnderRoot(gpa: std.mem.Allocator, dir: []const u8, spec: []const u8) !?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ dir, spec }) |p| {
        var it = std.mem.splitScalar(u8, p, '/');
        while (it.next()) |seg| {
            if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
            if (!std.mem.eql(u8, seg, "..")) {
                try parts.append(gpa, seg);
                continue;
            }
            if (parts.pop() == null) return null;
        }
    }
    return try std.mem.join(gpa, "/", parts.items);
}

fn identName(tok: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, tok, "@\"")) tok[2 .. tok.len - 1] else tok;
}

fn docBefore(gpa: std.mem.Allocator, t: *const Ast, tok: Ast.TokenIndex) ![]const u8 {
    var first = tok;
    while (first > 0 and t.tokenTag(first - 1) == .doc_comment) first -= 1;
    var out: std.ArrayList(u8) = .empty;
    for (first..tok) |i| {
        const line = std.mem.trim(u8, t.tokenSlice(@intCast(i))["///".len..], " \t\r");
        if (out.items.len > 0 and line.len > 0) try out.append(gpa, ' ');
        try out.appendSlice(gpa, line);
    }
    return out.items;
}

test "field docs: a field and a nested struct are found by the name @typeName gives, in the root and in an imported file" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const found = try collect(.{ .gpa = gpa, .io = std.testing.io, .roots = &.{"tools/docs_gen/field_docs_fixture/main.zig"}, .decls = true });
    const cases = [_]struct { container: []const u8, field: []const u8, text: []const u8 }{
        .{ .container = "main.Lamp", .field = "energy", .text = "How bright it is. One lux per unit." },
        .{ .container = "main.Lamp", .field = "", .text = "A lamp." },
        .{ .container = "main.Lamp.Shade", .field = "tint", .text = "The colour." },
        .{ .container = "sub.deep.Door", .field = "open", .text = "Whether it is open." },
    };
    for (cases) |case| {
        const text = found.get(try key(gpa, case.container, case.field)) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings(case.text, text);
    }
    try std.testing.expect(found.get(try key(gpa, "main.Lamp", "plain")) == null);
}
