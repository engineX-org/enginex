//! The strings of a scene or prefab file that name a project file: a `.prefab`, a component field such
//! as `Sprite2D.texture`, and a field of a game's own component that holds a path. A string names the
//! file when it is the file's path, relative to the folder the game reads it from, and it names a file
//! of a folder when it starts with the folder's path and a `/`. `rewrite` changes those strings and
//! keeps every other byte of the text.
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Move = struct {
    from: []const u8,
    to: []const u8,
    /// `from` is a folder: the move changes the paths below it.
    folder: bool,

    pub fn hits(mv: Move, path: []const u8) bool {
        if (!mv.folder) return std.mem.eql(u8, path, mv.from);
        return path.len > mv.from.len and std.mem.startsWith(u8, path, mv.from) and path[mv.from.len] == '/';
    }

    /// The path that `path` has after the move, or null when the move leaves it. The result is `to`
    /// or is written to `buf`; null too when it does not fit.
    pub fn apply(mv: Move, buf: []u8, path: []const u8) ?[]const u8 {
        if (!mv.hits(path)) return null;
        if (!mv.folder) return mv.to;
        return std.mem.print(buf, "{s}{s}", .{ mv.to, path[mv.from.len..] }) catch null;
    }

    /// The path that `path` has after the move, copied into `a`, or `path` itself when the move
    /// leaves it.
    pub fn moved(mv: Move, a: Allocator, path: []const u8) Allocator.Error![]const u8 {
        var buf: [1024]u8 = undefined;
        return a.dupe(u8, mv.apply(&buf, path) orelse return path);
    }

    pub fn back(mv: Move) Move {
        return .{ .from = mv.to, .to = mv.from, .folder = mv.folder };
    }
};

const Hit = struct { start: usize, end: usize, path: []const u8 };

const Hits = struct {
    a: Allocator,
    text: [:0]const u8,
    move: Move,
    tokens: std.zig.Tokenizer,

    fn next(h: *Hits) Allocator.Error!?Hit {
        while (true) {
            const t = h.tokens.next();
            if (t.tag == .eof) return null;
            if (t.tag != .string_literal) continue;
            const value = std.zig.string_literal.parseAlloc(h.a, h.text[t.loc.start..t.loc.end]) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidLiteral => continue,
            };
            if (h.move.hits(value)) return .{ .start = t.loc.start, .end = t.loc.end, .path = value };
        }
    }
};

/// Whether a string of `text` names the file `path`, or a file below it when `folder` is set. `a` is
/// an arena.
pub fn names(o: struct { a: Allocator, text: [:0]const u8, path: []const u8, folder: bool }) Allocator.Error!bool {
    var hits: Hits = .{ .a = o.a, .text = o.text, .move = .{ .from = o.path, .to = "", .folder = o.folder }, .tokens = .init(o.text) };
    return try hits.next() != null;
}

/// `text` with the strings that name a path `move` changes naming the new path, or null when no
/// string does. `a` is an arena: the result and the scratch memory belong to it.
pub fn rewrite(o: struct { a: Allocator, text: [:0]const u8, move: Move }) Allocator.Error!?[]u8 {
    var hits: Hits = .{ .a = o.a, .text = o.text, .move = o.move, .tokens = .init(o.text) };
    var out: std.Io.Writer.Allocating = .init(o.a);
    var at: usize = 0;
    var changed = false;
    while (try hits.next()) |hit| {
        var buf: [1024]u8 = undefined;
        const new = o.move.apply(&buf, hit.path) orelse continue;
        out.writer.print("{s}\"{f}\"", .{ o.text[at..hit.start], std.zig.fmtString(new) }) catch return error.OutOfMemory;
        at = hit.end;
        changed = true;
    }
    if (!changed) return null;
    out.writer.writeAll(o.text[at..]) catch return error.OutOfMemory;
    return out.written();
}

test "asset_refs: a move changes the strings that are the file's path or lie below the folder, and no other byte (a parser: scene text is too varied to cover through the editor)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\.{ .entities = .{
        \\    .{ .id = 1, .prefab = "prefabs/box.scene" }, // prefabs/box.scene
        \\    .{ .id = 2, .name = "prefabs", .components = .{ .Sprite2D = .{ .texture = "art/box.png" }, .Door = .{ .next = "prefabs/box.scene.bak" } } },
        \\} }
    ;
    const Case = struct { move: Move, old: ?[]const u8, new: []const u8 = "" };
    for ([_]Case{
        .{ .move = .{ .from = "prefabs/box.scene", .to = "things/crate.scene", .folder = false }, .old = "= \"prefabs/box.scene\"", .new = "= \"things/crate.scene\"" },
        .{ .move = .{ .from = "prefabs", .to = "things", .folder = true }, .old = "\"prefabs/", .new = "\"things/" },
        .{ .move = .{ .from = "art", .to = "img/\"new\"", .folder = true }, .old = "\"art/box.png\"", .new = "\"img/\\\"new\\\"/box.png\"" },
        .{ .move = .{ .from = "prefabs", .to = "things", .folder = false }, .old = "\"prefabs\"", .new = "\"things\"" },
        .{ .move = .{ .from = "prefabs/box", .to = "x", .folder = true }, .old = null },
        .{ .move = .{ .from = "box.png", .to = "x.png", .folder = false }, .old = null },
    }) |case| {
        const got = try rewrite(.{ .a = a, .text = text, .move = case.move });
        try std.testing.expectEqual(case.old != null, try names(.{ .a = a, .text = text, .path = case.move.from, .folder = case.move.folder }));
        const old = case.old orelse {
            try std.testing.expectEqual(@as(?[]u8, null), got);
            continue;
        };
        const want = try std.mem.replaceOwned(u8, a, text, old, case.new);
        try std.testing.expectEqualStrings(want, got.?);
    }
}
