//! The rendered check of "Add to graph" for FXAA and SMAA on a graph whose last pass is a present
//! pass with several inputs (`--aa-add-check`, needs a window and a GPU that can save a screenshot).
//! The graph is `mesh2d.zon`: its `final` pass is the composite of albedo, lit and light images with
//! the HUD layer, like the last pass of Courier's graph.
//!
//! - Adding both effects with `Gfx.addToGraph` switches FXAA on; with the antialiasing set to none the
//!   picture is the same bytes: the old present pass now draws into an `rgba8` target and the off passes copy it.
//! - The scene is three turned rectangles with hard edges, drawn into the world layer so the
//!   composite carries them to the antialiasing pass. With FXAA on and with SMAA on, at least 0.5 of
//!   the pixels of those edges change, and turning them off brings back the first bytes.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const gfx = e.gfx;

const dir = "zig-out/";
const before_png = dir ++ "mesh2d_aa_before.png";
const added_png = dir ++ "mesh2d_aa_added.png";
const fxaa_png = dir ++ "mesh2d_aa_fxaa.png";
const smaa_png = dir ++ "mesh2d_aa_smaa.png";
const off_png = dir ++ "mesh2d_aa_off.png";

fn differing(a: gfx.Rgba, b: gfx.Rgba) struct { n: usize, max: u8 } {
    var n: usize = 0;
    var max: u8 = 0;
    var i: usize = 0;
    while (i < a.px.len) : (i += 4) {
        var differs = false;
        for (0..4) |c| {
            const x = a.px[i + c];
            const y = b.px[i + c];
            const d = if (x > y) x - y else y - x;
            if (d != 0) differs = true;
            max = @max(max, d);
        }
        if (differs) n += 1;
    }
    return .{ .n = n, .max = max };
}

const min_share: f32 = 0.5;

const EdgeShare = struct {
    edges: usize = 0,
    changed: usize = 0,

    fn share(e_: EdgeShare) f32 {
        return if (e_.edges == 0) 0 else @as(f32, @floatFromInt(e_.changed)) / @as(f32, @floatFromInt(e_.edges));
    }
};

fn luma(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

fn samePixel(a: gfx.Rgba, b: gfx.Rgba, x: usize, y: usize) bool {
    const o = (y * a.w + x) * 4;
    return std.mem.eql(u8, a.px[o .. o + 4], b.px[o .. o + 4]);
}

fn edgeShare(base: gfx.Rgba, img: gfx.Rgba) EdgeShare {
    var out = EdgeShare{};
    for (0..base.h - 1) |y| {
        for (0..base.w - 1) |x| {
            const l = luma(base, x, y);
            const dx = @abs(luma(base, x + 1, y) - l) > 40;
            const dy = @abs(luma(base, x, y + 1) - l) > 40;
            if (!dx and !dy) continue;
            out.edges += 1;
            if (!samePixel(base, img, x, y) or (dx and !samePixel(base, img, x + 1, y)) or (dy and !samePixel(base, img, x, y + 1))) out.changed += 1;
        }
    }
    return out;
}

pub const Check = struct {
    failed: bool = false,

    /// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
    pub fn drive(c: *Check, gx: *gfx.Gfx, frame: u32) ?u8 {
        switch (frame) {
            8 => gx.requestScreenshot(before_png),
            12 => c.add(gx),
            20 => gx.requestScreenshot(added_png),
            24 => c.set(gx, .fxaa),
            32 => gx.requestScreenshot(fxaa_png),
            36 => c.set(gx, .{ .smaa = .high }),
            44 => gx.requestScreenshot(smaa_png),
            48 => c.set(gx, .none),
            56 => gx.requestScreenshot(off_png),
            62 => return c.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(c: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("mesh2d: aa-add FAIL " ++ fmt ++ "\n", args);
        c.failed = true;
    }

    fn add(c: *Check, gx: *gfx.Gfx) void {
        for ([_]gfx.QualityFeature{ .fxaa, .smaa }) |f| gx.addToGraph(f) catch |err| {
            const why = if (gx.graphHost()) |h| h.diag.message() else "";
            return c.fail("addToGraph(.{s}): {s}: {s}", .{ @tagName(f), @errorName(err), why });
        };
        if (gx.antialiasing() != .fxaa) c.fail("addToGraph(.fxaa) did not switch FXAA on", .{});
        c.set(gx, .none);
    }

    fn set(c: *Check, gx: *gfx.Gfx, mode: gfx.Antialiasing) void {
        gx.setAntialiasing(mode) catch |err| c.fail("setAntialiasing: {s}", .{@errorName(err)});
    }

    fn read(c: *Check, path: [:0]const u8) ?gfx.Rgba {
        return gfx.readImageFile(path) orelse {
            c.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
            return null;
        };
    }

    fn evaluate(c: *Check) u8 {
        const before = c.read(before_png) orelse return 1;
        defer before.deinit();
        const added = c.read(added_png) orelse return 1;
        defer added.deinit();
        const fxaa = c.read(fxaa_png) orelse return 1;
        defer fxaa.deinit();
        const smaa = c.read(smaa_png) orelse return 1;
        defer smaa.deinit();
        const off = c.read(off_png) orelse return 1;
        defer off.deinit();
        for ([_]gfx.Rgba{ added, fxaa, smaa, off }) |s| if (s.w != before.w or s.h != before.h) {
            c.fail("the shots differ in size", .{});
            return 1;
        };
        const a = differing(before, added);
        const o = differing(before, off);
        const f = edgeShare(before, fxaa);
        const s = edgeShare(before, smaa);
        log.debug("mesh2d: aa-add {d} hard edge pixels; pixels that differ from the first shot: after adding {d} (largest step {d}), both off again {d}; edge pixels changed with FXAA on {d} ({d:.2}), with SMAA on {d} ({d:.2})\n", .{ f.edges, a.n, a.max, o.n, f.changed, f.share(), s.changed, s.share() });
        if (a.n != 0) c.fail("adding the passes changed {d} pixels, wanted none", .{a.n});
        if (f.edges < 2000) c.fail("only {d} hard edge pixels in the first shot, wanted at least 2000", .{f.edges});
        if (f.share() < min_share) c.fail("FXAA on changed {d:.2} of the edge pixels, wanted at least {d:.2}", .{ f.share(), min_share });
        if (s.share() < min_share) c.fail("SMAA on changed {d:.2} of the edge pixels, wanted at least {d:.2}", .{ s.share(), min_share });
        if (o.n != 0) c.fail("switching both off again left {d} pixels different from the first shot, wanted none", .{o.n});
        log.result(!(c.failed), "mesh2d: aa-add {s}\n", .{if (c.failed) "FAILED" else "all ok"});
        return if (c.failed) 1 else 0;
    }
};
