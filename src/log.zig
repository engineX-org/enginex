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

var current: Level = .@"error";
var loaded: bool = false;

/// Set by a program that runs a check which must fail. `err` then prints its lines as XFAIL, at `debug`
/// only, so a passing run shows nothing from the mutation runs.
pub var expect_fail: bool = false;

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
    if (!expect_fail) return std.debug.print(fmt, args);
    if (!enabled(.debug)) return;
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
    if (std.mem.indexOf(u8, msg, "FAIL")) |i| {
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
    w.interface.flush() catch {};
}

/// A line that reports a result: `debug` when `ok`, else `err`.
pub fn result(ok: bool, comptime fmt: []const u8, args: anytype) void {
    if (ok) debug(fmt, args) else err(fmt, args);
}
