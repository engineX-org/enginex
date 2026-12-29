//! The rendered check of the view policy (`--check --view=<case>`, part of `zig build test-sprite2d`). A canvas of
//! 320 x 180 units is drawn into a window of another shape, or of a size that is not a multiple of it. The HUD fills
//! the canvas in blue, draws a checker of one-unit cells, green squares in two corners and a magenta square around
//! the canvas point 100, 50. A window manager may give a window a few pixels smaller than asked, so the shot is
//! measured against `ViewPolicy.fit` of the size it came out at, after checking that size still makes the case's
//! point: bars for `keep`, a canvas grown past the base for `expand`, and for integer scale a window at least the
//! base and not an exact multiple of it. Then:
//!
//! - every pixel outside the rectangle is a black bar, and none inside it is;
//! - the corner squares are at the corners of the rectangle;
//! - with integer scale every checker cell is exactly the scale's pixels wide and high;
//! - the window pixel at the middle of the magenta square reads back as the canvas point 100, 50, the mouse's way.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const gfx = e.gfx;
const m = e.math;

pub const Case = enum { keep, expand, keep_integer, expand_integer };

pub const Want = struct {
    policy: gfx.ViewPolicy,
    window: m.Size,
};

const base: m.Size = .{ .w = 320, .h = 180 };

pub fn want(c: Case) Want {
    return switch (c) {
        .keep => .{ .policy = .{ .base = base, .aspect = .keep }, .window = .{ .w = 800, .h = 800 } },
        .expand => .{ .policy = .{ .base = base, .aspect = .expand }, .window = .{ .w = 800, .h = 800 } },
        .keep_integer => .{ .policy = .{ .base = base, .aspect = .keep, .scale = .integer }, .window = .{ .w = 1000, .h = 700 } },
        .expand_integer => .{ .policy = .{ .base = base, .aspect = .expand, .scale = .integer }, .window = .{ .w = 1000, .h = 700 } },
    };
}

const checker = m.Rect.r(8, 8, 32, 16);
pub const point = m.v2(100, 50);
const shot_at = 4;
const blue = m.Color.rgba(0, 0, 1, 1);
const white = m.Color.rgba(1, 1, 1, 1);
const red = m.Color.rgba(1, 0, 0, 1);
const green = m.Color.rgba(0, 1, 0, 1);
const magenta = m.Color.rgba(1, 0, 1, 1);

pub fn path(c: Case) [:0]const u8 {
    return switch (c) {
        inline else => |t| "zig-out/sprite2d_view_" ++ @tagName(t) ++ ".png",
    };
}

/// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
pub fn drive(gx: *gfx.Gfx, c: Case, frame: u32) ?u8 {
    draw(gx);
    if (frame == shot_at) gx.requestScreenshot(path(c));
    if (frame < shot_at + 3) return null;
    return evaluate(gx, c);
}

pub fn draw(gx: *gfx.Gfx) void {
    gx.setView(m.v2(0, 0), 1);
    const cv = gx.layer("hud");
    const size = m.v2(gx.frame.canvas.x, gx.frame.canvas.y);
    cv.rect(.{ .size = size }, blue);
    for (0..@intFromFloat(checker.size.y)) |y| {
        for (0..@intFromFloat(checker.size.x)) |x| {
            const at = checker.pos.add(m.v2(@floatFromInt(x), @floatFromInt(y)));
            cv.rect(.{ .pos = at, .size = m.v2(1, 1) }, if ((x + y) % 2 == 0) white else red);
        }
    }
    cv.rect(.{ .size = m.v2(4, 4) }, green);
    cv.rect(.{ .pos = size.sub(m.v2(4, 4)), .size = m.v2(4, 4) }, green);
    cv.rect(.{ .pos = point.sub(m.v2(2, 2)), .size = m.v2(4, 4) }, magenta);
}

const Img = struct {
    img: gfx.Rgba,

    fn px(s: Img, x: i32, y: i32) [3]u8 {
        const o = (@as(usize, @intCast(y)) * s.img.w + @as(usize, @intCast(x))) * 4;
        return .{ s.img.px[o], s.img.px[o + 1], s.img.px[o + 2] };
    }

    fn is(s: Img, x: i32, y: i32, col: m.Color) bool {
        const p = s.px(x, y);
        const q = [3]f32{ col.r, col.g, col.b };
        for (p, q) |a, b| if (@abs(@as(f32, @floatFromInt(a)) - b * 255) > 8) return false;
        return true;
    }
};

fn evaluate(gx: *gfx.Gfx, c: Case) u8 {
    const wt = want(c);
    var failed = false;
    const img: Img = .{ .img = gfx.readImageFile(path(c)) orelse {
        log.err("sprite2d: view {s}: FAIL cannot read {s} (a screenshot needs Metal, Vulkan or a GL build)\n", .{ @tagName(c), path(c) });
        return 1;
    } };
    defer img.img.deinit();
    const iw: i32 = @intCast(img.img.w);
    const ih: i32 = @intCast(img.img.h);
    if (iw != wt.window.w or ih != wt.window.h) log.info("sprite2d: view {s}: the window is {d} x {d}, asked for {d} x {d}\n", .{ @tagName(c), iw, ih, wt.window.w, wt.window.h });
    const want_fit = wt.policy.fit(.{ .w = iw, .h = ih });
    const k = want_fit.scale;
    const bars = want_fit.w < iw or want_fit.h < ih;
    const grown = want_fit.canvas.x > @as(f32, @floatFromInt(base.w)) or want_fit.canvas.y > @as(f32, @floatFromInt(base.h));
    const multiple = @as(f32, @floatFromInt(iw)) == k * @as(f32, @floatFromInt(base.w)) and @as(f32, @floatFromInt(ih)) == k * @as(f32, @floatFromInt(base.h));
    const integer = wt.policy.scale == .integer;
    const meaningless: ?[]const u8 = if (wt.policy.aspect == .keep and !bars)
        "the window has the base's shape, so keep shows no bars"
    else if (wt.policy.aspect == .expand and !grown)
        "the window has the base's shape, so expand grows no side"
    else if (integer and k < 1)
        "the window is smaller than the base, so integer scale falls back to a fraction"
    else if (integer and multiple)
        "the window is an exact multiple of the base"
    else
        null;
    if (meaningless) |why| {
        log.err("sprite2d: view {s}: FAIL the window is {d} x {d}: {s}\n", .{ @tagName(c), iw, ih, why });
        return 1;
    }
    const fit = gx.frame;
    const same = std.meta.eql(fit, want_fit);
    log.result(same, "sprite2d: view {s}: {s} canvas {d} x {d} at {d}, {d} size {d} x {d} scale {d} (wanted {d} x {d} at {d}, {d} size {d} x {d} scale {d})\n", .{ @tagName(c), if (same) "ok  " else "FAIL", fit.canvas.x, fit.canvas.y, fit.x, fit.y, fit.w, fit.h, fit.scale, want_fit.canvas.x, want_fit.canvas.y, want_fit.x, want_fit.y, want_fit.w, want_fit.h, want_fit.scale });
    if (!same) failed = true;

    const x0 = want_fit.x;
    const y0 = want_fit.y;
    const x1 = x0 + want_fit.w;
    const y1 = y0 + want_fit.h;
    var bar_lit: u32 = 0;
    var canvas_black: u32 = 0;
    var sum = m.v2(0, 0);
    var n_magenta: f32 = 0;
    var y: i32 = 0;
    while (y < ih) : (y += 1) {
        var x: i32 = 0;
        while (x < iw) : (x += 1) {
            const inside = x >= x0 and x < x1 and y >= y0 and y < y1;
            const black = img.is(x, y, m.Color.rgba(0, 0, 0, 1));
            if (!inside and !black) bar_lit += 1;
            if (inside and black) canvas_black += 1;
            if (img.is(x, y, magenta)) {
                sum = sum.add(m.v2(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5));
                n_magenta += 1;
            }
        }
    }
    failed = count(c, "lit pixels on the bars", bar_lit, 0) or failed;
    failed = count(c, "black pixels on the canvas", canvas_black, 0) or failed;

    const corner_in: i32 = @intFromFloat(2 * k);
    const corners_ok = img.is(x0 + corner_in, y0 + corner_in, green) and img.is(x1 - 1 - corner_in, y1 - 1 - corner_in, green);
    log.result(corners_ok, "sprite2d: view {s}: {s} the corner squares are at the corners of the canvas\n", .{ @tagName(c), if (corners_ok) "ok  " else "FAIL" });
    if (!corners_ok) failed = true;

    if (integer) {
        const ki: i32 = @intFromFloat(k);
        var wrong: u32 = 0;
        const cx0 = x0 + @as(i32, @intFromFloat(checker.pos.x)) * ki;
        const cy0 = y0 + @as(i32, @intFromFloat(checker.pos.y)) * ki;
        var py: i32 = 0;
        while (py < @as(i32, @intFromFloat(checker.size.y)) * ki) : (py += 1) {
            var px: i32 = 0;
            while (px < @as(i32, @intFromFloat(checker.size.x)) * ki) : (px += 1) {
                const cell = @divFloor(px, ki) + @divFloor(py, ki);
                const cell_col = if (@mod(cell, 2) == 0) white else red;
                if (!img.is(cx0 + px, cy0 + py, cell_col)) wrong += 1;
            }
        }
        failed = count(c, "checker pixels off their one-unit cell", wrong, 0) or failed;
    }

    if (n_magenta == 0) {
        log.err("sprite2d: view {s}: FAIL no magenta square in the shot\n", .{@tagName(c)});
        return 1;
    }
    const mid = sum.scale(1 / n_magenta);
    const ws = gx.windowSize();
    const fb = gx.fbSize();
    const window_px = m.v2(mid.x * @as(f32, @floatFromInt(ws.w)) / @as(f32, @floatFromInt(fb.w)), mid.y * @as(f32, @floatFromInt(ws.h)) / @as(f32, @floatFromInt(fb.h)));
    const got = gx.canvasPoint(window_px);
    const near = @abs(got.x - point.x) <= 0.05 and @abs(got.y - point.y) <= 0.05;
    log.result(near, "sprite2d: view {s}: {s} the mouse at the magenta square reads {d:.3}, {d:.3} (wanted {d}, {d} +- 0.05)\n", .{ @tagName(c), if (near) "ok  " else "FAIL", got.x, got.y, point.x, point.y });
    if (!near) failed = true;

    log.result(!failed, "sprite2d: view {s}: {s}\n", .{ @tagName(c), if (failed) "FAILED" else "all checks passed" });
    return if (failed) 1 else 0;
}

fn count(c: Case, what: []const u8, got: u32, most: u32) bool {
    const ok = got <= most;
    log.result(ok, "sprite2d: view {s}: {s} {s}: {d} (wanted at most {d})\n", .{ @tagName(c), if (ok) "ok  " else "FAIL", what, got, most });
    return !ok;
}
