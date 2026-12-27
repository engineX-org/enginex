//! Rendered check of antialiasing (`checks3d --check=aa`, needs a window and a GPU).
//! `scenes/aa.scene` hangs a lit block, turned so its edges are slanted, in front of the sky. The
//! check takes a screenshot with MSAA and FXAA off, one with 4x MSAA and one with FXAA only, then
//! looks at the pixels around the block's silhouette: without antialiasing the step from sky to
//! block happens in one pixel, with it some pixels along the edge take values in between.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;

const off_png = "zig-out/aa_off.png";
const msaa_png = "zig-out/aa_msaa.png";
const fxaa_png = "zig-out/aa_fxaa.png";

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => common.setAntialiasing(.{ .gfx = gx, .samples = 1, .fxaa = false }),
            4 => gx.requestScreenshot(off_png),
            10 => common.setAntialiasing(.{ .gfx = gx, .samples = 4, .fxaa = false }),
            14 => gx.requestScreenshot(msaa_png),
            20 => common.setAntialiasing(.{ .gfx = gx, .samples = 1, .fxaa = true }),
            24 => gx.requestScreenshot(fxaa_png),
            30 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        const msaa = gfx.readImageFile(msaa_png) orelse return self.unreadable();
        defer msaa.deinit();
        const fxaa = gfx.readImageFile(fxaa_png) orelse return self.unreadable();
        defer fxaa.deinit();
        if (off.w != msaa.w or off.h != msaa.h or off.w != fxaa.w or off.h != fxaa.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        }
        const roi = Roi.of(off);
        const base = Edges.find(off, roi);
        log.debug("checks3d: aa check: {d} hard edge pixels around the block\n", .{base.n});
        if (base.n < 150) {
            self.fail("only {d} hard edge pixels in the block's region, is the block in view?", .{base.n});
            return 1;
        }
        const reference = base.soften(off, roi);
        const m = base.soften(msaa, roi);
        const f = base.soften(fxaa, roi);
        log.debug("checks3d: aa check: edge pixels with a value in between: off {d:.2}, msaa {d:.2}, fxaa {d:.2}\n", .{ reference, m, f });
        if (reference > 0.02) self.fail("without antialiasing {d:.2} of the edge pixels have in-between values, wanted about none", .{reference});
        if (m < 0.35) self.fail("with 4x MSAA only {d:.2} of the edge pixels have in-between values, wanted at least 0.35", .{m});
        if (f < 0.35) self.fail("with FXAA only {d:.2} of the edge pixels have in-between values, wanted at least 0.35", .{f});
        if (!self.failed) log.debug("checks3d: aa check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s}, {s} and {s} (a screenshot needs Metal, or a GL build)", .{ off_png, msaa_png, fxaa_png });
        return 1;
    }
};

/// The part of the image the block is in, as fractions of the 1600 x 900 frame.
pub const Roi = struct {
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,

    pub fn of(img: gfx.Rgba) Roi {
        const w: f32 = @floatFromInt(img.w);
        const h: f32 = @floatFromInt(img.h);
        return .{
            .x0 = @intFromFloat(w * 0.28),
            .x1 = @intFromFloat(w * 0.50),
            .y0 = @intFromFloat(h * 0.005),
            .y1 = @intFromFloat(h * 0.33),
        };
    }
};

pub fn luma(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

/// The pixels of the unantialiased image where brightness jumps by more than 50 levels in one step,
/// horizontally or vertically.
pub const Edges = struct {
    n: usize,
    list: [4096]Edge,

    const Edge = struct { x: u16, y: u16, dx: u1, step: f32 };

    pub fn find(img: gfx.Rgba, r: Roi) Edges {
        var out = Edges{ .n = 0, .list = undefined };
        var y = r.y0;
        while (y < r.y1) : (y += 1) {
            var x = r.x0;
            while (x < r.x1) : (x += 1) {
                const l = luma(img, x, y);
                const dx = @abs(luma(img, x + 1, y) - l);
                const dy = @abs(luma(img, x, y + 1) - l);
                if (dx > 50 and out.n < out.list.len) {
                    out.list[out.n] = .{ .x = @intCast(x), .y = @intCast(y), .dx = 1, .step = dx };
                    out.n += 1;
                } else if (dy > 50 and out.n < out.list.len) {
                    out.list[out.n] = .{ .x = @intCast(x), .y = @intCast(y), .dx = 0, .step = dy };
                    out.n += 1;
                }
            }
        }
        return out;
    }

    /// The share of those edges that another image has softened: the largest step across the
    /// edge, looking one pixel to each side, is below 80% of the step in the unantialiased image.
    pub fn soften(edges: Edges, img: gfx.Rgba, r: Roi) f32 {
        _ = r;
        var soft: usize = 0;
        for (edges.list[0..edges.n]) |ed| {
            var biggest: f32 = 0;
            var k: i32 = -1;
            while (k <= 1) : (k += 1) {
                const x0: i32 = @as(i32, ed.x) + if (ed.dx == 1) k else 0;
                const y0: i32 = @as(i32, ed.y) + if (ed.dx == 0) k else 0;
                const x1 = x0 + @as(i32, ed.dx);
                const y1 = y0 + @as(i32, 1 - ed.dx);
                const a = luma(img, @intCast(x0), @intCast(y0));
                const b = luma(img, @intCast(x1), @intCast(y1));
                biggest = @max(biggest, @abs(a - b));
            }
            if (biggest < 0.8 * ed.step) soft += 1;
        }
        return @as(f32, @floatFromInt(soft)) / @as(f32, @floatFromInt(edges.n));
    }
};
