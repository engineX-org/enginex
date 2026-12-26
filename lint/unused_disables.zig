//! Finds `zlinter-disable` comments that suppress nothing.
//!
//!   unused_disables mirror <root> <out> <path>...
//!   unused_disables check <root> <report.json> <path>...
//!
//! zlinter does not report what a disable comment hid, so `mirror` writes a copy of every file under the
//! paths that holds a disable comment, with the comments cut out and every line kept where it was, plus the
//! `zlinter.zon` files. zlinter runs on that copy with `--format json`, and `check` compares the hits of the
//! report with the disable comments of the real files. A path is a folder, or a file when it ends in `.zig`.
const std = @import("std");

const Kind = enum { from_here, next_line, current_line };

const Disable = struct {
    line: u32,
    kind: Kind,
    rules: []const []const u8,

    fn covers(d: Disable, hit: Hit) bool {
        const in_scope = switch (d.kind) {
            .from_here => hit.line >= d.line,
            .next_line => hit.line == d.line + 1,
            .current_line => hit.line == d.line,
        };
        if (!in_scope) return false;
        if (d.rules.len == 0) return true;
        for (d.rules) |rule| {
            if (std.mem.eql(u8, rule, hit.rule)) return true;
        }
        return false;
    }
};

const keyword = "zlinter-disable";

fn parseLine(arena: std.mem.Allocator, text: []const u8, line_no: u32) !?struct { disable: Disable, cut: usize } {
    const comment = std.mem.find(u8, text, "//") orelse return null;
    const at = std.mem.find(u8, text[comment..], keyword) orelse return null;
    const start = comment + at;
    if (std.mem.trim(u8, text[comment + 2 .. start], " \t/!").len != 0) return null;
    var rest = text[start + keyword.len ..];
    var kind: Kind = .from_here;
    if (std.mem.startsWith(u8, rest, "-next-line")) {
        kind = .next_line;
        rest = rest["-next-line".len..];
    } else if (std.mem.startsWith(u8, rest, "-current-line")) {
        kind = .current_line;
        rest = rest["-current-line".len..];
    }
    if (rest.len > 0 and rest[0] != ' ' and rest[0] != '\t') return null;
    const reason = std.mem.find(u8, rest, " - ") orelse rest.len;
    var rules: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeAny(u8, rest[0..reason], " \t");
    while (words.next()) |word| try rules.append(arena, word);
    return .{ .disable = .{ .line = line_no, .kind = kind, .rules = rules.items }, .cut = start };
}

fn parseDisables(arena: std.mem.Allocator, source: []const u8) ![]Disable {
    var out: std.ArrayList(Disable) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var n: u32 = 0;
    while (lines.next()) |text| {
        n += 1;
        if (try parseLine(arena, text, n)) |found| try out.append(arena, found.disable);
    }
    return out.items;
}

fn cutDisables(arena: std.mem.Allocator, source: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var n: u32 = 0;
    var first = true;
    while (lines.next()) |text| {
        n += 1;
        if (!first) try out.append(arena, '\n');
        first = false;
        if (try parseLine(arena, text, n)) |found| {
            try out.appendSlice(arena, text[0..found.cut]);
        } else try out.appendSlice(arena, text);
    }
    return out.items;
}

const Hit = struct { rule: []const u8, line: u32 };

fn unusedRules(arena: std.mem.Allocator, d: Disable, hits: []const Hit) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (d.rules.len == 0) {
        for (hits) |hit| {
            if (d.covers(hit)) return out.items;
        }
        try out.append(arena, "(every rule)");
        return out.items;
    }
    for (d.rules) |rule| {
        const one: Disable = .{ .line = d.line, .kind = d.kind, .rules = &.{rule} };
        var used = false;
        for (hits) |hit| used = used or one.covers(hit);
        if (!used) try out.append(arena, rule);
    }
    return out.items;
}

fn isSource(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".zig");
}

fn skipped(path: []const u8) bool {
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "zig-pkg") or std.mem.eql(u8, part, ".zig-cache") or std.mem.eql(u8, part, "zig-out")) return true;
    }
    return false;
}

fn listFiles(arena: std.mem.Allocator, io: std.Io, root: []const u8, paths: []const []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const cwd = std.Io.Dir.cwd();
    for (paths) |path| {
        if (isSource(path)) {
            try out.append(arena, path);
            continue;
        }
        var dir = try cwd.openDir(io, try std.Io.Dir.path.join(arena, &.{ root, path }), .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file or skipped(entry.path)) continue;
            if (isSource(entry.path) or std.mem.eql(u8, std.Io.Dir.path.basename(entry.path), "zlinter.zon")) {
                try out.append(arena, try std.Io.Dir.path.join(arena, &.{ path, entry.path }));
            }
        }
    }
    return out.items;
}

fn say(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const text = std.mem.print(&buf, fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, text) catch return;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 5) {
        say(io, "usage: unused_disables mirror <root> <out> <path>... | check <root> <report.json> <path>...\n", .{});
        return 2;
    }
    const root = args[2];
    const cwd = std.Io.Dir.cwd();
    const files = try listFiles(arena, io, root, args[4..]);
    if (std.mem.eql(u8, args[1], "mirror")) {
        try cwd.deleteTree(io, args[3]);
        try cwd.createDirPath(io, args[3]);
        for (files) |rel| {
            const text = try cwd.readFileAlloc(io, try std.Io.Dir.path.join(arena, &.{ root, rel }), arena, .limited(32 << 20));
            const is_config = !isSource(rel);
            if (!is_config and (try parseDisables(arena, text)).len == 0) continue;
            const target = try std.Io.Dir.path.join(arena, &.{ args[3], rel });
            if (std.Io.Dir.path.dirname(target)) |parent| try cwd.createDirPath(io, parent);
            try cwd.writeFile(io, .{ .sub_path = target, .data = if (is_config) text else try cutDisables(arena, text) });
        }
        return 0;
    }
    const report_bytes = try cwd.readFileAlloc(io, args[3], arena, .limited(256 << 20));
    const report = try std.json.parseFromSliceLeaky(std.json.Value, arena, report_bytes, .{});
    const results = report.object.get("results").?.array.items;
    var failed = false;
    for (files) |rel| {
        if (!isSource(rel)) continue;
        const text = try cwd.readFileAlloc(io, try std.Io.Dir.path.join(arena, &.{ root, rel }), arena, .limited(32 << 20));
        const disables = try parseDisables(arena, text);
        if (disables.len == 0) continue;
        var hits: std.ArrayList(Hit) = .empty;
        for (results) |result| {
            const path = result.object.get("filePath").?.string;
            if (!std.mem.endsWith(u8, path, rel) or (path.len > rel.len and path[path.len - rel.len - 1] != '/')) continue;
            for (result.object.get("messages").?.array.items) |message| {
                try hits.append(arena, .{
                    .rule = message.object.get("ruleId").?.string,
                    .line = @intCast(message.object.get("line").?.integer),
                });
            }
        }
        for (disables) |d| {
            for (try unusedRules(arena, d, hits.items)) |rule| {
                say(io, "{s}:{d}: zlinter-disable of {s} suppresses nothing: remove the comment\n", .{ rel, d.line, rule });
                failed = true;
            }
        }
    }
    return if (failed) 1 else 0;
}

test "a disable names its rules and its scope" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source = "// " ++ keyword ++ " rule_a rule_b - because\nconst x = 1;\n// " ++ keyword ++ "-next-line rule_c\n" ++
        "const y = 2; // " ++ keyword ++ "-current-line rule_d - why\nconst text = \"" ++ keyword ++ " rule_e\";";
    const found = try parseDisables(arena, source);
    try std.testing.expectEqual(@as(usize, 3), found.len);
    try std.testing.expectEqual(Kind.from_here, found[0].kind);
    try std.testing.expectEqual(@as(usize, 2), found[0].rules.len);
    try std.testing.expectEqual(Kind.next_line, found[1].kind);
    try std.testing.expectEqual(Kind.current_line, found[2].kind);
    try std.testing.expectEqual(@as(u32, 4), found[2].line);
}

test "a disable with no hit in its scope suppresses nothing" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const hits = [_]Hit{ .{ .rule = "rule_a", .line = 9 }, .{ .rule = "rule_c", .line = 3 } };
    const whole_file: Disable = .{ .line = 1, .kind = .from_here, .rules = &.{ "rule_a", "rule_b" } };
    const unused = try unusedRules(arena, whole_file, &hits);
    try std.testing.expectEqual(@as(usize, 1), unused.len);
    try std.testing.expectEqualStrings("rule_b", unused[0]);
    const next_line: Disable = .{ .line = 2, .kind = .next_line, .rules = &.{"rule_c"} };
    try std.testing.expectEqual(@as(usize, 0), (try unusedRules(arena, next_line, &hits)).len);
    const wrong_line: Disable = .{ .line = 5, .kind = .next_line, .rules = &.{"rule_c"} };
    try std.testing.expectEqual(@as(usize, 1), (try unusedRules(arena, wrong_line, &hits)).len);
}

test "the copy keeps every line and loses only the comment" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cut = try cutDisables(arena, "a();\nb(); // " ++ keyword ++ "-current-line r - why\n// " ++ keyword ++ " r\n");
    try std.testing.expectEqualStrings("a();\nb(); // \n// \n", cut);
}
