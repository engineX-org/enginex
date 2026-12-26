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

/// The log of one editor. The editor owns it, and the document and the panels write to it.
pub const Console = struct {
    ring: [capacity]Line = undefined,
    head: usize = 0,
    count: usize = 0,
    /// Bumped for every line, so a panel knows when to scroll.
    serial: u64 = 0,

    fn push(con: *Console, line: Line) void {
        const slot = (con.head + con.count) % capacity;
        if (con.count == capacity) {
            con.head = (con.head + 1) % capacity;
        } else con.count += 1;
        con.ring[slot] = line;
        con.serial += 1;
    }

    pub fn add(con: *Console, level: Level, text: []const u8) void {
        var line: Line = .{ .level = level, .len = 0, .text = undefined };
        const n = @min(text.len, line.text.len);
        @memcpy(line.text[0..n], text[0..n]);
        line.len = @intCast(n);
        con.push(line);
        verbosity.info("editor: {s}\n", .{text});
    }

    pub fn log(con: *Console, level: Level, comptime fmt: []const u8, args: anytype) void {
        var buf: [239]u8 = undefined;
        const s = std.mem.print(&buf, fmt, args) catch buf[0..];
        con.add(level, s);
    }

    pub fn info(con: *Console, comptime fmt: []const u8, args: anytype) void {
        con.log(.info, fmt, args);
    }
    pub fn warn(con: *Console, comptime fmt: []const u8, args: anytype) void {
        con.log(.warn, fmt, args);
    }
    pub fn err(con: *Console, comptime fmt: []const u8, args: anytype) void {
        con.log(.err, fmt, args);
    }

    pub fn lines(con: *Console, level: Level, text: []const u8) void {
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |l| {
            if (l.len == 0) continue;
            con.add(level, l);
        }
    }

    pub fn len(con: *const Console) usize {
        return con.count;
    }

    pub fn at(con: *const Console, i: usize) *const Line {
        return &con.ring[(con.head + i) % capacity];
    }

    pub fn clear(con: *Console) void {
        con.head = 0;
        con.count = 0;
        con.serial += 1;
    }

    /// A sokol log callback: records the message and forwards to the default logger. `user` is the
    /// `*Console`, set as the logger's `user_data`.
    // zlinter-disable-next-line max_positional_args - a C callback has the parameters of its C signature
    pub fn sokolLog(tag: [*c]const u8, level: u32, item: u32, message: [*c]const u8, line_nr: u32, filename: [*c]const u8, user: ?*anyopaque) callconv(.c) void {
        const sokol = @import("sokol");
        sokol.log.func(tag, level, item, message, line_nr, filename, null);
        const con: *Console = @ptrCast(@alignCast(user orelse return));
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
        con.push(line);
    }
};
