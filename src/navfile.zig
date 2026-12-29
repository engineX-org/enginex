const fileio = @import("fileio.zig");
const scene = @import("scene/scene.zig");
const scene_data = @import("scene/data.zig");
const std = @import("std");

pub const stamp_ext = ".stamp";
const stamp_prefix = "navmesh source ";

/// Writes baked bytes to `path`, a file path and not an asset name.
pub fn save(path: [:0]const u8, blob: []const u8) error{WriteFailed}!void {
    fileio.makeParentDirs(path);
    if (!fileio.writeFile(path, blob)) return error.WriteFailed;
}

/// Writes the stamp of a baked file to `path` plus `stamp_ext`: one line of text with the hash of the
/// level the mesh was baked from.
pub fn saveStamp(path: []const u8, hash: u64) error{WriteFailed}!void {
    var pb: [600]u8 = undefined;
    var tb: [64]u8 = undefined;
    const full = std.mem.printSentinel(&pb, "{s}{s}", .{ path, stamp_ext }, 0) catch return error.WriteFailed;
    const text = std.mem.print(&tb, "{s}{x:0>16}\n", .{ stamp_prefix, hash }) catch @panic("print buffer too small");
    if (!fileio.writeFile(full, text)) return error.WriteFailed;
}

pub fn readStamp(files: *const fileio.AssetFiles, asset: []const u8) ?u64 {
    var pb: [600]u8 = undefined;
    const name = std.mem.print(&pb, "{s}{s}", .{ asset, stamp_ext }) catch return null;
    const text = files.read(name) orelse return null;
    defer fileio.alloc.free(text);
    const line = std.mem.trim(u8, text, " \r\n");
    if (!std.mem.startsWith(u8, line, stamp_prefix)) return null;
    return std.fmt.parseInt(u64, line[stamp_prefix.len..], 16) catch null;
}

/// Adds the Inspector note of a mesh loaded from `asset`. `level` is the hash of the level now, null
/// when the game did not call `bakeFrom` of `module`. `baked` is the stamp of the loaded file.
pub fn staleNote(out: *scene.Notes, comptime module: []const u8, asset: []const u8, level: ?u64, baked: ?u64) void {
    const now = level orelse return out.info(module ++ ".bakeFrom was not called: cannot tell whether the mesh is stale", .{});
    const then = baked orelse return out.info("no {s}{s}: cannot tell whether the mesh is stale", .{ asset, stamp_ext });
    if (now == then) out.info("up to date with the level", .{}) else out.problem("stale: the static colliders or these settings changed since the bake", .{});
}

pub fn dataSet(comptime name: []const u8, comptime ext: []const u8) scene.DataSet {
    const T = struct {
        const fields: scene.Field = .{ .name = name, .kind = .@"struct", .type_name = name };
        fn get(_: ?*anyopaque, _: []const u8, _: *scene.Diag) scene_data.Error![]u8 {
            return error.FileNotFound;
        }
        // zlinter-disable-next-line no_empty_block - a nav file has no scene to reload
        fn reload(_: ?*anyopaque, _: []const u8, _: *scene.Diag) scene_data.Error!void {}
        fn text(_: ?*anyopaque, _: []const u8, _: *std.Io.Writer) scene_data.Error!void {
            return error.FileNotFound;
        }
        fn dirty(_: ?*anyopaque, _: []const u8) bool {
            return false;
        }
        // zlinter-disable-next-line no_empty_block - a nav file is never edited, so it is never dirty
        fn setDirty(_: ?*anyopaque, _: []const u8, _: bool) void {}
        // zlinter-disable-next-line no_empty_block - a nav file keeps no value to drop
        fn forget(_: ?*anyopaque, _: []const u8) void {}
        fn eql(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
        // zlinter-disable-next-line no_empty_block - a nav file lists no other files
        fn paths(_: ?*anyopaque, _: std.mem.Allocator, _: *std.ArrayList([]const u8)) scene_data.Error!void {}
    };
    return .{
        .name = name,
        .ext = ext,
        .fields = T.fields,
        .edit = false,
        .root = .assets,
        .size = 0,
        .ctx = null,
        .getFn = T.get,
        .reloadFn = T.reload,
        .textFn = T.text,
        .dirtyFn = T.dirty,
        .setDirtyFn = T.setDirty,
        .forgetFn = T.forget,
        .eqlFn = T.eql,
        .paths = T.paths,
    };
}
