//! Shader hot reload. Editor builds only (`-Deditor=true`); a shipping build has no shdc and no
//! reflection parser at runtime, only the shaders compiled when it was built.
//!
//! The watcher lists the `.glsl` files of the engine's shader folder, of `shaders` in the game's project folder
//! and of the folders a game gives (`Source.shader_dirs`), and compares their content once every half second (no file
//! stat: the engine's file layer reads files and `std.hash` tells whether they changed). A changed
//! file goes through the same tool the build uses:
//!
//!     sokol-shdc -i <file>.glsl -o <cache>/<name> -l <language of the backend> -f bare_yaml
//!
//! The binary is the host build of sokol-shdc that the build fetched with the sokol package
//! (`bin/osx_arm64`, `bin/osx`, `bin/linux`, `bin/linux_arm64`, `bin/win32`; the build picks the one
//! of the machine it runs on and passes the path in `build_options.shdc_path`). `ENGINEX_SHDC`
//! overrides it. Output goes to `shader_cache` in the user data folder. Only the
//! language of the running backend is compiled: glsl410 (GL), glsl300es (GLES), hlsl5 (D3D11),
//! metal_macos (Metal), spirv_vk (Vulkan; the compiled SPIR-V goes to sokol as bytecode). The result becomes shaders and pipelines in `Gfx.replacePrograms`; on any
//! error nothing changes and the message (shdc's own, `file:line:col: error: ...`) is queued for
//! the editor's Console and toast.
//!
//! shdc runs as a child process through `system()` and blocks the frame for the length of one
//! compile (about 0.2 s for the engine's shaders).
const builtin = @import("builtin");
const sokol = @import("sokol");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const verbosity = @import("../log.zig");
const sg = sokol.gfx;
const build_options = @import("build_options");
const fileio = @import("../fileio.zig");
const fx = @import("../rendergraph/effects.zig");
const gfx = @import("../gfx.zig");
const paths = @import("../platform/paths.zig");
const reflect = @import("reflect.zig");
const shader_stage = @import("shader_stage");
const shdc = @import("shdc.zig");

const alloc = fileio.alloc;

const engine_include_dir = build_options.shader_dir ++ "/enginex";

extern "c" fn system(cmd: [*:0]const u8) c_int;

fn compilerPath() ?[]const u8 {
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

// ------------------------------------------------------------------------------ compiling

pub const CompileError = error{ NoCompiler, CompilerFailed, InvalidShader, OutOfMemory };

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

    const io = std.Io.Threaded.global_single_threaded.io();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const base = std.Io.Dir.path.stem(glsl_path);
    const stage_dir = try std.Io.Dir.path.join(a, &.{ out_dir, "stage", base });
    var failed: []const u8 = "";
    const staged = shader_stage.stage(.{ .io = io, .a = a, .input = glsl_path, .engine_dir = engine_include_dir, .out_dir = stage_dir, .failed = &failed }) catch |err| {
        switch (err) {
            error.CannotRead => diag.print("{s}: cannot read {s}\n", .{ glsl_path, failed }),
            error.CannotWrite => diag.print("{s}: cannot write the staging folder {s}\n", .{ glsl_path, stage_dir }),
            error.OutOfMemory => return error.OutOfMemory,
        }
        return error.InvalidShader;
    };

    const refl = reflect.parse(.{ .arena = a, .file = glsl_path, .included = try staged.includedText(a), .src = staged.text, .d = diag }) catch |e| switch (e) {
        error.InvalidShader => return error.InvalidShader,
        error.OutOfMemory => return error.OutOfMemory,
    };

    var mb: [1100]u8 = undefined;
    fileio.makeParentDirs(std.mem.print(&mb, "{s}/x", .{out_dir}) catch return error.OutOfMemory);
    var cb: [2048]u8 = undefined;
    const log_path = std.mem.print(&cb, "{s}/{s}.log", .{ out_dir, base }) catch return error.OutOfMemory;
    const staged_path = try std.Io.Dir.path.join(a, &.{ stage_dir, std.Io.Dir.path.basename(glsl_path) });
    const cmd = try gpa.printSentinel("{s}\"{s}\" -i \"{s}\" -o \"{s}/{s}\" -l {s} -f bare_yaml --errfmt=gcc --no-log-cmdline > \"{s}\" 2>&1{s}", .{
        if (builtin.os.tag == .windows) "\"" else "",
        tool,
        staged_path,
        out_dir,
        base,
        slang,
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
            // sokol-shdc reports the staged copies' paths; name the files the game edits instead.
            const dir = std.Io.Dir.path.dirname(glsl_path) orelse ".";
            const named = try std.mem.replaceOwned(u8, a, t, stage_dir, dir);
            diag.print("{s}\n", .{if (named.len > 0) named else "sokol-shdc failed without a message"});
        } else diag.print("{s}: sokol-shdc failed (status {d}) and wrote no log\n", .{ glsl_path, status });
        return error.CompilerFailed;
    }

    var yb: [2048]u8 = undefined;
    const yaml_path = std.mem.printSentinel(&yb, "{s}/{s}_reflection.yaml", .{ out_dir, base }, 0) catch return error.OutOfMemory;
    const yaml = fileio.readFile(yaml_path) orelse {
        diag.print("{s}: sokol-shdc wrote no reflection file at {s}\n", .{ glsl_path, yaml_path });
        return error.InvalidShader;
    };
    defer fileio.alloc.free(yaml);
    shdc.build(.{ .gpa = gpa, .out = &progs, .file = glsl_path, .refl = &refl, .rel = yaml, .load_opts = diag }) catch |e| switch (e) {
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

pub const Watch = struct {
    ring: [ring_len]Event = undefined,
    ring_head: usize = 0,
    ring_count: usize = 0,
    files: std.ArrayList(File) = .empty,
    dirs: std.ArrayList([]u8) = .empty,
    started: bool = false,
    poll_timer: fileio.Poll = .{ .period = 0.5 },
    scan_timer: fileio.Poll = .{ .period = 5 },
    out_dir_buf: [512]u8 = undefined,
    out_dir_len: usize = 0,
    app: []const u8 = "Game",

    pub fn deinit(w: *Watch) void {
        for (w.files.items) |f| alloc.free(f.path);
        w.files.deinit(alloc);
        for (w.dirs.items) |d| alloc.free(d);
        w.dirs.deinit(alloc);
        w.* = .{ .app = w.app };
    }

    fn emit(w: *Watch, o: struct { ok: bool, text: []const u8 }) void {
        var e = Event{ .ok = o.ok, .len = 0, .text = undefined };
        const n = @min(o.text.len, e.text.len);
        @memcpy(e.text[0..n], o.text[0..n]);
        e.len = @intCast(n);
        if (w.ring_count == ring_len) {
            w.ring_head = (w.ring_head + 1) % ring_len;
            w.ring_count -= 1;
        }
        w.ring[(w.ring_head + w.ring_count) % ring_len] = e;
        w.ring_count += 1;
        verbosity.info("shaders: {s}\n", .{o.text});
    }

    pub fn nextEvent(w: *Watch, out: *Event) bool {
        if (w.ring_count == 0) return false;
        out.* = w.ring[w.ring_head];
        w.ring_head = (w.ring_head + 1) % ring_len;
        w.ring_count -= 1;
        return true;
    }

    pub fn addDir(w: *Watch, path: []const u8) void {
        for (w.dirs.items) |d| if (std.mem.eql(u8, d, path)) return;
        const copy = alloc.dupe(u8, path) catch return;
        w.dirs.append(alloc, copy) catch alloc.free(copy);
    }

    fn scan(w: *Watch) void {
        const io = std.Io.Threaded.global_single_threaded.io();
        for (w.dirs.items) |dpath| {
            var dir = std.Io.Dir.cwd().openDir(io, dpath, .{ .iterate = true }) catch continue;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".glsl")) continue;
                const full = alloc.printSentinel("{s}/{s}", .{ dpath, entry.name }, 0) catch continue;
                var known = false;
                for (w.files.items) |f| if (std.mem.eql(u8, f.path, full)) {
                    known = true;
                };
                if (known) {
                    alloc.free(full);
                    continue;
                }
                const data = fileio.readFile(full) orelse {
                    alloc.free(full);
                    continue;
                };
                defer alloc.free(data);
                w.files.append(alloc, .{ .path = full, .hash = std.hash.Wyhash.hash(0, data) }) catch alloc.free(full);
            }
        }
    }

    fn start(w: *Watch) void {
        w.started = true;
        w.addDir(build_options.shader_dir);
        w.addDir(engine_include_dir);
        if (fileio.project_dir.len > 0) w.addDir(fileio.project_dir ++ "/shaders");
        var pb: [512]u8 = undefined;
        const p = fileio.userPath(.{ .buf = &pb, .app = w.app, .name = "shader_cache/x" });
        const dir = std.Io.Dir.path.dirname(p) orelse ".";
        @memcpy(w.out_dir_buf[0..dir.len], dir);
        w.out_dir_len = dir.len;
        w.scan();
    }

    /// Recompiles the engine's shader file `name` (`pbr.glsl`) and swaps its programs into `gx`. True when they were
    /// swapped in.
    pub fn reloadEngineFile(w: *Watch, gx: *gfx.Gfx, name: []const u8) bool {
        if (!w.started) w.start();
        var pb: [1024]u8 = undefined;
        return w.reload(gx, std.mem.print(&pb, "{s}/{s}", .{ build_options.shader_dir, name }) catch return false);
    }

    pub fn poll(w: *Watch, gx: *gfx.Gfx, dt: f64) void {
        if (!w.started) {
            w.start();
            return;
        }
        if (!w.poll_timer.due(dt)) return;
        if (w.scan_timer.due(0.5)) w.scan();
        for (w.files.items) |*f| {
            const data = fileio.readFile(f.path) orelse continue;
            defer alloc.free(data);
            const hash = std.hash.Wyhash.hash(0, data);
            if (hash == f.hash) continue;
            f.hash = hash;
            if (std.mem.find(u8, data, "@program") != null) {
                _ = w.reload(gx, f.path);
            } else w.reloadIncluding(gx, f.path);
        }
    }

    fn reloadIncluding(w: *Watch, gx: *gfx.Gfx, path: []const u8) void {
        const io = std.Io.Threaded.global_single_threaded.io();
        for (w.files.items) |f| {
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            var failed: []const u8 = "";
            const staged = shader_stage.stage(.{ .io = io, .a = arena.allocator(), .input = f.path, .engine_dir = engine_include_dir, .failed = &failed }) catch continue;
            if (std.mem.find(u8, staged.text, "@program") == null) continue;
            const uses = for (staged.includes) |inc| {
                if (std.mem.eql(u8, inc.source_path, path)) break true;
            } else false;
            if (uses) _ = w.reload(gx, f.path);
        }
    }

    pub fn reload(w: *Watch, gx: *gfx.Gfx, path: []const u8) bool {
        var d: shdc.Diag = .{};
        var progs = compileFile(alloc, sg.queryBackend(), path, w.out_dir_buf[0..w.out_dir_len], &d) catch {
            w.emit(.{ .ok = false, .text = std.mem.trim(u8, d.message(), "\n") });
            return false;
        };
        if (std.mem.startsWith(u8, path, build_options.shader_dir ++ "/")) for (progs.items) |*p| {
            p.name = p.arena.allocator().print("{s}{s}", .{ fx.builtin_prefix, p.name }) catch @panic("oom");
            p.info.name = p.name;
        };
        defer {
            for (progs.items) |*p| p.deinit();
            progs.deinit(alloc);
        }
        var d2: shdc.Diag = .{};
        const ptrs = alloc.alloc(*shdc.Dyn, progs.items.len) catch @panic("oom");
        defer alloc.free(ptrs);
        for (progs.items, ptrs) |*p, *ptr| ptr.* = p;
        if (gx.replacePrograms(ptrs, &d2)) {
            progs.clearRetainingCapacity();
            var buf: [256]u8 = undefined;
            w.emit(.{ .ok = true, .text = std.mem.print(&buf, "reloaded {s}", .{std.Io.Dir.path.basename(path)}) catch "reloaded" });
            return true;
        }
        w.emit(.{ .ok = false, .text = std.mem.trim(u8, d2.message(), "\n") });
        return false;
    }
};

// ------------------------------------------------------------------------------ tests

pub fn testBackend() sg.Backend {
    return switch (builtin.os.tag) {
        .macos => .METAL_MACOS,
        .windows => .D3D11,
        else => if (build_options.vulkan) .VULKAN else .GLCORE,
    };
}

fn fixture(buf: []u8, name: []const u8) []const u8 {
    const engine_dir = std.Io.Dir.path.dirname(build_options.shader_dir).?;
    return std.mem.print(buf, "{s}/material/testdata/{s}", .{ engine_dir, name }) catch @panic("print buffer too small");
}

test "hot: shdc compiles a shader into a runtime program that a material can use" {
    const gpa = std.testing.allocator;
    var pb: [600]u8 = undefined;
    var out = try test_scratch.Scratch.init();
    defer out.deinit();
    var d = shdc.Diag{};
    var progs = compileFile(gpa, testBackend(), fixture(&pb, "ok.glsl"), out.path(), &d) catch |e| {
        verbosity.err("{s}\n", .{d.message()});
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
    const blk = p.info.blockNamed("fs_params").?;
    try std.testing.expectEqual(@as(u16, 12), blk.members[1].offset);

    // The editor reads the new program as a material parameter set.
    const material = @import("material.zig");
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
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
    var out = try test_scratch.Scratch.init();
    defer out.deinit();
    var d = shdc.Diag{};
    try std.testing.expectError(error.CompilerFailed, compileFile(gpa, testBackend(), fixture(&pb, "broken.glsl"), out.path(), &d));
    std.testing.expect(std.mem.find(u8, d.message(), "broken.glsl:7:") != null or std.mem.find(u8, d.message(), "broken.glsl:6:") != null) catch |e| {
        verbosity.err("message was: {s}\n", .{d.message()});
        return e;
    };
}

test "hot: a shader that includes enginex/mesh.glsl compiles from its staging folder, and its messages name the file (no public interface runs sokol-shdc)" {
    const gpa = std.testing.allocator;
    var pb: [600]u8 = undefined;
    var out = try test_scratch.Scratch.init();
    defer out.deinit();
    var d = shdc.Diag{};
    var progs = compileFile(gpa, testBackend(), fixture(&pb, "mesh.glsl"), out.path(), &d) catch |e| {
        verbosity.err("{s}\n", .{d.message()});
        return e;
    };
    defer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(gpa);
    }
    try std.testing.expectEqual(@as(usize, 3), progs.items.len);
    try std.testing.expectEqualStrings("lit", progs.items[0].name);
    try std.testing.expectEqualStrings("enginex_vs_mesh", progs.items[0].info.vs_section);
    try std.testing.expect(progs.items[0].info.hasAttr("inst0"));

    var d2 = shdc.Diag{};
    try std.testing.expectError(error.CompilerFailed, compileFile(gpa, testBackend(), fixture(&pb, "mesh_broken.glsl"), out.path(), &d2));
    std.testing.expect(std.mem.find(u8, d2.message(), "testdata/mesh_broken.glsl:") != null) catch |e| {
        verbosity.err("message was: {s}\n", .{d2.message()});
        return e;
    };
}
