//! The editor's log: its own messages, scene load warnings and errors, and the lines sokol logs
//! (window, graphics). A ring of the last lines for the Console panel; every line is also printed to
//! stderr.
const std = @import("std");
const verbosity = @import("../log.zig");

pub const Level = enum { info, warn, err };

pub const Line = struct {
    level: Level,
    len: u16,
    text: [239]u8,

    pub fn slice(l: *const Line) []const u8 {
        return l.text[0..l.len];
    }
};

const capacity = 512;
var ring: [capacity]Line = undefined;
var head: usize = 0; // index of the oldest line
var count: usize = 0;
/// Bumped for every line, so a panel knows when to scroll.
pub var serial: u64 = 0;

pub fn add(level: Level, text: []const u8) void {
    var line: Line = .{ .level = level, .len = 0, .text = undefined };
    const n = @min(text.len, line.text.len);
    @memcpy(line.text[0..n], text[0..n]);
    line.len = @intCast(n);
    const slot = (head + count) % capacity;
    if (count == capacity) {
        head = (head + 1) % capacity;
    } else count += 1;
    ring[slot] = line;
    serial += 1;
    verbosity.info("editor: {s}\n", .{text});
}

pub fn log(level: Level, comptime fmt: []const u8, args: anytype) void {
    var buf: [239]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch buf[0..];
    add(level, s);
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    log(.info, fmt, args);
}
pub fn warn(comptime fmt: []const u8, args: anytype) void {
    log(.warn, fmt, args);
}
pub fn err(comptime fmt: []const u8, args: anytype) void {
    log(.err, fmt, args);
}

/// Lines of a multi-line message (a scene diagnostic), one entry each.
pub fn lines(level: Level, text: []const u8) void {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (l.len == 0) continue;
        add(level, l);
    }
}

pub fn len() usize {
    return count;
}

/// `i`-th line, oldest first.
pub fn at(i: usize) *const Line {
    return &ring[(head + i) % capacity];
}

pub fn clear() void {
    head = 0;
    count = 0;
    serial += 1;
}

/// A sokol log callback: records the message and forwards to the default logger.
// zlinter-disable-next-line max_positional_args - a C callback has the parameters of its C signature
pub fn sokolLog(tag: [*c]const u8, level: u32, item: u32, message: [*c]const u8, line_nr: u32, filename: [*c]const u8, user: ?*anyopaque) callconv(.c) void {
    const sokol = @import("sokol");
    sokol.log.func(tag, level, item, message, line_nr, filename, user);
    const lv: Level = switch (level) {
        0, 1 => .err,
        2 => .warn,
        else => .info,
    };
    var buf: [239]u8 = undefined;
    const msg: []const u8 = if (message != null) std.mem.span(message) else "(no message)";
    const t: []const u8 = if (tag != null) std.mem.span(tag) else "sokol";
    const s = std.mem.print(&buf, "[{s}] {s}", .{ t, msg }) catch buf[0..];
    var line: Line = .{ .level = lv, .len = @intCast(s.len), .text = undefined };
    @memcpy(line.text[0..s.len], s);
    const slot = (head + count) % capacity;
    if (count == capacity) {
        head = (head + 1) % capacity;
    } else count += 1;
    ring[slot] = line;
    serial += 1;
}
