const ig = @import("ig.zig");
const c = ig.c;

const ConsolePanel = @This();
const Editor = @import("Editor.zig");

level_mask: u8 = 7,
shown_serial: u64 = 0,

pub fn draw(p: *ConsolePanel, ed: *Editor) void {
    const open = c.igBegin("Console", null, 0);
    ed.bottom_dock = c.igGetWindowDockID();
    if (!open) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (c.igButton("Clear")) ed.console.clear();
    inline for (.{ .{ "Info", 1 }, .{ "Warnings", 2 }, .{ "Errors", 4 } }) |lv| {
        c.igSameLine();
        var on = (p.level_mask & lv[1]) != 0;
        if (c.igCheckbox(lv[0], &on)) p.level_mask = if (on) p.level_mask | lv[1] else p.level_mask & ~@as(u8, lv[1]);
    }
    c.igSeparator();
    if (c.igBeginChild("##log", ig.v2(0, 0), 0, c.ImGuiWindowFlags_HorizontalScrollbar)) {
        for (0..ed.console.len()) |i| {
            const l = ed.console.at(i);
            const bit: u8 = switch (l.level) {
                .info => 1,
                .warn => 2,
                .err => 4,
            };
            if (p.level_mask & bit == 0) continue;
            const col = switch (l.level) {
                .info => ig.v4(0.82, 0.82, 0.85, 1),
                .warn => ig.v4(1.0, 0.82, 0.35, 1),
                .err => ig.v4(1.0, 0.45, 0.45, 1),
            };
            ig.textColoredf(col, "{s}", .{l.slice()});
        }
        if (p.shown_serial != ed.console.serial) {
            p.shown_serial = ed.console.serial;
            c.igSetScrollHereY(1.0);
        }
    }
    c.igEndChild();
}
