//! The rendered check of the built-in sprites and lights (`--check`, needs a window and a GPU). Each scene
//! file is shown for a few frames and saved as a PNG; the pictures are then measured against the art files
//! and the formulas of the lights. Colours are 0 to 255, a shot of a point is the mean of a 3 x 3 patch.
//!
//! - regions: every pixel of a sprite of the sheet is the texel of its region, flipped or not, with a
//!   pivot at the middle and at a corner and for the whole texture; no pixel outside a sprite is drawn,
//!   and the edge pixels of a texel (the outer ring of its 10 x 10 pixels) are the texel too. A smooth
//!   (`linear`) sprite shows no colour of the neighbouring regions, which are far from its own.
//! - regions_lit: the same sprites with the sheet's normal map under a directional light show
//!   `albedo * (ambient + max(N.L, 0))` of the texel they came from, with the normal mirrored in x and y
//!   where the sprite is flipped.
//! - lit and lit_flat: a dome under a point light shows `gray * (0.2 + (1 - d / range) * N.L)`; the sprite is
//!   brighter near the light than far from it, and the normal map changes the shading.
//! - order: where sprites overlap the highest `z` is in front, whatever the order of the file.
//! - shadow: a floor is dark behind an occluder wall and lit beside it.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");

const gfx = e.gfx;
const Scene = scenes.Scene;

const dir = "zig-out/";
const art = "examples/sprite2d/assets/art/";
const per_scene = 14;
const shot_at = 8;

const order = [_]Scene{ .lit, .lit_flat, .regions, .regions_lit, .order, .shadow };

fn scenePath(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "sprite2d_" ++ @tagName(t) ++ ".png",
    };
}

/// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
pub fn drive(frame: u32) ?u8 {
    const n: u32 = order.len * per_scene;
    if (frame < n) {
        const k = frame / per_scene;
        const f = frame % per_scene;
        if (f == 0) scenes.setup(order[k]);
        if (f == shot_at) gfx.requestScreenshot(scenePath(order[k]));
        return null;
    }
    if (frame < n + 4) return null;
    return evaluate();
}

const Shot = struct {
    img: gfx.Rgba,
    kx: f32,
    ky: f32,

    fn load(path: [:0]const u8) ?Shot {
        const img = gfx.readImageFile(path) orelse {
            std.debug.print("sprite2d: FAIL cannot read {s} (a screenshot needs Metal, or a GL build)\n", .{path});
            return null;
        };
        return .{ .img = img, .kx = @as(f32, @floatFromInt(img.w)) / gfx.view_w, .ky = @as(f32, @floatFromInt(img.h)) / gfx.view_h };
    }

    fn deinit(s: Shot) void {
        s.img.deinit();
    }

    fn px(s: Shot, x: i32, y: i32) [3]f32 {
        const cx = std.math.clamp(x, 0, @as(i32, @intCast(s.img.w)) - 1);
        const cy = std.math.clamp(y, 0, @as(i32, @intCast(s.img.h)) - 1);
        const o = (@as(usize, @intCast(cy)) * s.img.w + @as(usize, @intCast(cx))) * 4;
        return .{ @floatFromInt(s.img.px[o]), @floatFromInt(s.img.px[o + 1]), @floatFromInt(s.img.px[o + 2]) };
    }

    fn ix(s: Shot, wx: f32) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(s.img.w)) * 0.5 + wx * s.kx));
    }

    fn iy(s: Shot, wy: f32) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(s.img.h)) * 0.5 + wy * s.ky));
    }

    fn at(s: Shot, wx: f32, wy: f32) [3]f32 {
        var sum = [3]f32{ 0, 0, 0 };
        const cx = s.ix(wx);
        const cy = s.iy(wy);
        var dy: i32 = -1;
        while (dy <= 1) : (dy += 1) {
            var dx: i32 = -1;
            while (dx <= 1) : (dx += 1) {
                const p = s.px(cx + dx, cy + dy);
                for (0..3) |c| sum[c] += p[c] / 255.0 / 9.0;
            }
        }
        return sum;
    }
};

const Art = struct {
    img: gfx.Rgba,

    fn load(name: []const u8) ?Art {
        var b: [160]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&b, art ++ "{s}", .{name}, 0) catch return null;
        const img = gfx.readImageFile(path) orelse {
            std.debug.print("sprite2d: FAIL cannot read {s}\n", .{path});
            return null;
        };
        return .{ .img = img };
    }

    fn deinit(a: Art) void {
        a.img.deinit();
    }

    fn texel(a: Art, x: u32, y: u32) [4]f32 {
        const o = (@as(usize, y) * a.img.w + x) * 4;
        return .{ @floatFromInt(a.img.px[o]), @floatFromInt(a.img.px[o + 1]), @floatFromInt(a.img.px[o + 2]), @floatFromInt(a.img.px[o + 3]) };
    }
};

const Report = struct {
    failed: bool = false,

    fn near(r: *Report, what: []const u8, got: f32, want: f32, t: f32) void {
        const ok = @abs(got - want) <= t;
        std.debug.print("sprite2d: {s} {s}: {d:.3} (wanted {d:.3} +- {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, want, t });
        if (!ok) r.failed = true;
    }

    fn range(r: *Report, what: []const u8, got: f32, lo: f32, hi: f32) void {
        const ok = got >= lo and got <= hi;
        std.debug.print("sprite2d: {s} {s}: {d:.3} (wanted {d:.3} to {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, lo, hi });
        if (!ok) r.failed = true;
    }

    fn count(r: *Report, what: []const u8, got: u32, most: u32) void {
        const ok = got <= most;
        std.debug.print("sprite2d: {s} {s}: {d} (wanted at most {d})\n", .{ if (ok) "ok  " else "FAIL", what, got, most });
        if (!ok) r.failed = true;
    }
};

const Item = struct {
    name: []const u8,
    x: f32,
    y: f32,
    k: f32,
    rx: u32,
    ry: u32,
    rw: u32,
    rh: u32,
    flip_x: bool = false,
    flip_y: bool = false,
    pivot: [2]f32 = .{ 0.5, 0.5 },

    fn source(it: Item, u: u32, v: u32) [2]u32 {
        return .{ it.rx + (if (it.flip_x) it.rw - 1 - u else u), it.ry + (if (it.flip_y) it.rh - 1 - v else v) };
    }

    fn left(it: Item, s: Shot) i32 {
        return s.ix(it.x - it.pivot[0] * @as(f32, @floatFromInt(it.rw)) * it.k);
    }

    fn top(it: Item, s: Shot) i32 {
        return s.iy(it.y - it.pivot[1] * @as(f32, @floatFromInt(it.rh)) * it.k);
    }

    fn cell(it: Item, s: Shot) i32 {
        return @intFromFloat(@round(it.k * s.kx));
    }
};

const unlit_items = [_]Item{
    .{ .name = "a", .x = -300, .y = -100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4 },
    .{ .name = "a flipped in x", .x = -200, .y = -100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_x = true },
    .{ .name = "a flipped in y", .x = -100, .y = -100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_y = true },
    .{ .name = "a flipped in both", .x = 0, .y = -100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_x = true, .flip_y = true },
    .{ .name = "b", .x = 100, .y = -100, .k = 8, .rx = 4, .ry = 0, .rw = 4, .rh = 4 },
    .{ .name = "c flipped in x", .x = 200, .y = -100, .k = 8, .rx = 0, .ry = 4, .rw = 4, .rh = 4, .flip_x = true },
    .{ .name = "d flipped in y", .x = 300, .y = -100, .k = 8, .rx = 4, .ry = 4, .rw = 4, .rh = 4, .flip_y = true },
    .{ .name = "whole texture", .x = -200, .y = 60, .k = 4, .rx = 0, .ry = 0, .rw = 8, .rh = 8 },
    .{ .name = "a with its pivot at the top left", .x = 100, .y = 44, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .pivot = .{ 0, 0 } },
    .{ .name = "a with its pivot at the bottom right", .x = 200, .y = 100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .pivot = .{ 1, 1 } },
};

const smooth_a: Item = .{ .name = "a smooth", .x = -300, .y = 60, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4 };

const lit_items = [_]Item{
    .{ .name = "a", .x = -300, .y = 0, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4 },
    .{ .name = "a flipped in x", .x = -200, .y = 0, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_x = true },
    .{ .name = "a flipped in y", .x = -100, .y = 0, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_y = true },
    .{ .name = "a flipped in both", .x = 0, .y = 0, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .flip_x = true, .flip_y = true },
    .{ .name = "d flipped in y", .x = 100, .y = 0, .k = 8, .rx = 4, .ry = 4, .rw = 4, .rh = 4, .flip_y = true },
    .{ .name = "b", .x = 200, .y = 0, .k = 8, .rx = 4, .ry = 0, .rw = 4, .rh = 4 },
    .{ .name = "c flipped in x", .x = 300, .y = 0, .k = 8, .rx = 0, .ry = 4, .rw = 4, .rh = 4, .flip_x = true },
};

fn litTexel(sheet: Art, normals: Art, x: u32, y: u32, flip_x: bool, flip_y: bool) [3]f32 {
    const d = sheet.texel(x, y);
    const nt = normals.texel(x, y);
    var n = [3]f32{ nt[0] / 255 * 2 - 1, -(nt[1] / 255 * 2 - 1), nt[2] / 255 * 2 - 1 };
    const nl = @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    if (flip_x) n[0] = -n[0];
    if (flip_y) n[1] = -n[1];
    for (&n) |*c| c.* /= nl;
    const rot: f32 = 2.2143;
    const l = [3]f32{ @sin(rot), -@cos(rot), 1 };
    const ll = @sqrt(l[0] * l[0] + l[1] * l[1] + l[2] * l[2]);
    const facing = @max((n[0] * l[0] + n[1] * l[1] + n[2] * l[2]) / ll, 0);
    const amb: f32 = 76.0 / 255.0;
    const k = amb + facing;
    return .{ @min(d[0] * k, 255), @min(d[1] * k, 255), @min(d[2] * k, 255) };
}

const Measure = struct {
    worst: f32 = 0,
    worst_edge: f32 = 0,
    off: u32 = 0,
    pixels: u32 = 0,
    ring: u32 = 0,
};

fn maxDiff(a: [3]f32, b: [3]f32) f32 {
    return @max(@abs(a[0] - b[0]), @max(@abs(a[1] - b[1]), @abs(a[2] - b[2])));
}

fn measureItem(m: *Measure, s: Shot, it: Item, ctx: anytype, comptime want: fn (@TypeOf(ctx), x: u32, y: u32) [3]f32, tol: f32) void {
    const l = it.left(s);
    const t = it.top(s);
    const c = it.cell(s);
    const w: i32 = @intCast(it.rw);
    const h: i32 = @intCast(it.rh);
    var y: i32 = 0;
    while (y < h * c) : (y += 1) {
        var x: i32 = 0;
        while (x < w * c) : (x += 1) {
            const src = it.source(@intCast(@divFloor(x, c)), @intCast(@divFloor(y, c)));
            const d = maxDiff(s.px(l + x, t + y), want(ctx, src[0], src[1]));
            const edge = @mod(x, c) == 0 or @mod(x, c) == c - 1 or @mod(y, c) == 0 or @mod(y, c) == c - 1;
            m.pixels += 1;
            m.worst = @max(m.worst, d);
            if (edge) m.worst_edge = @max(m.worst_edge, d);
            if (d > tol) m.off += 1;
        }
    }
    var k: i32 = -1;
    while (k <= w * c) : (k += 1) {
        for ([_][2]i32{ .{ k, -1 }, .{ k, h * c } }) |p| if (maxDiff(s.px(l + p[0], t + p[1]), .{ 0, 0, 0 }) > 1) {
            m.ring += 1;
        };
    }
    k = 0;
    while (k < h * c) : (k += 1) {
        for ([_][2]i32{ .{ -1, k }, .{ w * c, k } }) |p| if (maxDiff(s.px(l + p[0], t + p[1]), .{ 0, 0, 0 }) > 1) {
            m.ring += 1;
        };
    }
}

fn sheetColour(a: Art, x: u32, y: u32) [3]f32 {
    const t = a.texel(x, y);
    return .{ t[0], t[1], t[2] };
}

const LitCtx = struct { sheet: Art, normals: Art, flip_x: bool, flip_y: bool };

fn litColour(c: LitCtx, x: u32, y: u32) [3]f32 {
    const v = litTexel(c.sheet, c.normals, x, y, c.flip_x, c.flip_y);
    return .{ v[0], v[1], v[2] };
}

fn checkRegions(r: *Report, sheet: Art) void {
    const s = Shot.load(scenePath(.regions)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    var all: Measure = .{};
    for (unlit_items) |it| {
        var one: Measure = .{};
        measureItem(&one, s, it, sheet, sheetColour, 1);
        std.debug.print("sprite2d: regions {s}: {d} pixels, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ it.name, one.pixels, one.worst, one.worst_edge, one.off, one.ring });
        all.pixels += one.pixels;
        all.worst = @max(all.worst, one.worst);
        all.worst_edge = @max(all.worst_edge, one.worst_edge);
        all.off += one.off;
        all.ring += one.ring;
    }
    r.count("regions: pixels more than 1 level from their texel", all.off, 0);
    r.count("regions: pixels outside a sprite that are not the clear colour", all.ring, 0);

    var lo = [3]f32{ 255, 255, 255 };
    var hi = [3]f32{ 0, 0, 0 };
    for (0..4) |y| for (0..4) |x| {
        const c = sheetColour(sheet, @intCast(x), @intCast(y));
        for (0..3) |k| {
            lo[k] = @min(lo[k], c[k]);
            hi[k] = @max(hi[k], c[k]);
        }
    };
    const l = smooth_a.left(s);
    const t = smooth_a.top(s);
    const side: i32 = 40;
    var outside: u32 = 0;
    var edge_outside: u32 = 0;
    var worst: f32 = 0;
    var y: i32 = 0;
    while (y < side) : (y += 1) {
        var x: i32 = 0;
        while (x < side) : (x += 1) {
            const p = s.px(l + x, t + y);
            const edge = x == 0 or y == 0 or x == side - 1 or y == side - 1;
            for (0..3) |k| {
                const over = @max(lo[k] - p[k], p[k] - hi[k]);
                if (over > 1) {
                    outside += 1;
                    if (edge) edge_outside += 1;
                    worst = @max(worst, over);
                    break;
                }
            }
        }
    }
    std.debug.print("sprite2d: regions {s}: region a holds {d:.0} to {d:.0} in red, neighbours 150 to 250; worst excess {d:.1}\n", .{ smooth_a.name, lo[0], hi[0], worst });
    r.count("regions: pixels of the smooth sprite with a colour of another region", outside, 0);
    r.count("regions: edge pixels of the smooth sprite with a colour of another region", edge_outside, 0);
}

fn checkRegionsLit(r: *Report, sheet: Art, normals: Art) void {
    const s = Shot.load(scenePath(.regions_lit)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    var all: Measure = .{};
    for (lit_items) |it| {
        var one: Measure = .{};
        measureItem(&one, s, it, LitCtx{ .sheet = sheet, .normals = normals, .flip_x = it.flip_x, .flip_y = it.flip_y }, litColour, 1.5);
        std.debug.print("sprite2d: regions_lit {s}: {d} pixels, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ it.name, one.pixels, one.worst, one.worst_edge, one.off, one.ring });
        all.pixels += one.pixels;
        all.worst = @max(all.worst, one.worst);
        all.worst_edge = @max(all.worst_edge, one.worst_edge);
        all.off += one.off;
        all.ring += one.ring;
    }
    r.count("regions_lit: pixels more than 1.5 levels from albedo * (ambient + N.L) of their texel", all.off, 0);
    r.count("regions_lit: pixels outside a sprite that are not the clear colour", all.ring, 0);
}

const lamp = [2]f32{ 300, -60 };
const lamp_height: f32 = 150;
const lamp_range: f32 = 800;
const gray: f32 = 153.0 / 255.0;
const ambient: f32 = 51.0 / 255.0;
const dome_radius: f32 = 128;

fn domeWant(off: f32, normal_mapped: bool) f32 {
    const to = [2]f32{ lamp[0] - off, lamp[1] };
    const d = @sqrt(to[0] * to[0] + to[1] * to[1]);
    const atten = @max(1 - d / lamp_range, 0);
    var facing: f32 = 1;
    if (normal_mapped) {
        const dx = off / dome_radius;
        const n = [3]f32{ dx, 0, @sqrt(1 - dx * dx) };
        const ll = @sqrt(to[0] * to[0] + to[1] * to[1] + lamp_height * lamp_height);
        facing = @max((n[0] * to[0] + n[1] * to[1] + n[2] * lamp_height) / ll, 0);
    }
    return gray * (ambient + atten * facing);
}

fn checkDome(r: *Report) void {
    const flat = Shot.load(scenePath(.lit_flat)) orelse {
        r.failed = true;
        return;
    };
    defer flat.deinit();
    const lit = Shot.load(scenePath(.lit)) orelse {
        r.failed = true;
        return;
    };
    defer lit.deinit();
    const near = 80;
    const far = -80;
    const flat_near = flat.at(near, 0)[0];
    const flat_far = flat.at(far, 0)[0];
    r.near("lit_flat: sprite near the light", flat_near, domeWant(near, false), 0.03);
    r.near("lit_flat: sprite far from the light", flat_far, domeWant(far, false), 0.03);
    r.range("lit_flat: near minus far", flat_near - flat_far, 0.08, 1);
    const lit_near = lit.at(near, 0)[0];
    const lit_far = lit.at(far, 0)[0];
    r.near("lit: normal mapped, the side facing the light", lit_near, domeWant(near, true), 0.04);
    r.near("lit: normal mapped, the side facing away", lit_far, domeWant(far, true), 0.04);
    r.range("lit: normal map changes the side facing away, flat minus mapped", flat_far - lit_far, 0.15, 1);
    r.range("lit: facing side minus away side", lit_near - lit_far, 0.25, 1);
    r.near("lit: a pixel of the sprite's transparent corner is not drawn", lit.at(-125, -125)[0], 0, 0.01);
}

fn checkOrder(r: *Report, sheet: Art) void {
    const s = Shot.load(scenePath(.order)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    const Probe = struct { what: []const u8, x: f32, y: f32, texel: [2]u32 };
    const probes = [_]Probe{
        .{ .what = "order: front (z 5) over middle (z 1)", .x = -4, .y = -4, .texel = .{ 3, 3 } },
        .{ .what = "order: middle (z 1) over back (z -3)", .x = 4, .y = 4, .texel = .{ 6, 2 } },
        .{ .what = "order: back alone", .x = 24, .y = 24, .texel = .{ 7, 7 } },
    };
    for (probes) |p| {
        const want = sheetColour(sheet, p.texel[0], p.texel[1]);
        const got = s.px(s.ix(p.x), s.iy(p.y));
        r.near(p.what, maxDiff(got, want), 0, 1);
    }
}

fn checkShadow(r: *Report) void {
    const s = Shot.load(scenePath(.shadow)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    const floor: f32 = 128.0 / 255.0;
    r.near("shadow: floor behind the wall is the ambient light only", s.at(150, 100)[0], floor * ambient, 0.03);
    const d: f32 = @sqrt(@as(f32, 150 * 150 + 300 * 300));
    r.near("shadow: floor beside the wall is lit", s.at(-150, 100)[0], floor * (ambient + 1 - d / 1000), 0.03);
}

fn evaluate() u8 {
    var r: Report = .{};
    const sheet = Art.load("sheet.png") orelse return 1;
    defer sheet.deinit();
    const normals = Art.load("sheet_n.png") orelse return 1;
    defer normals.deinit();
    checkRegions(&r, sheet);
    checkRegionsLit(&r, sheet, normals);
    checkDome(&r);
    checkOrder(&r, sheet);
    checkShadow(&r);
    std.debug.print("sprite2d: {s}\n", .{if (r.failed) "FAILED" else "all checks passed"});
    return if (r.failed) 1 else 0;
}
