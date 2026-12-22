//! Where scene and prefab files come from: disk, `@embedFile` copies, or both.
const std = @import("std");

const Allocator = std.mem.Allocator;

/// Where files come from. A scene and its prefabs are found by path through one `Source`, so a
/// shipping build can serve them from `@embedFile` and a debug build from disk.
pub const Source = struct {
    ctx: ?*const anyopaque = null,
    /// Returns the file's bytes, allocated with `gpa` and zero-terminated, or null.
    readFn: *const fn (ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8,

    pub const none: Source = .{ .readFn = struct {
        fn f(_: ?*const anyopaque, _: Allocator, _: []const u8) ?[:0]u8 {
            return null;
        }
    }.f };

    pub fn read(s: Source, gpa: Allocator, path: []const u8) ?[:0]u8 {
        if (editor_overlay) |o| {
            if (o.readFn(o.ctx, gpa, path)) |bytes| return bytes;
        }
        return s.readFn(s.ctx, gpa, path);
    }
};

/// Files the editor serves in place of the game's own: a prefab it wrote somewhere the game does not
/// read from, or the old text of a prefab while an undo went back past its save. Every `Source.read`
/// looks here first, so a game that builds a new `Prefabs` on each reload reads them too. Null outside
/// the editor.
pub var editor_overlay: ?Source = null;

/// A zero-terminated copy of `bytes`.
pub fn dupeZ(gpa: Allocator, bytes: []const u8) Allocator.Error![:0]u8 {
    const buf = try gpa.allocSentinel(u8, bytes.len, 0);
    @memcpy(buf, bytes);
    return buf;
}

pub const EmbeddedFile = struct { path: []const u8, bytes: [:0]const u8 };

/// Files compiled into the binary: `.{ .path = "prefabs/x.scene", .bytes = @embedFile("prefabs/x.scene") }`.
pub const EmbeddedSource = struct {
    files: []const EmbeddedFile,

    pub fn source(s: *const EmbeddedSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const EmbeddedSource = @ptrCast(@alignCast(ctx.?));
        for (s.files) |f| {
            if (std.mem.eql(u8, f.path, path)) return dupeZ(gpa, f.bytes) catch null;
        }
        return null;
    }
};

/// Files below a directory on disk. Debug builds use it so an edit shows up without a rebuild. An
/// empty `root` (a shipping build has no project folder) finds nothing.
pub const DiskSource = struct {
    root: []const u8,

    pub fn source(s: *const DiskSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const DiskSource = @ptrCast(@alignCast(ctx.?));
        if (s.root.len == 0) return null;
        const fileio = @import("../fileio.zig");
        var buf: [1024]u8 = undefined;
        const full = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ s.root, path }, 0) catch return null;
        const data = fileio.readFile(full) orelse return null;
        defer fileio.alloc.free(data);
        return dupeZ(gpa, data) catch null;
    }
};

/// Tries `first`, then `second`.
pub const LayeredSource = struct {
    first: Source,
    second: Source,

    pub fn source(s: *const LayeredSource) Source {
        return .{ .ctx = s, .readFn = read };
    }

    fn read(ctx: ?*const anyopaque, gpa: Allocator, path: []const u8) ?[:0]u8 {
        const s: *const LayeredSource = @ptrCast(@alignCast(ctx.?));
        return s.first.read(gpa, path) orelse s.second.read(gpa, path);
    }
};
