//! Rendered check that the sharpening of the temporal pass cannot overflow the HDR colour (`checks3d --check=taasharpen`,
//! needs a window and a GPU), on the default graph with TAA added. `scenes/taasharpen.scene` is a cube that emits 5.0
//! on a floor that emits 0.1, with no other light, so the HDR image holds exactly those two values and the rim of
//! the cube between them.
//!
//! The HDR target `hdr_taa` is read through the tonemap: the tonemap runs with a small exposure and no vignette or
//! saturation, so the cube lands in the middle of the 8 bit range, and the shot's pixels are mapped back through
//! the inverse sRGB and curve to the HDR value. A pixel at the top of the range reads as "far above the cube".
//!
//! - Bound: with the sharpen of 0.25, no pixel of the picture is above the unsharpened maximum times 1.25 (plus
//!   what one level of the 8 bit shot hides).
//! - Overflow: no pixel is at the top of the 8 bit range, where the mapping back has no value.
//! - Sharpen: the bound is not met by turning the sharpening off. Some rim pixel is above the unsharpened maximum.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;

const flat_png = "zig-out/taa_sharpen_0.png";
const sharp_png = "zig-out/taa_sharpen_25.png";

/// The tonemap's exposure for the check: the cube's 5.0 comes out about 0.85 after the curve.
const exposure: f32 = 0.12;
const sharpen: f32 = 0.25;
const cube_value: f32 = 5.0;
const floor_value: f32 = 0.1;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        // The orbit camera eases towards its place for a few seconds.
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        switch (k) {
            0 => {
                setPass(.{ .gfx = gx, .name = "taa", .on = true });
                setParam(gx, "materials/tonemap.material", "exposure", exposure);
                setParam(gx, "materials/tonemap.material", "saturation", 1);
                setParam(gx, "materials/tonemap.material", "vignette", 0);
                setParam(gx, "materials/taa.material", "sharpen", 0);
            },
            50 => gx.requestScreenshot(flat_png),
            52 => setParam(gx, "materials/taa.material", "sharpen", sharpen),
            102 => gx.requestScreenshot(sharp_png),
            106 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const flat = gfx.readImageFile(flat_png) orelse return self.unreadable();
        defer flat.deinit();
        const sharp = gfx.readImageFile(sharp_png) orelse return self.unreadable();
        defer sharp.deinit();
        if (flat.w != sharp.w or flat.h != sharp.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        }
        const a = measure(flat);
        const b = measure(sharp);
        log.debug("checks3d: taa sharpen check: sharpen 0: max {d:.2}, floor {d:.3}, {d} pixels above 1.15 times the cube; sharpen {d:.2}: max {d:.2}, {d} pixels above 1.15 times the cube, {d} at the top of the range\n", .{ a.max, a.floor, a.above, sharpen, b.max, b.above, b.clipped });
        if (a.above > 0 or a.clipped > 0) self.fail("the picture without sharpening has values above the cube ({d} pixels, max {d:.2})", .{ a.above, a.max });
        if (@abs(a.max - cube_value) > 0.15 * cube_value) self.fail("the cube reads {d:.2} in the HDR target, wanted about {d:.1}: the shot or the tonemap setup is off", .{ a.max, cube_value });
        if (@abs(a.floor - floor_value) > 0.05) self.fail("the floor reads {d:.3}, wanted about {d:.1}", .{ a.floor, floor_value });
        const bound = a.max * (1 + sharpen) * 1.04;
        if (b.max > bound) self.fail("sharpening put a pixel at {d:.2}, above the bound {d:.2} (the unsharpened maximum {d:.2} times {d:.2})", .{ b.max, bound, a.max, 1 + sharpen });
        if (b.clipped > 0) self.fail("{d} pixels are at the top of the range with sharpening: an overflow", .{b.clipped});
        if (b.max < a.max * 1.02) self.fail("sharpening changed nothing at the rim (max {d:.2} against {d:.2}): is the pass on?", .{ b.max, a.max });
        if (!self.failed) log.debug("checks3d: taa sharpen check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

const Stats = struct {
    /// The largest HDR value of the picture (the green channel).
    max: f32 = 0,
    /// The mean of a patch of the floor.
    floor: f32 = 0,
    /// Pixels above 1.15 times the cube's value.
    above: u32 = 0,
    /// Pixels at 255, where the mapping back has no value.
    clipped: u32 = 0,
};

fn measure(img: gfx.Rgba) Stats {
    var s = Stats{};
    // The cube and its rim, without the HUD text.
    const x0 = img.w * 3 / 10;
    const x1 = img.w * 7 / 10;
    const y0 = img.h * 15 / 100;
    const y1 = img.h * 75 / 100;
    var y: usize = y0;
    while (y < y1) : (y += 1) {
        var x: usize = x0;
        while (x < x1) : (x += 1) {
            const level = img.px[(y * img.w + x) * 4 + 1];
            const v = hdrOf(level);
            if (level >= 254) s.clipped += 1;
            s.max = @max(s.max, v);
            if (v > 1.15 * cube_value) s.above += 1;
        }
    }
    // The floor: a patch of 8 x 8 pixels to the right of the cube.
    var sum: f32 = 0;
    var n: f32 = 0;
    y = img.h * 6 / 10;
    while (y < img.h * 6 / 10 + 8) : (y += 1) {
        var x: usize = img.w * 85 / 100;
        while (x < img.w * 85 / 100 + 8) : (x += 1) {
            sum += hdrOf(img.px[(y * img.w + x) * 4 + 1]);
            n += 1;
        }
    }
    s.floor = sum / n;
    return s;
}

/// The HDR value a shot level stands for: the sRGB transfer function and the tonemap's curve undone.
fn hdrOf(level: u8) f32 {
    const c: f32 = @as(f32, @floatFromInt(level)) / 255.0;
    const lin: f32 = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    // y = x (2.51 x + 0.03) / (x (2.43 x + 0.59) + 0.14), solved for x.
    const qa = 2.51 - 2.43 * lin;
    const qb = 0.03 - 0.59 * lin;
    const qc = -0.14 * lin;
    const x = (-qb + @sqrt(@max(qb * qb - 4 * qa * qc, 0))) / (2 * qa);
    return x / exposure;
}

fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, o.name)) _ = h.setEnabled(.{ .pass = i, .on = o.on });
    }
}

fn setParam(gx: *gfx.Gfx, material: []const u8, field: []const u8, v: f32) void {
    const h = gx.graphHost() orelse return;
    _ = h.setMaterialParam(.{ .material = material, .field = field, .vals = &.{v} });
}
