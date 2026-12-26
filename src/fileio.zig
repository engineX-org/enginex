//! Small file helpers on top of libc, so the engine does not depend on the churn in std.Io.
const build_options = @import("build_options");
const log = @import("log.zig");
const paths = @import("platform/paths.zig");
const std = @import("std");

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fwrite(ptr: [*]const u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn fseek(f: *FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *FILE) c_long;

/// Global allocator. With `-Dprofile=true` it wraps the C allocator and counts calls and bytes
/// (atomic counters, read per frame by the profiler); otherwise it is the C allocator.
pub const alloc: std.mem.Allocator = if (build_options.profiler) .{ .ptr = undefined, .vtable = &counting_vtable } else std.heap.c_allocator;

/// The allocator of engine internals that the profiler's memory counters leave out: `alloc` counts what it hands out, this one does not.
pub const uncounted: std.mem.Allocator = .{ .ptr = undefined, .vtable = std.heap.c_allocator.vtable };

pub const MemStats = struct { allocs: u64 = 0, frees: u64 = 0, bytes: u64 = 0, live: u64 = 0 };

const Counters = struct {
    allocs: std.atomic.Value(u64) = .init(0),
    frees: std.atomic.Value(u64) = .init(0),
    bytes: std.atomic.Value(u64) = .init(0),
    live: std.atomic.Value(u64) = .init(0),
};
var counters: Counters = .{};

/// What the counting allocator has counted so far. The counters are atomic, so threads may allocate and free while it reads;
/// the four values are read one after another, not as one snapshot.
pub fn memStats() MemStats {
    return .{
        .allocs = counters.allocs.load(.monotonic),
        .frees = counters.frees.load(.monotonic),
        .bytes = counters.bytes.load(.monotonic),
        .live = counters.live.load(.monotonic),
    };
}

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
        _ = counters.allocs.fetchAdd(1, .monotonic);
        _ = counters.bytes.fetchAdd(len, .monotonic);
        _ = counters.live.fetchAdd(len, .monotonic);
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
    _ = counters.frees.fetchAdd(1, .monotonic);
    _ = counters.live.fetchSub(buf.len, .monotonic);
}

fn grew(old: usize, new: usize) void {
    if (new >= old) {
        _ = counters.live.fetchAdd(new - old, .monotonic);
        _ = counters.bytes.fetchAdd(new - old, .monotonic);
    } else {
        _ = counters.live.fetchSub(old - new, .monotonic);
    }
}

test "fileio: the counting allocator keeps exact counts while several threads allocate and free (a plain counter loses updates)" {
    const counting: std.mem.Allocator = .{ .ptr = undefined, .vtable = &counting_vtable };
    const before = memStats();
    const Worker = struct {
        fn run(a: std.mem.Allocator) void {
            var kept: [8][]u8 = undefined;
            for (0..40000) |i| {
                const slot = i % kept.len;
                if (i >= kept.len) a.free(kept[slot]);
                kept[slot] = a.alloc(u8, 16 + i % 48) catch return;
            }
            for (kept) |k| a.free(k);
        }
    };
    var threads: [8]std.Thread = undefined;
    for (&threads) |*t| t.* = std.Thread.spawn(.{}, Worker.run, .{counting}) catch return error.SkipZigTest;
    for (threads) |t| t.join();
    const after = memStats();
    try std.testing.expectEqual(before.live, after.live);
    try std.testing.expectEqual(@as(u64, 8 * 40000), after.allocs - before.allocs);
    try std.testing.expectEqual(@as(u64, 8 * 40000), after.frees - before.frees);
}

var root_buf: [1024]u8 = undefined;
var root_len: usize = 0;

/// Sets the folder `assetPath` resolves against.
pub fn setAssetRoot(path: []const u8) void {
    @memcpy(root_buf[0..path.len], path);
    root_len = path.len;
}

/// The folder of the game's source files (scenes, render graph, styles), as the build saw it. Debug
/// and editor builds read and write files there. A shipping build (an optimized build without the
/// editor) leaves it empty so that no path of the build machine ends up in the binary.
pub const project_dir: []const u8 = blk: {
    const d = build_options.project_dir;
    break :blk if (std.mem.endsWith(u8, d, "/.")) d[0 .. d.len - 2] else d;
};

/// The path of the file `rel` in the folder `root`, zero-terminated in `buf`, or null when it does not fit. Every file
/// of the project and of the asset folder gets its path here, from a root that does not depend on the working
/// directory: `project_dir`, `assetRoot()` or the folder an editor document was opened on.
pub fn pathIn(buf: []u8, root: []const u8, rel: []const u8) ?[:0]const u8 {
    return std.mem.printSentinel(buf, "{s}/{s}", .{ root, rel }, 0) catch null;
}

/// The path of the file `rel` in the project folder (`"scenes/main.scene"`, `"render.zon"`), or null in a
/// shipping build, where the game reads its embedded copy.
pub fn projectPath(buf: []u8, rel: []const u8) ?[:0]const u8 {
    if (project_dir.len == 0) return null;
    return pathIn(buf, project_dir, rel);
}

/// The part of the absolute path `path` below the folder `root`, or null when `path` is not below it. This is
/// how a path the user gives turns into the name the project knows the file by.
pub fn below(root: []const u8, path: []const u8) ?[]const u8 {
    if (root.len == 0 or path.len <= root.len + 1 or !std.mem.startsWith(u8, path, root)) return null;
    if (std.mem.findScalar(u8, paths.separators, path[root.len]) == null) return null;
    return path[root.len + 1 ..];
}

/// `path` as an absolute path in `buf`: a relative one is taken from the working directory, the way a shell
/// reads an argument. Only a path from the command line goes through here. Null when it does not fit.
pub fn absolute(buf: []u8, path: []const u8) ?[]const u8 {
    const io = std.Io.Threaded.global_single_threaded.io();
    var cwd_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = std.process.currentPath(io, &cwd_buf) catch return null;
    var fba: std.heap.FixedBufferAllocator = .init(buf);
    return std.Io.Dir.path.resolveAlloc(fba.allocator(), &.{ cwd_buf[0..n], path }) catch null;
}

fn dirExists(path: []const u8) bool {
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// Sets the asset root the build gave the game (`GameOptions.assets`): that folder in the source
/// tree when it exists (a shipping build does not know it), else `assets` next to the executable
/// (where the build installs a copy). A shipping build also tries `assets` in the working directory;
/// a build that knows its project folder never looks there. False, with the root unchanged, when none
/// exists.
pub fn useDefaultAssetRoot() bool {
    if (build_options.assets_dir.len > 0 and dirExists(build_options.assets_dir)) {
        setAssetRoot(build_options.assets_dir);
        return true;
    }
    const io = std.Io.Threaded.global_single_threaded.io();
    var exe_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    if (std.process.executableDirPath(io, &exe_buf)) |n| {
        var buf: [1024]u8 = undefined;
        const next_to_exe = std.mem.print(&buf, "{s}/assets", .{exe_buf[0..n]}) catch "";
        if (next_to_exe.len > 0 and dirExists(next_to_exe)) {
            setAssetRoot(next_to_exe);
            return true;
        }
    } else |err| log.debug("assets: cannot find the executable folder: {s}", .{@errorName(err)});
    if (project_dir.len == 0 and dirExists("assets")) {
        setAssetRoot("assets");
        return true;
    }
    return false;
}

/// The folder `assetPath` resolves against.
pub fn assetRoot() []const u8 {
    return root_buf[0..root_len];
}

/// The folder of the project that the build writes generated files in (`SheetSource` in `enginex-build/game.zig`). An asset below it
/// that is not in the asset root is read from the project folder, so a run from the source tree finds it; the
/// installed assets hold a copy.
pub const generated_dir = ".enginex";

pub fn assetPath(buf: []u8, rel: []const u8) [:0]const u8 {
    const path = pathIn(buf, root_buf[0..root_len], rel).?;
    if (project_dir.len > 0 and std.mem.startsWith(u8, rel, generated_dir ++ "/") and !exists(path)) {
        return projectPath(buf, rel).?;
    }
    return path;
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

/// Appends the files below the folder `dir_path` whose names end in `ext` to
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
        if (std.mem.findScalar(u8, paths.separators, path[i]) == null) continue;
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

/// Names the per-user folder.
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
    const full = std.mem.printSentinel(buf, "{s}{c}{s}", .{ dir, sep, name }, 0) catch @panic("print buffer too small");
    makeParentDirs(full);
    return full;
}

extern "c" fn time(t: ?*c_long) c_long;

/// Seed for the global random source.
pub fn timeSeed() u64 {
    return @intCast(time(null));
}
