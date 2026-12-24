//! Finds paths of the build machine in shipping binaries.
//!
//!   release-paths-scan [--ignore-debug] --forbid=<text> [--forbid=<text> ...] <file> [<file> ...]
//!
//! `--ignore-debug` leaves out the DWARF sections of an ELF file: an object file keeps the debug
//! information of C code, and the linker that makes the executable drops it.
//!
//! Prints every string that holds a forbidden text, with the file it is in, and exits 1 when there is
//! one. Exits 2 when a file cannot be read or the command line is wrong.
const std = @import("std");

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = write(2, s.ptr, s.len);
}

fn readAll(alloc: std.mem.Allocator, path: [:0]const u8) ![]u8 {
    const f = fopen(path.ptr, "rb") orelse return error.FileNotFound;
    defer _ = fclose(f);
    var list: std.ArrayList(u8) = .empty;
    var chunk: [65536]u8 = undefined;
    while (true) {
        const n = fread(&chunk, 1, chunk.len, f);
        if (n == 0) break;
        try list.appendSlice(alloc, chunk[0..n]);
    }
    return list.items;
}

fn le(comptime T: type, data: []const u8, at: usize) ?T {
    if (at + @sizeOf(T) > data.len) return null;
    return std.mem.readInt(T, data[at..][0..@sizeOf(T)], .little);
}

const Elf = struct {
    shoff: usize,
    shentsize: usize,
    shnum: usize,
    names_off: usize,

    fn parse(data: []const u8) ?Elf {
        if (data.len < 64 or !std.mem.eql(u8, data[0..4], "\x7fELF") or data[4] != 2 or data[5] != 1) return null;
        const shoff: usize = @intCast(le(u64, data, 0x28) orelse return null);
        const shentsize: usize = le(u16, data, 0x3A) orelse return null;
        const shnum: usize = le(u16, data, 0x3C) orelse return null;
        const shstrndx: usize = le(u16, data, 0x3E) orelse return null;
        const names_off: usize = @intCast(le(u64, data, shoff + shstrndx * shentsize + 0x18) orelse return null);
        return .{ .shoff = shoff, .shentsize = shentsize, .shnum = shnum, .names_off = names_off };
    }

    fn header(e: Elf, i: usize) usize {
        return e.shoff + i * e.shentsize;
    }

    fn name(e: Elf, data: []const u8, i: usize) []const u8 {
        const at = e.names_off + (le(u32, data, e.header(i)) orelse return "");
        if (at >= data.len) return "";
        return std.mem.sliceTo(data[at..], 0);
    }

    fn range(e: Elf, data: []const u8, i: usize) ?struct { off: usize, size: usize } {
        const off: usize = @intCast(le(u64, data, e.header(i) + 0x18) orelse return null);
        const size: usize = @intCast(le(u64, data, e.header(i) + 0x20) orelse return null);
        if (off > data.len or size > data.len - off) return null;
        return .{ .off = off, .size = size };
    }
};

/// Overwrites the `.debug*` and `.rela.debug*` sections of a 64-bit little-endian ELF file with zeros.
fn blankDebugSections(data: []u8) void {
    const elf = Elf.parse(data) orelse return;
    for (0..elf.shnum) |i| {
        const nm = elf.name(data, i);
        if (!std.mem.startsWith(u8, nm, ".debug") and !std.mem.startsWith(u8, nm, ".rela.debug")) continue;
        const r = elf.range(data, i) orelse return;
        @memset(data[r.off..][0..r.size], 0);
    }
}

fn printable(c: u8) bool {
    return c >= 0x20 and c < 0x7f;
}

fn around(data: []const u8, at: usize) []const u8 {
    var lo = at;
    while (lo > 0 and printable(data[lo - 1]) and at - lo < 100) lo -= 1;
    var hi = at;
    while (hi < data.len and printable(data[hi]) and hi - at < 100) hi += 1;
    return data[lo..hi];
}

pub fn main(init_: std.process.Init) !u8 {
    const arena = init_.arena.allocator();
    const args = try init_.minimal.args.toSlice(arena);
    var needles: std.ArrayList([]const u8) = .empty;
    var files: std.ArrayList([:0]const u8) = .empty;
    var ignore_debug = false;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--ignore-debug")) {
            ignore_debug = true;
        } else if (std.mem.startsWith(u8, a, "--forbid=")) {
            if (a.len > "--forbid=".len) try needles.append(arena, a["--forbid=".len..]);
        } else try files.append(arena, a);
    }
    if (needles.items.len == 0 or files.items.len == 0) {
        say("usage: release-paths-scan [--ignore-debug] --forbid=<text> [--forbid=<text> ...] <file> [<file> ...]\n", .{});
        return 2;
    }
    var found: usize = 0;
    for (files.items) |path| {
        const data = readAll(arena, path) catch {
            say("release-paths-scan: cannot read {s}\n", .{path});
            return 2;
        };
        if (ignore_debug) blankDebugSections(data);
        for (needles.items) |needle| {
            var from: usize = 0;
            while (std.mem.indexOfPos(u8, data, from, needle)) |at| {
                say("{s}: contains \"{s}\" in: {s}\n", .{ path, needle, around(data, at) });
                found += 1;
                from = at + needle.len;
            }
        }
    }
    if (found > 0) {
        say("release-paths-scan: {d} path(s) of the build machine in a shipping binary\n", .{found});
        return 1;
    }
    return 0;
}
