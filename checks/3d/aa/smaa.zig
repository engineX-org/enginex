//! Rendered check of SMAA (`checks3d --check=smaa`, needs a window and a GPU), on the default graph with SMAA added.
//! `scenes/smaa.scene` is the antialiasing check's block with a grille of thin rods next to it, on a
//! flagstone ground. The reference shots (no antialiasing, FXAA) come from a run of `checks3d --check=smaa --run=ref` on
//! the default graph, which has the FXAA pass; this run takes the shots of SMAA.
//!
//! Edges: with SMAA off the silhouette of the block steps from sky to block in one pixel, with SMAA on
//! some pixels along it take in-between values, and a higher edge threshold finds fewer edges.
//! Detail: the grille and the flagstones are texture and thin geometry that FXAA softens; SMAA keeps
//! more of their contrast. Off: the pass copies its input, so the shot equals the one without any pass.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const aa = @import("aa.zig");
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;

const none_png = "zig-out/smaa_none.png";
const fxaa_png = "zig-out/smaa_fxaa.png";
const off_png = "zig-out/smaa_off.png";
const low_png = "zig-out/smaa_low.png";
const high_png = "zig-out/smaa_high.png";
const ultra_png = "zig-out/smaa_ultra.png";
const thr_png = "zig-out/smaa_threshold.png";

/// The run on the default graph that takes the reference shots.
pub const Reference = struct {
    t0: u32 = 0,

    pub fn step(self: *Reference, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        // The orbit camera eases towards its place for a few seconds; the runs must see the same view.
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => common.setAntialiasing(.{ .gfx = gx, .samples = 1, .fxaa = false }),
            4 => gx.requestScreenshot(none_png),
            10 => common.setAntialiasing(.{ .gfx = gx, .samples = 1, .fxaa = true }),
            14 => gx.requestScreenshot(fxaa_png),
            20 => return 0,
            else => {},
        }
        return null;
    }
};

pub const Measure = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Measure, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => common.setSmaa(.{ .gfx = gx, .on = false, .preset = 2, .threshold = 0 }),
            4 => gx.requestScreenshot(off_png),
            10 => common.setSmaa(.{ .gfx = gx, .on = true, .preset = 0, .threshold = 0 }),
            14 => gx.requestScreenshot(low_png),
            20 => common.setSmaa(.{ .gfx = gx, .on = true, .preset = 2, .threshold = 0 }),
            24 => gx.requestScreenshot(high_png),
            30 => common.setSmaa(.{ .gfx = gx, .on = true, .preset = 3, .threshold = 0 }),
            34 => gx.requestScreenshot(ultra_png),
            40 => common.setSmaa(.{ .gfx = gx, .on = true, .preset = 2, .threshold = 0.5 }),
            44 => gx.requestScreenshot(thr_png),
            50 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Measure, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Measure) u8 {
        const none = gfx.readImageFile(none_png) orelse return self.unreadable(none_png);
        defer none.deinit();
        const fxaa = gfx.readImageFile(fxaa_png) orelse return self.unreadable(fxaa_png);
        defer fxaa.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable(off_png);
        defer off.deinit();
        const low = gfx.readImageFile(low_png) orelse return self.unreadable(low_png);
        defer low.deinit();
        const high = gfx.readImageFile(high_png) orelse return self.unreadable(high_png);
        defer high.deinit();
        const ultra = gfx.readImageFile(ultra_png) orelse return self.unreadable(ultra_png);
        defer ultra.deinit();
        const thr = gfx.readImageFile(thr_png) orelse return self.unreadable(thr_png);
        defer thr.deinit();
        const shots = [_]gfx.Rgba{ fxaa, off, low, high, ultra, thr };
        for (shots) |s| if (s.w != none.w or s.h != none.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };

        const roi = aa.Roi.of(none);
        const base = aa.Edges.find(none, roi);
        log.debug("checks3d: smaa check: {d} hard edge pixels around the block\n", .{base.n});
        if (base.n < 150) {
            self.fail("only {d} hard edge pixels in the block's region, is the block in view?", .{base.n});
            return 1;
        }
        const s_off = base.soften(off, roi);
        const s_fxaa = base.soften(fxaa, roi);
        const s_low = base.soften(low, roi);
        const s_high = base.soften(high, roi);
        const s_ultra = base.soften(ultra, roi);
        const s_thr = base.soften(thr, roi);
        log.debug("checks3d: smaa check: edge pixels with a value in between: off {d:.2}, fxaa {d:.2}, low {d:.2}, high {d:.2}, ultra {d:.2}, high at threshold 0.5 {d:.2}\n", .{ s_off, s_fxaa, s_low, s_high, s_ultra, s_thr });

        // The grille below the HUD text (its place is fixed in pixels from the middle, the window's width
        // varies), and the flagstones away from the hero.
        const grille = Region.fromMiddle(none, -600, -530, 0.125, 0.24);
        const ground = Region.fractions(none, 0.1, 0.6, 0.9, 0.95);
        const d_grille = [_]f32{ grille.detail(none), grille.detail(fxaa), grille.detail(high) };
        const d_ground = [_]f32{ ground.detail(none), ground.detail(fxaa), ground.detail(high) };
        log.debug("checks3d: smaa check: mean step between neighbours in the grille (none, fxaa, smaa high): {d:.2}, {d:.2}, {d:.2}; on the flagstones: {d:.2}, {d:.2}, {d:.2}\n", .{ d_grille[0], d_grille[1], d_grille[2], d_ground[0], d_ground[1], d_ground[2] });
        const wrong = differing(none, off);
        log.debug("checks3d: smaa check: with the pass off {d} pixels differ from the image without it\n", .{wrong});

        if (wrong != 0) self.fail("with SMAA off {d} pixels differ from the image of the graph without the pass, wanted none: the pass must copy its input", .{wrong});
        if (s_off > 0.02) self.fail("with SMAA off {d:.2} of the edge pixels have in-between values, wanted about none", .{s_off});
        const presets = [_]struct { name: []const u8, v: f32 }{ .{ .name = "low", .v = s_low }, .{ .name = "high", .v = s_high }, .{ .name = "ultra", .v = s_ultra } };
        for (presets) |p| {
            if (p.v < 0.35) self.fail("with the {s} preset only {d:.2} of the edge pixels have in-between values, wanted at least 0.35", .{ p.name, p.v });
        }
        if (s_thr > s_high - 0.2) self.fail("an edge threshold of 0.5 leaves {d:.2} of the edge pixels softened against {d:.2} at the preset's: a higher threshold must find fewer edges", .{ s_thr, s_high });
        if (differing(low, ultra) == 0) self.fail("the low and the ultra preset draw the same image", .{});
        const names = [_][]const u8{ "grille", "flagstones" };
        for ([_][3]f32{ d_grille, d_ground }, names) |d, name| {
            if (d[2] < 0.8 * d[0]) self.fail("SMAA keeps {d:.2} of the {s} contrast of the image without antialiasing, wanted at least 0.8", .{ d[2] / d[0], name });
            if (d[2] < 1.04 * d[1]) self.fail("SMAA keeps {d:.2} against FXAA's {d:.2} of the {s} detail, wanted at least 4% more", .{ d[2], d[1], name });
        }
        if (!self.failed) log.debug("checks3d: smaa check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Measure, path: []const u8) u8 {
        self.fail("cannot read {s} (a screenshot needs Metal, or a GL build; run --smaa-ref first)", .{path});
        return 1;
    }
};

/// A part of the image, in pixels.
const Region = struct {
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,

    /// Columns `dx0` to `dx1` pixels from the middle of the image, rows `y0` to `y1` as fractions of the height.
    fn fromMiddle(img: gfx.Rgba, dx0: i32, dx1: i32, y0: f32, y1: f32) Region {
        const mid: i32 = @intCast(img.w / 2);
        const h: f32 = @floatFromInt(img.h);
        return .{ .x0 = @intCast(mid + dx0), .y0 = @intFromFloat(h * y0), .x1 = @intCast(mid + dx1), .y1 = @intFromFloat(h * y1) };
    }

    fn fractions(img: gfx.Rgba, x0: f32, y0: f32, x1: f32, y1: f32) Region {
        const w: f32 = @floatFromInt(img.w);
        const h: f32 = @floatFromInt(img.h);
        return .{ .x0 = @intFromFloat(w * x0), .y0 = @intFromFloat(h * y0), .x1 = @intFromFloat(w * x1), .y1 = @intFromFloat(h * y1) };
    }

    /// The mean brightness step between a pixel and its right and lower neighbours.
    fn detail(r: Region, img: gfx.Rgba) f32 {
        var sum: f64 = 0;
        var n: usize = 0;
        var y = r.y0;
        while (y < r.y1 - 1) : (y += 1) {
            var x = r.x0;
            while (x < r.x1 - 1) : (x += 1) {
                const l = aa.luma(img, x, y);
                sum += @abs(aa.luma(img, x + 1, y) - l) + @abs(aa.luma(img, x, y + 1) - l);
                n += 1;
            }
        }
        return @floatCast(sum / @as(f64, @floatFromInt(n)));
    }
};

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < a.px.len) : (i += 4) {
        if (!std.mem.eql(u8, a.px[i..][0..4], b.px[i..][0..4])) n += 1;
    }
    return n;
}

pub const Check = struct {
    ref: bool = false,
    measure: Measure = .{},
    reference: Reference = .{},

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.ref = std.mem.eql(u8, run, "ref");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        return if (self.ref) self.reference.step(world, frames, tick_count) else self.measure.step(world, frames, tick_count);
    }
};
