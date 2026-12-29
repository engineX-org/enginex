//! The rendered check of SMAA in a 2D game (`--smaa-check`, needs a window and a GPU that can save a
//! screenshot). The scene is three rectangles turned by other angles on a flat background, drawn
//! with hard edges (`scenes.setup(gx, .smaa)`); the graph is `smaa.zon`. Screenshots are taken with
//! SMAA off, at each preset and at a high edge threshold, through the settings a game and the
//! editor's Quality section use.
//!
//! - Off: the pass copies its input; this picture is the reference the others are measured against.
//! - Each preset: at least 0.35 of the edge pixels of the unantialiased picture take a value in
//!   between (the step across the edge, looking one pixel to each side, is below 80 % of the
//!   original step).
//! - Flat areas (every pixel within 5 pixels has the same colour in the unantialiased picture) stay
//!   within 1 level per channel of it, with SMAA on.
//! - An edge threshold of 0.4 leaves the weak edge (a luma step of 0.23) alone and keeps softening
//!   the two strong ones.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const gfx = e.gfx;

const dir = "zig-out/";
const off_png = dir ++ "mesh2d_smaa_off.png";
const low_png = dir ++ "mesh2d_smaa_low.png";
const high_png = dir ++ "mesh2d_smaa_high.png";
const ultra_png = dir ++ "mesh2d_smaa_ultra.png";
const thr_png = dir ++ "mesh2d_smaa_threshold.png";

/// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
pub fn drive(gx: *gfx.Gfx, frame: u32) ?u8 {
    switch (frame) {
        4 => set(gx, .none, 0),
        10 => gx.requestScreenshot(off_png),
        14 => set(gx, .{ .smaa = .low }, 0),
        20 => gx.requestScreenshot(low_png),
        24 => set(gx, .{ .smaa = .high }, 0),
        30 => gx.requestScreenshot(high_png),
        34 => set(gx, .{ .smaa = .ultra }, 0),
        40 => gx.requestScreenshot(ultra_png),
        44 => set(gx, .{ .smaa = .high }, 0.4),
        50 => gx.requestScreenshot(thr_png),
        56 => return evaluate(),
        else => {},
    }
    return null;
}

fn set(gx: *gfx.Gfx, mode: gfx.Antialiasing, threshold: f32) void {
    gx.setAntialiasing(mode) catch |err| fatal("setAntialiasing: {s}", .{@errorName(err)});
    const u = gx.uniform("smaa.edge_threshold") catch |err| fatal("smaa.edge_threshold: {s}", .{@errorName(err)});
    gx.setUniform(u, threshold) catch |err| fatal("smaa.edge_threshold: {s}", .{@errorName(err)});
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    log.err("mesh2d: FAIL " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

const Report = struct {
    failed: bool = false,

    fn is(r: *Report, what: []const u8, ok: bool, comptime fmt: []const u8, args: anytype) void {
        log.result(ok, "mesh2d: smaa {s} {s}: " ++ fmt ++ "\n", .{ if (ok) "ok  " else "FAIL", what } ++ args);
        if (!ok) r.failed = true;
    }

    fn fail(r: *Report, what: []const u8, comptime fmt: []const u8, args: anytype) void {
        log.err("mesh2d: smaa FAIL {s}: " ++ fmt ++ "\n", .{what} ++ args);
        r.failed = true;
    }
};

fn luma(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

const Share = struct { edges: usize = 0, soft: usize = 0 };
const Shares = struct { strong: Share = .{}, weak: Share = .{} };

fn softened(base: gfx.Rgba, img: gfx.Rgba) Shares {
    var out = Shares{};
    const split = base.w * 53 / 80;
    for (1..base.h - 2) |y| {
        for (1..base.w - 2) |x| {
            const l = luma(base, x, y);
            const dx = @abs(luma(base, x + 1, y) - l);
            const dy = @abs(luma(base, x, y + 1) - l);
            const horizontal = dx > 40;
            const step = if (horizontal) dx else dy;
            if (step <= 40) continue;
            var biggest: f32 = 0;
            for ([_]i32{ -1, 0, 1 }) |k| {
                const x0: usize = @intCast(@as(i32, @intCast(x)) + if (horizontal) k else 0);
                const y0: usize = @intCast(@as(i32, @intCast(y)) + if (horizontal) 0 else k);
                const a = luma(img, x0, y0);
                const b = luma(img, x0 + @intFromBool(horizontal), y0 + @intFromBool(!horizontal));
                biggest = @max(biggest, @abs(a - b));
            }
            const g = if (x < split) &out.strong else &out.weak;
            g.edges += 1;
            if (biggest < 0.8 * step) g.soft += 1;
        }
    }
    return out;
}

fn share(s: Share) f32 {
    return if (s.edges == 0) 0 else @as(f32, @floatFromInt(s.soft)) / @as(f32, @floatFromInt(s.edges));
}

const flat_radius = 5;

fn flatDiff(base: gfx.Rgba, img: gfx.Rgba) struct { n: usize, max: u8 } {
    var n: usize = 0;
    var max: u8 = 0;
    var y: usize = flat_radius;
    while (y + flat_radius < base.h) : (y += 1) {
        var x: usize = flat_radius;
        while (x + flat_radius < base.w) : (x += 1) {
            const o = (y * base.w + x) * 4;
            var uniform = true;
            var wy = y - flat_radius;
            while (uniform and wy <= y + flat_radius) : (wy += 1) {
                var wx = x - flat_radius;
                while (wx <= x + flat_radius) : (wx += 1) {
                    const q = (wy * base.w + wx) * 4;
                    if (!std.mem.eql(u8, base.px[q .. q + 3], base.px[o .. o + 3])) {
                        uniform = false;
                        break;
                    }
                }
            }
            if (!uniform) continue;
            n += 1;
            for (0..3) |c| {
                const a = base.px[o + c];
                const b = img.px[o + c];
                max = @max(max, if (a > b) a - b else b - a);
            }
        }
    }
    return .{ .n = n, .max = max };
}

fn evaluate() u8 {
    var r = Report{};
    const off = gfx.readImageFile(off_png) orelse return unreadable(off_png);
    defer off.deinit();
    const low = gfx.readImageFile(low_png) orelse return unreadable(low_png);
    defer low.deinit();
    const high = gfx.readImageFile(high_png) orelse return unreadable(high_png);
    defer high.deinit();
    const ultra = gfx.readImageFile(ultra_png) orelse return unreadable(ultra_png);
    defer ultra.deinit();
    const thr = gfx.readImageFile(thr_png) orelse return unreadable(thr_png);
    defer thr.deinit();
    for ([_]gfx.Rgba{ low, high, ultra, thr }) |s| if (s.w != off.w or s.h != off.h) {
        r.fail("size", "the shots differ in size", .{});
        return 1;
    };
    if (off.w * 9 != off.h * 16) {
        r.fail("size", "the picture is {d} x {d}, the scene needs 16:9", .{ off.w, off.h });
        return 1;
    }

    const base = softened(off, off);
    r.is("edges", base.strong.edges >= 1500 and base.weak.edges >= 400, "{d} hard edge pixels around the two strong rectangles, {d} around the weak one", .{ base.strong.edges, base.weak.edges });

    const names = [_][]const u8{ "low", "high", "ultra" };
    for ([_]gfx.Rgba{ low, high, ultra }, names) |img, name| {
        const s = softened(off, img);
        const all = Share{ .edges = s.strong.edges + s.weak.edges, .soft = s.strong.soft + s.weak.soft };
        r.is(name, share(all) >= 0.35, "{d:.2} of the edge pixels have a value in between (at least 0.35)", .{share(all)});
        const f = flatDiff(off, img);
        r.is(name, f.n * 2 >= @as(usize, off.w) * off.h and f.max <= 1, "{d} flat pixels differ by at most {d} levels (at most 1)", .{ f.n, f.max });
    }

    const t = softened(off, thr);
    const h = softened(off, high);
    r.is("threshold", share(h.weak) >= 0.35 and share(h.strong) >= 0.35, "at the preset's threshold {d:.2} of the weak and {d:.2} of the strong edge pixels are softened (at least 0.35)", .{ share(h.weak), share(h.strong) });
    r.is("threshold", share(t.weak) <= 0.05 and share(t.strong) >= 0.35, "at 0.4 {d:.2} of the weak edge pixels (at most 0.05) and {d:.2} of the strong ones (at least 0.35) are softened", .{ share(t.weak), share(t.strong) });
    log.result(!(r.failed), "mesh2d: smaa {s}\n", .{if (r.failed) "FAILED" else "all ok"});
    return if (r.failed) 1 else 0;
}

fn unreadable(path: []const u8) u8 {
    log.err("mesh2d: smaa FAIL cannot read {s} (a screenshot needs Metal, or a GL build)\n", .{path});
    return 1;
}
