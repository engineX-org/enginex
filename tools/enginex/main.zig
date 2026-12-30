const cli_options = @import("cli_options");
// zlinter-disable no_debug_print - the init tool does not link the engine, so it has no log module
const std = @import("std");

const Dim = enum { @"2d", @"3d" };

const File = struct {
    path: []const u8,
    text: []const u8,
    /// Binary files are copied as they are; text files get their `{{...}}` fields filled in.
    binary: bool = false,
};

const common = [_]File{
    .{ .path = "build.zig", .text = @embedFile("templates/common/build.zig") },
    .{ .path = "build.zig.zon", .text = @embedFile("templates/common/build.zig.zon") },
    .{ .path = ".gitignore", .text = @embedFile("templates/common/gitignore") },
    .{ .path = "README.md", .text = @embedFile("templates/common/README.md") },
    .{ .path = "assets/fonts/Cinzel.ttf", .text = @embedFile("templates/common/assets/fonts/Cinzel.ttf"), .binary = true },
    .{ .path = "assets/fonts/OFL.txt", .text = @embedFile("templates/common/assets/fonts/OFL.txt"), .binary = true },
};

const files_2d = [_]File{
    .{ .path = "src/main.zig", .text = @embedFile("templates/2d/src/main.zig") },
    .{ .path = "src/main_test.zig", .text = @embedFile("templates/2d/src/main_test.zig") },
    .{ .path = "src/project.zon", .text = @embedFile("templates/2d/src/project.zon") },
    .{ .path = "assets/art/crate.png", .text = @embedFile("templates/2d/assets/art/crate.png"), .binary = true },
};

const files_2d_lit = [_]File{
    .{ .path = "assets/art/crate_n.png", .text = @embedFile("templates/2d/assets/art/crate_n.png"), .binary = true },
    .{ .path = "assets/art/LICENSES.md", .text = @embedFile("templates/2d/assets/art/LICENSES.md"), .binary = true },
    .{ .path = "src/{{graph}}", .text = @embedFile("templates/2d/src/render.zon") },
    .{ .path = "src/scenes/main.scene", .text = @embedFile("templates/2d/src/scenes/main.scene") },
};

const files_2d_unlit = [_]File{
    .{ .path = "assets/art/LICENSES.md", .text = @embedFile("templates/2d/unlit/LICENSES.md"), .binary = true },
    .{ .path = "src/{{graph}}", .text = @embedFile("templates/2d/unlit/render.zon") },
    .{ .path = "src/scenes/main.scene", .text = @embedFile("templates/2d/unlit/main.scene") },
};

const files_3d = [_]File{
    .{ .path = "src/main.zig", .text = @embedFile("templates/3d/src/main.zig") },
    .{ .path = "src/main_test.zig", .text = @embedFile("templates/3d/src/main_test.zig") },
    .{ .path = "src/project.zon", .text = @embedFile("templates/3d/src/project.zon") },
    .{ .path = "src/{{graph}}", .text = @embedFile("templates/3d/src/render.zon") },
    .{ .path = "src/scenes/main.scene", .text = @embedFile("templates/3d/src/scenes/main.scene") },
    .{ .path = "src/materials/pbr.material", .text = @embedFile("templates/3d/src/materials/pbr.material") },
    .{ .path = "src/materials/tonemap.material", .text = @embedFile("templates/3d/src/materials/tonemap.material") },
    .{ .path = "src/materials/ssao.material", .text = @embedFile("templates/3d/src/materials/ssao.material") },
    .{ .path = "src/materials/ssao_blur.material", .text = @embedFile("templates/3d/src/materials/ssao_blur.material") },
};

pub const usage =
    \\Usage:
    \\  enginex init (--2d [--unlit] | --3d) [--engine-path <dir> | --release-base <url-or-dir>] [--force] <dir>
    \\
    \\Writes a new game that builds against engineX into <dir>:
    \\  --2d            a lit, normal mapped crate you move, with white ambient light and a lamp that is
    \\                  off: the crate shows as drawn
    \\  --unlit         with --2d: a graph with no lights, so sprites always show as drawn
    \\  --3d            a cube on a ground under a sun and a lamp, with shadows
    \\  --engine-path   depend on a local copy of engineX (a path dependency)
    \\  --release-base  where the release archives are: a URL or a folder holding v<version>.tar.gz.
    \\                  The default is the GitHub tags of engineX. `init` runs `zig fetch --save=enginex`
    \\                  on the archive of this tool's own version, so the game pins that release.
    \\                  The zig to run is the one in the ENGINEX_ZIG variable, else `zig` from the PATH.
    \\  The render graph is written to src/<name>.zon, <name> being the folder name in lowercase
    \\  letters, digits and underscores (at most 32; `g_` first if it starts with a digit).
    \\  --force         write into a folder that is not empty (files of the same name are replaced)
    \\
;

const default_release_base = "https://github.com/engineX-org/enginex/archive/refs/tags";
const version = cli_options.version;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var dim: ?Dim = null;
    var engine_path: ?[]const u8 = null;
    var release_base: ?[]const u8 = null;
    var unlit = false;
    var force = false;
    var target: ?[]const u8 = null;
    var i: usize = 1;
    if (args.len < 2 or !std.mem.eql(u8, args[1], "init")) return fail(usage, .{});
    i = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--2d")) {
            dim = .@"2d";
        } else if (std.mem.eql(u8, a, "--3d")) {
            dim = .@"3d";
        } else if (std.mem.eql(u8, a, "--unlit")) {
            unlit = true;
        } else if (std.mem.eql(u8, a, "--force")) {
            force = true;
        } else if (std.mem.eql(u8, a, "--engine-path")) {
            i += 1;
            if (i >= args.len) return fail("--engine-path needs a folder\n", .{});
            engine_path = args[i];
        } else if (std.mem.startsWith(u8, a, "--engine-path=")) {
            engine_path = a["--engine-path=".len..];
        } else if (std.mem.eql(u8, a, "--release-base")) {
            i += 1;
            if (i >= args.len) return fail("--release-base needs a URL or a folder\n", .{});
            release_base = args[i];
        } else if (std.mem.startsWith(u8, a, "--release-base=")) {
            release_base = a["--release-base=".len..];
        } else if (std.mem.startsWith(u8, a, "--")) {
            return fail("unknown option {s}\n\n" ++ usage, .{a});
        } else if (target == null) {
            target = a;
        } else return fail("only one folder, got {s} and {s}\n", .{ target.?, a });
    }
    if (engine_path != null and release_base != null) return fail("--engine-path and --release-base exclude each other\n", .{});
    const d = dim orelse return fail("say --2d or --3d\n\n" ++ usage, .{});
    if (unlit and d != .@"2d") return fail("--unlit goes with --2d\n\n" ++ usage, .{});
    const dir_arg = target orelse return fail("say the folder to write into\n\n" ++ usage, .{});

    const cwd = std.Io.Dir.cwd();
    if (!force) {
        if (cwd.openDir(io, dir_arg, .{ .iterate = true })) |opened| {
            var dir = opened;
            defer dir.close(io);
            var it = dir.iterate();
            if (try it.next(io)) |entry| {
                return fail("{s} is not empty (it has {s}); pass --force to write into it anyway\n", .{ dir_arg, entry.name });
            }
        } else |err| if (err != error.FileNotFound) return fail("cannot read {s}: {s}\n", .{ dir_arg, @errorName(err) });
    }
    try cwd.createDirPath(io, dir_arg);

    const abs_dir = try cwd.realPathFileAlloc(io, dir_arg, arena);
    const base = std.Io.Dir.path.basename(abs_dir);
    const ident = try identOf(arena, base);

    const archive = try archiveOf(arena, io, release_base orelse default_release_base);
    var engine_dep: []const u8 = "        // `enginex init` adds engineX here with `zig fetch --save=enginex`.";
    var engine_note: []const u8 = try arena.print("`build.zig.zon` pins engineX {s}: its release archive and the hash of that archive.\nTo upgrade, read the release notes of engineX for the versions in between (https://github.com/engineX-org/enginex/releases), then run this in the folder of the game:\n\n```sh\nzig fetch --save=enginex <archive of the new version>\n```\n\nTo work on a local copy of engineX instead, generate the game with\n`enginex init --engine-path <dir>`, which writes a path dependency on it.", .{version});
    if (engine_path) |p| {
        const abs_engine = cwd.realPathFileAlloc(io, p, arena) catch return fail("cannot find the engineX folder {s}\n", .{p});
        // A path dependency is relative to the folder of the game.
        const rel_engine = try std.Io.Dir.path.relativeAlloc(arena, "/", null, abs_dir, abs_engine);
        engine_dep = try arena.print("        .enginex = .{{ .path = \"{s}\" }},", .{rel_engine});
        engine_note = try arena.print("`build.zig.zon` depends on the local copy of engineX at `{s}`.\nTo use the published package instead, replace that entry by running\nthe release archive: `zig fetch --save=enginex <archive>`.", .{rel_engine});
    }

    var id_bytes: [4]u8 = undefined;
    std.Io.random(io, &id_bytes);
    var id = std.mem.readInt(u32, &id_bytes, .little);
    if (id == 0 or id == 0xffff_ffff) id = 0x1234_5678;
    const fingerprint = try arena.print("0x{x}", .{(@as(u64, std.hash.Crc32.hash(ident)) << 32) | id});

    const graph = try arena.print("{s}.zon", .{ident});

    const Fill = struct { key: []const u8, value: []const u8 };
    const fills = [_]Fill{
        .{ .key = "{{name}}", .value = base },
        .{ .key = "{{ident}}", .value = ident },
        .{ .key = "{{graph}}", .value = graph },
        .{ .key = "{{fingerprint}}", .value = fingerprint },
        .{ .key = "{{engine_dep}}", .value = engine_dep },
        .{ .key = "{{engine_note}}", .value = engine_note },
        .{ .key = "{{profile}}", .value = @tagName(d) },
        .{ .key = "{{what}}", .value = if (d == .@"2d" and unlit) "It draws a crate sprite from the scene file, with no lights." else if (d == .@"2d") "It draws a normal mapped crate sprite from the scene file. The ambient light is white and the point light in the scene is off, so the crate shows as drawn." else "It draws a cube on a ground under a sun and a lamp, with shadows." },
        .{ .key = "{{scene_doc}}", .value = if (d != .@"2d") "" else if (unlit) "The crate is a `Sprite2D` entity of the scene; the engine draws it." else "The crate and the lamp are `Sprite2D` and `PointLight2D` entities of the scene; the engine draws them, lit.\n//! The lamp is off and the ambient light is white, so the crate shows as drawn: to light the scene,\n//! lower the ambient light in the editor's toolbar and switch the lamp on." },
        .{ .key = "{{lamps}}", .value = if (d == .@"2d" and !unlit) "1" else "0" },
        .{ .key = "{{physics}}", .value = if (d == .@"2d") "The game is seen from above, so `install` in `src/main.zig` gives the physics no gravity: a dynamic body stays where it is until something pushes it. For a game seen from the side, take `.gravity = m.v2(0, 0)` out and bodies fall at 9.81 metres per second squared." else "Gravity pulls a dynamic body down at 9.81 metres per second squared." },
        .{ .key = "{{keys}}", .value = if (d == .@"2d") "arrow keys or WASD move the crate, Esc quits." else "arrow keys or WASD move the cube, Esc quits." },
    };

    const specific: []const File = if (d == .@"2d") &files_2d else &files_3d;
    const graph_files: []const File = if (d == .@"3d") &.{} else if (unlit) &files_2d_unlit else &files_2d_lit;
    for ([_][]const File{ &common, specific, graph_files }) |list| {
        for (list) |f| {
            var text: []const u8 = f.text;
            if (!f.binary) {
                for (fills) |fill| text = try std.mem.replaceOwned(u8, arena, text, fill.key, fill.value);
            }
            var rel: []const u8 = f.path;
            for (fills) |fill| rel = try std.mem.replaceOwned(u8, arena, rel, fill.key, fill.value);
            const path = try std.Io.Dir.path.join(arena, &.{ dir_arg, rel });
            if (std.Io.Dir.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
            try cwd.writeFile(io, .{ .sub_path = path, .data = text });
        }
    }

    if (engine_path == null) {
        const zig = init.environ_map.get("ENGINEX_ZIG") orelse "zig";
        const fetched = std.process.run(arena, io, .{
            .argv = &.{ zig, "fetch", "--save=enginex", archive },
            .cwd = .{ .path = dir_arg },
        }) catch |err| return fetchFailed(dir_arg, archive, @errorName(err));
        if (!(fetched.term == .exited and fetched.term.exited == 0)) return fetchFailed(dir_arg, archive, std.mem.trim(u8, fetched.stderr, " \n"));
    }

    const out = try arena.print(
        \\Wrote a {s} game to {s}.
        \\{s}
        \\Next:
        \\  cd {s}
        \\  zig build run
        \\  zig build run -- --editor
        \\
    , .{
        @tagName(d),
        dir_arg,
        if (engine_path == null) "build.zig.zon pins engineX " ++ version ++ ".\n" else "",
        dir_arg,
    });
    try std.Io.File.stdout().writeStreamingAll(io, out);
}

fn fetchFailed(dir: []const u8, archive: []const u8, why: []const u8) error{Usage} {
    std.debug.print(
        \\The game is in {s}, but engineX {s} could not be fetched from
        \\  {s}
        \\{s}
        \\No release of this version may exist yet. Once it does, run in {s}:
        \\  zig fetch --save=enginex {s}
        \\or write the game again with `--engine-path <checkout of engineX>`.
        \\
    , .{ dir, version, archive, why, dir, archive });
    std.process.exit(1);
}

fn archiveOf(arena: std.mem.Allocator, io: std.Io, base: []const u8) ![]const u8 {
    const file = try arena.print("v{s}.tar.gz", .{version});
    if (std.mem.startsWith(u8, base, "http://") or std.mem.startsWith(u8, base, "https://")) {
        return arena.print("{s}/{s}", .{ std.mem.trimEnd(u8, base, "/"), file });
    }
    const abs = std.Io.Dir.cwd().realPathFileAlloc(io, base, arena) catch return fail("cannot find the release folder {s}\n", .{base});
    return std.Io.Dir.path.join(arena, &.{ abs, file });
}

fn fail(comptime fmt: []const u8, args: anytype) error{Usage} {
    std.debug.print(fmt, args);
    std.process.exit(2);
}

/// A Zig identifier for the package name: lowercase letters, digits and underscores, at most 32.
fn identOf(arena: std.mem.Allocator, base: []const u8) ![]const u8 {
    var buf = try arena.alloc(u8, @min(base.len + 2, 32));
    var n: usize = 0;
    if (base.len == 0 or std.ascii.isDigit(base[0])) {
        buf[0] = 'g';
        buf[1] = '_';
        n = 2;
    }
    for (base) |ch| {
        if (n == buf.len) break;
        buf[n] = if (std.ascii.isAlphanumeric(ch)) std.ascii.toLower(ch) else '_';
        n += 1;
    }
    return buf[0..n];
}
