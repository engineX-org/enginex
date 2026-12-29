//! Staging of a GLSL file for sokol-shdc. sokol-shdc has no include path: it reads every `@include`, the
//! included files' own too, against the folder of the file it compiles. A game's shader includes the engine's
//! files as `@include enginex/...`, so it is compiled from a staging folder that holds a copy of it and of every
//! file it includes.
const std = @import("std");

/// The folder name an `@include` starts with to name a file of the engine's `src/shaders/enginex`.
pub const engine_prefix = "enginex/";

pub const Error = error{ OutOfMemory, CannotRead, CannotWrite };

pub const Include = struct {
    /// As the `@include` line names it, relative to the staging folder.
    name: []const u8,
    source_path: []const u8,
    text: []const u8,
    /// Named by the staged file itself, not by one of its includes.
    direct: bool,
};

/// What `stage` read: the shader file and its includes, in the order they were found.
pub const Staged = struct {
    text: []const u8,
    includes: []const Include,

    /// The texts of the files the shader includes directly, in include order, each followed by a newline: what the
    /// reflection reads before the file (`glsl_included`). The caller owns the result, allocated with `a`.
    pub fn directText(s: Staged, a: std.mem.Allocator) error{OutOfMemory}![]u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s.includes) |inc| if (inc.direct) {
            try out.appendSlice(a, inc.text);
            try out.append(a, '\n');
        };
        return out.toOwnedSlice(a);
    }
};

/// The file an `@include` of `name` reads, for a shader in `dir`: a name under `enginex/` is the engine's.
pub fn sourceOf(a: std.mem.Allocator, o: struct { name: []const u8, dir: []const u8, engine_dir: []const u8 }) error{OutOfMemory}![]u8 {
    if (std.mem.startsWith(u8, o.name, engine_prefix)) return std.Io.Dir.path.join(a, &.{ o.engine_dir, o.name[engine_prefix.len..] });
    return std.Io.Dir.path.join(a, &.{ o.dir, o.name });
}

/// Reads the shader `input` and every file it includes, and when `out_dir` is not empty writes them there under the
/// names the `@include` lines give, the shader under its own file name. `engine_dir` is the engine's
/// `src/shaders/enginex`. Memory comes from `a`, an arena.
/// On `CannotRead`, `failed` holds the path of the file that could not be read.
pub fn stage(o: struct { io: std.Io, a: std.mem.Allocator, input: []const u8, engine_dir: []const u8, out_dir: []const u8 = "", failed: *[]const u8 }) Error!Staged {
    const cwd = std.Io.Dir.cwd();
    o.failed.* = o.input;
    const text = cwd.readFileAlloc(o.io, o.input, o.a, .limited(1 << 24)) catch return error.CannotRead;
    const dir = std.Io.Dir.path.dirname(o.input) orelse ".";
    var found: std.ArrayList(Include) = .empty;
    try scan(.{ .io = o.io, .a = o.a, .text = text, .dir = dir, .engine_dir = o.engine_dir, .direct = true, .found = &found, .failed = o.failed });
    if (o.out_dir.len > 0) {
        var out = cwd.createDirPathOpen(o.io, o.out_dir, .{}) catch return error.CannotWrite;
        defer out.close(o.io);
        out.writeFile(o.io, .{ .sub_path = std.Io.Dir.path.basename(o.input), .data = text }) catch return error.CannotWrite;
        for (found.items) |inc| {
            if (std.Io.Dir.path.dirname(inc.name)) |sub| out.createDirPath(o.io, sub) catch return error.CannotWrite;
            out.writeFile(o.io, .{ .sub_path = inc.name, .data = inc.text }) catch return error.CannotWrite;
        }
    }
    return .{ .text = text, .includes = found.items };
}

fn scan(o: struct { io: std.Io, a: std.mem.Allocator, text: []const u8, dir: []const u8, engine_dir: []const u8, direct: bool, found: *std.ArrayList(Include), failed: *[]const u8 }) Error!void {
    var lines = std.mem.splitScalar(u8, o.text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "@include ")) continue;
        const name = std.mem.trim(u8, line["@include ".len..], " \t");
        const known = for (o.found.items) |inc| {
            if (std.mem.eql(u8, inc.name, name)) break true;
        } else false;
        if (known) continue;
        const source = try sourceOf(o.a, .{ .name = name, .dir = o.dir, .engine_dir = o.engine_dir });
        o.failed.* = source;
        const text = std.Io.Dir.cwd().readFileAlloc(o.io, source, o.a, .limited(1 << 24)) catch return error.CannotRead;
        try o.found.append(o.a, .{ .name = try o.a.dupe(u8, name), .source_path = source, .text = text, .direct = o.direct });
        try scan(.{ .io = o.io, .a = o.a, .text = text, .dir = o.dir, .engine_dir = o.engine_dir, .direct = false, .found = o.found, .failed = o.failed });
    }
}
