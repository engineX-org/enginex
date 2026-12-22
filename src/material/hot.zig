//! Shader hot reload. Editor builds only (`-Deditor=true`); a shipping build has no shdc and no
//! reflection parser at runtime, only the shaders compiled when it was built.
//!
//! The watcher lists the `.glsl` files of the engine's shader folder and of the folders a game
//! gives (`Source.shader_dirs`), and compares their content once every half second (no file
//! stat: the engine's file layer reads files and `std.hash` tells whether they changed). A changed
//! file goes through the same tool the build uses:
//!
//!     sokol-shdc -i <file>.glsl -o <cache>/<name> -l <language of the backend> -f bare_yaml
//!
//! The binary is the host build of sokol-shdc that the build fetched with the sokol package
//! (`bin/osx_arm64`, `bin/osx`, `bin/linux`, `bin/linux_arm64`, `bin/win32`; the build picks the one
//! of the machine it runs on and passes the path in `build_options.shdc_path`). `ENGINEX_SHDC` or
//! `hot.shdc_path` overrides it. Output goes to `shader_cache` in the user data folder. Only the
//! language of the running backend is compiled: glsl410 (GL), glsl300es (GLES), hlsl5 (D3D11),
//! metal_macos (Metal), spirv_vk (Vulkan; the compiled SPIR-V goes to sokol as bytecode). The result becomes shaders and pipelines in `gfx.replacePrograms`; on any
//! error nothing changes and the message (shdc's own, `file:line:col: error: ...`) is queued for
//! the editor's Console and toast.
//!
//! shdc runs as a child process through `system()` and blocks the frame for the length of one
//! compile (about 0.2 s for the engine's shaders).
const std = @import("std");
const builtin = @import("builtin");
const sokol = @import("sokol");
const sg = sokol.gfx;
const build_options = @import("build_options");
const fileio = @import("../fileio.zig");
const paths = @import("../platform/paths.zig");
const reflect = @import("reflect.zig");
const shdc = @import("shdc.zig");
const gfx = @import("../gfx.zig");

const alloc = fileio.alloc;

extern "c" fn system(cmd: [*:0]const u8) c_int;

/// Overrides the compiler path (`--shdc=<path>`).
pub var shdc_path: ?[]const u8 = null;

fn compilerPath() ?[]const u8 {
    if (shdc_path) |p| return p;
    if (fileio.env("ENGINEX_SHDC")) |p| return p;
    if (build_options.shdc_path.len > 0) return build_options.shdc_path;
    return null;
}

// ------------------------------------------------------------------------------ messages

pub const Event = struct {
    ok: bool,
    len: u16,
    text: [1023]u8,

    pub fn slice(e: *const Event) []const u8 {
        return e.text[0..e.len];
    }
};

const ring_len = 16;
var ring: [ring_len]Event = undefined;
var ring_head: usize = 0;
var ring_count: usize = 0;

fn emit(ok: bool, text: []const u8) void {
    var e = Event{ .ok = ok, .len = 0, .text = undefined };
    const n = @min(text.len, e.text.len);
    @memcpy(e.text[0..n], text[0..n]);
    e.len = @intCast(n);
    if (ring_count == ring_len) {
        ring_head = (ring_head + 1) % ring_len;
        ring_count -= 1;
    }
    ring[(ring_head + ring_count) % ring_len] = e;
    ring_count += 1;
    std.debug.print("shaders: {s}\n", .{text});
}

/// The oldest message not taken yet. The editor shows them in its Console and as a toast.
pub fn nextEvent(out: *Event) bool {
    if (ring_count == 0) return false;
    out.* = ring[ring_head];
    ring_head = (ring_head + 1) % ring_len;
    ring_count -= 1;
    return true;
}

// ------------------------------------------------------------------------------ compiling

pub const CompileError = error{ NoCompiler, CompilerFailed, InvalidShader, OutOfMemory };

fn includedText(gpa: std.mem.Allocator, glsl_path: []const u8, src: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const dir = std.fs.path.dirname(glsl_path) orelse "";
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "@include ")) continue;
        const name = std.mem.trim(u8, line["@include ".len..], " \t");
        var pb: [1024]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&pb, "{s}{s}{s}", .{ dir, if (dir.len > 0) "/" else "", name }, 0) catch continue;
        const text = fileio.readFile(path) orelse continue;
        defer fileio.alloc.free(text);
        try out.appendSlice(gpa, text);
        try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

/// Compiles the `.glsl` file for `backend` with sokol-shdc into `out_dir` and returns its
/// programs. `diag` has the reason on failure, starting with `file:line`.
pub fn compileFile(gpa: std.mem.Allocator, backend: sg.Backend, glsl_path: []const u8, out_dir: []const u8, diag: *shdc.Diag) CompileError!std.ArrayList(shdc.Dyn) {
    var progs: std.ArrayList(shdc.Dyn) = .empty;
    errdefer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(gpa);
    }
    const slang = shdc.slangFor(backend) orelse {
        diag.print("{s}: no shader language for the {s} backend\n", .{ glsl_path, @tagName(backend) });
        return error.NoCompiler;
    };
    const tool = compilerPath() orelse {
        diag.print("{s}: sokol-shdc was not found (build with -Deditor=true, or set ENGINEX_SHDC)\n", .{glsl_path});
        return error.NoCompiler;
    };

    const glslz = try gpa.dupeSentinel(u8, glsl_path, 0);
    defer gpa.free(glslz);
    const src = fileio.readFile(glslz) orelse {
        diag.print("{s}: cannot read the file\n", .{glsl_path});
        return error.InvalidShader;
    };
    defer fileio.alloc.free(src);

    const included = try includedText(gpa, glsl_path, src);
    defer gpa.free(included);
    var refl: reflect.File = undefined;
    reflect.parseWith(&refl, glsl_path, included, src, diag) catch return error.InvalidShader;

    const base = std.fs.path.stem(glsl_path);
    const defines: []const u8 = if (build_options.skin_texture) " --defines=SKIN_TEXTURE" else "";
    var mb: [1100]u8 = undefined;
    fileio.makeParentDirs(std.fmt.bufPrint(&mb, "{s}/x", .{out_dir}) catch return error.OutOfMemory);
    var cb: [2048]u8 = undefined;
    const log_path = std.fmt.bufPrint(&cb, "{s}/{s}.log", .{ out_dir, base }) catch return error.OutOfMemory;
    const cmd = try std.fmt.allocPrintSentinel(gpa, "{s}\"{s}\" -i \"{s}\" -o \"{s}/{s}\" -l {s} -f bare_yaml --errfmt=gcc --no-log-cmdline{s} > \"{s}\" 2>&1{s}", .{
        if (builtin.os.tag == .windows) "\"" else "",
        tool,
        glsl_path,
        out_dir,
        base,
        slang,
        defines,
        log_path,
        if (builtin.os.tag == .windows) "\"" else "",
    }, 0);
    defer gpa.free(cmd);
    const status = system(cmd.ptr);

    const logz = try gpa.dupeSentinel(u8, log_path, 0);
    defer gpa.free(logz);
    if (status != 0) {
        if (fileio.readFile(logz)) |log| {
            defer fileio.alloc.free(log);
            const t = std.mem.trim(u8, log, " \r\n");
            diag.print("{s}\n", .{if (t.len > 0) t else "sokol-shdc failed without a message"});
        } else diag.print("{s}: sokol-shdc failed (status {d}) and wrote no log\n", .{ glsl_path, status });
        return error.CompilerFailed;
    }

    var yb: [2048]u8 = undefined;
    const yaml_path = std.fmt.bufPrintSentinel(&yb, "{s}/{s}_reflection.yaml", .{ out_dir, base }, 0) catch return error.OutOfMemory;
    const yaml = fileio.readFile(yaml_path) orelse {
        diag.print("{s}: sokol-shdc wrote no reflection file at {s}\n", .{ glsl_path, yaml_path });
        return error.InvalidShader;
    };
    defer fileio.alloc.free(yaml);
    shdc.build(gpa, &progs, glsl_path, &refl, yaml, diag) catch |e| switch (e) {
        error.InvalidShader => return error.InvalidShader,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return progs;
}

// ------------------------------------------------------------------------------ watching

const File = struct {
    path: [:0]u8,
    hash: u64,
};

var files: std.ArrayList(File) = .empty;
var dirs: std.ArrayList([]u8) = .empty;
var started = false;
var last_poll_ms: u64 = 0;
var last_scan_ms: u64 = 0;
var out_dir_buf: [512]u8 = undefined;
var out_dir_len: usize = 0;

/// Folders whose `.glsl` files are watched. The engine's own is always one.
pub fn addDir(path: []const u8) void {
    for (dirs.items) |d| if (std.mem.eql(u8, d, path)) return;
    const copy = alloc.dupe(u8, path) catch return;
    dirs.append(alloc, copy) catch alloc.free(copy);
}

fn scan() void {
    const io = std.Io.Threaded.global_single_threaded.io();
    for (dirs.items) |dpath| {
        var dir = std.Io.Dir.cwd().openDir(io, dpath, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".glsl")) continue;
            const full = std.fmt.allocPrintSentinel(alloc, "{s}/{s}", .{ dpath, entry.name }, 0) catch continue;
            var known = false;
            for (files.items) |f| if (std.mem.eql(u8, f.path, full)) {
                known = true;
            };
            if (known) {
                alloc.free(full);
                continue;
            }
            // The first look sets the baseline: what the binary was built from.
            const data = fileio.readFile(full) orelse {
                alloc.free(full);
                continue;
            };
            defer alloc.free(data);
            files.append(alloc, .{ .path = full, .hash = std.hash.Wyhash.hash(0, data) }) catch alloc.free(full);
        }
    }
}

fn start() void {
    started = true;
    addDir(build_options.shader_dir);
    var pb: [512]u8 = undefined;
    const p = fileio.userPath(&pb, "shader_cache/x");
    const dir = std.fs.path.dirname(p) orelse ".";
    @memcpy(out_dir_buf[0..dir.len], dir);
    out_dir_len = dir.len;
    scan();
}

pub fn reloadEngineFile(name: []const u8) bool {
    if (!started) start();
    var pb: [1024]u8 = undefined;
    return reload(std.fmt.bufPrint(&pb, "{s}/{s}", .{ build_options.shader_dir, name }) catch return false);
}

/// Call once per frame from `gfx.beginFrame` with a millisecond clock. Compiles a watched file
/// that changed and hands the result to the renderer.
pub fn poll(now_ms: u64) void {
    if (!started) {
        start();
        last_scan_ms = now_ms;
        last_poll_ms = now_ms;
        return;
    }
    if (now_ms -% last_poll_ms < 500) return;
    last_poll_ms = now_ms;
    if (now_ms -% last_scan_ms > 5000) {
        last_scan_ms = now_ms;
        scan();
    }
    for (files.items) |*f| {
        const data = fileio.readFile(f.path) orelse continue;
        defer alloc.free(data);
        const hash = std.hash.Wyhash.hash(0, data);
        if (hash == f.hash) continue;
        f.hash = hash;
        _ = reload(f.path);
    }
}

/// Compiles `path` and swaps the programs in. Used by the watcher and by tests.
pub fn reload(path: []const u8) bool {
    var d: shdc.Diag = .{};
    var progs = compileFile(alloc, sg.queryBackend(), path, out_dir_buf[0..out_dir_len], &d) catch {
        emit(false, std.mem.trim(u8, d.message(), "\n"));
        return false;
    };
    defer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(alloc);
    }
    var d2: shdc.Diag = .{};
    var ptrs: [reflect.max_programs]*shdc.Dyn = undefined;
    for (progs.items, 0..) |*p, i| ptrs[i] = p;
    if (gfx.replacePrograms(ptrs[0..progs.items.len], &d2)) {
        // The renderer keeps the programs it took; the rest is freed here.
        progs.clearRetainingCapacity();
        var buf: [256]u8 = undefined;
        emit(true, std.fmt.bufPrint(&buf, "reloaded {s}", .{std.fs.path.basename(path)}) catch "reloaded");
        return true;
    }
    emit(false, std.mem.trim(u8, d2.message(), "\n"));
    return false;
}

// ------------------------------------------------------------------------------ tests

fn testBackend() sg.Backend {
    return switch (builtin.os.tag) {
        .macos => .METAL_MACOS,
        .windows => .D3D11,
        else => if (build_options.vulkan) .VULKAN else .GLCORE,
    };
}

/// Paths of the fixtures and of a scratch folder (inside the build's cache folder).
fn fixture(buf: []u8, name: []const u8) []const u8 {
    const engine_dir = std.fs.path.dirname(build_options.shader_dir).?;
    return std.fmt.bufPrint(buf, "{s}/material/testdata/{s}", .{ engine_dir, name }) catch unreachable;
}

fn scratch(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/enginex_hot_test", .{}) catch unreachable;
}

test "hot: shdc compiles a shader into a runtime program that a material can use" {
    const gpa = std.testing.allocator;
    var pb: [600]u8 = undefined;
    var ob: [600]u8 = undefined;
    var d = shdc.Diag{};
    var progs = compileFile(gpa, testBackend(), fixture(&pb, "ok.glsl"), scratch(&ob), &d) catch |e| {
        std.debug.print("{s}\n", .{d.message()});
        return e;
    };
    defer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(gpa);
    }
    try std.testing.expectEqual(@as(usize, 1), progs.items.len);
    const p = &progs.items[0];
    try std.testing.expectEqualStrings("okfx", p.name);
    // Source text for GL, D3D11 and Metal; SPIR-V bytes for Vulkan.
    const has_code = if (testBackend() == .VULKAN)
        p.desc.fragment_func.bytecode.size > 0 and p.desc.vertex_func.bytecode.size > 0
    else
        p.desc.fragment_func.source != null and p.desc.vertex_func.source != null;
    try std.testing.expect(has_code);
    try std.testing.expectEqual(@as(u32, 16), p.desc.uniform_blocks[1].size);
    try std.testing.expectEqual(sg.ShaderStage.FRAGMENT, p.desc.uniform_blocks[1].stage);
    try std.testing.expectEqual(sg.ShaderStage.FRAGMENT, p.desc.views[0].texture.stage);
    const blk = p.info.findBlock("fs_params").?;
    try std.testing.expectEqual(@as(u16, 12), blk.members[1].offset);

    // The editor reads the new program as a material parameter set.
    const fx = @import("../rendergraph/effects.zig");
    const material = @import("material.zig");
    var reg = fx.Registry.withBuiltins();
    try reg.addProgram(.{ .name = p.name, .info = &p.info, .shader = null, .file = "ok.glsl" });
    var md = shdc.Diag{};
    var m = try material.load(gpa, "fx.material", ".{ .shader = \"okfx\", .params = .{ .{ .name = \"tint\", .value = .{ 1, 0.5, 0.25 } }, .{ .name = \"strength\", .value = .{0.5} } } }", &reg, &md);
    defer m.deinit();
    try std.testing.expect(m.params[0].hint.color);
    try std.testing.expect(m.params[1].hint.has_range);
}

test "hot: a broken shader fails with file and line and makes no program" {
    const gpa = std.testing.allocator;
    var pb: [600]u8 = undefined;
    var ob: [600]u8 = undefined;
    var d = shdc.Diag{};
    try std.testing.expectError(error.CompilerFailed, compileFile(gpa, testBackend(), fixture(&pb, "broken.glsl"), scratch(&ob), &d));
    std.testing.expect(std.mem.indexOf(u8, d.message(), "broken.glsl:7:") != null or std.mem.indexOf(u8, d.message(), "broken.glsl:6:") != null) catch |e| {
        std.debug.print("message was: {s}\n", .{d.message()});
        return e;
    };
}
