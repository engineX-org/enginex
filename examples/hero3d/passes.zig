const std = @import("std");
const e = @import("enginex");

pub fn setPass(name: []const u8, on: bool) void {
    const h = e.gfx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, name)) _ = h.setEnabled(i, on);
    }
}
