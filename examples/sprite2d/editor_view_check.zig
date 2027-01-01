//! Editor check of the Game view's framing (`sprite2d-check --editor --editor-view=<case>`, part of
//! `zig build test-sprite2d-editor`, needs a window and a GPU). The game draws the picture of `view_check.zig`
//! under the case's view policy. The check reads the shot that `--check --view=<case>` took of the game's own
//! window, sets the Game view to a window of that size and takes a picture of the editor. Then:
//!
//! - before the size is set, with the Game panel behind the Scene tab, the game's canvas is the one the policy
//!   gives the game's own window;
//! - once it is set, still behind the tab, the canvas is the one the policy gives that size, which is the size
//!   of a selected camera's view rectangle in the Scene view;
//! - the canvas and the magenta square are at the same place in the Game view's image as in the game's window;
//! - while the game runs, a click on the magenta square reads back as its canvas point.
const e = @import("enginex");
const std = @import("std");
const view_check = @import("view_check.zig");
const log = e.log;

const m = e.math;

const shot = "zig-out/sprite2d_editor/editor_view.png";
const game_window: m.Size = .{ .w = 1600, .h = 900 };
/// The button stays down until a tick of the game sees it: a window that is not lockstep draws many frames per tick.
const press_frames_max = 600;

const Seen = struct {
    canvas_lo: m.Vec2,
    canvas_hi: m.Vec2,
    mark_mid: m.Vec2,

    fn fractionsOf(img: e.gfx.Rgba, rect: [4]f32) ?Seen {
        const x0: usize = @intFromFloat(@max(@round(rect[0]), 0));
        const y0: usize = @intFromFloat(@max(@round(rect[1]), 0));
        const x1: usize = @min(@as(usize, @intFromFloat(@max(@round(rect[0] + rect[2]), 0))), img.w);
        const y1: usize = @min(@as(usize, @intFromFloat(@max(@round(rect[1] + rect[3]), 0))), img.h);
        var lo = m.v2(std.math.floatMax(f32), std.math.floatMax(f32));
        var hi = m.v2(0, 0);
        var sum = m.v2(0, 0);
        var n: f32 = 0;
        for (y0..y1) |y| {
            for (x0..x1) |x| {
                const o = (y * img.w + x) * 4;
                const p = img.px[o .. o + 3];
                if (@max(p[0], p[1], p[2]) < 128) continue;
                const at = m.v2(@floatFromInt(x - x0), @floatFromInt(y - y0));
                lo = m.v2(@min(lo.x, at.x), @min(lo.y, at.y));
                hi = m.v2(@max(hi.x, at.x + 1), @max(hi.y, at.y + 1));
                if (p[0] > 200 and p[1] < 60 and p[2] > 200) {
                    sum = sum.add(at.add(m.v2(0.5, 0.5)));
                    n += 1;
                }
            }
        }
        if (n == 0) return null;
        const size = m.v2(@floatFromInt(x1 - x0), @floatFromInt(y1 - y0));
        return .{ .canvas_lo = m.v2(lo.x / size.x, lo.y / size.y), .canvas_hi = m.v2(hi.x / size.x, hi.y / size.y), .mark_mid = m.v2(sum.x / n / size.x, sum.y / n / size.y) };
    }
};

pub const Check = struct {
    case: view_check.Case = .keep,
    last_canvas_size: m.Vec2 = .{},
    last_held_point: ?m.Vec2 = null,
    ok: bool = true,
    window: m.Size = .{ .w = 0, .h = 0 },
    want: ?Seen = null,
    rect: [4]f32 = @splat(0),
    click_at: [2]f32 = @splat(0),
    released: ?u32 = null,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("sprite2d: editor view {s}: FAIL " ++ fmt ++ "\n", .{@tagName(self.case)} ++ args);
        self.ok = false;
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        const policy = view_check.want(self.case).policy;
        switch (frame) {
            5 => {
                s.hideGraphPanel();
                s.focusWindow("Scene");
                const ref = e.gfx.readImageFile(view_check.path(self.case)) orelse return self.fail("cannot read {s}, the shot of the game's window: run --check --view={s} first", .{ view_check.path(self.case), @tagName(self.case) });
                defer ref.deinit();
                self.window = .{ .w = @intCast(ref.w), .h = @intCast(ref.h) };
                self.want = Seen.fractionsOf(ref, .{ 0, 0, @floatFromInt(ref.w), @floatFromInt(ref.h) });
                if (self.want == null) self.fail("no magenta square in {s}", .{view_check.path(self.case)});
            },
            12 => {
                if (s.gameViewRect() != null) self.fail("the Game panel is shown before the views are split, so the check of a panel that is not shown checks nothing", .{});
                self.expectCanvas("for the game's own window", policy.fit(game_window).canvas);
                s.setGameSize(.{ .fixed = self.window });
            },
            20 => {
                self.expectCanvas("with the Game panel not shown", policy.fit(self.window).canvas);
                s.splitViews();
            },
            60 => {
                self.rect = s.gameViewRect() orelse return self.fail("the Game view is not shown", .{});
                e.fileio.makeParentDirs(shot);
                s.screenshot(shot);
            },
            70 => {
                self.compare();
                s.report("play", s.doc().play());
            },
            80 => s.mouse(.{ .at = self.click_at, .down = false }),
            86 => s.mouse(.{ .at = self.click_at, .down = true }),
            else => if (frame > 86) {
                if (self.released == null and (self.last_held_point != null or frame >= 86 + press_frames_max)) {
                    s.mouse(.{ .at = self.click_at, .down = false });
                    self.released = frame;
                }
                if (self.released) |at| if (frame == at + 6) {
                    self.expectClick(policy.fit(self.window));
                    if (self.ok) log.debug("sprite2d: editor view {s}: all checks passed\n", .{@tagName(self.case)});
                    s.quit(if (self.ok) 0 else 1);
                };
            },
        }
    }

    fn expectCanvas(self: *Check, when: []const u8, want: m.Vec2) void {
        if (!std.meta.eql(self.last_canvas_size, want)) self.fail("the canvas is {d} x {d} {s}, want {d} x {d}", .{ self.last_canvas_size.x, self.last_canvas_size.y, when, want.x, want.y });
    }

    fn compare(self: *Check) void {
        const want = self.want orelse return;
        const img = e.gfx.readImageFile(shot) orelse return self.fail("{s} was not written", .{shot});
        defer img.deinit();
        const got = Seen.fractionsOf(img, self.rect) orelse return self.fail("no magenta square in the Game view", .{});
        const shape = self.rect[2] / self.rect[3] * @as(f32, @floatFromInt(self.window.h)) / @as(f32, @floatFromInt(self.window.w));
        if (@abs(shape - 1) > 0.01) self.fail("the Game view's image is {d} x {d}, not the shape of a {d} x {d} window", .{ self.rect[2], self.rect[3], self.window.w, self.window.h });
        const tol = 1.5 / @min(self.rect[2], self.rect[3], @as(f32, @floatFromInt(@min(self.window.w, self.window.h))));
        inline for (.{ "canvas_lo", "canvas_hi", "mark_mid" }, .{ "the canvas's top left", "the canvas's bottom right", "the magenta square" }) |field, name| {
            const a: m.Vec2 = @field(got, field);
            const b: m.Vec2 = @field(want, field);
            if (@abs(a.x - b.x) > tol or @abs(a.y - b.y) > tol) self.fail("{s} is at {d:.4}, {d:.4} of the Game view's image and at {d:.4}, {d:.4} of the game's window (+- {d:.4})", .{ name, a.x, a.y, b.x, b.y, tol });
        }
        self.click_at = .{ self.rect[0] + got.mark_mid.x * self.rect[2], self.rect[1] + got.mark_mid.y * self.rect[3] };
    }

    fn expectClick(self: *Check, fit: e.gfx.ViewFit) void {
        const got = self.last_held_point orelse return self.fail("a click in the Game view did not reach the running game", .{});
        const tol = 1.5 * @as(f32, @floatFromInt(self.window.w)) / self.rect[2] / fit.scale;
        const want = view_check.point;
        if (@abs(got.x - want.x) > tol or @abs(got.y - want.y) > tol) self.fail("a click on the magenta square reads {d:.3}, {d:.3}, want {d}, {d} +- {d:.3}", .{ got.x, got.y, want.x, want.y, tol });
    }
};
