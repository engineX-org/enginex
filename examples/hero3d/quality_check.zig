//! Rendered check of the antialiasing and upscaling settings (`--quality-check`, needs a window and a GPU), on
//! the default graph of `hero3d.zon`. One process switches through none, FXAA, SMAA, MSAA 4x, TAA, FSR2
//! Balanced, a render scale of 0.6 and back to off with `gfx.setAntialiasing` and `gfx.setUpscaler`, after
//! `gfx.addToGraph` put in what the graph lacked, and takes a shot of each. `checks/taa.scene` is the scene.
//!
//! Each shot has the window's size and is not black. Each mode but none draws something other than none.
//! The first shot is the graph as it was loaded with the antialiasing set to none; the last is the graph
//! after FSR2 and the render scale with the upscaler off. They must be the same pixels: off is the native
//! resolution, and the passes that were added copy their input while they are off. The box around the
//! hero is left out of that comparison: its idle animation runs with the ticks. Without compute shaders
//! (OpenGL 4.1) FSR2 must be unavailable with its reason, and the check skips that shot.
const std = @import("std");
const e = @import("enginex");

const gfx = e.gfx;

pub const scene_text: [:0]const u8 = @embedFile("checks/taa.scene");

const Shot = enum { native0, none, fxaa, smaa, msaa, taa, fsr2, scale, off };
const shot_names = [_][:0]const u8{
    "zig-out/quality_native0.png", "zig-out/quality_none.png",  "zig-out/quality_fxaa.png",
    "zig-out/quality_smaa.png",    "zig-out/quality_msaa.png",  "zig-out/quality_taa.png",
    "zig-out/quality_fsr2.png",    "zig-out/quality_scale.png", "zig-out/quality_off.png",
};

fn path(s: Shot) [:0]const u8 {
    return shot_names[@backingInt(s)];
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    fsr2_reason: ?[]const u8 = null,
    fsr2_ran: bool = false,

    pub fn step(self: *Check, frames: u32, tick_count: u32) ?u8 {
        // The orbit camera eases towards its place for a few seconds.
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => self.setAa(.none),
            8 => gfx.requestScreenshot(path(.native0)),
            12 => self.addAll(),
            14 => self.setAa(.none),
            22 => gfx.requestScreenshot(path(.none)),
            26 => self.setAa(.fxaa),
            34 => gfx.requestScreenshot(path(.fxaa)),
            38 => self.setAa(.{ .smaa = .high }),
            46 => gfx.requestScreenshot(path(.smaa)),
            50 => self.setAa(.{ .msaa = 4 }),
            58 => gfx.requestScreenshot(path(.msaa)),
            62 => self.setAa(.taa),
            86 => gfx.requestScreenshot(path(.taa)),
            90 => self.setFsr2(),
            120 => if (self.fsr2_ran) gfx.requestScreenshot(path(.fsr2)),
            124 => self.setUp(.{ .render_scale = 0.6 }),
            136 => gfx.requestScreenshot(path(.scale)),
            140 => {
                self.setUp(.off);
                self.setAa(.none);
            },
            152 => gfx.requestScreenshot(path(.off)),
            156 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn setAa(self: *Check, mode: gfx.Antialiasing) void {
        gfx.setAntialiasing(mode) catch |err| {
            self.fail("setAntialiasing({any}): {s}: {s}", .{ mode, @errorName(err), gfx.antialiasingAvailability(mode) orelse "" });
            return;
        };
        if (!std.meta.eql(gfx.antialiasing(), mode)) self.fail("setAntialiasing({any}) reads back as {any}", .{ mode, gfx.antialiasing() });
    }

    fn setUp(self: *Check, mode: gfx.Upscaler) void {
        gfx.setUpscaler(mode) catch |err| {
            self.fail("setUpscaler({any}): {s}: {s}", .{ mode, @errorName(err), gfx.upscalerAvailability(mode) orelse "" });
            return;
        };
        if (!std.meta.eql(gfx.upscaler(), mode)) self.fail("setUpscaler({any}) reads back as {any}", .{ mode, gfx.upscaler() });
    }

    fn addAll(self: *Check) void {
        const features = [_]gfx.QualityFeature{ .smaa, .taa, .render_scale, .fsr2 };
        for (features) |f| gfx.addToGraph(f) catch |err| {
            if (f == .fsr2 and !gfx.computeAvailable()) continue;
            self.fail("addToGraph({s}): {s}", .{ @tagName(f), @errorName(err) });
        };
    }

    fn setFsr2(self: *Check) void {
        const mode: gfx.Upscaler = .{ .fsr2 = .balanced };
        if (gfx.upscalerAvailability(mode)) |why| {
            std.debug.print("hero3d: quality check: FSR2 is unavailable here: {s}\n", .{why});
            if (gfx.computeAvailable()) self.fail("FSR2 is unavailable although the device has compute shaders: {s}", .{why});
            self.fsr2_reason = why;
            return;
        }
        if (!gfx.computeAvailable()) self.fail("FSR2 is available without compute shaders", .{});
        self.setUp(mode);
        self.fsr2_ran = true;
    }

    fn evaluate(self: *Check) u8 {
        const native0 = gfx.readImageFile(path(.native0)) orelse return self.unreadable(.native0);
        defer native0.deinit();
        var shots: [shot_names.len]?gfx.Rgba = @splat(null);
        defer for (shots) |s| if (s) |img| img.deinit();
        for (0..shot_names.len) |i| {
            const s: Shot = @fromBackingInt(@intCast(i));
            if (s == .fsr2 and !self.fsr2_ran) continue;
            shots[i] = gfx.readImageFile(path(s)) orelse return self.unreadable(s);
        }
        const none = shots[@backingInt(Shot.none)].?;
        for (shots, 0..) |maybe, i| {
            const img = maybe orelse continue;
            if (img.w != native0.w or img.h != native0.h) self.fail("shot {s} is {d}x{d}, the window is {d}x{d}", .{ @tagName(@as(Shot, @fromBackingInt(@intCast(i)))), img.w, img.h, native0.w, native0.h });
            const mean = meanLuma(img);
            std.debug.print("hero3d: quality check: {s}: {d}x{d}, mean luma {d:.1}\n", .{ @tagName(@as(Shot, @fromBackingInt(@intCast(i)))), img.w, img.h, mean });
            if (mean < 4) self.fail("shot {s} is black (mean luma {d:.1})", .{ @tagName(@as(Shot, @fromBackingInt(@intCast(i)))), mean });
        }
        for ([_]Shot{ .fxaa, .smaa, .msaa, .taa, .fsr2, .scale }) |s| {
            const img = shots[@backingInt(s)] orelse continue;
            const n = differing(none, img);
            std.debug.print("hero3d: quality check: {s} differs from none in {d} pixels\n", .{ @tagName(s), n });
            if (n == 0) self.fail("{s} draws the same image as none", .{@tagName(s)});
        }
        // Adding passes to the graph changes nothing while they are off, and off is native.
        const added = differingOutsideHero(native0, none);
        const off = differingOutsideHero(native0, shots[@backingInt(Shot.off)].?);
        std.debug.print("hero3d: quality check: against the graph as loaded: after add to graph {d} pixels differ, after fsr2, render scale and off {d}\n", .{ added, off });
        if (added != 0) self.fail("after Add to graph with everything off {d} pixels differ from the graph as loaded", .{added});
        if (off != 0) self.fail("after FSR2 and the render scale with the upscaler off {d} pixels differ from the native shot", .{off});
        if (!self.failed) std.debug.print("hero3d: quality check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check, s: Shot) u8 {
        self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path(s)});
        return 1;
    }
};

fn meanLuma(img: gfx.Rgba) f64 {
    var sum: f64 = 0;
    var i: usize = 0;
    while (i < img.px.len) : (i += 4) {
        sum += 0.2126 * @as(f64, @floatFromInt(img.px[i])) + 0.7152 * @as(f64, @floatFromInt(img.px[i + 1])) + 0.0722 * @as(f64, @floatFromInt(img.px[i + 2]));
    }
    return sum / @as(f64, @floatFromInt(img.px.len / 4));
}

/// Pixels that differ, except the box around the hero in the middle of the image: its idle animation runs
/// with the ticks, so shots taken at other frames show another pose.
fn differingOutsideHero(a: gfx.Rgba, b: gfx.Rgba) usize {
    const x0 = a.w * 40 / 100;
    const x1 = a.w * 62 / 100;
    const y0 = a.h * 40 / 100;
    const y1 = a.h * 65 / 100;
    var n: usize = 0;
    var y: usize = 0;
    while (y < a.h) : (y += 1) {
        var x: usize = 0;
        while (x < a.w) : (x += 1) {
            if (x >= x0 and x < x1 and y >= y0 and y < y1) continue;
            const i = (y * a.w + x) * 4;
            if (!std.mem.eql(u8, a.px[i..][0..4], b.px[i..][0..4])) n += 1;
        }
    }
    return n;
}

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < a.px.len) : (i += 4) {
        if (!std.mem.eql(u8, a.px[i..][0..4], b.px[i..][0..4])) n += 1;
    }
    return n;
}
