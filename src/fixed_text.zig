//! Messages built in a buffer of fixed size, for the screen or a log line. Text that does not fit is
//! cut; the writer is never an error.
const std = @import("std");

pub fn print(w: *std.Io.Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch |err| switch (err) {
        error.WriteFailed => return,
    };
}

pub fn writeAll(w: *std.Io.Writer, bytes: []const u8) void {
    w.writeAll(bytes) catch |err| switch (err) {
        error.WriteFailed => return,
    };
}

/// Formats into `buf` and ends the text with a zero byte, for a C string. What does not fit is cut.
pub fn printZ(buf: []u8, comptime fmt: []const u8, args: anytype) void {
    const room = buf[0 .. buf.len - 1];
    const text = std.mem.print(room, fmt, args) catch room;
    buf[text.len] = 0;
}
