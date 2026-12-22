//! The `enginex` command line: `enginex init --2d my_game` writes a new game folder that builds with
//! `enginex.addGame`. The templates are in `templates/` and are embedded in the executable.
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
    .{ .path = "src/{{graph}}", .text = @embedFile("templates/2d/src/render.zon") },
    .{ .path = "src/scenes/main.scene", .text = @embedFile("templates/2d/src/scenes/main.scene") },
    .{ .path = "assets/art/crate.png", .text = @embedFile("templates/2d/assets/art/crate.png"), .binary = true },
    .{ .path = "assets/art/crate_n.png", .text = @embedFile("templates/2d/assets/art/crate_n.png"), .binary = true },
    .{ .path = "assets/art/LICENSES.md", .text = @embedFile("templates/2d/assets/art/LICENSES.md"), .binary = true },
};

const files_3d = [_]File{
    .{ .path = "src/main.zig", .text = @embedFile("templates/3d/src/main.zig") },
    .{ .path = "src/{{graph}}", .text = @embedFile("templates/3d/src/render.zon") },
    .{ .path = "src/scenes/main.scene", .text = @embedFile("templates/3d/src/scenes/main.scene") },
    .{ .path = "src/materials/pbr.material", .text = @embedFile("templates/3d/src/materials/pbr.material") },
    .{ .path = "src/materials/tonemap.material", .text = @embedFile("templates/3d/src/materials/tonemap.material") },
    .{ .path = "src/materials/ssao.material", .text = @embedFile("templates/3d/src/materials/ssao.material") },
    .{ .path = "src/materials/ssao_blur.material", .text = @embedFile("templates/3d/src/materials/ssao_blur.material") },
};

const usage =
    \\Usage:
    \\  enginex init (--2d | --3d) [--engine-path <dir>] [--force] <dir>
    \\
    \\Writes a new game that builds against engineX into <dir>:
    \\  --2d            a lit, normal mapped crate you move, under a lamp
    \\  --3d            a cube on a ground under a sun and a lamp, with shadows
    \\  --engine-path   depend on a local copy of engineX (a path dependency); the default is
    \\                  git+https://github.com/engineX-org/enginex, added with `zig fetch --save`
    \\  The render graph is written to src/<name>.zon, <name> being the folder name in lowercase
    \\  letters, digits and underscores (at most 32; `g_` first if it starts with a digit).
    \\  --force         write into a folder that is not empty (files of the same name are replaced)
    \\
;

const git_url = "git+https://github.com/engineX-org/enginex";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var dim: ?Dim = null;
    var engine_path: ?[]const u8 = null;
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
        } else if (std.mem.eql(u8, a, "--force")) {
            force = true;
        } else if (std.mem.eql(u8, a, "--engine-path")) {
            i += 1;
            if (i >= args.len) return fail("--engine-path needs a folder\n", .{});
            engine_path = args[i];
        } else if (std.mem.startsWith(u8, a, "--engine-path=")) {
            engine_path = a["--engine-path=".len..];
        } else if (std.mem.startsWith(u8, a, "--")) {
            return fail("unknown option {s}\n\n" ++ usage, .{a});
        } else if (target == null) {
            target = a;
        } else return fail("only one folder, got {s} and {s}\n", .{ target.?, a });
    }
    const d = dim orelse return fail("say --2d or --3d\n\n" ++ usage, .{});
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
        } else |_| {}
    }
    try cwd.createDirPath(io, dir_arg);

    const abs_dir = try cwd.realPathFileAlloc(io, dir_arg, arena);
    const base = std.fs.path.basename(abs_dir);
    const ident = try identOf(arena, base);

    var engine_dep: []const u8 = "        // Run `zig fetch --save " ++ git_url ++ "` here to add engineX.";
    var engine_note: []const u8 = "The engine is not in `build.zig.zon` yet. Run this once in this folder:\n\n```sh\nzig fetch --save " ++ git_url ++ "\n```\n\nTo work on a local copy of engineX instead, generate the game with\n`enginex init --engine-path <dir>`, which writes a path dependency on it.";
    if (engine_path) |p| {
        const abs_engine = cwd.realPathFileAlloc(io, p, arena) catch return fail("cannot find the engineX folder {s}\n", .{p});
        // A path dependency is relative to the folder of the game.
        const rel_engine = try std.fs.path.relativeAlloc(arena, "/", null, abs_dir, abs_engine);
        engine_dep = try std.fmt.allocPrint(arena, "        .enginex = .{{ .path = \"{s}\" }},", .{rel_engine});
        engine_note = try std.fmt.allocPrint(arena, "`build.zig.zon` depends on the local copy of engineX at `{s}`.\nTo use the published package instead, replace that entry by running\n`zig fetch --save " ++ git_url ++ "`.", .{rel_engine});
    }

    var id_bytes: [4]u8 = undefined;
    std.Io.random(io, &id_bytes);
    var id = std.mem.readInt(u32, &id_bytes, .little);
    if (id == 0 or id == 0xffff_ffff) id = 0x1234_5678;
    const fingerprint = try std.fmt.allocPrint(arena, "0x{x}", .{(@as(u64, std.hash.Crc32.hash(ident)) << 32) | id});

    const graph = try std.fmt.allocPrint(arena, "{s}.zon", .{ident});

    const Fill = struct { key: []const u8, value: []const u8 };
    const fills = [_]Fill{
        .{ .key = "{{name}}", .value = base },
        .{ .key = "{{ident}}", .value = ident },
        .{ .key = "{{graph}}", .value = graph },
        .{ .key = "{{fingerprint}}", .value = fingerprint },
        .{ .key = "{{engine_dep}}", .value = engine_dep },
        .{ .key = "{{engine_note}}", .value = engine_note },
        .{ .key = "{{profile}}", .value = @tagName(d) },
        .{ .key = "{{what}}", .value = if (d == .@"2d") "It draws a normal mapped crate sprite under a point light, both from the scene file." else "It draws a cube on a ground under a sun and a lamp, with shadows." },
        .{ .key = "{{keys}}", .value = if (d == .@"2d") "arrow keys or WASD move the crate, Esc quits." else "arrow keys or WASD move the cube, Esc quits." },
    };

    const specific: []const File = if (d == .@"2d") &files_2d else &files_3d;
    for ([_][]const File{ &common, specific }) |list| {
        for (list) |f| {
            var text: []const u8 = f.text;
            if (!f.binary) {
                for (fills) |fill| text = try std.mem.replaceOwned(u8, arena, text, fill.key, fill.value);
            }
            var rel: []const u8 = f.path;
            for (fills) |fill| rel = try std.mem.replaceOwned(u8, arena, rel, fill.key, fill.value);
            const path = try std.fs.path.join(arena, &.{ dir_arg, rel });
            if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
            try cwd.writeFile(io, .{ .sub_path = path, .data = text });
        }
    }

    const out = try std.fmt.allocPrint(arena,
        \\Wrote a {s} game to {s}.
        \\{s}
        \\Next:
        \\  cd {s}
        \\{s}  zig build run
        \\  zig build run -- --editor
        \\
    , .{
        @tagName(d),
        dir_arg,
        if (engine_path == null) "engineX is not a dependency yet; the first step adds it.\n" else "",
        dir_arg,
        if (engine_path == null) "  zig fetch --save " ++ git_url ++ "\n" else "",
    });
    try std.Io.File.stdout().writeStreamingAll(io, out);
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
