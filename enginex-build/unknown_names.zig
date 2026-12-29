const std = @import("std");

fn hasEnding(name: []const u8, endings: []const []const u8) bool {
    for (endings) |ext| if (std.mem.endsWith(u8, name, ext)) return true;
    return false;
}

pub const Text = struct { path: []const u8, text: [:0]const u8 };
pub const Missing = struct { file: []const u8, name: []const u8 };

/// The strings of `files` that end in one of `endings` and name no path of `known`, once per file and name.
pub fn unknown(arena: std.mem.Allocator, o: struct { files: []const Text, known: []const []const u8, endings: []const []const u8 }) []const Missing {
    var out: std.ArrayList(Missing) = .empty;
    for (o.files) |f| {
        var tokens: std.zig.Tokenizer = .init(f.text);
        while (true) {
            const t = tokens.next();
            if (t.tag == .eof) break;
            if (t.tag != .string_literal) continue;
            const name = std.zig.string_literal.parseAlloc(arena, f.text[t.loc.start..t.loc.end]) catch continue;
            if (name.len == 0 or !hasEnding(name, o.endings)) continue;
            const is_known = for (o.known) |k| {
                if (std.mem.eql(u8, k, name)) break true;
            } else false;
            if (is_known) continue;
            const seen = for (out.items) |m| {
                if (std.mem.eql(u8, m.file, f.path) and std.mem.eql(u8, m.name, name)) break true;
            } else false;
            if (!seen) out.append(arena, .{ .file = f.path, .name = name }) catch @panic("oom");
        }
    }
    return out.items;
}

test "unknown lists each unknown data file name once per file and skips known ones (a failing configure is unreachable from zig build test)" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files = [_]Text{
        .{ .path = "a.scene", .text = ".{ .p = \"x/walk.anim2d\", .q = \"x/walk.anim2d\", .r = \"x/gone.timeline\", .t = \"art/hero.png\", .u = \"s/rock.style\" } // \"c/comment.timeline\"" },
        .{ .path = "b.zon", .text = ".{ .p = \"x/walk.anim2d\", .q = \"x/gone.timeline\" }" },
    };
    const got = unknown(arena, .{ .files = &files, .known = &.{"x/walk.anim2d"}, .endings = &.{ ".anim2d", ".timeline", ".style" } });
    const want = [_]Missing{
        .{ .file = "a.scene", .name = "x/gone.timeline" },
        .{ .file = "a.scene", .name = "s/rock.style" },
        .{ .file = "b.zon", .name = "x/gone.timeline" },
    };
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try std.testing.expectEqualStrings(w.file, g.file);
        try std.testing.expectEqualStrings(w.name, g.name);
    }
    try std.testing.expectEqual(@as(usize, 0), unknown(arena, .{ .files = &files, .known = &.{ "x/walk.anim2d", "x/gone.timeline" }, .endings = &.{ ".anim2d", ".timeline" } }).len);
}
