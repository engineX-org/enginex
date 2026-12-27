//! Editor check of the Render Graph panel (`checks3d --check=editoraa --editor`, needs a window and a GPU).
//! The panel's preview shows what the view draws; switching the FXAA pass on must change that
//! picture within a few frames, without the script leaving the panel for the Scene view.
//! `--run=game` runs the same steps with the Game view in front instead of the Scene view.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const before_png = "zig-out/aa_editor_before.png";
const after_png = "zig-out/aa_editor_after.png";

pub const Check = struct {
    /// The ImGui window of the view that is in front ("Scene" or "Game").
    focus: [:0]const u8 = "Scene",
    /// The views are hidden for the second half, as when the panel's tab is in front of them.
    hide: bool = true,
    rect: ?[4]f32 = null,
    /// `--shots=<dir>`: also photograph the panel, FXAA selected, into this folder.
    shot_dir: ?[]const u8 = null,

    pub fn start(self: *Check, run: []const u8, shots: ?[]const u8) void {
        self.focus = if (std.mem.eql(u8, run, "game")) "Game" else "Scene";
        self.shot_dir = shots;
    }

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn evaluate(self: *Check) u8 {
        const rect = self.rect orelse {
            log.err("checks3d: FAIL the panel drew no target preview\n", .{});
            return 1;
        };
        const before = e.gfx.readImageFile(before_png) orelse return unreadable();
        defer before.deinit();
        const after = e.gfx.readImageFile(after_png) orelse return unreadable();
        defer after.deinit();
        if (before.w != after.w or before.h != after.h) {
            log.err("checks3d: FAIL the two shots differ in size\n", .{});
            return 1;
        }
        const x0: usize = @intFromFloat(@max(rect[0], 0));
        const y0: usize = @intFromFloat(@max(rect[1], 0));
        const x1: usize = @min(@as(usize, @intFromFloat(rect[0] + rect[2])), before.w);
        const y1: usize = @min(@as(usize, @intFromFloat(rect[1] + rect[3])), before.h);
        if (x1 <= x0 or y1 <= y0) {
            log.err("checks3d: FAIL the preview at {d},{d} {d}x{d} lies outside the {d} x {d} screenshot\n", .{ rect[0], rect[1], rect[2], rect[3], before.w, before.h });
            return 1;
        }
        var changed: usize = 0;
        var total: usize = 0;
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const o = (y * before.w + x) * 4;
                var d: u8 = 0;
                for (0..3) |k| d = @max(d, @as(u8, @intCast(@abs(@as(i16, before.px[o + k]) - @as(i16, after.px[o + k])))));
                if (d > 2) changed += 1;
                total += 1;
            }
        }
        log.debug("checks3d: editor aa check: preview {d} x {d} px, {d} pixels changed after FXAA was switched on\n", .{ x1 - x0, y1 - y0, changed });
        if (total < 1000) {
            log.err("checks3d: FAIL the preview is only {d} pixels\n", .{total});
            return 1;
        }
        if (changed < 50) {
            log.err("checks3d: FAIL the preview did not change after the FXAA pass was switched on\n", .{});
            return 1;
        }
        log.debug("checks3d: editor aa check ok\n", .{});
        return 0;
    }
};

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const self: *Check = @ptrCast(@alignCast(ctx.?));
    const gx = s.ed.gx;
    switch (frame) {
        // Wait for the models to load and the first frames to settle.
        20 => s.focusWindow(self.focus),
        120 => {
            s.selectGraphTarget(e.gfx.output_target);
            s.setGraphPassEnabled(.{ .name = "fxaa", .on = false });
        },
        150 => s.hideViews(self.hide),
        170 => {
            self.rect = s.graphPreviewRect();
            s.screenshot(before_png);
        },
        175 => s.setGraphPassEnabled(.{ .name = "fxaa", .on = true }),
        205 => s.screenshot(after_png),
        207 => if (self.shot_dir != null) {
            // The picture of the Quality section shows FSR2.
            gx.addToGraph(.fsr2) catch |err| @panic(@errorName(err));
            gx.setUpscaler(.{ .fsr2 = .balanced }) catch |err| @panic(@errorName(err));
        },
        210 => {
            s.selectGraphPass("fxaa");
            s.selectGraphTarget("hdr");
        },
        225 => if (self.shot_dir) |dir| {
            var buf: [600]u8 = undefined;
            s.screenshot(std.mem.print(&buf, "{s}/editor_panel_aa.png", .{dir}) catch return);
        },
        240 => s.quit((self).evaluate()),
        else => {},
    }
}

fn unreadable() u8 {
    log.err("checks3d: FAIL cannot read {s} and {s} (a screenshot needs Metal, or a GL build)\n", .{ before_png, after_png });
    return 1;
}
