// zlinter-disable no_debug_print - the log module is the one place that writes the log to stderr
//! How much a program prints. A passing run prints nothing; a failing one says what failed, with the
//! value, the limit and where.
//!
//!   error   failures and anything broken: a file that cannot load, an error in a shader (the default)
//!   warn    plus engine warnings: something is dropped, degraded or missing but the run goes on
//!   info    plus what the engine does: files saved, scenes rebuilt, worker threads, a check skipped
//!   debug   plus every value a check measures, and the lines of a run that is expected to fail
//!
//! A program takes `--verbosity=<level>`. `zig build -Dverbosity=<level> <step>` sets `ENGINEX_VERBOSITY`
//! for every run step: games, test binaries and scripts. `--verbosity` wins over the variable. An unknown
//! level exits with code 2 and lists the levels.
const std = @import("std");

pub const Level = enum(u8) { @"error", warn, info, debug };

/// The names of `Level`, for the message of an unknown level.
pub const names = "error warn info debug";

pub const env_name = "ENGINEX_VERBOSITY";

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

// zlinter-disable-next-line no_global_vars - the level is the process's: it comes from its environment and command line, and code with no run in reach logs too
var current: Level = .@"error";
// zlinter-disable-next-line no_global_vars - says the process has read its environment once
var loaded: bool = false;

// zlinter-disable-next-line no_global_vars - filters the one stderr of the process: `err` is called from code with no run in reach
var expected: ?[]const u8 = null;
// zlinter-disable-next-line no_global_vars - belongs to `expected`
var expected_count: u32 = 0;

/// From now until `endExpectedErr`, `err` prints a line that contains `contains` as XFAIL, at `debug`
/// only; other lines print as usual. The empty default matches every line, for a run that must fail.
/// `contains` must outlive the expectation.
pub fn expectErr(o: struct { contains: []const u8 = "" }) void {
    expected = o.contains;
    expected_count = 0;
}

/// Ends the expectation `expectErr` set. True when `err` got a matching line since.
pub fn endExpectedErr() bool {
    expected = null;
    return expected_count > 0;
}

/// How many lines `err` has taken as expected since the last `expectErr`. `endExpectedErr` does
/// not reset it.
pub fn expectedErrCount() u32 {
    return expected_count;
}

pub fn parse(text: []const u8) ?Level {
    return std.meta.stringToEnum(Level, text);
}

pub fn set(l: Level) void {
    loaded = true;
    current = l;
}

pub fn level() Level {
    if (!loaded) {
        loaded = true;
        if (getenv(env_name)) |p| {
            if (parse(std.mem.span(p))) |l| current = l;
        }
    }
    return current;
}

pub fn enabled(l: Level) bool {
    return @backingInt(level()) >= @backingInt(l);
}

/// A failure and what explains it. Always printed, on stderr.
pub fn err(comptime fmt: []const u8, args: anytype) void {
    const want = expected orelse return std.debug.print(fmt, args);
    var buf: [4096]u8 = undefined;
    const msg = std.mem.print(&buf, fmt, args) catch buf[0..];
    if (std.mem.find(u8, msg, want) == null) return std.debug.print(fmt, args);
    expected_count += 1;
    if (!enabled(.debug)) return;
    if (std.mem.find(u8, msg, "FAIL")) |i| {
        std.debug.print("{s}X{s}", .{ msg[0..i], msg[i..] });
    } else {
        std.debug.print("XFAIL {s}", .{msg});
    }
}

pub fn warn(comptime fmt: []const u8, args: anytype) void {
    if (enabled(.warn)) std.debug.print(fmt, args);
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    if (enabled(.info)) std.debug.print(fmt, args);
}

pub fn debug(comptime fmt: []const u8, args: anytype) void {
    if (enabled(.debug)) std.debug.print(fmt, args);
}

/// A line of what a program produces, such as a bench table: written to stdout at every level.
pub fn out(comptime fmt: []const u8, args: anytype) void {
    var threaded: std.Io.Threaded = .init_single_threaded;
    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stdout().writer(threaded.io(), &buf);
    w.interface.print(fmt, args) catch return;
    w.interface.flush() catch return;
}

/// A line that reports a result: `debug` when `ok`, else `err`.
pub fn result(ok: bool, comptime fmt: []const u8, args: anytype) void {
    if (ok) debug(fmt, args) else err(fmt, args);
}
