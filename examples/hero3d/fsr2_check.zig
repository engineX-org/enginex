//! Rendered check of FSR2 (`--fsr2-check`, needs a window and a GPU), on the graph of `hero3d_fsr2.zon`
//! at a render scale of 0.5, in the scene of the temporal check (`checks/taa.scene`: a block and a mover).
//!
//! Size: every shot has the window's size, whatever the scene is rendered at. Sharpness: in the region
//! of the block, FSR2 at 0.5 must be closer to the picture it is meant to reproduce (FSR2 at a render
//! scale of 1, where it only antialiases) than the plain bilinear resample at 0.5 is, and its edges must
//! have steeper steps. Ghosting: the mover rests, goes away and comes back; some frames later the pixels
//! of the place it left show what a picture where it never went shows. Cut: the view jumps to the first
//! person camera, and one frame later the picture has none of the old view in it. On a context without
//! compute shaders the pass resamples and says so: the check then asks for the size, the warning and the
//! resampled look.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");
const aa = @import("aa_check.zig");
const taa = @import("taa_check.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const Vec3 = e.math3d.Vec3;

const ref_png = "zig-out/fsr2_ref.png";
const bilinear_png = "zig-out/fsr2_bilinear.png";
const native_png = "zig-out/fsr2_native.png";
const still_png = "zig-out/fsr2_still.png";
const away_png = "zig-out/fsr2_away.png";
const back_png = "zig-out/fsr2_back.png";
const old_png = "zig-out/fsr2_old.png";
const cut_png = "zig-out/fsr2_cut.png";
const late_png = "zig-out/fsr2_late.png";

const rest = Vec3.v(-2.5, 3.2, 0);
const away = Vec3.v(4.2, 3.2, 0);
/// Frames FSR2 gets to settle after something changed.
const settle = 40;
/// Frames the mover has to be gone before the shot of the ghost.
const gone = 14;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The view when the check started: the camera has to stay there, or the shots do not compare.
    vp0: e.math3d.Mat4 = e.math3d.Mat4.identity,

    /// Call once per rendered frame. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            self.vp0 = r3d.render.frame.vp_still;
        }
        const k = frames - self.t0;
        // The plan of the check, in frames: scale 0.5 with FSR2, bilinear, native, scale 0.5 again, the mover
        // away and back, the cut.
        const a = settle;
        const b = a + 8;
        const c = b + settle;
        const d = c + 8;
        const f = d + settle;
        const g = f + 8 + settle;
        const h = g + 4 + gone;
        switch (k) {
            0 => {
                taa.setPass("fsr2", true);
                taa.place(sim, rest);
            },
            a + 1 => taa.setPass("fsr2", false),
            a + 5 => gfx.requestScreenshot(bilinear_png),
            b => {
                setScale(1);
                taa.setPass("fsr2", true);
            },
            c => gfx.requestScreenshot(native_png),
            c + 2 => taa.setPass("fsr2", false),
            c + 6 => gfx.requestScreenshot(still_png),
            d => {
                setScale(0.5);
                taa.setPass("fsr2", true);
            },
            f => gfx.requestScreenshot(ref_png),
            f + 4 => taa.place(sim, away),
            f + 4 + settle => gfx.requestScreenshot(away_png),
            g => taa.place(sim, rest),
            g + gone => gfx.requestScreenshot(back_png),
            h => gfx.requestScreenshot(old_png),
            h + 4 => sim.setFirstPerson(true),
            h + 4 + 1 => gfx.requestScreenshot(cut_png),
            h + 4 + 1 + settle => gfx.requestScreenshot(late_png),
            h + 4 + 1 + settle + 6 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const bil = gfx.readImageFile(bilinear_png) orelse return self.unreadable();
        defer bil.deinit();
        const native = gfx.readImageFile(native_png) orelse return self.unreadable();
        defer native.deinit();
        const still = gfx.readImageFile(still_png) orelse return self.unreadable();
        defer still.deinit();
        const far = gfx.readImageFile(away_png) orelse return self.unreadable();
        defer far.deinit();
        const back = gfx.readImageFile(back_png) orelse return self.unreadable();
        defer back.deinit();
        const old = gfx.readImageFile(old_png) orelse return self.unreadable();
        defer old.deinit();
        const cut = gfx.readImageFile(cut_png) orelse return self.unreadable();
        defer cut.deinit();
        const late = gfx.readImageFile(late_png) orelse return self.unreadable();
        defer late.deinit();

        const win = gfx.fbSize();
        for ([_]gfx.Rgba{ ref, bil, native, still, far, back, old, cut, late }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }
        if (@as(i32, @intCast(ref.w)) != win[0] or @as(i32, @intCast(ref.h)) != win[1]) {
            self.fail("the output is {d} x {d}, the window {d} x {d}", .{ ref.w, ref.h, win[0], win[1] });
            return 1;
        }
        const h = gfx.graphHost() orelse return 1;
        if (h.plan.fsr2_fallback) return self.evaluateFallback(ref, bil);

        // Sharpness, in the region of the block, against FSR2 at the window's own size.
        const roi = aa.Roi.of(ref);
        const err_fsr2 = rmse(ref, native, roi);
        const err_bil = rmse(bil, native, roi);
        const peak_fsr2 = peakStep(ref, roi);
        const peak_bil = peakStep(bil, roi);
        const peak_native = peakStep(native, roi);
        const hard = aa.Edges.find(still, roi);
        std.debug.print("hero3d: fsr2 check: error against FSR2 at scale 1: {d:.2} levels with FSR2 at 0.5, {d:.2} with a bilinear resample; steepest edge step: {d:.1} against {d:.1} (scale 1: {d:.1}); {d} hard edge pixels in the block's region\n", .{ err_fsr2, err_bil, peak_fsr2, peak_bil, peak_native, hard.n });
        if (hard.n < 150) self.fail("only {d} hard edge pixels in the block's region, is the block in view?", .{hard.n});
        if (err_fsr2 > 0.85 * err_bil) self.fail("FSR2 at 0.5 is {d:.2} levels off the picture at scale 1, the bilinear resample {d:.2}: it should be clearly closer", .{ err_fsr2, err_bil });
        if (peak_fsr2 < 1.1 * peak_bil) self.fail("the steepest edge step of FSR2 at 0.5 is {d:.1}, of the bilinear resample {d:.1}: FSR2 should be sharper", .{ peak_fsr2, peak_bil });

        // Ghosts, as in the temporal check: where the mover was while it was away, the picture must be
        // the one it never left.
        const vp_still = self.vp0;
        const left = taa.pixelOf(vp_still, away, ref);
        const home = taa.pixelOf(vp_still, rest, ref);
        const present = taa.diff(taa.mean(far, left), taa.mean(ref, left));
        const trail = taa.diff(taa.mean(back, left), taa.mean(ref, left));
        const returned = taa.diff(taa.mean(back, home), taa.mean(ref, home));
        std.debug.print("hero3d: fsr2 check: mover away shows {d:.1} levels of it at its place, {d:.1} after it left {d} frames ago; back home {d:.1} off\n", .{ present, trail, gone, returned });
        if (present < 25) self.fail("the mover is not at its far place in the shot (only {d:.1} levels of difference)", .{present});
        if (trail > 3) self.fail("{d:.1} levels of the mover are left {d} frames after it moved: a ghost", .{ trail, gone });
        if (returned > 6) self.fail("the mover is {d:.1} levels off at its own place {d} frames after it came back", .{ returned, gone });

        // Cut: two frames after the view jumped, the picture is the new one, not a mix with the old.
        const to_late = meanAbs(cut, late);
        const to_old = meanAbs(cut, old);
        const views = meanAbs(old, late);
        std.debug.print("hero3d: fsr2 check: after the cut the picture is {d:.2} levels from the settled new view and {d:.2} from the old one (the two views differ by {d:.2})\n", .{ to_late, to_old, views });
        if (views < 8) self.fail("the first person view does not differ from the orbit view ({d:.2} levels): nothing was cut", .{views});
        if (to_late > 0.1 * to_old) self.fail("{d:.2} levels from the settled new view against {d:.2} from the old one: the history of the old view was kept", .{ to_late, to_old });

        if (!self.failed) std.debug.print("hero3d: fsr2 check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    /// A context without compute shaders: the pass resamples, which is what the shot with the pass off
    /// shows too, and the plan says so.
    fn evaluateFallback(self: *Check, ref: gfx.Rgba, bil: gfx.Rgba) u8 {
        const h = gfx.graphHost() orelse return 1;
        var warned = false;
        for (h.plan.warnings) |w| {
            if (std.mem.indexOf(u8, w, "FSR2 needs compute shaders") != null) warned = true;
        }
        const d = meanAbs(ref, bil);
        std.debug.print("hero3d: fsr2 check: no compute shaders here, the pass resamples: {d:.2} levels from the plain resample\n", .{d});
        if (!warned) self.fail("the plan has no warning about the missing compute shaders", .{});
        if (d > 1.0) self.fail("without compute the pass should resample like the pass that is off, but differs by {d:.2} levels", .{d});
        if (!self.failed) std.debug.print("hero3d: fsr2 check ok (fallback)\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

/// The graph's render scale, as the panel's slider sets it.
fn setScale(scale: f32) void {
    const hh = gfx.graphHost() orelse return;
    _ = hh.setRenderScale(scale);
}

/// Root mean square of the colour difference of two images in a region, in levels.
fn rmse(a: gfx.Rgba, b: gfx.Rgba, r: aa.Roi) f32 {
    var sum: f64 = 0;
    var n: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            for (0..3) |ch| {
                const d: f64 = @as(f64, @floatFromInt(a.px[o + ch])) - @as(f64, @floatFromInt(b.px[o + ch]));
                sum += d * d;
                n += 1;
            }
        }
    }
    return @floatCast(@sqrt(sum / n));
}

/// The mean absolute difference of two whole images, in levels.
fn meanAbs(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var sum: f64 = 0;
    var o: usize = 0;
    while (o < a.w * a.h * 4) : (o += 4) {
        for (0..3) |ch| sum += @abs(@as(f64, @floatFromInt(a.px[o + ch])) - @as(f64, @floatFromInt(b.px[o + ch])));
    }
    return @floatCast(sum / @as(f64, @floatFromInt(a.w * a.h * 3)));
}

/// The mean of the 200 largest one pixel steps of brightness in a region: how steep the sharpest edges are.
fn peakStep(img: gfx.Rgba, r: aa.Roi) f32 {
    var top: [200]f32 = @splat(0);
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const l = aa.luma(img, x, y);
            const s = @max(@abs(aa.luma(img, x + 1, y) - l), @abs(aa.luma(img, x, y + 1) - l));
            if (s <= top[top.len - 1]) continue;
            var j: usize = top.len - 1;
            while (j > 0 and top[j - 1] < s) : (j -= 1) top[j] = top[j - 1];
            top[j] = s;
        }
    }
    var sum: f32 = 0;
    for (top) |s| sum += s;
    return sum / top.len;
}
