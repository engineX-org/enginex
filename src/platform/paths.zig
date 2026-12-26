//! Per-user data directory and directory creation, one backend per OS family. Nothing outside
//! this file knows where an OS keeps user data. A new OS or console adds a branch here.
const builtin = @import("builtin");
const std = @import("std");

const Os = std.Target.Os.Tag;

fn isBsdLike(os: Os) bool {
    return switch (os) {
        .linux, .freebsd, .netbsd, .openbsd, .dragonfly => true,
        // zlinter-disable-next-line require_exhaustive_enum_switch - std.Target.Os.Tag has about 40 tags and only five use the XDG directories
        else => false,
    };
}

/// Builds the per-user directory for `app_name` on `os`. `env` has a method
/// `get(name) ?[]const u8`; the test passes a fake, the engine passes `ProcessEnv`.
/// Returns null when the buffer is too small.
pub fn userDirFor(comptime os: Os, buf: []u8, app_name: []const u8, env: anytype) ?[:0]const u8 {
    if (os == .macos) {
        const home = env.get("HOME") orelse ".";
        return std.mem.printSentinel(buf, "{s}/Library/Application Support/{s}", .{ home, app_name }, 0) catch null;
    } else if (os == .windows) {
        const appdata = env.get("APPDATA") orelse ".";
        return std.mem.printSentinel(buf, "{s}\\{s}", .{ appdata, app_name }, 0) catch null;
    } else if (comptime isBsdLike(os)) {
        if (env.get("XDG_CONFIG_HOME")) |x| {
            if (x.len > 0 and x[0] == '/') return std.mem.printSentinel(buf, "{s}/{s}", .{ x, app_name }, 0) catch null;
        }
        const home = env.get("HOME") orelse ".";
        return std.mem.printSentinel(buf, "{s}/.config/{s}", .{ home, app_name }, 0) catch null;
    } else {
        @compileError("platform/paths.zig has no user data directory for " ++ @tagName(os) ++ ": add a branch in userDirFor in platform/paths.zig");
    }
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

/// The process environment.
pub const ProcessEnv = struct {
    pub fn get(_: ProcessEnv, name: [:0]const u8) ?[]const u8 {
        const p = getenv(name.ptr) orelse return null;
        return std.mem.span(p);
    }
};

/// The per-user directory of this process on the host OS. Does not create it.
pub fn userDir(buf: []u8, app_name: []const u8) [:0]const u8 {
    return userDirFor(builtin.os.tag, buf, app_name, ProcessEnv{}) orelse ".";
}

pub const separators = if (builtin.os.tag == .windows) "/\\" else "/";

extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
// The CRT (mingw and MSVC) takes no mode argument.
extern "c" fn _mkdir(path: [*:0]const u8) c_int;

/// Creates one directory; an existing directory or any failure is ignored.
pub fn makeDir(path: [:0]const u8) void {
    switch (builtin.os.tag) {
        .windows => _ = _mkdir(path.ptr),
        else => {
            if (comptime !isBsdLike(builtin.os.tag) and builtin.os.tag != .macos) {
                @compileError("platform/paths.zig has no makeDir for " ++ @tagName(builtin.os.tag) ++ ": add a branch in makeDir in platform/paths.zig");
            }
            _ = mkdir(path.ptr, 0o755);
        },
    }
}

test "user dir on each OS family" {
    const Fake = struct {
        home: ?[]const u8 = null,
        appdata: ?[]const u8 = null,
        xdg: ?[]const u8 = null,
        pub fn get(self: @This(), name: []const u8) ?[]const u8 {
            if (std.mem.eql(u8, name, "HOME")) return self.home;
            if (std.mem.eql(u8, name, "APPDATA")) return self.appdata;
            if (std.mem.eql(u8, name, "XDG_CONFIG_HOME")) return self.xdg;
            return null;
        }
    };
    var buf: [128]u8 = undefined;
    const t = std.testing;
    try t.expectEqualStrings("/Users/a/Library/Application Support/MyGame", userDirFor(.macos, &buf, "MyGame", Fake{ .home = "/Users/a" }).?);
    try t.expectEqualStrings("C:\\Users\\a\\AppData\\Roaming\\Game", userDirFor(.windows, &buf, "Game", Fake{ .appdata = "C:\\Users\\a\\AppData\\Roaming" }).?);
    try t.expectEqualStrings("/xdg/Game", userDirFor(.linux, &buf, "Game", Fake{ .home = "/home/a", .xdg = "/xdg" }).?);
    try t.expectEqualStrings("/home/a/.config/Game", userDirFor(.linux, &buf, "Game", Fake{ .home = "/home/a" }).?);
    try t.expectEqualStrings("/home/a/.config/Game", userDirFor(.freebsd, &buf, "Game", Fake{ .home = "/home/a", .xdg = "relative" }).?);
    var tiny: [4]u8 = undefined;
    try t.expect(userDirFor(.linux, &tiny, "Game", Fake{ .home = "/home/a" }) == null);
}
