//! Small file helpers on top of libc, so the engine does not depend on the churn in std.Io.
const std = @import("std");
const build_options = @import("build_options");

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fwrite(ptr: [*]const u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fseek(f: *FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *FILE) c_long;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;

/// Global allocator. With `-Dprofile=true` it wraps the C allocator and counts calls and bytes
/// (single-threaded counters, read per frame by the profiler); otherwise it is the C allocator.
pub const alloc: std.mem.Allocator = if (build_options.profile) .{ .ptr = undefined, .vtable = &counting_vtable } else std.heap.c_allocator;

pub const MemStats = struct { allocs: u64 = 0, frees: u64 = 0, bytes: u64 = 0, live: u64 = 0 };
pub var mem_stats: MemStats = .{};

const base = std.heap.c_allocator;
const counting_vtable: std.mem.Allocator.VTable = .{
    .alloc = countAlloc,
    .resize = countResize,
    .remap = countRemap,
    .free = countFree,
};

fn countAlloc(_: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
    const p = base.vtable.alloc(base.ptr, len, al, ra);
    if (p != null) {
        mem_stats.allocs += 1;
        mem_stats.bytes += len;
        mem_stats.live += len;
    }
    return p;
}

fn countResize(_: *anyopaque, buf: []u8, al: std.mem.Alignment, new_len: usize, ra: usize) bool {
    const ok = base.vtable.resize(base.ptr, buf, al, new_len, ra);
    if (ok) grew(buf.len, new_len);
    return ok;
}

fn countRemap(_: *anyopaque, buf: []u8, al: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
    const p = base.vtable.remap(base.ptr, buf, al, new_len, ra);
    if (p != null) grew(buf.len, new_len);
    return p;
}

fn countFree(_: *anyopaque, buf: []u8, al: std.mem.Alignment, ra: usize) void {
    base.vtable.free(base.ptr, buf, al, ra);
    mem_stats.frees += 1;
    mem_stats.live -%= buf.len;
}

fn grew(old: usize, new: usize) void {
    mem_stats.live = mem_stats.live -% old +% new;
    if (new > old) mem_stats.bytes += new - old;
}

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

/// mkdir -p for the directories in front of the last path component.
pub fn makeParentDirs(path: []const u8) void {
    var buf: [1024]u8 = undefined;
    var i: usize = 1;
    while (i < path.len and i < buf.len - 1) : (i += 1) {
        if (path[i] != '/') continue;
        @memcpy(buf[0..i], path[0..i]);
        buf[i] = 0;
        _ = mkdir(@ptrCast(&buf), 0o755);
    }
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
