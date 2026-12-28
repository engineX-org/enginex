const std = @import("std");
const Build = std.Build;

const max_library_bytes = 256 << 20;
const sht_gnu_verneed = 0x6ffffffe;

pub const Need = struct {
    version: std.SemanticVersion,
    library: []const u8,
};

/// The newest `GLIBC_<major>.<minor>[.<patch>]` version that a file in `<root>/lib` whose name
/// contains ".so" needs, from the version needs (`.gnu.version_r`) of each 64-bit little-endian ELF
/// file among them, and the file that needs it. Null when none needs a glibc version. Ends the build
/// with `std.process.fatal` when the directory or one of those files cannot be read.
pub fn newestNeed(b: *Build, root: []const u8) ?Need {
    const io = b.graph.io;
    const dir = std.Io.Dir.path.join(b.allocator, &.{ root, "lib" }) catch @panic("oom");
    var d = std.Io.Dir.openDirAbsolute(io, dir, .{ .iterate = true }) catch |err| std.process.fatal("-Dlinux-sysroot: cannot open {s}: {s}", .{ dir, @errorName(err) });
    defer d.close(io);
    var newest: ?Need = null;
    var it = d.iterate();
    while (it.next(io) catch |err| std.process.fatal("-Dlinux-sysroot: cannot list {s}: {s}", .{ dir, @errorName(err) })) |entry| {
        if (entry.kind == .directory or std.mem.find(u8, entry.name, ".so") == null) continue;
        const data = d.readFileAlloc(io, entry.name, b.allocator, .limited(max_library_bytes)) catch |err| std.process.fatal("-Dlinux-sysroot: cannot read {s}/{s}: {s}", .{ dir, entry.name, @errorName(err) });
        const version = newestInElf(data) orelse continue;
        if (newest == null or version.order(newest.?.version) == .gt) {
            newest = .{ .version = version, .library = b.graph.dupeString(entry.name) };
        }
    }
    return newest;
}

fn le(T: type, data: []const u8, at: usize) ?T {
    if (at > data.len or data.len - at < @sizeOf(T)) return null;
    return std.mem.readInt(T, data[at..][0..@sizeOf(T)], .little);
}

fn newestInElf(data: []const u8) ?std.SemanticVersion {
    if (data.len < 64 or !std.mem.eql(u8, data[0..4], "\x7fELF") or data[4] != 2 or data[5] != 1) return null;
    const shoff: usize = @intCast(le(u64, data, 0x28) orelse return null);
    const shentsize: usize = le(u16, data, 0x3A) orelse return null;
    const shnum: usize = le(u16, data, 0x3C) orelse return null;
    var newest: ?std.SemanticVersion = null;
    for (0..shnum) |i| {
        const sh = shoff + i * shentsize;
        if ((le(u32, data, sh + 4) orelse return null) != sht_gnu_verneed) continue;
        const strings_sh = shoff + @as(usize, le(u32, data, sh + 0x28) orelse return null) * shentsize;
        const strings: usize = @intCast(le(u64, data, strings_sh + 0x18) orelse return null);
        var vn: usize = @intCast(le(u64, data, sh + 0x18) orelse return null);
        for (0..le(u32, data, sh + 0x2C) orelse return null) |_| {
            var aux = vn + (le(u32, data, vn + 8) orelse return null);
            for (0..le(u16, data, vn + 2) orelse return null) |_| {
                const at = strings + (le(u32, data, aux + 8) orelse return null);
                if (at >= data.len) return null;
                if (parseGlibc(std.mem.sliceTo(data[at..], 0))) |v| {
                    if (newest == null or v.order(newest.?) == .gt) newest = v;
                }
                aux += le(u32, data, aux + 12) orelse return null;
            }
            vn += le(u32, data, vn + 12) orelse return null;
        }
    }
    return newest;
}

fn parseGlibc(name: []const u8) ?std.SemanticVersion {
    const prefix = "GLIBC_";
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    var parts = std.mem.splitScalar(u8, name[prefix.len..], '.');
    var v: [3]usize = .{ 0, 0, 0 };
    var n: usize = 0;
    while (parts.next()) |p| : (n += 1) {
        if (n == v.len) return null;
        v[n] = std.fmt.parseInt(usize, p, 10) catch return null;
    }
    if (n < 2) return null;
    return .{ .major = v[0], .minor = v[1], .patch = v[2] };
}
