const shader_stage = @import("shader_stage.zig");
const std = @import("std");

extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch return;
    _ = write(2, s.ptr, s.len);
}

pub fn main(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = init.minimal.args.toSlice(arena) catch return 2;
    if (args.len == 6 and std.mem.eql(u8, args[1], "stage")) return stageMain(io, arena, args[2..]);
    if (args.len != 5) {
        say("usage: shader_glsl <shdc_output.zig> <input.glsl> <out.zig> <out.d>\n       shader_glsl stage <input.glsl> <engine shader dir> <out dir> <out.d>\n", .{});
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const generated = cwd.readFileAlloc(io, args[1], arena, .limited(1 << 28)) catch {
        say("shader_glsl: cannot read {s}\n", .{args[1]});
        return 1;
    };
    const dir = std.Io.Dir.path.dirname(args[2]) orelse ".";
    var failed: []const u8 = "";
    const staged = shader_stage.stage(.{ .io = io, .a = arena, .input = args[2], .engine_dir = std.Io.Dir.path.join(arena, &.{ dir, "enginex" }) catch return 1, .failed = &failed }) catch {
        say("shader_glsl: {s}: cannot read {s}\n", .{ args[2], failed });
        return 1;
    };
    var deps: std.Io.Writer.Allocating = .init(arena);
    deps.writer.print("{s}: {s}", .{ args[3], args[2] }) catch return 1;
    for (staged.includes) |inc| deps.writer.print(" {s}", .{inc.source_path}) catch return 1;
    deps.writer.writeAll("\n") catch return 1;
    const included = staged.includedText(arena) catch return 1;

    var out: std.Io.Writer.Allocating = .init(arena);
    out.writer.print("{s}\npub const glsl_file = \"{f}\";\npub const glsl = \"{f}\";\npub const glsl_included = \"{f}\";\n", .{
        generated,
        std.zig.fmtString(std.Io.Dir.path.basename(args[2])),
        std.zig.fmtString(staged.text),
        std.zig.fmtString(included),
    }) catch return 1;
    for ([_][]const u8{ args[3], args[4] }, [_][]const u8{ out.written(), deps.written() }) |path, data| {
        cwd.writeFile(io, .{ .sub_path = path, .data = data }) catch {
            say("shader_glsl: cannot write {s}\n", .{path});
            return 1;
        };
    }
    return 0;
}

fn stageMain(io: std.Io, arena: std.mem.Allocator, args: []const []const u8) u8 {
    var failed: []const u8 = "";
    const staged = shader_stage.stage(.{ .io = io, .a = arena, .input = args[0], .engine_dir = args[1], .out_dir = args[2], .failed = &failed }) catch |err| {
        switch (err) {
            error.CannotRead => say("{s}: cannot read the included {s}\n", .{ args[0], failed }),
            error.CannotWrite => say("shader_glsl: cannot write the staging folder {s}\n", .{args[2]}),
            error.OutOfMemory => say("shader_glsl: out of memory\n", .{}),
        }
        return 1;
    };
    var deps: std.Io.Writer.Allocating = .init(arena);
    deps.writer.print("{s}: {s}", .{ args[3], args[0] }) catch return 1;
    for (staged.includes) |inc| deps.writer.print(" {s}", .{inc.source_path}) catch return 1;
    deps.writer.writeAll("\n") catch return 1;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = deps.written() }) catch {
        say("shader_glsl: cannot write {s}\n", .{args[3]});
        return 1;
    };
    return 0;
}
