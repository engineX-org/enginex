//! Writes the doc comments of the struct fields under the given root source files as a Zig module for the
//! editor's Inspector, and a depfile that lists the files read.
//! Usage: field_docs_gen <out.zig> <out.d> <root.zig>...
const field_docs = @import("field_docs.zig");
const std = @import("std");

extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch return;
    _ = write(2, s.ptr, s.len);
}

fn lessThan(_: void, a: field_docs.Entry, b: field_docs.Entry) bool {
    const order = std.mem.order(u8, a.container, b.container);
    if (order != .eq) return order == .lt;
    return std.mem.order(u8, a.field, b.field) == .lt;
}

pub fn main(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    const args = init.minimal.args.toSlice(arena) catch return 2;
    if (args.len < 4) {
        say("usage: field_docs_gen <out.zig> <out.d> <root.zig>...\n", .{});
        return 2;
    }
    var read: std.ArrayList([]const u8) = .empty;
    const found = field_docs.collect(.{ .gpa = arena, .io = init.io, .roots = args[3..], .read = &read }) catch |err| {
        say("field_docs_gen: {t}\n", .{err});
        return 1;
    };
    var entries: std.ArrayList(field_docs.Entry) = .empty;
    var it = found.iterator();
    while (it.next()) |kv| {
        const sep = std.mem.findScalar(u8, kv.key_ptr.*, 0).?;
        entries.append(arena, .{ .container = kv.key_ptr.*[0..sep], .field = kv.key_ptr.*[sep + 1 ..], .text = kv.value_ptr.* }) catch return 1;
    }
    std.mem.sort(field_docs.Entry, entries.items, {}, lessThan);

    var out: std.Io.Writer.Allocating = .init(arena);
    out.writer.writeAll("pub const Entry = struct { container: []const u8, field: []const u8, text: []const u8 };\npub const entries = [_]Entry{\n") catch return 1;
    for (entries.items) |e| {
        out.writer.print("    .{{ .container = \"{f}\", .field = \"{f}\", .text = \"{f}\" }},\n", .{ std.zig.fmtString(e.container), std.zig.fmtString(e.field), std.zig.fmtString(e.text) }) catch return 1;
    }
    out.writer.writeAll("};\n") catch return 1;
    var deps: std.Io.Writer.Allocating = .init(arena);
    deps.writer.print("{s}:", .{args[1]}) catch return 1;
    for (read.items) |p| deps.writer.print(" {s}", .{p}) catch return 1;
    deps.writer.writeAll("\n") catch return 1;
    const cwd = std.Io.Dir.cwd();
    for ([_][]const u8{ args[1], args[2] }, [_][]const u8{ out.written(), deps.written() }) |path, data| {
        cwd.writeFile(init.io, .{ .sub_path = path, .data = data }) catch {
            say("field_docs_gen: cannot write {s}\n", .{path});
            return 1;
        };
    }
    return 0;
}
