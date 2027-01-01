//! Editor check of the Unlit switch in a 3D scene (`checks3d --check=editorunlit --editor`, needs a window and a GPU),
//! on `scenes/unlit.scene`: a block on the ground with no light but a dark ambient colour. The Scene view and
//! the Game view are side by side. A first picture has the scene as it is lit, a second has Unlit switched on
//! for scene tabs. The Unlit Scene view must show the base colours, so it is much brighter than the lit one, and
//! the Game view must not change with the switch.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const gfx = e.gfx;

const lit_png = "zig-out/unlit_editor_lit.png";
const unlit_png = "zig-out/unlit_editor_unlit.png";

const block_sid: u32 = 4;
const min_unlit_luma = 0.2;
const max_lit_luma_share = 0.5;

pub const Check = struct {
    scene: ?[4]f32 = null,
    game: ?[4]f32 = null,
    moved: bool = false,
    on_at_start: bool = false,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn evaluate(self: *Check) u8 {
        if (self.on_at_start) return fail("Unlit is on in a scene tab before it is switched on", .{});
        if (self.moved) return fail("a view moved between the pictures", .{});
        const scene = self.scene orelse return fail("the Scene view drew no picture", .{});
        const game = self.game orelse return fail("the Game view drew no picture", .{});
        const lit = gfx.readImageFile(lit_png) orelse return unreadable();
        defer lit.deinit();
        const unlit = gfx.readImageFile(unlit_png) orelse return unreadable();
        defer unlit.deinit();
        const lit_luma = meanLuma(lit, scene);
        const unlit_luma = meanLuma(unlit, scene);
        const game_changed = unlit.differingIn(lit, game) orelse return fail("the shots differ in size", .{});
        log.debug("checks3d: editor unlit check: mean luma of the Scene view: {d:.4} lit, {d:.4} unlit; the switch changes {d} pixels of the Game view\n", .{ lit_luma, unlit_luma, game_changed });
        if (unlit_luma < min_unlit_luma) return fail("the unlit Scene view has a mean luma of {d:.4}, want at least {d}", .{ unlit_luma, min_unlit_luma });
        if (lit_luma > unlit_luma * max_lit_luma_share) return fail("the Scene view has a mean luma of {d:.4} lit and {d:.4} unlit, want the lit one at most {d} of the unlit one", .{ lit_luma, unlit_luma, max_lit_luma_share });
        if (game_changed != 0) return fail("the Unlit switch changes {d} pixels of the Game view", .{game_changed});
        log.debug("checks3d: editor unlit check ok\n", .{});
        return 0;
    }
};

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const self: *Check = @ptrCast(@alignCast(ctx.?));
    switch (frame) {
        20 => {
            s.hideGraphPanel();
            s.splitViews();
            s.focusWindow("Scene");
        },
        30 => {
            s.showSceneOverlays(.{ .on = false });
            s.selectAndFrame(block_sid);
        },
        120 => s.doc().select(null),
        150 => {
            self.on_at_start = s.ed.sceneUnlit();
            self.scene = s.sceneViewRect();
            self.game = s.gameViewRect();
            s.screenshot(lit_png);
        },
        155 => s.ed.unlit.getPtr(.scene).* = true,
        190 => {
            self.moved = !sameRect(self.scene, s.sceneViewRect()) or !sameRect(self.game, s.gameViewRect());
            s.screenshot(unlit_png);
        },
        200 => s.quit(self.evaluate()),
        else => {},
    }
}

fn sameRect(a: ?[4]f32, b: ?[4]f32) bool {
    return a != null and b != null and std.mem.eql(f32, &a.?, &b.?);
}

fn meanLuma(img: gfx.Rgba, rect: [4]f32) f64 {
    const x0: usize = @intFromFloat(@max(rect[0], 0));
    const y0: usize = @intFromFloat(@max(rect[1], 0));
    const x1: usize = @min(@as(usize, @intFromFloat(@max(rect[0] + rect[2], 0))), img.w);
    const y1: usize = @min(@as(usize, @intFromFloat(@max(rect[1] + rect[3], 0))), img.h);
    if (x1 <= x0 or y1 <= y0) return 0;
    var sum: f64 = 0;
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            const o = (y * img.w + x) * 4;
            sum += 0.2126 * @as(f64, @floatFromInt(img.px[o])) + 0.7152 * @as(f64, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f64, @floatFromInt(img.px[o + 2]));
        }
    }
    return sum / @as(f64, @floatFromInt((x1 - x0) * (y1 - y0))) / 255;
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
    return 1;
}

fn unreadable() u8 {
    log.err("checks3d: FAIL cannot read {s} and {s} (a screenshot needs Metal, or a GL build)\n", .{ lit_png, unlit_png });
    return 1;
}
