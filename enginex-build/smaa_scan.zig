//! Decides at configure time whether a game uses SMAA, so a game that does not never fetches or
//! builds it. A render graph file is a `.zon` file whose root has a `passes` list; it uses SMAA when
//! one pass is `.kind = .{ .present = .{ .effect = "builtin:smaa", ... } }`. The files are parsed with the
//! Zig ZON parser, so comments, strings and other fields that mention "smaa" do not count.
const std = @import("std");
const Zoir = std.zig.Zoir;
const Build = std.Build;

const max_file_bytes = 8 << 20;

const skipped_dirs = [_][]const u8{ "zig-pkg", "zig-out", "node_modules" };

/// Whether `source` is a render graph with an `smaa` present pass. A file that does not parse, or
/// is not a graph, is not one.
pub fn sourceUsesSmaa(gpa: std.mem.Allocator, source: [:0]const u8) bool {
    var ast = std.zig.Ast.parse(gpa, source, .{ .mode = .zon }) catch return false;
    defer ast.deinit(gpa);
    if (ast.errors.len != 0) return false;
    var zoir = std.zig.ZonGen.generate(gpa, ast, .{}) catch return false;
    defer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) return false;
    const passes = field(&zoir, .root, "passes") orelse return false;
    const list = switch (passes.get(&zoir)) {
        .array_literal => |r| r,
        else => return false,
    };
    for (0..list.len) |i| {
        const kind = field(&zoir, list.at(@intCast(i)), "kind") orelse continue;
        const present = field(&zoir, kind, "present") orelse continue;
        const effect = field(&zoir, present, "effect") orelse continue;
        switch (effect.get(&zoir)) {
            .string_literal => |s| if (std.mem.eql(u8, s, "builtin:smaa")) return true,
            else => {},
        }
    }
    return false;
}

fn field(zoir: *const Zoir, node: Zoir.Node.Index, name: []const u8) ?Zoir.Node.Index {
    const s = switch (node.get(zoir)) {
        .struct_literal => |s| s,
        else => return null,
    };
    for (s.names, 0..) |n, i| {
        if (std.mem.eql(u8, n.get(zoir), name)) return s.vals.at(@intCast(i));
    }
    return null;
}

fn skipped(name: []const u8) bool {
    for (skipped_dirs) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

/// Whether a graph file under `dir` (an absolute path), at any depth, uses SMAA. Every folder and
/// every `.zon` file looked at is registered with the build, so adding or removing SMAA in a graph,
/// or adding or removing a file, repeats the configure phase on the next `zig build`.
pub fn dirUsesSmaa(b: *Build, dir: []const u8) bool {
    const io = b.graph.io;
    const arena = b.allocator;
    var d = std.Io.Dir.openDirAbsolute(io, dir, .{ .iterate = true }) catch return false;
    defer d.close(io);
    b.dependOnDirectoryContents(.{ .cwd_relative = dir });
    var found = false;
    var it = d.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const path = std.Io.Dir.path.join(arena, &.{ dir, entry.name }) catch @panic("oom");
        switch (entry.kind) {
            .directory => if (!skipped(entry.name)) {
                if (dirUsesSmaa(b, path)) found = true;
            },
            .file => if (std.mem.endsWith(u8, entry.name, ".zon")) {
                b.dependOnFileContents(.{ .cwd_relative = path });
                const source = d.readFileAllocOptions(io, entry.name, arena, .limited(max_file_bytes), .of(u8), 0) catch continue;
                if (sourceUsesSmaa(arena, source)) found = true;
            },
            else => {},
        }
    }
    return found;
}

fn expectUses(expected: bool, source: [:0]const u8) !void {
    try std.testing.expectEqual(expected, sourceUsesSmaa(std.testing.allocator, source));
}

test "smaa scan: only an smaa present pass of a graph counts" {
    const pass = "\n        .{ .name = \"aa\", .kind = .{ .present = .{ .effect = \"builtin:smaa\", .inputs = .{.{ .slot = \"src\", .target = \"scene\" }} } } },";
    try expectUses(true, ".{ .targets = .{}, .passes = .{" ++ pass ++ "} }");
    try expectUses(true, ".{ .passes = .{ .{ .name = \"w\", .kind = .{ .canvas = .{ .layer = \"world\" } } }," ++ pass ++ "} }");
    try expectUses(false, ".{ .passes = .{\n // .effect = \"builtin:smaa\"\n .{ .name = \"smaa\", .note = \".effect = \\\"smaa\\\"\", .kind = .{ .present = .{ .effect = \"builtin:fxaa\" } } } } }");
    try expectUses(false, ".{ .passes = .{ .{ .name = \"x\", .kind = .{ .present = .{ .effect = \"builtin:post\", .set = .{.{ .name = \"smaa\", .value = .{1} }} } } } } }");
    try expectUses(false, ".{ .passes = .{ .{ .name = \"x\", .kind = .{ .fullscreen = .{ .effect = \"builtin:smaa\" } } } } }");
    try expectUses(false, ".{ .effect = \"builtin:smaa\", .kind = .{ .present = .{ .effect = \"builtin:smaa\" } } }");
    try expectUses(false, ".{ .name = \"game\", .dependencies = .{ .smaa = .{} } }");
    try expectUses(false, ".{ .passes = .{" ++ pass ++ " ");
    try expectUses(false, ".{ .passes = .{} }");
    try expectUses(false, "");
}
