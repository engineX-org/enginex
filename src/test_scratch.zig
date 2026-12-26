//! Paths given to the methods are relative to the folder, with `/` separators.
const fileio = @import("fileio.zig");
const std = @import("std");

pub const Scratch = struct {
    tmp: std.testing.TmpDir,
    path_buf: [48]u8,
    path_len: usize,

    pub fn init() !Scratch {
        var s: Scratch = .{ .tmp = std.testing.tmpDir(.{}), .path_buf = @splat(0), .path_len = 0 };
        errdefer s.tmp.cleanup();
        s.path_len = (try std.mem.print(&s.path_buf, ".zig-cache/tmp/{s}", .{&s.tmp.sub_path})).len;
        return s;
    }

    pub fn deinit(s: *Scratch) void {
        s.tmp.cleanup();
    }

    /// The folder, relative to the working directory. Valid while the `Scratch` stays where it is.
    pub fn path(s: *const Scratch) []const u8 {
        return s.path_buf[0..s.path_len];
    }

    pub fn pathOf(s: *const Scratch, buf: []u8, rel: []const u8) ![:0]const u8 {
        return std.mem.printSentinel(buf, "{s}/{s}", .{ s.path(), rel }, 0);
    }

    pub fn write(s: *const Scratch, rel: []const u8, bytes: []const u8) !void {
        var buf: [512]u8 = undefined;
        const full = try s.pathOf(&buf, rel);
        fileio.makeParentDirs(full);
        if (!fileio.writeFile(full, bytes)) return error.TestUnexpectedResult;
    }

    /// The file's bytes, which the caller frees with `fileio.alloc`. A missing file is
    /// `error.TestUnexpectedResult`.
    pub fn read(s: *const Scratch, rel: []const u8) ![]u8 {
        var buf: [512]u8 = undefined;
        return fileio.readFile(try s.pathOf(&buf, rel)) orelse error.TestUnexpectedResult;
    }

    pub fn remove(s: *const Scratch, rel: []const u8) void {
        s.tmp.dir.deleteFile(std.testing.io, rel) catch |err| switch (err) {
            error.FileNotFound => return,
            else => @panic(@errorName(err)),
        };
    }

    pub fn expectFile(s: *const Scratch, rel: []const u8, want: []const u8) !void {
        const got = try s.read(rel);
        defer fileio.alloc.free(got);
        try std.testing.expectEqualStrings(want, got);
    }

    pub fn expectReplaced(s: *const Scratch, o: struct { rel: []const u8, original: []const u8, old: []const u8, new: []const u8, expected_count: ?usize = null }) !void {
        const want = try std.mem.replaceOwned(u8, std.testing.allocator, o.original, o.old, o.new);
        defer std.testing.allocator.free(want);
        if (o.expected_count) |n| {
            try std.testing.expectEqual(n, std.mem.count(u8, o.original, o.old));
        } else {
            try std.testing.expect(!std.mem.eql(u8, want, o.original));
        }
        try s.expectFile(o.rel, want);
    }
};
