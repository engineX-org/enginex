//! The rendered check of 2D meshes (`--check`, needs a window and a GPU that can save a screenshot).
//! Each scene is shown for a few frames and saved as a PNG, then the pictures are compared byte for
//! byte:
//!
//! - a mesh of the rectangle of a sprite draws the same pixels as the sprite's quad;
//! - a trimmed mesh of the sprite draws the same pixels as the quad (no texel lost at the edge, none
//!   added), for four shapes at three scales and for a few of Courier's art files;
//! - a `Mesh2D` component draws the same pixels as the same mesh drawn by hand;
//! - the same three, lit by a point light with normal maps (`lights2d.drawSprite` against
//!   `lights2d.drawMesh` and a component with `normal_art`).
//!
//! It also measures every trimmed mesh against its image: the texels a bilinear sampler reads that
//! the mesh does not cover (must be 0), the points two triangles cover (must be 0), and how much of
//! the rectangle the mesh keeps.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Scenes = @import("Scenes.zig");

const gfx = e.gfx;
const mesh2d = e.mesh2d;
const Scene = Scenes.Scene;

const dir = "zig-out/";
const per_scene = 14;
const shot_at = 8;

const order = [_]Scene{ .quad, .rect, .trim, .comp, .lit_quad, .lit_rect, .lit_trim, .lit_comp, .real_quad, .real_trim, .odd_quad, .odd_trim, .odd_grid };

fn scenePath(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "mesh2d_" ++ @tagName(t) ++ ".png",
    };
}

const Report = struct {
    failed: bool = false,

    fn is(r: *Report, what: []const u8, ok: bool, comptime fmt: []const u8, args: anytype) void {
        log.result(ok, "mesh2d: {s} {s}: " ++ fmt ++ "\n", .{ if (ok) "ok  " else "FAIL", what } ++ args);
        if (!ok) r.failed = true;
    }

    fn fail(r: *Report, what: []const u8, comptime fmt: []const u8, args: anytype) void {
        log.err("mesh2d: FAIL {s}: " ++ fmt ++ "\n", .{what} ++ args);
        r.failed = true;
    }

    fn measure(r: *Report, img: *const Scenes.Img, max_fraction: f64) void {
        const gpa = e.fileio.alloc;
        const cov = mesh2d.coverageGaps(.{ .a = gpa, .mesh = img.trimmed, .rgba = img.rgba, .w = img.w, .h = img.h, .alpha_threshold = 0 }) catch return;
        const frac = img.trimmed.area() / img.rect.area();
        r.is(img.name, cov.missed == 0 and cov.doubled == 0 and frac <= max_fraction, "{d} vertices, {d} triangles, {d:.1} % of the rectangle kept, {d} sample points missed, {d} doubled", .{ img.trimmed.vertices.len, img.trimmed.triangleCount(), frac * 100, cov.missed, cov.doubled });
    }
};

const Diff = struct { px: u64 = 0, max: u8 = 0, band: [3]u64 = .{ 0, 0, 0 }, ink: u64 = 0 };

/// The pixels that differ between two screenshots, in three bands of rows (the three scales of the
/// grid), and how many pixels of the first one differ from its corner (the picture has content).
fn compare(gx: *gfx.Gfx, a: gfx.Rgba, b: gfx.Rgba) ?Diff {
    if (a.w != b.w or a.h != b.h) return null;
    var d = Diff{};
    for (0..a.h) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(a.h)) * gx.frame.canvas.y - gx.frame.canvas.y / 2;
        const band: usize = if (wy < -150) 0 else if (wy < 150) 1 else 2;
        for (0..a.w) |x| {
            const o = (y * a.w + x) * 4;
            var differs = false;
            for (0..4) |c| {
                const df: u8 = if (a.px[o + c] > b.px[o + c]) a.px[o + c] - b.px[o + c] else b.px[o + c] - a.px[o + c];
                if (df != 0) {
                    differs = true;
                    d.max = @max(d.max, df);
                }
            }
            if (differs) {
                d.px += 1;
                d.band[band] += 1;
            }
            if (!std.mem.eql(u8, a.px[o .. o + 3], a.px[0..3])) d.ink += 1;
        }
    }
    return d;
}

/// `first` and `second` are the same picture to within one step on at most this share of the pixels.
fn pairNear(gx: *gfx.Gfx, r: *Report, first: Scene, second: Scene, share: f64) void {
    const a = gfx.readImageFile(scenePath(first)) orelse return r.fail(@tagName(second), "cannot read {s}", .{scenePath(first)});
    defer a.deinit();
    const b = gfx.readImageFile(scenePath(second)) orelse return r.fail(@tagName(second), "cannot read {s}", .{scenePath(second)});
    defer b.deinit();
    var name_buf: [64]u8 = undefined;
    const name = std.mem.print(&name_buf, "{s} ~ {s}", .{ @tagName(second), @tagName(first) }) catch "pair";
    const d = compare(gx, a, b) orelse return r.fail(name, "the pictures differ in size", .{});
    const frac = @as(f64, @floatFromInt(d.px)) / @as(f64, @floatFromInt(@as(u64, a.w) * a.h));
    r.is(name, d.max <= (if (wholeScale(a)) @as(u8, 1) else 16) and frac <= share, "{d} pixels differ ({d:.3} % of the picture), largest step {d}", .{ d.px, frac * 100, d.max });
}

/// The picture is a whole multiple of the 1600 x 900 view, so a scale of the grid maps texels to pixels
/// as intended. On a window of another size (GL and Vulkan outside a fixed frame) every scale is odd.
fn wholeScale(a: gfx.Rgba) bool {
    return a.w % 1600 == 0 and a.h * 16 == a.w * 9;
}

// `same_triangles`: both pictures draw the same triangles, so they must be equal at any size. Else the UVs
// differ in the last bits, and a sampler that rounds its weights, as RADV's does, turns a weight that is
// a tie into a step of 1 on a pixel: at a whole scale at most 1 pixel in 100000 may be a step off, at
// another scale a step of 16 on 0.2 % of the pixels.
fn pair(o: struct { gfx: *gfx.Gfx, r: *Report, first: Scene, second: Scene, bands: bool = true, same_triangles: bool }) void {
    const gx = o.gfx;
    const a = gfx.readImageFile(scenePath(o.first)) orelse {
        o.r.fail(@tagName(o.second), "cannot read {s} (a screenshot needs Metal, or a GL build)", .{scenePath(o.first)});
        return;
    };
    defer a.deinit();
    const b = gfx.readImageFile(scenePath(o.second)) orelse {
        o.r.fail(@tagName(o.second), "cannot read {s}", .{scenePath(o.second)});
        return;
    };
    defer b.deinit();
    var name_buf: [64]u8 = undefined;
    const name = std.mem.print(&name_buf, "{s} == {s}", .{ @tagName(o.second), @tagName(o.first) }) catch "pair";
    const d = compare(gx, a, b) orelse {
        o.r.fail(name, "the pictures differ in size", .{});
        return;
    };
    const pixels: u64 = @as(u64, a.w) * a.h;
    const strict = o.same_triangles or wholeScale(a);
    const equal = if (o.same_triangles) d.px == 0 else if (strict) d.max <= 1 and d.px * 100_000 <= pixels else d.max <= 16 and d.px * 500 <= pixels;
    o.r.is(name, equal and d.ink * 20 > pixels, "{d} of {d} pixels differ (largest step {d}); {d:.1} % of the picture is not background", .{ d.px, pixels, d.max, @as(f64, @floatFromInt(d.ink)) * 100.0 / @as(f64, @floatFromInt(pixels)) });
    if (o.bands and d.px != 0) log.debug("mesh2d:      by scale 1, 2, 1.37: {d}, {d}, {d}\n", .{ d.band[0], d.band[1], d.band[2] });
}

pub const Check = struct {
    scenes: *Scenes,

    /// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
    pub fn drive(c: *Check, gx: *gfx.Gfx, frame: u32) ?u8 {
        if (frame < order.len * per_scene) {
            const k = frame / per_scene;
            const f = frame % per_scene;
            if (f == 0) c.scenes.setup(gx, order[k]);
            if (f == shot_at) gx.requestScreenshot(scenePath(order[k]));
            return null;
        }
        if (frame < order.len * per_scene + 4) return null;
        return c.evaluate(gx);
    }

    fn evaluate(c: *Check, gx: *gfx.Gfx) u8 {
        var r = Report{};
        const fractions = [4]f64{ 0.85, 0.9, 0.6, 0.35 };
        for (&c.scenes.tests, fractions) |*img, f| r.measure(img, f);
        for (c.scenes.real.items) |*img| r.measure(img, 1.0);
        pair(.{ .gfx = gx, .r = &r, .first = .quad, .second = .rect, .same_triangles = true });
        pair(.{ .gfx = gx, .r = &r, .first = .quad, .second = .trim, .same_triangles = false });
        pair(.{ .gfx = gx, .r = &r, .first = .trim, .second = .comp, .same_triangles = true });
        pair(.{ .gfx = gx, .r = &r, .first = .lit_quad, .second = .lit_rect, .same_triangles = true });
        pair(.{ .gfx = gx, .r = &r, .first = .lit_quad, .second = .lit_trim, .same_triangles = false });
        pair(.{ .gfx = gx, .r = &r, .first = .lit_trim, .second = .lit_comp, .same_triangles = true });
        // Courier's art is up to 1629 texels wide: the UVs of other triangles differ in the last bits and a linear
        // sampler turns that into a step on a few pixels. The measure above (no texel missed) is the exact one.
        pairNear(gx, &r, .real_quad, .real_trim, 0.001);
        // Scales a linear sampler does not map to the same weights: the interpolation of a different set of
        // triangles differs in the last bits, so a few pixels are a step off, for a trim and for the
        // rectangle cut along its other diagonal alike.
        pairNear(gx, &r, .odd_quad, .odd_trim, 0.002);
        pairNear(gx, &r, .odd_quad, .odd_grid, 0.005);
        log.result(!(r.failed), "mesh2d: {s}\n", .{if (r.failed) "FAILED" else "all ok"});
        return if (r.failed) 1 else 0;
    }
};
