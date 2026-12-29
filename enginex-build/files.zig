//! The `game_files` module of a game: the data files of its project folder (every file that ends in one of
//! `data_files.embedded` or in an ending the game registers), compiled in, so that a shipping build needs no
//! `@embedFile` line for each one. The folder is listed at configure time; every folder and file looked at is
//! registered with the build, so adding, removing or editing a file repeats the configure phase on the next
//! `zig build`. The build stops when an embedded file names a data file that is not embedded.
const data_files = @import("../src/data_files.zig");
const names = @import("unknown_names.zig");
const std = @import("std");
const Build = std.Build;

const skipped_dirs = [_][]const u8{ "zig-pkg", "zig-out", "node_modules", "assets" };

fn hasEnding(name: []const u8, extra: []const []const u8) bool {
    for (data_files.embedded) |ext| if (std.mem.endsWith(u8, name, ext)) return true;
    for (extra) |ext| if (std.mem.endsWith(u8, name, ext)) return true;
    return false;
}

fn wanted(name: []const u8, extra: []const []const u8) bool {
    if (std.mem.eql(u8, name, "build.zig.zon")) return false;
    return hasEnding(name, extra);
}

fn skipped(name: []const u8) bool {
    for (skipped_dirs) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

fn collect(b: *Build, o: struct { root: []const u8, rel: []const u8, extra: []const []const u8, out: *std.ArrayList([]const u8) }) void {
    const io = b.graph.io;
    const arena = b.allocator;
    const dir_path = if (o.rel.len == 0) o.root else std.Io.Dir.path.join(arena, &.{ o.root, o.rel }) catch @panic("oom");
    var d = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer d.close(io);
    b.dependOnDirectoryContents(.{ .cwd_relative = dir_path });
    var it = d.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const path = if (o.rel.len == 0) arena.dupe(u8, entry.name) else arena.print("{s}/{s}", .{ o.rel, entry.name });
        const child = path catch @panic("oom");
        switch (entry.kind) {
            .directory => if (!skipped(entry.name)) collect(b, .{ .root = o.root, .rel = child, .extra = o.extra, .out = o.out }),
            .file => if (wanted(entry.name, o.extra)) o.out.append(arena, child) catch @panic("oom"),
            else => {},
        }
    }
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A packed sheet: `<name>.png` and `<name>.atlas` in `dir`, made by a build step.
pub const Generated = struct {
    name: []const u8,
    dir: Build.LazyPath,
};

/// The module `game_files`, with `pub const files: []const enginex.scene.EmbeddedFile`. The atlas of each generated
/// sheet is in it as `.enginex/<name>.atlas`, read from the step that makes it, so a compile that imports the module
/// waits for the step. Stops the build when a string in an embedded file ends in one of the embedded endings and
/// names a file that is neither embedded nor in the asset folder.
pub fn addGameFiles(b: *Build, o: struct {
    engine: *Build.Module,
    /// Absolute path of the project folder. null: the module has no files.
    project_dir: ?[]const u8,
    /// Absolute path of the asset folder. A data file that is there needs no copy in the module.
    assets_dir: ?[]const u8 = null,
    generated: []const Generated = &.{},
    /// Endings of the game's own data files, with the dot (".style"), embedded like the engine's.
    extensions: []const []const u8 = &.{},
}) *Build.Module {
    const arena = b.allocator;
    const io = b.graph.io;
    var list: std.ArrayList([]const u8) = .empty;
    if (o.project_dir) |dir| collect(b, .{ .root = dir, .rel = "", .extra = o.extensions, .out = &list });
    std.mem.sort([]const u8, list.items, {}, lessThan);
    var known: std.ArrayList([]const u8) = .empty;
    known.appendSlice(arena, list.items) catch @panic("oom");
    for (o.generated) |g| known.append(arena, b.fmt(".enginex/{s}{s}", .{ g.name, data_files.atlas })) catch @panic("oom");
    var texts: std.ArrayList(names.Text) = .empty;
    for (list.items) |rel| {
        const full = std.Io.Dir.path.join(arena, &.{ o.project_dir.?, rel }) catch @panic("oom");
        b.dependOnFileContents(.{ .cwd_relative = full });
        const text = std.Io.Dir.cwd().readFileAllocOptions(io, full, arena, .unlimited, .of(u8), 0) catch |err|
            std.process.fatal("game_files: cannot read {s}: {s}", .{ full, @errorName(err) });
        texts.append(arena, .{ .path = rel, .text = text }) catch @panic("oom");
    }
    var endings: std.ArrayList([]const u8) = .empty;
    endings.appendSlice(arena, &data_files.embedded) catch @panic("oom");
    endings.appendSlice(arena, o.extensions) catch @panic("oom");
    var report: std.ArrayList(u8) = .empty;
    for (names.unknown(arena, .{ .files = texts.items, .known = known.items, .endings = endings.items })) |m| {
        if (o.assets_dir) |dir| {
            const asset = std.Io.Dir.path.join(arena, &.{ dir, m.name }) catch @panic("oom");
            const in_assets = if (std.Io.Dir.accessAbsolute(io, asset, .{})) |_| true else |_| false;
            if (in_assets) continue;
        }
        report.print(arena, "  {s} names \"{s}\"\n", .{ m.file, m.name }) catch @panic("oom");
    }
    if (report.items.len != 0) std.process.fatal(
        "game_files: an embedded file names a data file that a shipping build does not embed:\n{s}" ++
            "A project file is embedded when its name ends in an ending of src/data_files.zig or of GameOptions.data_extensions " ++
            "and it is outside zig-pkg, zig-out, node_modules, assets and folders that start with a dot.",
        .{report.items},
    );
    const wf = b.addWriteFiles();
    var src: std.Io.Writer.Allocating = .init(arena);
    src.writer.writeAll("const enginex = @import(\"enginex\");\n\npub const files: []const enginex.scene.EmbeddedFile = &.{\n") catch @panic("oom");
    for (list.items) |rel| {
        _ = wf.addCopyFile(.{ .cwd_relative = std.Io.Dir.path.join(arena, &.{ o.project_dir.?, rel }) catch @panic("oom") }, rel);
        src.writer.print("    .{{ .path = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ rel, rel }) catch @panic("oom");
    }
    for (o.generated) |g| {
        const rel = b.fmt(".enginex/{s}{s}", .{ g.name, data_files.atlas });
        _ = wf.addCopyFile(g.dir.path(b, b.fmt("{s}{s}", .{ g.name, data_files.atlas })), rel);
        src.writer.print("    .{{ .path = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ rel, rel }) catch @panic("oom");
    }
    src.writer.writeAll("};\n") catch @panic("oom");
    const root = wf.add("game_files.zig", src.written());
    return b.createModule(.{
        .root_source_file = root,
        .imports = &.{.{ .name = "enginex", .module = o.engine }},
    });
}
