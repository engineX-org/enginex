//! The table of the boids bench: `zig build boids-bench` runs the game with `--bench` and then this program
//! with `--table <report.json> ...`. The game is `main.zig`.
const std = @import("std");
const log = @import("enginex").log;
const table = @import("table.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |a| if (std.mem.eql(u8, a, "--table")) return table.print(args[1..]);
    log.err("boids-check: usage: --table <report.json> ...\n", .{});
    std.process.exit(2);
}
