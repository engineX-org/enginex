//! Small file helpers on top of libc, so the engine does not depend on the churn in std.Io.
const std = @import("std");

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fwrite(ptr: [*]const u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fseek(f: *FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *FILE) c_long;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;

pub const alloc = std.heap.c_allocator;

var root_buf: [512]u8 = undefined;
var root_len: usize = 0;

/// Assets stay in the Godot project (`game/`) so both versions share one copy.
pub fn setAssetRoot(path: []const u8) void {
    @memcpy(root_buf[0..path.len], path);
    root_len = path.len;
}

pub fn assetPath(buf: []u8, rel: []const u8) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ root_buf[0..root_len], rel }, 0) catch unreachable;
}

pub fn exists(path: [:0]const u8) bool {
    const f = fopen(path.ptr, "rb") orelse return false;
    _ = fclose(f);
    return true;
}

pub fn assetExists(rel: []const u8) bool {
    var buf: [1024]u8 = undefined;
    return exists(assetPath(&buf, rel));
}

pub fn readFile(path: [:0]const u8) ?[]u8 {
    const f = fopen(path.ptr, "rb") orelse return null;
    defer _ = fclose(f);
    _ = fseek(f, 0, 2);
    const n: usize = @intCast(ftell(f));
    _ = fseek(f, 0, 0);
    const mem = alloc.alloc(u8, n) catch return null;
    if (fread(mem.ptr, 1, n, f) != n) {
        alloc.free(mem);
        return null;
    }
    return mem;
}

pub fn readAsset(rel: []const u8) ?[]u8 {
    var buf: [1024]u8 = undefined;
    return readFile(assetPath(&buf, rel));
}

pub fn writeFile(path: [:0]const u8, data: []const u8) bool {
    const f = fopen(path.ptr, "wb") orelse return false;
    defer _ = fclose(f);
    return fwrite(data.ptr, 1, data.len, f) == data.len;
}

pub fn env(name: [:0]const u8) ?[]const u8 {
    const p = getenv(name.ptr) orelse return null;
    return std.mem.span(p);
}

pub fn makeDir(path: [:0]const u8) void {
    _ = mkdir(path.ptr, 0o755);
}

/// Per-user settings directory (macOS: ~/Library/Application Support/CourierZig).
pub fn userPath(buf: []u8, name: []const u8) [:0]const u8 {
    const home = env("HOME") orelse ".";
    var dir_buf: [512]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&dir_buf, "{s}/Library/Application Support/CourierZig", .{home}, 0) catch unreachable;
    makeDir(dir);
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, name }, 0) catch unreachable;
}

extern "c" fn time(t: ?*c_long) c_long;

/// Seed for the global random source (Godot's randomize()).
pub fn timeSeed() u64 {
    return @intCast(time(null));
}
