//! Editor check of temporal antialiasing in the Scene view (`checks3d --check=editortaa --editor`, needs a window and a
//! GPU), on the default graph with TAA added and the scene `scenes/taa.scene`. The Scene view has its own camera,
//! jitter and history, so the check photographs the view's own rectangle of the window:
//!
//! - Softening: the editor camera looks at the block and stays there. With the temporal pass off the edges of
//!   the block are hard; with it on and the view still, `soften_bound` of those edge pixels take in-between values.
//! - No visible ghost: the block moves away and comes back while the camera stays. After it settled the picture must
//!   be the one of before, within `ghost_block_levels` for every 16 x 16 block. The shot with the block away must differ
//!   from it, or the check proves nothing. This guards that no ghost stays on screen; it does not test the velocity,
//!   because the temporal pass's clipping removes a ghost even where the Scene view's velocity is wrong.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const aa = @import("aa.zig");

const gfx = e.gfx;
const tr = e.transform;

const off_png = "zig-out/taa_editor_off.png";
const off_away_png = "zig-out/taa_editor_off_away.png";
const on_png = "zig-out/taa_editor_on.png";
const away_png = "zig-out/taa_editor_away.png";
const back_png = "zig-out/taa_editor_back.png";

const block_sid: u32 = 5;
const away_by: f32 = 3.0;
const soften_bound: f32 = 0.35;
const ghost_block_levels: f32 = 2.0;
const away_levels_min: f32 = 20.0;

pub const Check = struct {
    rect: ?[4]f32 = null,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn evaluate(self: *Check) u8 {
        const rect = self.rect orelse return fail("the Scene view drew no picture", .{});
        const off = gfx.readImageFile(off_png) orelse return unreadable();
        defer off.deinit();
        const off_away = gfx.readImageFile(off_away_png) orelse return unreadable();
        defer off_away.deinit();
        const on = gfx.readImageFile(on_png) orelse return unreadable();
        defer on.deinit();
        const away = gfx.readImageFile(away_png) orelse return unreadable();
        defer away.deinit();
        const back = gfx.readImageFile(back_png) orelse return unreadable();
        defer back.deinit();
        for ([_]gfx.Rgba{ off_away, on, away, back }) |img| {
            if (img.w != off.w or img.h != off.h) return fail("the shots differ in size", .{});
        }
        const x0: usize = @intFromFloat(@max(rect[0], 1));
        const y0: usize = @intFromFloat(@max(rect[1], 1));
        const x1: usize = @min(@as(usize, @intFromFloat(rect[0] + rect[2])), off.w - 2);
        const y1: usize = @min(@as(usize, @intFromFloat(rect[1] + rect[3])), off.h - 2);
        if (x1 <= x0 + 200 or y1 <= y0 + 200) return fail("the Scene view is only {d} x {d} pixels in the window", .{ x1 -| x0, y1 -| y0 });
        const roi = aa.Roi{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 };

        const base = silhouette(aa.Edges.find(off, roi), off, off_away);
        const soft_off = base.soften(off, roi);
        const soft_on = base.soften(on, roi);
        log.debug("checks3d: editor taa check: Scene view {d} x {d} px, {d} hard edge pixels; with in-between values: temporal pass off {d:.2}, on {d:.2}\n", .{ x1 - x0, y1 - y0, base.n, soft_off, soft_on });
        if (base.n < 150) return fail("only {d} hard edge pixels in the Scene view, is the block in view?", .{base.n});
        if (soft_off > 0.02) return fail("with the pass off {d:.2} of the edge pixels have in-between values, wanted about none", .{soft_off});
        if (soft_on < soften_bound) return fail("with the pass on only {d:.2} of the edge pixels have in-between values, wanted at least {d:.2}", .{ soft_on, soften_bound });

        const moved = blockStep(away, on, roi);
        const ghost = blockStep(back, on, roi);
        log.debug("checks3d: editor taa check: largest 16 x 16 block difference from the settled picture: {d:.1} levels with the block away, {d:.2} after it came back and settled (at most {d:.1} wanted)\n", .{ moved, ghost, ghost_block_levels });
        if (moved < away_levels_min) return fail("the block moving away changed no 16 x 16 block by more than {d:.1} levels, did it move?", .{away_levels_min});
        if (ghost > ghost_block_levels) return fail("a 16 x 16 block is still {d:.2} levels off after the block came back: a ghost", .{ghost});
        log.debug("checks3d: editor taa check ok\n", .{});
        return 0;
    }
};

fn move(s: *e.editor.Session, dx: f32) void {
    const w = s.doc().world();
    const ent = s.doc().entity(block_sid) orelse return;
    w.get(tr.Transform3D, ent).?.pos.x += dx;
}

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const self: *Check = @ptrCast(@alignCast(ctx.?));
    switch (frame) {
        20 => {
            s.hideGraphPanel();
            s.focusWindow("Scene");
        },
        30 => {
            s.showSceneOverlays(.{ .on = false });
            s.selectAndFrame(block_sid);
        },
        120 => s.doc().select(null),
        125 => s.setGraphPassEnabled(.{ .name = "taa", .on = false }),
        140 => {
            self.rect = s.sceneViewRect();
            s.screenshot(off_png);
        },
        142 => move(s, away_by),
        150 => s.screenshot(off_away_png),
        152 => move(s, -away_by),
        155 => s.setGraphPassEnabled(.{ .name = "taa", .on = true }),
        215 => s.screenshot(on_png),
        217 => move(s, away_by),
        260 => s.screenshot(away_png),
        262 => move(s, -away_by),
        310 => s.screenshot(back_png),
        315 => e.app.requestQuit((self).evaluate()),
        else => {},
    }
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
    return 1;
}

fn differs(a: gfx.Rgba, b: gfx.Rgba, x: usize, y: usize, level: i32) bool {
    const o = (y * a.w + x) * 4;
    for (0..3) |c| {
        const d = @as(i32, a.px[o + c]) - @as(i32, b.px[o + c]);
        if (d > level or d < -level) return true;
    }
    return false;
}

fn unreadable() u8 {
    return fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
}

fn silhouette(edges: aa.Edges, with: gfx.Rgba, gone: gfx.Rgba) aa.Edges {
    var out = aa.Edges{ .n = 0, .list = undefined };
    for (edges.list[0..edges.n]) |ed| {
        const x: usize = ed.x;
        const y: usize = ed.y;
        const here = differs(with, gone, x, y, 40);
        const there = differs(with, gone, x + ed.dx, y + (1 - ed.dx), 40);
        if (here != there) {
            out.list[out.n] = ed;
            out.n += 1;
        }
    }
    return out;
}

fn blockStep(a: gfx.Rgba, b: gfx.Rgba, r: aa.Roi) f32 {
    var worst: f32 = 0;
    var by = r.y0;
    while (by + 16 <= r.y1) : (by += 16) {
        var bx = r.x0;
        while (bx + 16 <= r.x1) : (bx += 16) {
            var sum: f32 = 0;
            for (0..16) |dy| for (0..16) |dx| {
                sum += aa.luma(a, bx + dx, by + dy) - aa.luma(b, bx + dx, by + dy);
            };
            worst = @max(worst, @abs(sum / 256.0));
        }
    }
    return worst;
}
