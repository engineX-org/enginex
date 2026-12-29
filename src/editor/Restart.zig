//! Rebuild and restart: the editor runs the build it was started by, and when the build succeeds the
//! rebuilt editor takes the place of this process and restores the session (`Workspace.zig`).
//!
//! The build records its root, the zig executable, the step that runs the game and its `-D` options
//! in `fileio.rebuild_spec`. The editor runs that step with `probe_flag` after `--`, so the rebuilt
//! game prints where it is and exits. A build that named no run step cannot rebuild itself.
const app = @import("../app.zig");
const builtin = @import("builtin");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const std = @import("std");
const c = ig.c;

const Editor = @import("Editor.zig");
const Restart = @This();

pub const probe_flag = flag: {
    const field = @tagName(std.meta.FieldEnum(app.StdFlags).exe_path);
    var name: [field.len]u8 = undefined;
    for (field, 0..) |ch, i| name[i] = if (ch == '_') '-' else ch;
    const dashed = name;
    break :flag "--" ++ dashed;
};

const title = "Rebuilding";
const out_name = fileio.generated_dir ++ "/rebuild.out";
const err_name = fileio.generated_dir ++ "/rebuild.err";

extern "c" fn system(cmd: [*:0]const u8) c_int;
extern "c" fn execv(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _execv(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) isize;

spec: ?[]const u8 = fileio.rebuild_spec,
thread: ?std.Thread = null,
// zlinter-disable-next-line no_literal_args - std.atomic.Value takes its first value as a positional bool
done: std.atomic.Value(bool) = .init(false),
status: c_int = 0,
command: ?[:0]u8 = null,
out_path: [1100:0]u8 = @splat(0),
err_path: [1100:0]u8 = @splat(0),
opening: bool = false,
exe_path: ?[:0]u8 = null,

pub fn deinit(rs: *Restart, gpa: std.mem.Allocator) void {
    if (rs.thread) |t| t.join();
    if (rs.command) |cmd| gpa.free(cmd);
    if (rs.exe_path) |exe| gpa.free(exe);
}

pub fn building(rs: *const Restart) bool {
    return rs.thread != null;
}

/// The shell command that runs the build of `spec` in its build root, with the standard output in the
/// file `out` and the errors in `err`. Null when `spec` lacks the root, the zig executable or the step.
pub fn shellCommand(gpa: std.mem.Allocator, o: struct { spec: []const u8, out: []const u8, err: []const u8 }) !?[:0]u8 {
    const quote: u8 = if (builtin.os.tag == .windows) '"' else '\'';
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    var lines = std.mem.splitScalar(u8, o.spec, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        switch (n) {
            0 => try w.writeAll(if (builtin.os.tag == .windows) "cd /d " else "cd "),
            1 => try w.writeAll(" && "),
            2 => try w.writeAll(" build "),
            else => try w.writeByte(' '),
        }
        try w.writeByte(quote);
        for (line) |ch| {
            if (ch == '\'' and quote == '\'') try w.writeAll("'\\''") else try w.writeByte(ch);
        }
        try w.writeByte(quote);
        n += 1;
    }
    if (n < 3) return null;
    try w.print(" -- " ++ probe_flag ++ " >{c}{s}{c} 2>{c}{s}{c}", .{ quote, o.out, quote, quote, o.err, quote });
    return try gpa.dupeSentinel(u8, text.written(), 0);
}

/// Starts the build, after the Unsaved changes dialog when a tab or a data file has edits.
pub fn request(rs: *Restart, ed: *Editor) void {
    if (ed.unsaved.proceed(ed, .restart)) rs.start(ed);
}

/// Saves the session and starts the build on a thread. `draw` shows it running and acts on its end.
pub fn start(rs: *Restart, ed: *Editor) void {
    if (rs.thread != null) return;
    const spec = rs.spec orelse return ed.console.warn("rebuild: this build named no step that runs the game (GameOptions.run_step), so the editor cannot rebuild it", .{});
    ed.doc.stop();
    ed.workspace.save(ed);
    var rel_out: [1100]u8 = undefined;
    var rel_err: [1100]u8 = undefined;
    var abs_out: [1100]u8 = undefined;
    var abs_err: [1100]u8 = undefined;
    const out = fileio.absolute(&abs_out, fileio.pathIn(&rel_out, ed.opts.source_dir, out_name) orelse return ed.console.err("rebuild: the source folder path is too long", .{})) orelse return ed.console.err("rebuild: the source folder path is too long", .{});
    const err = fileio.absolute(&abs_err, fileio.pathIn(&rel_err, ed.opts.source_dir, err_name) orelse return ed.console.err("rebuild: the source folder path is too long", .{})) orelse return ed.console.err("rebuild: the source folder path is too long", .{});
    rs.out_path = @splat(0);
    rs.err_path = @splat(0);
    @memcpy(rs.out_path[0..out.len], out);
    @memcpy(rs.err_path[0..err.len], err);
    fileio.makeParentDirs(out);
    if (rs.command) |old| ed.gpa.free(old);
    rs.command = null;
    const made = shellCommand(ed.gpa, .{ .spec = spec, .out = out, .err = err }) catch return ed.console.err("rebuild: out of memory", .{});
    rs.command = made orelse return ed.console.err("rebuild: the build did not record its root, its zig and its step", .{});
    // zlinter-disable-next-line no_literal_args - std.atomic.Value.store takes the value as a positional bool
    rs.done.store(false, .release);
    rs.thread = std.Thread.spawn(.{}, runBuild, .{rs}) catch |e| return ed.console.err("rebuild: cannot start the build: {s}", .{@errorName(e)});
    rs.opening = true;
    ed.console.info("rebuild: {s}", .{rs.command.?});
}

fn runBuild(rs: *Restart) void {
    rs.status = system(rs.command.?.ptr);
    // zlinter-disable-next-line no_literal_args - std.atomic.Value.store takes the value as a positional bool
    rs.done.store(true, .release);
}

/// Once per frame. While the build runs a dialog says so. A failed build puts its errors in the
/// Console and the editor keeps running. A build that succeeded ends the run, and `replaceProcess`
/// starts the rebuilt editor.
pub fn draw(rs: *Restart, ed: *Editor) void {
    const t = rs.thread orelse return;
    if (rs.opening) {
        _ = c.igOpenPopup(title, 0);
        rs.opening = false;
    }
    const finished = rs.done.load(.acquire);
    if (c.igBeginPopupModal(title, null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        c.igTextUnformatted("The build is running. The editor restarts when it succeeds.");
        if (finished) c.igCloseCurrentPopup();
        c.igEndPopup();
    }
    if (!finished) return;
    t.join();
    rs.thread = null;
    const errors: []const u8 = fileio.readFile(&rs.err_path) orelse "";
    defer if (errors.len > 0) fileio.alloc.free(errors);
    if (rs.status != 0) {
        ed.console.lines(.err, errors);
        return ed.console.err("rebuild: the build failed, so the editor keeps running", .{});
    }
    const printed: []const u8 = fileio.readFile(&rs.out_path) orelse "";
    defer if (printed.len > 0) fileio.alloc.free(printed);
    var exe: []const u8 = "";
    var lines = std.mem.splitScalar(u8, printed, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len > 0) exe = trimmed;
    }
    if (exe.len == 0) {
        ed.console.lines(.err, errors);
        return ed.console.err("rebuild: the build passed but the game did not print its path for " ++ probe_flag ++ ", so the editor keeps running", .{});
    }
    if (rs.exe_path) |old| ed.gpa.free(old);
    rs.exe_path = ed.gpa.dupeSentinel(u8, exe, 0) catch return ed.console.err("rebuild: out of memory", .{});
    ed.console.info("rebuild: restarting as {s}", .{exe});
    if (ed.app_run) |r| r.requestQuit(0);
}

/// Starts the rebuilt executable in place of this process, with `args` after its name. It drops any
/// `--select=`, so the restored selection stays. Returns when no rebuild succeeded, or when the
/// system refuses.
pub fn replaceProcess(rs: *Restart, gpa: std.mem.Allocator, args: []const [:0]const u8) void {
    const exe = rs.exe_path orelse return;
    const argv = gpa.allocSentinel(?[*:0]const u8, args.len + 1, null) catch return log.err("rebuild: out of memory, not restarted\n", .{});
    defer gpa.free(argv);
    argv[0] = exe.ptr;
    var n: usize = 1;
    for (args) |a| {
        if (std.mem.startsWith(u8, a, "--select=")) continue;
        argv[n] = a.ptr;
        n += 1;
    }
    argv[n] = null;
    if (builtin.os.tag == .windows) _ = _execv(exe.ptr, argv.ptr) else _ = execv(exe.ptr, argv.ptr);
    log.err("rebuild: cannot start {s}\n", .{exe});
}
