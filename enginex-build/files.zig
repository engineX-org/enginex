//! The `game_files` module of a game: the scenes, materials and `.zon` files of its project folder,
//! compiled in, so that a shipping build needs no `@embedFile` line for each one. The folder is listed
//! at configure time; every folder looked at is registered with the build, so adding or removing a
//! file repeats the configure phase on the next `zig build`.
const std = @import("std");
const Build = std.Build;

const skipped_dirs = [_][]const u8{ "zig-pkg", "zig-out", "node_modules", "assets" };
const extensions = [_][]const u8{ ".scene", ".material", ".zon", ".animgraph" };

fn wanted(name: []const u8) bool {
    if (std.mem.eql(u8, name, "build.zig.zon")) return false;
    for (extensions) |ext| if (std.mem.endsWith(u8, name, ext)) return true;
    return false;
}

fn skipped(name: []const u8) bool {
    for (skipped_dirs) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

fn collect(b: *Build, root: []const u8, rel: []const u8, out: *std.ArrayList([]const u8)) void {
    const io = b.graph.io;
    const arena = b.allocator;
    const dir_path = if (rel.len == 0) root else std.Io.Dir.path.join(arena, &.{ root, rel }) catch @panic("oom");
    var d = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer d.close(io);
    b.dependOnDirectoryContents(.{ .cwd_relative = dir_path });
    var it = d.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const path = if (rel.len == 0) arena.dupe(u8, entry.name) else arena.print("{s}/{s}", .{ rel, entry.name });
        const child = path catch @panic("oom");
        switch (entry.kind) {
            .directory => if (!skipped(entry.name)) collect(b, root, child, out),
            .file => if (wanted(entry.name)) out.append(arena, child) catch @panic("oom"),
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
/// waits for the step.
pub fn addGameFiles(b: *Build, engine: *Build.Module, project_dir: []const u8, generated: []const Generated) *Build.Module {
    const arena = b.allocator;
    var list: std.ArrayList([]const u8) = .empty;
    collect(b, project_dir, "", &list);
    std.mem.sort([]const u8, list.items, {}, lessThan);
    const wf = b.addWriteFiles();
    var src: std.Io.Writer.Allocating = .init(arena);
    src.writer.writeAll("const enginex = @import(\"enginex\");\n\npub const files: []const enginex.scene.EmbeddedFile = &.{\n") catch @panic("oom");
    for (list.items) |rel| {
        _ = wf.addCopyFile(.{ .cwd_relative = std.Io.Dir.path.join(arena, &.{ project_dir, rel }) catch @panic("oom") }, rel);
        src.writer.print("    .{{ .path = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ rel, rel }) catch @panic("oom");
    }
    for (generated) |g| {
        const rel = b.fmt(".enginex/{s}.atlas", .{g.name});
        _ = wf.addCopyFile(g.dir.path(b, b.fmt("{s}.atlas", .{g.name})), rel);
        src.writer.print("    .{{ .path = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ rel, rel }) catch @panic("oom");
    }
    src.writer.writeAll("};\n") catch @panic("oom");
    const root = wf.add("game_files.zig", src.written());
    return b.createModule(.{
        .root_source_file = root,
        .imports = &.{.{ .name = "enginex", .module = engine }},
    });
}
