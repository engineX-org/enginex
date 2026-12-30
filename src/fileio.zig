//! Small file helpers on top of libc, so the engine does not depend on the churn in std.Io.
const build_options = @import("build_options");
const builtin = @import("builtin");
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
extern "c" fn system(cmd: [*:0]const u8) c_int;
extern "c" fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;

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
// zlinter-disable-next-line no_global_vars - the counting allocator is one per process: `alloc` is a constant that code with no run in reach allocates from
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

/// The folder of the game's source files (scenes, render graph, styles), as the build saw it. Debug
/// and editor builds read and write files there. A shipping build (an optimized build without the
/// editor) leaves it empty so that no path of the build machine ends up in the binary.
pub const project_dir: []const u8 = blk: {
    const d = build_options.project_dir;
    break :blk if (std.mem.endsWith(u8, d, "/.")) d[0 .. d.len - 2] else d;
};

/// The game's root source file, as the build saw it. Empty in a shipping build and for a game built
/// without `enginex-build/game.zig`.
pub const game_root: []const u8 = build_options.game_root;

/// What the editor's Rebuild and restart runs, one item per line: the build root, the zig executable,
/// the step and the `-D` options of this build. Null when the build named no run step.
pub const rebuild_spec: ?[]const u8 = if (build_options.rebuild.len > 0) build_options.rebuild else null;

/// The path of the file `rel` in the folder `root`, zero-terminated in `buf`, or null when it does not fit.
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

/// Whether the relative path `path` is `target` or a path below the folder `target`.
pub fn isOrBelow(path: []const u8, target: []const u8) bool {
    if (!std.mem.startsWith(u8, path, target)) return false;
    return path.len == target.len or path[target.len] == '/';
}

pub fn dirExists(path: []const u8) bool {
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// The folder of the project that the build writes generated files in (`SheetSource` in `enginex-build/game.zig`). An asset below it
/// that is not in the asset root is read from the project folder, so a run from the source tree finds it; the
/// installed assets hold a copy.
pub const generated_dir = ".enginex";

pub fn exists(path: [:0]const u8) bool {
    const f = fopen(path.ptr, "rb") orelse return false;
    _ = fclose(f);
    return true;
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

/// Where the bytes of an asset come from, for a platform with its own file system (a console, a package, a network
/// mount): set `AssetFiles.io` and the engine reads every model, texture and sound through it. Both functions are
/// called from worker threads while assets stream, so they must be thread safe. `read` returns bytes allocated with
/// `alloc`.
pub const AssetIo = struct {
    ctx: ?*anyopaque = null,
    read: *const fn (ctx: ?*anyopaque, rel: []const u8) ?[]u8,
    /// The size of the file in bytes, without reading it.
    size: *const fn (ctx: ?*anyopaque, rel: []const u8) ?u64,
    /// Opens the file for ranged reads and returns a handle for `readAt` and `close`, or null when it cannot be
    /// opened. A stream opens its file on the game thread, then calls `readAt` from the audio thread as it plays.
    open: *const fn (ctx: ?*anyopaque, rel: []const u8) ?*anyopaque,
    /// Copies the bytes of an open file from `offset` into `out` and returns how many it copied: `out.len`, fewer
    /// only at the end of the file. Two handles may be read at once.
    readAt: *const fn (ctx: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize,
    /// Releases a handle that `open` returned. Null for files held in memory, which have nothing to release.
    close: ?*const fn (ctx: ?*anyopaque, file: *anyopaque) void = null,
};

/// A file open for ranged reads: `AssetFiles.open` makes one and `close` ends it.
pub const File = struct {
    source: union(enum) { disk: *FILE, io: struct { io: AssetIo, handle: *anyopaque } },

    /// Reads up to `out.len` bytes from byte `offset`. The count is `out.len` unless the file ends first.
    pub fn readAt(f: *const File, offset: u64, out: []u8) usize {
        switch (f.source) {
            .disk => |file| {
                if (fseek(file, @intCast(offset), 0) != 0) return 0;
                return fread(out.ptr, 1, out.len, file);
            },
            .io => |o| return o.io.readAt(o.io.ctx, o.handle, offset, out),
        }
    }

    pub fn close(f: *File) void {
        switch (f.source) {
            .disk => |file| _ = fclose(file),
            .io => |o| if (o.io.close) |release| release(o.io.ctx, o.handle),
        }
    }
};

/// The part of `bytes` from `offset` that fits in `out`, copied into it, and its length. A `readAt` over
/// files held in memory is this.
pub fn copyAt(bytes: []const u8, offset: u64, out: []u8) usize {
    if (offset >= bytes.len) return 0;
    const n = @min(out.len, bytes.len - @as(usize, @intCast(offset)));
    @memcpy(out[0..n], bytes[@intCast(offset)..][0..n]);
    return n;
}

pub const AssetFiles = struct {
    root_buf: [1024]u8 = undefined,
    root_len: usize = 0,
    /// Null reads the files below the root through libc.
    io: ?AssetIo = null,

    pub fn setRoot(f: *AssetFiles, dir: []const u8) void {
        @memcpy(f.root_buf[0..dir.len], dir);
        f.root_len = dir.len;
    }

    pub fn root(f: *const AssetFiles) []const u8 {
        return f.root_buf[0..f.root_len];
    }

    /// Sets the asset root the build gave the game (`GameOptions.assets`): that folder in the source
    /// tree when it exists (a shipping build does not know it), else `assets` next to the executable
    /// (where the build installs a copy). A shipping build also tries `assets` in the working directory;
    /// a build that knows its project folder never looks there. False, with the root unchanged, when none
    /// exists.
    pub fn useDefaultRoot(f: *AssetFiles) bool {
        if (build_options.assets_dir.len > 0 and dirExists(build_options.assets_dir)) {
            f.setRoot(build_options.assets_dir);
            return true;
        }
        const io = std.Io.Threaded.global_single_threaded.io();
        var exe_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (std.process.executableDirPath(io, &exe_buf)) |n| {
            var buf: [1024]u8 = undefined;
            const next_to_exe = std.mem.print(&buf, "{s}/assets", .{exe_buf[0..n]}) catch "";
            if (next_to_exe.len > 0 and dirExists(next_to_exe)) {
                f.setRoot(next_to_exe);
                return true;
            }
        } else |err| log.debug("assets: cannot find the executable folder: {s}", .{@errorName(err)});
        if (project_dir.len == 0 and dirExists("assets")) {
            f.setRoot("assets");
            return true;
        }
        return false;
    }

    pub fn path(f: *const AssetFiles, buf: []u8, rel: []const u8) [:0]const u8 {
        const full = pathIn(buf, f.root(), rel).?;
        if (project_dir.len > 0 and std.mem.startsWith(u8, rel, generated_dir ++ "/") and !exists(full)) {
            return projectPath(buf, rel).?;
        }
        return full;
    }

    /// Whether the asset `rel` exists: through `io` when it is set, as `size` does.
    pub fn has(f: *const AssetFiles, rel: []const u8) bool {
        if (f.io != null) return f.size(rel) != null;
        var buf: [1024]u8 = undefined;
        return exists(f.path(&buf, rel));
    }

    /// The bytes of the asset `rel`, allocated with `alloc`, or null when it cannot be read.
    pub fn read(f: *const AssetFiles, rel: []const u8) ?[]u8 {
        if (f.io) |io| return io.read(io.ctx, rel);
        var buf: [1024]u8 = undefined;
        return readFile(f.path(&buf, rel));
    }

    /// Opens the asset `rel` for ranged reads, through `io` when it is set. Null when it cannot be opened.
    pub fn open(f: *const AssetFiles, rel: []const u8) ?File {
        if (f.io) |io| return .{ .source = .{ .io = .{ .io = io, .handle = io.open(io.ctx, rel) orelse return null } } };
        var buf: [1024]u8 = undefined;
        return .{ .source = .{ .disk = fopen(f.path(&buf, rel).ptr, "rb") orelse return null } };
    }

    pub fn size(f: *const AssetFiles, rel: []const u8) ?u64 {
        if (f.io) |io| return io.size(io.ctx, rel);
        var buf: [1024]u8 = undefined;
        const file = fopen(f.path(&buf, rel).ptr, "rb") orelse return null;
        defer _ = fclose(file);
        _ = fseek(file, 0, 2);
        return @intCast(ftell(file));
    }

    /// The modification time of an asset file in nanoseconds since the epoch, or 0 when the file is not on the
    /// file system (`io` is set) or the platform does not say.
    pub fn modified(f: *const AssetFiles, rel: []const u8) i96 {
        if (f.io != null) return 0;
        var buf: [1024]u8 = undefined;
        const full = f.path(&buf, rel);
        const io = std.Io.Threaded.global_single_threaded.io();
        const info = std.Io.Dir.cwd().statFile(io, full, .{}) catch return 0;
        return info.mtime.nanoseconds;
    }
};

/// `period` and the `dt` passed to `due` are in seconds. `due` returns true once `period` seconds of `dt`
/// have built up, then counts again from zero and drops the leftover time.
pub const Poll = struct {
    period: f64,
    elapsed: f64 = 0,
    signature: u64 = 0,

    pub fn due(p: *Poll, dt: f64) bool {
        p.elapsed += dt;
        if (p.elapsed < p.period) return false;
        p.elapsed = 0;
        return true;
    }

    /// Stores `signature` and returns whether it differs from the previous one. The first call compares against 0.
    pub fn changed(p: *Poll, signature: u64) bool {
        const differs = signature != p.signature;
        p.signature = signature;
        return differs;
    }
};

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
    return listBelow(.{ .gpa = gpa, .dir_path = dir_path, .kind = .file, .ext = ext, .out = out });
}

/// `listFiles` for the folders below `dir_path`, empty ones too.
pub fn listFolders(gpa: std.mem.Allocator, dir_path: []const u8, out: *std.ArrayList([]u8)) !void {
    return listBelow(.{ .gpa = gpa, .dir_path = dir_path, .kind = .directory, .ext = "", .out = out });
}

fn listBelow(o: struct { gpa: std.mem.Allocator, dir_path: []const u8, kind: std.Io.File.Kind, ext: []const u8, out: *std.ArrayList([]u8) }) !void {
    const gpa = o.gpa;
    const out = o.out;
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, o.dir_path, .{ .iterate = true }) catch return error.CannotList;
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    const first = out.items.len;
    walk: while (walker.next(io) catch null) |entry| {
        if (entry.kind != o.kind or !std.mem.endsWith(u8, entry.path, o.ext)) continue;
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

/// Moves the file or folder `from` to `to`, creating the folders in front of `to`. False when the
/// platform refuses, as it does when `to` is a folder that holds files.
pub fn move(from: [:0]const u8, to: [:0]const u8) bool {
    makeParentDirs(to);
    return rename(from.ptr, to.ptr) == 0;
}

/// Removes the folder `path` when it is empty. False when it is not, or is not a folder.
pub fn removeEmptyDir(path: []const u8) bool {
    const io = std.Io.Threaded.global_single_threaded.io();
    std.Io.Dir.cwd().deleteDir(io, path) catch return false;
    return true;
}

/// The shell command that shows the file or folder `path` in the platform's file manager: Finder with
/// the item selected on macOS, Explorer on Windows, and the handler of the folder (`xdg-open`)
/// elsewhere. Null when it does not fit in `buf`.
pub fn revealCommand(buf: []u8, path: []const u8) ?[:0]const u8 {
    var w = std.Io.Writer.fixed(buf);
    switch (builtin.os.tag) {
        .windows => w.print("explorer /select,\"{s}\"", .{path}) catch return null,
        else => {
            const shown = if (builtin.os.tag == .macos or dirExists(path)) path else std.Io.Dir.path.dirname(path) orelse ".";
            w.writeAll(if (builtin.os.tag == .macos) "open -R '" else "xdg-open '") catch return null;
            for (shown) |ch| {
                if (ch == '\'') w.writeAll("'\\''") catch return null else w.writeByte(ch) catch return null;
            }
            w.writeAll(if (builtin.os.tag == .macos) "'" else "' >/dev/null 2>&1 &") catch return null;
        },
    }
    w.writeByte(0) catch return null;
    const text = w.buffered();
    return text[0 .. text.len - 1 :0];
}

/// Runs `revealCommand` for `path`. False when the command does not fit or the shell reports a failure.
pub fn reveal(path: []const u8) bool {
    var buf: [2048]u8 = undefined;
    return system((revealCommand(&buf, path) orelse return false).ptr) == 0;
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

/// Path of `name` inside the per-user data directory of the game `app` (see platform/paths.zig).
/// Creates the directory.
pub fn userPath(o: struct { buf: []u8, app: []const u8, name: []const u8 }) [:0]const u8 {
    var dir_buf: [512]u8 = undefined;
    const dir = paths.userDir(&dir_buf, o.app);
    const sep = paths.separators[paths.separators.len - 1];
    const full = std.mem.printSentinel(o.buf, "{s}{c}{s}", .{ dir, sep, o.name }, 0) catch @panic("print buffer too small");
    makeParentDirs(full);
    return full;
}

extern "c" fn time(t: ?*c_long) c_long;

/// Seed for the global random source.
pub fn timeSeed() u64 {
    return @intCast(time(null));
}

test "fileio: with an AssetIo, has, read and size agree on packed files that are not on disk, and modified is 0" {
    const Pack = struct {
        fn find(rel: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, rel, "packed/level.txt")) "#..#" else null;
        }
        fn read(_: ?*anyopaque, rel: []const u8) ?[]u8 {
            return alloc.dupe(u8, find(rel) orelse return null) catch null;
        }
        fn size(_: ?*anyopaque, rel: []const u8) ?u64 {
            return (find(rel) orelse return null).len;
        }
        fn open(_: ?*anyopaque, rel: []const u8) ?*anyopaque {
            return @ptrCast(@constCast((find(rel) orelse return null).ptr));
        }
        fn readAt(_: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
            return copyAt(@as([*]const u8, @ptrCast(file))[0..4], offset, out);
        }
    };
    var files: AssetFiles = .{ .io = .{ .read = Pack.read, .size = Pack.size, .open = Pack.open, .readAt = Pack.readAt } };
    files.setRoot("/nonexistent-enginex-root");
    try std.testing.expect(files.has("packed/level.txt"));
    try std.testing.expect(!files.has("packed/missing.txt"));
    const bytes = files.read("packed/level.txt").?;
    defer alloc.free(bytes);
    try std.testing.expectEqualStrings("#..#", bytes);
    try std.testing.expectEqual(@as(?u64, 4), files.size("packed/level.txt"));
    var tail: [8]u8 = undefined;
    var file = files.open("packed/level.txt").?;
    defer file.close();
    try std.testing.expectEqual(@as(usize, 2), file.readAt(2, &tail));
    try std.testing.expectEqualStrings(".#", tail[0..2]);
    try std.testing.expectEqual(@as(usize, 0), file.readAt(4, &tail));
    try std.testing.expect(files.open("packed/missing.txt") == null);
    try std.testing.expectEqual(@as(?[]u8, null), files.read("packed/missing.txt"));
    try std.testing.expectEqual(@as(?u64, null), files.size("packed/missing.txt"));
    try std.testing.expectEqual(@as(i96, 0), files.modified("packed/level.txt"));
}

test "fileio: the reveal command keeps a quote in a path inside its argument (a shell line: a wrong quote runs the rest of the name as a command)" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const cmd = revealCommand(&buf, "/nonexistent-enginex-root/it's; rm x/a.png").?;
    const quoted = "'/nonexistent-enginex-root/it'\\''s; rm x";
    try std.testing.expect(std.mem.find(u8, cmd, quoted) != null);
    try std.testing.expectEqual(@as(?[:0]const u8, null), revealCommand(buf[0..8], "/a/b/c.png"));
}
