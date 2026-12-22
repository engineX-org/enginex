//! Small file helpers on top of libc, so the engine does not depend on the churn in std.Io.
const std = @import("std");
const build_options = @import("build_options");
const paths = @import("platform/paths.zig");

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fwrite(ptr: [*]const u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fseek(f: *FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *FILE) c_long;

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

var root_buf: [1024]u8 = undefined;
var root_len: usize = 0;

/// Sets the folder `assetPath` resolves against.
pub fn setAssetRoot(path: []const u8) void {
    @memcpy(root_buf[0..path.len], path);
    root_len = path.len;
}

/// Sets the asset root to the first of `candidates` (paths relative to the working directory) that
/// holds the file `marker`. False, with the root unchanged, when none does. An example lists the
/// folders its assets are in when it runs from the repository root, from its own folder and from
/// `zig-out/bin`.
pub fn findAssetRoot(candidates: []const []const u8, marker: []const u8) bool {
    for (candidates) |dir| {
        var buf: [1024]u8 = undefined;
        const probe = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, marker }, 0) catch continue;
        if (!exists(probe)) continue;
        setAssetRoot(dir);
        return true;
    }
    return false;
}

/// The folder of the game's source files (scenes, render graph, styles), as the build saw it. Debug
/// and editor builds read and write files there. A shipping build (an optimized build without the
/// editor) leaves it empty so that no path of the build machine ends up in the binary.
pub const project_dir: []const u8 = blk: {
    const d = build_options.project_dir;
    break :blk if (std.mem.endsWith(u8, d, "/.")) d[0 .. d.len - 2] else d;
};

/// The file `rel` (written with a leading slash, such as "/render.zon") below `project_dir`, or null in
/// a shipping build, where the game reads its embedded copy.
pub fn projectFile(comptime rel: [:0]const u8) ?[:0]const u8 {
    if (project_dir.len == 0) return null;
    return project_dir ++ rel;
}

fn dirExists(path: []const u8) bool {
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// Sets the asset root the build gave the game (`GameOptions.assets`): that folder in the source
/// tree when it exists (a shipping build does not know it), else `assets` next to the executable
/// (where the build installs a copy), else `assets` in the working directory. False, with the root
/// unchanged, when none exists.
pub fn useDefaultAssetRoot() bool {
    if (build_options.assets_dir.len > 0 and dirExists(build_options.assets_dir)) {
        setAssetRoot(build_options.assets_dir);
        return true;
    }
    const io = std.Io.Threaded.global_single_threaded.io();
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.process.executableDirPath(io, &exe_buf)) |n| {
        var buf: [1024]u8 = undefined;
        const next_to_exe = std.fmt.bufPrint(&buf, "{s}/assets", .{exe_buf[0..n]}) catch "";
        if (next_to_exe.len > 0 and dirExists(next_to_exe)) {
            setAssetRoot(next_to_exe);
            return true;
        }
    } else |_| {}
    if (dirExists("assets")) {
        setAssetRoot("assets");
        return true;
    }
    return false;
}

/// The folder `assetPath` resolves against.
pub fn assetRoot() []const u8 {
    return root_buf[0..root_len];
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

/// Where the bytes of an asset come from. The engine reads every model and texture of the asset root
/// through `asset_io`, so a platform with its own file system (a console, a package, a network
/// mount) replaces the two functions and nothing else changes. Both are called from worker threads
/// while assets stream, so they must be thread safe. `read` returns bytes allocated with `alloc`.
pub const AssetIo = struct {
    ctx: ?*anyopaque = null,
    read: *const fn (ctx: ?*anyopaque, rel: []const u8) ?[]u8,
    /// The size of the file in bytes, without reading it.
    size: *const fn (ctx: ?*anyopaque, rel: []const u8) ?u64,
};

fn fsRead(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    var buf: [1024]u8 = undefined;
    return readFile(assetPath(&buf, rel));
}

fn fsSize(_: ?*anyopaque, rel: []const u8) ?u64 {
    var buf: [1024]u8 = undefined;
    const path = assetPath(&buf, rel);
    const f = fopen(path.ptr, "rb") orelse return null;
    defer _ = fclose(f);
    _ = fseek(f, 0, 2);
    return @intCast(ftell(f));
}

/// The default: files below the asset root, through libc.
pub const fs_io: AssetIo = .{ .read = fsRead, .size = fsSize };

/// The back end in use. Set it before the first asset loads.
pub var asset_io: AssetIo = fs_io;

pub fn readAsset(rel: []const u8) ?[]u8 {
    return asset_io.read(asset_io.ctx, rel);
}

/// The size of an asset file in bytes, or null when it does not exist.
pub fn assetSize(rel: []const u8) ?u64 {
    return asset_io.size(asset_io.ctx, rel);
}

/// The modification time of an asset file in nanoseconds since the epoch, or 0 when the file is not on the
/// file system (another back end, a packaged asset) or the platform does not say.
pub fn assetModified(rel: []const u8) i96 {
    var buf: [1024]u8 = undefined;
    const full = assetPath(&buf, rel);
    const io = std.Io.Threaded.global_single_threaded.io();
    const info = std.Io.Dir.cwd().statFile(io, full, .{}) catch return 0;
    return info.mtime.nanoseconds;
}

pub fn writeFile(path: [:0]const u8, data: []const u8) bool {
    const f = fopen(path.ptr, "wb") orelse return false;
    defer _ = fclose(f);
    return fwrite(data.ptr, 1, data.len, f) == data.len;
}

/// Appends the files below `dir_path` (relative to the working directory) whose names end in `ext` to
/// `out`, as paths relative to `dir_path` with `/` separators, sorted. Folders that start with a dot
/// are skipped. The strings belong to `gpa`. This is how the editor lists scenes, styles and textures,
/// on every platform the engine builds for.
pub fn listFiles(gpa: std.mem.Allocator, dir_path: []const u8, ext: []const u8, out: *std.ArrayList([]u8)) !void {
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return error.CannotList;
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    const first = out.items.len;
    walk: while (walker.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ext)) continue;
        var parts = std.mem.tokenizeAny(u8, entry.path, "/\\");
        while (parts.next()) |part| {
            if (part.len > 0 and part[0] == '.') continue :walk;
        }
        const copy = try gpa.dupe(u8, entry.path);
        for (copy) |*ch| {
            if (ch.* == '\\') ch.* = '/';
        }
        out.append(gpa, copy) catch {
            gpa.free(copy);
            return error.OutOfMemory;
        };
    }
    std.mem.sort([]u8, out.items[first..], {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
}

/// mkdir -p for the directories in front of the last path component.
pub fn makeParentDirs(path: []const u8) void {
    var buf: [1024]u8 = undefined;
    var i: usize = 1;
    while (i < path.len and i < buf.len - 1) : (i += 1) {
        if (std.mem.indexOfScalar(u8, paths.separators, path[i]) == null) continue;
        @memcpy(buf[0..i], path[0..i]);
        buf[i] = 0;
        paths.makeDir(buf[0..i :0]);
    }
}

pub fn env(name: [:0]const u8) ?[]const u8 {
    return paths.ProcessEnv.get(.{}, name);
}

pub fn makeDir(path: [:0]const u8) void {
    paths.makeDir(path);
}

var app_name_buf: [64]u8 = undefined;
var app_name_len: usize = 0;

/// Names the per-user folder. Set by `app.run` from `Config.app_name`.
pub fn setAppName(name: []const u8) void {
    const n = @min(name.len, app_name_buf.len);
    @memcpy(app_name_buf[0..n], name[0..n]);
    app_name_len = n;
}

pub fn appName() []const u8 {
    return if (app_name_len == 0) "Game" else app_name_buf[0..app_name_len];
}

/// Path of `name` inside the per-user data directory (see platform/paths.zig). Creates the directory.
pub fn userPath(buf: []u8, name: []const u8) [:0]const u8 {
    var dir_buf: [512]u8 = undefined;
    const dir = paths.userDir(&dir_buf, appName());
    const sep = paths.separators[paths.separators.len - 1];
    const full = std.fmt.bufPrintSentinel(buf, "{s}{c}{s}", .{ dir, sep, name }, 0) catch unreachable;
    makeParentDirs(full);
    return full;
}

extern "c" fn time(t: ?*c_long) c_long;

/// Seed for the global random source.
pub fn timeSeed() u64 {
    return @intCast(time(null));
}
