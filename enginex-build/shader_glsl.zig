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
    if (args.len != 5) {
        say("usage: shader_glsl <shdc_output.zig> <input.glsl> <out.zig> <out.d>\n", .{});
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const generated = cwd.readFileAlloc(io, args[1], arena, .limited(1 << 28)) catch {
        say("shader_glsl: cannot read {s}\n", .{args[1]});
        return 1;
    };
    const glsl = cwd.readFileAlloc(io, args[2], arena, .limited(1 << 24)) catch {
        say("shader_glsl: cannot read {s}\n", .{args[2]});
        return 1;
    };
    const dir = std.Io.Dir.path.dirname(args[2]) orelse ".";

    var included: std.Io.Writer.Allocating = .init(arena);
    var deps: std.Io.Writer.Allocating = .init(arena);
    deps.writer.print("{s}:", .{args[3]}) catch return 1;
    var lines = std.mem.splitScalar(u8, glsl, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "@include ")) continue;
        const path = std.Io.Dir.path.join(arena, &.{ dir, std.mem.trim(u8, line["@include ".len..], " \t") }) catch return 1;
        const text = cwd.readFileAlloc(io, path, arena, .limited(1 << 24)) catch {
            say("shader_glsl: {s}: cannot read the included {s}\n", .{ args[2], path });
            return 1;
        };
        included.writer.print("{s}\n", .{text}) catch return 1;
        deps.writer.print(" {s}", .{path}) catch return 1;
    }
    deps.writer.writeAll("\n") catch return 1;

    var out: std.Io.Writer.Allocating = .init(arena);
    out.writer.print("{s}\npub const glsl_file = \"{f}\";\npub const glsl = \"{f}\";\npub const glsl_included = \"{f}\";\n", .{
        generated,
        std.zig.fmtString(std.Io.Dir.path.basename(args[2])),
        std.zig.fmtString(glsl),
        std.zig.fmtString(included.written()),
    }) catch return 1;
    for ([_][]const u8{ args[3], args[4] }, [_][]const u8{ out.written(), deps.written() }) |path, data| {
        cwd.writeFile(io, .{ .sub_path = path, .data = data }) catch {
            say("shader_glsl: cannot write {s}\n", .{path});
            return 1;
        };
    }
    return 0;
}
