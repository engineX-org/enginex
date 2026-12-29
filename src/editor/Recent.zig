//! The scenes the editor opened last, newest first, kept in a text file of the user data folder with one
//! path below the source folder per line.
const fileio = @import("../fileio.zig");
const std = @import("std");

const Recent = @This();

pub const cap = 10;
pub const path_max = 160;

paths: [cap][path_max]u8 = @splat(@splat(0)),
lens: [cap]u8 = @splat(0),
n: usize = 0,

pub fn at(r: *const Recent, i: usize) []const u8 {
    return r.paths[i][0..r.lens[i]];
}

/// Puts `path` first. A path seen before moves up; the oldest falls off past `cap`. An empty path, or
/// one longer than `path_max`, is ignored.
pub fn add(r: *Recent, path: []const u8) void {
    if (path.len == 0 or path.len > path_max) return;
    var from = r.n;
    for (0..r.n) |i| if (std.mem.eql(u8, r.at(i), path)) {
        from = i;
        break;
    };
    if (from == r.n and r.n < cap) r.n += 1;
    const last = @min(from, cap - 1);
    var i = last;
    while (i > 0) : (i -= 1) {
        r.paths[i] = r.paths[i - 1];
        r.lens[i] = r.lens[i - 1];
    }
    r.paths[0] = @splat(0);
    @memcpy(r.paths[0][0..path.len], path);
    r.lens[0] = @intCast(path.len);
}

/// Gives entry `i` the path `path`. An empty path or one longer than `path_max` leaves the entry as it is.
pub fn set(r: *Recent, i: usize, path: []const u8) void {
    if (path.len == 0 or path.len > path_max) return;
    r.paths[i] = @splat(0);
    @memcpy(r.paths[i][0..path.len], path);
    r.lens[i] = @intCast(path.len);
}

/// Takes entry `i` out; the later ones move up.
pub fn remove(r: *Recent, i: usize) void {
    for (i..r.n - 1) |k| {
        r.paths[k] = r.paths[k + 1];
        r.lens[k] = r.lens[k + 1];
    }
    r.n -= 1;
}

/// Replaces the list with the first `cap` non-empty lines of the file. A missing file leaves it empty.
pub fn load(r: *Recent, file: [:0]const u8) void {
    r.* = .{};
    const bytes = fileio.readFile(file) orelse return;
    defer fileio.alloc.free(bytes);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    var read: [cap][]const u8 = undefined;
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0 or count == cap) continue;
        read[count] = line;
        count += 1;
    }
    while (count > 0) {
        count -= 1;
        r.add(read[count]);
    }
}

pub fn save(r: *const Recent, file: [:0]const u8) void {
    var buf: [cap * (path_max + 1)]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    for (0..r.n) |i| w.print("{s}\n", .{r.at(i)}) catch return;
    _ = fileio.writeFile(file, w.buffered());
}
