//! The rendered check of the built-in sprites and lights (`--check`, needs a window and a GPU). Each scene
//! file is shown for a few frames and saved as a PNG; the pictures are then measured against the art files
//! and the formulas of the lights. Colours are 0 to 255, a shot of a point is the mean of a 3 x 3 patch.
//!
//! - regions: every pixel of a sprite of the sheet is the texel of its region, flipped or not, with a
//!   pivot at the middle, at a corner and at a texel, and for the whole texture; no pixel outside a sprite is drawn,
//!   and the edge pixels of a texel (the outer ring of its 10 x 10 pixels) are the texel too. A smooth
//!   (`linear`) sprite shows no colour of the neighbouring regions, which are far from its own.
//! - regions_lit: the same sprites with the sheet's normal map under a directional light show
//!   `albedo * (ambient + max(N.L, 0))` of the texel they came from, with the normal mirrored in x and y
//!   where the sprite is flipped.
//! - lit and lit_flat: a dome under a point light shows `gray * (0.2 + (1 - d / range) * N.L)`; the sprite is
//!   brighter near the light than far from it, and the normal map changes the shading.
//! - order: where sprites overlap the highest `z` is in front, whatever the order of the file.
//! - shadow: a floor is dark behind an occluder wall and lit beside it.
//! - anim: sprites with a `SpriteAnimator2D` play a clip of 8 frames, 5 ticks each, and are shot in the middle of
//!   every frame. Each sprite has the region and flips of the frame it should show on that tick; a nearest sprite
//!   shows the texel of the frame at every pixel, edges included, and flipped by a variant of the clip or by the
//!   animator it shows the mirrored texels; a linear sprite takes no colour from the frames beside it on the
//!   sheet; from one frame to the next the pixels of the 16 x 16 texel block change as the art does and nothing
//!   around the block changes.
//! - turned_lit: sheet regions turned, flipped and drawn with a negative scale, with normal and specular maps, show
//!   `albedo * (ambient + I * (N.L + S * N.H ^ shininess))` of the texel they came from, the normal mirrored for the
//!   flip and then turned with the sprite.
//! - specular and specular_moved: three domes under a point light, one with a tinted specular map, one with none and
//!   one with a tight highlight, are measured texel by texel against the formula before and after the light moves:
//!   the highlight sits where the formula puts it, follows the light, and the dome without a map has none.
//! - overlap_lit: a sprite without maps over a dome with a normal and a specular map is lit flat with no highlight
//!   where it covers the dome, as it is beside it, and the dome beside it keeps its highlight.
//! - specular_mesh: a `Mesh2D` of the dome's quad with the same maps, upright and turned, is lit as the sprite is.
//! - anim_lit: the same animated sprites with the sheet's normal map under a directional light show
//!   `albedo * (ambient + max(N.L, 0))` of the texels and normals of their own frame, mirrored where flipped.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Scenes = @import("Scenes.zig");

const gfx = e.gfx;
const Scene = Scenes.Scene;

const dir = "zig-out/";
const art = "examples/sprite2d/assets/art/";
const per_scene = 14;
const shot_at = 8;

const order = [_]Scene{ .lit, .lit_flat, .regions, .regions_lit, .order, .shadow, .turned_lit, .specular, .specular_moved, .overlap_lit, .specular_mesh };
const anim_scenes = [_]Scene{ .anim, .anim_lit };
const anim_shots = 8;
const anim_first = 2;
const anim_every = 5;
const anim_len = anim_first + anim_every * (anim_shots - 1) + 3;

fn animPath(buf: []u8, s: Scene, i: u32) [:0]const u8 {
    return std.mem.printSentinel(buf, dir ++ "sprite2d_{s}_{d}.png", .{ @tagName(s), i }, 0) catch @panic("print buffer too small");
}

const AnimSprite = struct {
    id: u32,
    name: []const u8,
    x: f32,
    y: f32,
    linear: bool = false,
    flip_x: bool = false,
    flip_y: bool = false,
};

const unlit_anim = [_]AnimSprite{
    .{ .id = 2, .name = "nearest", .x = -480, .y = -120 },
    .{ .id = 3, .name = "linear", .x = -240, .y = -120, .linear = true },
    .{ .id = 4, .name = "variant left", .x = 0, .y = -120, .flip_x = true },
    .{ .id = 5, .name = "flipped in y", .x = 240, .y = -120, .flip_y = true },
    .{ .id = 6, .name = "double speed", .x = -480, .y = 120 },
    .{ .id = 7, .name = "plays once", .x = -240, .y = 120 },
    .{ .id = 8, .name = "linear, variant left", .x = 0, .y = 120, .linear = true, .flip_x = true },
};

const lit_anim = [_]AnimSprite{
    .{ .id = 3, .name = "plain", .x = -360, .y = 0 },
    .{ .id = 4, .name = "variant left", .x = -120, .y = 0, .flip_x = true },
    .{ .id = 5, .name = "flipped in y", .x = 120, .y = 0, .flip_y = true },
    .{ .id = 6, .name = "left and flipped in y", .x = 360, .y = 0, .flip_x = true, .flip_y = true },
};

fn animSprites(s: Scene) []const AnimSprite {
    return if (s == .anim) &unlit_anim else &lit_anim;
}

fn frameOf(s: Scene, id: u32, shot: u32) u32 {
    if (s == .anim and id == 6) return (2 * shot) % 8;
    if (s == .anim and id == 7) return 4 + @as(u32, @min(shot, 3));
    return shot;
}

fn animItem(s: Scene, sp: AnimSprite, shot: u32) Item {
    const f = frameOf(s, sp.id, shot);
    return .{ .name = sp.name, .x = sp.x, .y = sp.y, .k = 8, .rx = 16 * (f % 4), .ry = 16 * (f / 4), .rw = 16, .rh = 16, .flip_x = sp.flip_x, .flip_y = sp.flip_y };
}

fn scenePath(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "sprite2d_" ++ @tagName(t) ++ ".png",
    };
}

pub const Check = struct {
    report: Report = .{},

    fn checkAnimRegions(c: *Check, scenes: *const Scenes, s: Scene, shot: u32) void {
        for (animSprites(s)) |a| {
            const sp = scenes.spriteOf(a.id) orelse {
                c.report.region_wrong += 1;
                continue;
            };
            const it = animItem(s, a, shot);
            c.report.region_checked += 1;
            const same = sp.region.pos.x == @as(f32, @floatFromInt(it.rx)) and sp.region.pos.y == @as(f32, @floatFromInt(it.ry)) and
                sp.region.size.x == 16 and sp.region.size.y == 16 and sp.flip_x == a.flip_x and sp.flip_y == a.flip_y;
            if (!same) c.report.region_wrong += 1;
        }
    }

    /// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
    pub fn drive(c: *Check, gx: *gfx.Gfx, scenes: *Scenes, frame: u32) ?u8 {
        const n: u32 = order.len * per_scene;
        if (frame < n) {
            const k = frame / per_scene;
            const f = frame % per_scene;
            if (f == 0) scenes.setup(order[k]);
            if (f == shot_at) gx.requestScreenshot(scenePath(order[k]));
            return null;
        }
        const a = frame - n;
        if (a < anim_scenes.len * anim_len) {
            const k = a / anim_len;
            const f = a % anim_len;
            if (f == 0) scenes.setup(anim_scenes[k]);
            if (f >= anim_first and (f - anim_first) % anim_every == 0 and (f - anim_first) / anim_every < anim_shots) {
                const i = (f - anim_first) / anim_every;
                var buf: [96]u8 = undefined;
                gx.requestScreenshot(animPath(&buf, anim_scenes[k], i));
                c.checkAnimRegions(scenes, anim_scenes[k], i);
            }
            return null;
        }
        if (a < anim_scenes.len * anim_len + 4) return null;
        return c.evaluate();
    }

    fn evaluate(c: *Check) u8 {
        const r = &c.report;
        const sheet = Art.load("sheet.png") orelse return 1;
        defer sheet.deinit();
        const normals = Art.load("sheet_n.png") orelse return 1;
        defer normals.deinit();
        {
            const sheet_s = Art.load("sheet_s.png") orelse return 1;
            defer sheet_s.deinit();
            checkTurned(r, sheet, normals, sheet_s);
            const dome_n = Art.load("dome_n.png") orelse return 1;
            defer dome_n.deinit();
            checkSpecular(r, dome_n);
            checkOverlap(r, dome_n);
            checkSpecularMesh(r, dome_n);
        }
        checkRegions(r, sheet);
        checkRegionsLit(r, sheet, normals);
        checkDome(r);
        checkOrder(r, sheet);
        checkShadow(r);
        {
            const walk = Art.load("walk.png") orelse return 1;
            defer walk.deinit();
            const walk_n = Art.load("walk_n.png") orelse return 1;
            defer walk_n.deinit();
            checkAnim(r, walk);
            checkAnimLit(r, walk, walk_n);
        }
        log.result(!r.failed, "sprite2d: {s}\n", .{if (r.failed) "FAILED" else "all checks passed"});
        return if (r.failed) 1 else 0;
    }
};

const Shot = struct {
    img: gfx.Rgba,
    kx: f32,
    ky: f32,

    fn load(path: [:0]const u8) ?Shot {
        const img = gfx.readImageFile(path) orelse {
            log.err("sprite2d: FAIL cannot read {s} (a screenshot needs Metal, or a GL build)\n", .{path});
            return null;
        };
        const k = (gfx.ViewPolicy{}).fit(.{ .w = @intCast(img.w), .h = @intCast(img.h) }).scale;
        return .{ .img = img, .kx = k, .ky = k };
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
        const path = std.mem.printSentinel(&b, art ++ "{s}", .{name}, 0) catch return null;
        const img = gfx.readImageFile(path) orelse {
            log.err("sprite2d: FAIL cannot read {s}\n", .{path});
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

    fn litTexel(sheet: Art, o: struct { normals: Art, x: u32, y: u32, flip_x: bool, flip_y: bool }) [3]f32 {
        const d = sheet.texel(o.x, o.y);
        const nt = o.normals.texel(o.x, o.y);
        var n = [3]f32{ nt[0] / 255 * 2 - 1, -(nt[1] / 255 * 2 - 1), nt[2] / 255 * 2 - 1 };
        const nl = @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
        if (o.flip_x) n[0] = -n[0];
        if (o.flip_y) n[1] = -n[1];
        for (&n) |*c| c.* /= nl;
        const rot: f32 = 2.2143;
        const l = [3]f32{ @sin(rot), -@cos(rot), 1 };
        const ll = @sqrt(l[0] * l[0] + l[1] * l[1] + l[2] * l[2]);
        const facing = @max((n[0] * l[0] + n[1] * l[1] + n[2] * l[2]) / ll, 0);
        const amb: f32 = 76.0 / 255.0;
        const k = amb + facing;
        return .{ @min(d[0] * k, 255), @min(d[1] * k, 255), @min(d[2] * k, 255) };
    }

    fn texelDiffers(a: Art, o: struct { b: Art, ax: u32, ay: u32, bx: u32, by: u32 }) bool {
        const p = a.texel(o.ax, o.ay);
        const q = o.b.texel(o.bx, o.by);
        return maxDiff(.{ p[0], p[1], p[2] }, .{ q[0], q[1], q[2] }) > 2;
    }

    fn turnedTexel(sheet: Art, o: struct { normals: Art, specular: Art, it: Turned, u: u32, v: u32 }) [3]f32 {
        const sx = o.it.rx + (if (o.it.flip_x) 3 - o.u else o.u);
        const sy = o.it.ry + (if (o.it.flip_y) 3 - o.v else o.v);
        const d = sheet.texel(sx, sy);
        var n = texelNormal(o.normals.texel(sx, sy));
        if (o.it.flip_x != o.it.mirror_scale) n[0] = -n[0];
        if (o.it.flip_y) n[1] = -n[1];
        const a = std.math.degreesToRadians(o.it.rot_deg);
        const turned = [3]f32{ @cos(a) * n[0] - @sin(a) * n[1], @sin(a) * n[0] + @cos(a) * n[1], n[2] };
        var sp: Spec = .{ .shininess = turned_shininess };
        if (o.it.specular) {
            const st = o.specular.texel(sx, sy);
            sp.colour = .{ st[0] / 255, st[1] / 255, st[2] / 255 };
        }
        return shade(.{ .albedo = .{ d[0], d[1], d[2] }, .ambient_level = 76.0 / 255.0, .energy = turned_energy, .n = turned, .to_light = turned_sun, .sp = sp });
    }
};

const Report = struct {
    failed: bool = false,
    region_checked: u32 = 0,
    region_wrong: u32 = 0,

    fn near(r: *Report, what: []const u8, got: f32, want: f32, t: f32) void {
        const ok = @abs(got - want) <= t;
        log.result(ok, "sprite2d: {s} {s}: {d:.3} (wanted {d:.3} +- {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, want, t });
        if (!ok) r.failed = true;
    }

    fn range(r: *Report, what: []const u8, got: f32, lo: f32, hi: f32) void {
        const ok = got >= lo and got <= hi;
        log.result(ok, "sprite2d: {s} {s}: {d:.3} (wanted {d:.3} to {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, lo, hi });
        if (!ok) r.failed = true;
    }

    fn count(r: *Report, what: []const u8, got: u32, most: u32) void {
        const ok = got <= most;
        log.result(ok, "sprite2d: {s} {s}: {d} (wanted at most {d})\n", .{ if (ok) "ok  " else "FAIL", what, got, most });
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
    pivot: [2]f32 = .{ 0, 0 },

    fn source(it: Item, u: u32, v: u32) [2]u32 {
        return .{ it.rx + (if (it.flip_x) it.rw - 1 - u else u), it.ry + (if (it.flip_y) it.rh - 1 - v else v) };
    }

    fn left(it: Item, s: Shot) i32 {
        return s.ix(it.x - (@as(f32, @floatFromInt(it.rw)) / 2 + it.pivot[0]) * it.k);
    }

    fn top(it: Item, s: Shot) i32 {
        return s.iy(it.y - (@as(f32, @floatFromInt(it.rh)) / 2 + it.pivot[1]) * it.k);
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
    .{ .name = "a with its pivot at the top left", .x = 100, .y = 44, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .pivot = .{ -2, -2 } },
    .{ .name = "a with its pivot at the bottom right", .x = 200, .y = 100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .pivot = .{ 2, 2 } },
    .{ .name = "a with its pivot at the texel (1, 2)", .x = 300, .y = 100, .k = 8, .rx = 0, .ry = 0, .rw = 4, .rh = 4, .pivot = .{ 1, 2 } },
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
    const v = (c.sheet).litTexel(.{ .normals = c.normals, .x = x, .y = y, .flip_x = c.flip_x, .flip_y = c.flip_y });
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
        log.debug("sprite2d: regions {s}: {d} pixels, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ it.name, one.pixels, one.worst, one.worst_edge, one.off, one.ring });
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
    log.debug("sprite2d: regions {s}: region a holds {d:.0} to {d:.0} in red, neighbours 150 to 250; worst excess {d:.1}\n", .{ smooth_a.name, lo[0], hi[0], worst });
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
        log.debug("sprite2d: regions_lit {s}: {d} pixels, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ it.name, one.pixels, one.worst, one.worst_edge, one.off, one.ring });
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

fn domeWant(o: struct { off: f32, normal_mapped: bool }) f32 {
    const to = [2]f32{ lamp[0] - o.off, lamp[1] };
    const d = @sqrt(to[0] * to[0] + to[1] * to[1]);
    const atten = @max(1 - d / lamp_range, 0);
    var facing: f32 = 1;
    if (o.normal_mapped) {
        const dx = o.off / dome_radius;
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
    r.near("lit_flat: sprite near the light", flat_near, domeWant(.{ .off = near, .normal_mapped = false }), 0.03);
    r.near("lit_flat: sprite far from the light", flat_far, domeWant(.{ .off = far, .normal_mapped = false }), 0.03);
    r.range("lit_flat: near minus far", flat_near - flat_far, 0.08, 1);
    const lit_near = lit.at(near, 0)[0];
    const lit_far = lit.at(far, 0)[0];
    r.near("lit: normal mapped, the side facing the light", lit_near, domeWant(.{ .off = near, .normal_mapped = true }), 0.04);
    r.near("lit: normal mapped, the side facing away", lit_far, domeWant(.{ .off = far, .normal_mapped = true }), 0.04);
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

const AnimShots = struct {
    shots: [anim_shots]Shot = undefined,
    n: usize = 0,

    fn load(s: Scene) ?AnimShots {
        var a: AnimShots = .{};
        for (0..anim_shots) |i| {
            var buf: [96]u8 = undefined;
            a.shots[i] = Shot.load(animPath(&buf, s, @intCast(i))) orelse {
                a.deinit();
                return null;
            };
            a.n += 1;
        }
        return a;
    }

    fn deinit(a: AnimShots) void {
        for (a.shots[0..a.n]) |s| s.deinit();
    }
};

fn checkAnim(r: *Report, sheet: Art) void {
    const shots = AnimShots.load(.anim) orelse {
        r.failed = true;
        return;
    };
    defer shots.deinit();
    for (unlit_anim) |sp| {
        var all: Measure = .{};
        var outside: u32 = 0;
        var edge_outside: u32 = 0;
        for (shots.shots, 0..) |s, i| {
            const it = animItem(.anim, sp, @intCast(i));
            if (!sp.linear) {
                measureItem(&all, s, it, sheet, sheetColour, 1);
                continue;
            }
            var lo = [3]f32{ 255, 255, 255 };
            var hi = [3]f32{ 0, 0, 0 };
            for (0..16) |v| for (0..16) |u| {
                const c = sheetColour(sheet, it.rx + @as(u32, @intCast(u)), it.ry + @as(u32, @intCast(v)));
                for (0..3) |k| {
                    lo[k] = @min(lo[k], c[k]);
                    hi[k] = @max(hi[k], c[k]);
                }
            };
            const side = 16 * it.cell(s);
            const l = it.left(s);
            const t = it.top(s);
            var y: i32 = 0;
            while (y < side) : (y += 1) {
                var x: i32 = 0;
                while (x < side) : (x += 1) {
                    const p = s.px(l + x, t + y);
                    for (0..3) |k| {
                        if (@max(lo[k] - p[k], p[k] - hi[k]) > 1) {
                            outside += 1;
                            if (x == 0 or y == 0 or x == side - 1 or y == side - 1) edge_outside += 1;
                            break;
                        }
                    }
                }
            }
            var ring: u32 = 0;
            var q: i32 = -1;
            while (q <= side) : (q += 1) {
                for ([_][2]i32{ .{ q, -1 }, .{ q, side }, .{ -1, q }, .{ side, q } }) |p| {
                    if (maxDiff(s.px(l + p[0], t + p[1]), .{ 0, 0, 0 }) > 1) ring += 1;
                }
            }
            all.ring += ring;
        }
        if (sp.linear) {
            log.debug("sprite2d: anim {s}: {d} frames, pixels outside the colours of their own frame {d}, on the edge {d}, ring {d}\n", .{ sp.name, shots.n, outside, edge_outside, all.ring });
            r.count("anim: pixels of a linear sprite with a colour of another frame", outside, 0);
            r.count("anim: edge pixels of a linear sprite with a colour of another frame", edge_outside, 0);
        } else {
            log.debug("sprite2d: anim {s}: {d} pixels in 8 frames, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ sp.name, all.pixels, all.worst, all.worst_edge, all.off, all.ring });
            r.count("anim: pixels more than 1 level from the texel of their frame", all.off, 0);
        }
        r.count("anim: pixels around a sprite that are not the clear colour", all.ring, 0);
    }

    const a = unlit_anim[0];
    var block_changed: u32 = 0;
    var block_expected: u32 = 0;
    var block_pixels: u32 = 0;
    var around_changed: u32 = 0;
    for (0..anim_shots - 1) |i| {
        const s0 = shots.shots[i];
        const s1 = shots.shots[i + 1];
        const f0 = animItem(.anim, a, @intCast(i));
        const f1 = animItem(.anim, a, @intCast(i + 1));
        const c = f0.cell(s0);
        const l = f0.left(s0);
        const t = f0.top(s0);
        const side = 16 * c;
        const margin: i32 = 8;
        block_pixels += @intCast(side * side);
        var y: i32 = -margin;
        while (y < side + margin) : (y += 1) {
            var x: i32 = -margin;
            while (x < side + margin) : (x += 1) {
                const changed = maxDiff(s0.px(l + x, t + y), s1.px(l + x, t + y)) > 2;
                if (x < 0 or y < 0 or x >= side or y >= side) {
                    if (changed) around_changed += 1;
                    continue;
                }
                if (changed) block_changed += 1;
                const u: u32 = @intCast(@divFloor(x, c));
                const v: u32 = @intCast(@divFloor(y, c));
                if ((sheet).texelDiffers(.{ .b = sheet, .ax = f0.rx + u, .ay = f0.ry + v, .bx = f1.rx + u, .by = f1.ry + v })) block_expected += 1;
            }
        }
    }
    log.debug("sprite2d: anim step between frames: {d} pixels of the block changed, the art changes {d}; {d} pixels around it changed\n", .{ block_changed, block_expected, around_changed });
    r.near("anim: pixels of the 16 x 16 texel block that change from frame to frame, against the art", @floatFromInt(block_changed), @floatFromInt(block_expected), 0);
    r.range("anim: pixels of the block that change are all of its pixels", @floatFromInt(block_changed), @floatFromInt(block_pixels), @floatFromInt(block_pixels));
    r.count("anim: pixels around the block that change from frame to frame", around_changed, 0);
    r.near("anim: sprites checked for their region and flips", @floatFromInt(r.region_checked), @floatFromInt(anim_shots * (unlit_anim.len + lit_anim.len)), 0);
    r.count("anim: sprites whose region or flips are not those of their frame", r.region_wrong, 0);
}

fn checkAnimLit(r: *Report, sheet: Art, normals: Art) void {
    const shots = AnimShots.load(.anim_lit) orelse {
        r.failed = true;
        return;
    };
    defer shots.deinit();
    var all: Measure = .{};
    for (lit_anim) |sp| {
        var one: Measure = .{};
        for (shots.shots, 0..) |s, i| {
            const it = animItem(.anim_lit, sp, @intCast(i));
            measureItem(&one, s, it, LitCtx{ .sheet = sheet, .normals = normals, .flip_x = sp.flip_x, .flip_y = sp.flip_y }, litColour, 1.5);
        }
        log.debug("sprite2d: anim_lit {s}: {d} pixels in 8 frames, worst {d:.1}, worst edge {d:.1}, off {d}, ring {d}\n", .{ sp.name, one.pixels, one.worst, one.worst_edge, one.off, one.ring });
        all.off += one.off;
        all.ring += one.ring;
    }
    r.count("anim_lit: pixels more than 1.5 levels from albedo * (ambient + N.L) of their frame", all.off, 0);
    r.count("anim_lit: pixels outside a sprite that are not the clear colour", all.ring, 0);
}

const Spec = struct {
    colour: [3]f32 = .{ 0, 0, 0 },
    shininess: f32 = 1,
};

fn unit(v: [3]f32) [3]f32 {
    const l = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    return .{ v[0] / l, v[1] / l, v[2] / l };
}

fn dot3(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

/// The normal of a normal map texel, x to the right and y down the screen, as the lights read it.
fn texelNormal(nt: [4]f32) [3]f32 {
    return unit(.{ nt[0] / 255 * 2 - 1, -(nt[1] / 255 * 2 - 1), nt[2] / 255 * 2 - 1 });
}

/// What a lit texel shows: `albedo * (ambient + energy * (N.L + specular colour * (N.H) ^ shininess))`, the viewer on +z.
fn shade(o: struct { albedo: [3]f32, ambient_level: f32, energy: f32, n: [3]f32, to_light: [3]f32, sp: Spec }) [3]f32 {
    const l = unit(o.to_light);
    const h = unit(.{ l[0], l[1], l[2] + 1 });
    const facing = @max(dot3(o.n, l), 0);
    const hl = std.math.pow(f32, @max(dot3(o.n, h), 0), o.sp.shininess);
    var out: [3]f32 = undefined;
    for (0..3) |c| out[c] = @min(o.albedo[c] * (o.ambient_level + o.energy * (facing + o.sp.colour[c] * hl)), 255);
    return out;
}

const Turned = struct {
    name: []const u8,
    x: f32,
    y: f32,
    rot_deg: f32,
    rx: u32 = 0,
    ry: u32 = 0,
    flip_x: bool = false,
    flip_y: bool = false,
    mirror_scale: bool = false,
    specular: bool = true,
};

const turned_items = [_]Turned{
    .{ .name = "a", .x = -300, .y = -100, .rot_deg = 0 },
    .{ .name = "a turned 90", .x = -150, .y = -100, .rot_deg = 90 },
    .{ .name = "a turned 180", .x = 0, .y = -100, .rot_deg = 180 },
    .{ .name = "a turned 270", .x = 150, .y = -100, .rot_deg = 270 },
    .{ .name = "a flipped in x, turned 90", .x = 300, .y = -100, .rot_deg = 90, .flip_x = true },
    .{ .name = "d flipped in y, turned 30", .x = -300, .y = 100, .rot_deg = 30, .rx = 4, .ry = 4, .flip_y = true },
    .{ .name = "a flipped in both, turned 200", .x = -100, .y = 100, .rot_deg = 200, .flip_x = true, .flip_y = true },
    .{ .name = "a with a mirrored scale, turned 90", .x = 100, .y = 100, .rot_deg = 90, .mirror_scale = true },
    .{ .name = "a without a specular map, turned 60", .x = 300, .y = 100, .rot_deg = 60, .specular = false },
};

const turned_energy: f32 = 0.6;
const turned_shininess: f32 = 4;
const turned_sun = [3]f32{ 0.8, 0.6, 1 };

fn checkTurned(r: *Report, sheet: Art, normals: Art, specular: Art) void {
    const s = Shot.load(scenePath(.turned_lit)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    var all_off: u32 = 0;
    var all_texels: u32 = 0;
    var worst: f32 = 0;
    for (turned_items) |it| {
        const a = std.math.degreesToRadians(it.rot_deg);
        const k: f32 = 8;
        const kx: f32 = if (it.mirror_scale) -k else k;
        var off: u32 = 0;
        var worst_one: f32 = 0;
        for (0..4) |vi| {
            for (0..4) |ui| {
                const lx = (@as(f32, @floatFromInt(ui)) + 0.5 - 2) * kx;
                const ly = (@as(f32, @floatFromInt(vi)) + 0.5 - 2) * k;
                const wx = it.x + @cos(a) * lx - @sin(a) * ly;
                const wy = it.y + @sin(a) * lx + @cos(a) * ly;
                const want = (sheet).turnedTexel(.{ .normals = normals, .specular = specular, .it = it, .u = @intCast(ui), .v = @intCast(vi) });
                const d = maxDiff(s.px(s.ix(wx), s.iy(wy)), want);
                worst_one = @max(worst_one, d);
                if (d > 3) off += 1;
            }
        }
        log.debug("sprite2d: turned_lit {s}: worst {d:.1} levels, {d} of 16 texels off\n", .{ it.name, worst_one, off });
        all_off += off;
        all_texels += 16;
        worst = @max(worst, worst_one);
    }
    r.near("turned_lit: texels measured", @floatFromInt(all_texels), @floatFromInt(turned_items.len * 16), 0);
    r.count("turned_lit: texels more than 3 levels from albedo * (ambient + N.L + specular) with the normal flipped and turned", all_off, 0);
}

const SpecDome = struct {
    name: []const u8,
    x: f32,
    sp: Spec,
};

const spec_domes = [_]SpecDome{
    .{ .name = "tinted", .x = -300, .sp = .{ .colour = .{ 1, 128.0 / 255.0, 64.0 / 255.0 }, .shininess = 32 } },
    .{ .name = "plain", .x = 0, .sp = .{} },
    .{ .name = "tight", .x = 300, .sp = .{ .colour = .{ 1, 1, 1 }, .shininess = 128 } },
};

const dome_scale: f32 = 3;
const spec_lamps = [_][2]f32{ .{ -80, -260 }, .{ 220, 220 } };
const spec_lamp_height: f32 = 120;
const spec_lamp_range: f32 = 900;
const spec_lamp_energy: f32 = 0.8;

const DomeResult = struct { off: u32 = 0, texels: u32 = 0, worst: f32 = 0, peak: [2]f32 = .{ 0, 0 }, peak_want: [2]f32 = .{ 0, 0 }, boost: f32 = 0 };

/// Every texel of a dome of `spec_domes` in the shot of scene `which`, against the formula and the dome's own normal map.
fn measureDome(s: Shot, dome_n: Art, dome: SpecDome, light: [2]f32, r: *DomeResult) void {
    var peak: f32 = -1;
    var peak_want: f32 = -1;
    for (0..64) |ty| {
        for (0..64) |tx| {
            const nt = dome_n.texel(@intCast(tx), @intCast(ty));
            if (nt[3] < 128) continue;
            const wx = dome.x + (@as(f32, @floatFromInt(tx)) + 0.5 - 32) * dome_scale;
            const wy = (@as(f32, @floatFromInt(ty)) + 0.5 - 32) * dome_scale;
            const to = [2]f32{ light[0] - wx, light[1] - wy };
            const atten = @max(1 - @sqrt(to[0] * to[0] + to[1] * to[1]) / spec_lamp_range, 0);
            const albedo = [3]f32{ 153, 153, 153 };
            const n = texelNormal(nt);
            const want = shade(.{ .albedo = albedo, .ambient_level = 51.0 / 255.0, .energy = spec_lamp_energy * atten, .n = n, .to_light = .{ to[0], to[1], spec_lamp_height }, .sp = dome.sp });
            const plain = shade(.{ .albedo = albedo, .ambient_level = 51.0 / 255.0, .energy = spec_lamp_energy * atten, .n = n, .to_light = .{ to[0], to[1], spec_lamp_height }, .sp = .{} });
            const got = s.px(s.ix(wx), s.iy(wy));
            const d = maxDiff(got, want);
            r.texels += 1;
            r.worst = @max(r.worst, d);
            if (d > 3) r.off += 1;
            if (got[0] > peak) {
                peak = got[0];
                r.peak = .{ wx, wy };
            }
            if (want[0] > peak_want) {
                peak_want = want[0];
                r.peak_want = .{ wx, wy };
            }
            r.boost = @max(r.boost, got[0] - plain[0]);
        }
    }
}

fn checkSpecular(r: *Report, dome_n: Art) void {
    const scenes_shot = [_]Scene{ .specular, .specular_moved };
    var peaks: [2][2]f32 = undefined;
    for (scenes_shot, spec_lamps, 0..) |sc, light, i| {
        const s = Shot.load(scenePath(sc)) orelse {
            r.failed = true;
            return;
        };
        defer s.deinit();
        for (spec_domes, 0..) |dome, di| {
            var res: DomeResult = .{};
            measureDome(s, dome_n, dome, light, &res);
            log.debug("sprite2d: {s} {s}: {d} texels, worst {d:.1} levels, {d} off, brightest at ({d:.0}, {d:.0}), the formula's at ({d:.0}, {d:.0}), highlight adds {d:.1}\n", .{ @tagName(sc), dome.name, res.texels, res.worst, res.off, res.peak[0], res.peak[1], res.peak_want[0], res.peak_want[1], res.boost });
            var nm: [160]u8 = undefined;
            r.count(std.mem.print(&nm, "{s} {s}: texels more than 3 levels from the formula", .{ @tagName(sc), dome.name }) catch "dome", res.off, 0);
            if (di == 0) {
                peaks[i] = res.peak;
                r.range(std.mem.print(&nm, "{s} {s}: the highlight adds at least this to the diffuse", .{ @tagName(sc), dome.name }) catch "boost", res.boost, 25, 255);
                const dist = @sqrt((res.peak[0] - res.peak_want[0]) * (res.peak[0] - res.peak_want[0]) + (res.peak[1] - res.peak_want[1]) * (res.peak[1] - res.peak_want[1]));
                r.range(std.mem.print(&nm, "{s} {s}: distance of the brightest texel from the formula's", .{ @tagName(sc), dome.name }) catch "peak", dist, 0, 9);
            }
            if (di == 1) r.range(std.mem.print(&nm, "{s} {s}: the map-less dome shows no highlight, the most it differs from the diffuse term", .{ @tagName(sc), dome.name }) catch "plain", res.boost, -255, 3);
        }
    }
    const moved = @sqrt((peaks[1][0] - peaks[0][0]) * (peaks[1][0] - peaks[0][0]) + (peaks[1][1] - peaks[0][1]) * (peaks[1][1] - peaks[0][1]));
    r.range("specular: the highlight of the tinted dome moves with the light by", moved, 40, 400);
}

const dome_sun = [3]f32{ 0.8, 0.6, 1 };
const dome_sun_energy: f32 = 0.6;

/// The dome sprite at `centre` with scale `scale`, turned by `quarter` quarter turns: the world position of the texel.
fn domeAt(centre: [2]f32, scale: f32, quarter: u32, tx: usize, ty: usize) [2]f32 {
    const lx = (@as(f32, @floatFromInt(tx)) + 0.5 - 32) * scale;
    const ly = (@as(f32, @floatFromInt(ty)) + 0.5 - 32) * scale;
    return switch (quarter) {
        0 => .{ centre[0] + lx, centre[1] + ly },
        else => .{ centre[0] - ly, centre[1] + lx },
    };
}

fn checkOverlap(r: *Report, dome_n: Art) void {
    const s = Shot.load(scenePath(.overlap_lit)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    const centre = [2]f32{ -150, 0 };
    const flat = 128.0 * (51.0 / 255.0 + dome_sun_energy);
    const white = Spec{ .colour = .{ 1, 1, 1 }, .shininess = 8 };
    var covered: u32 = 0;
    var covered_off: u32 = 0;
    var free: u32 = 0;
    var free_off: u32 = 0;
    var boost: f32 = 0;
    for (0..64) |ty| {
        for (0..64) |tx| {
            const nt = dome_n.texel(@intCast(tx), @intCast(ty));
            if (nt[3] < 128) continue;
            const w = domeAt(centre, 4, 0, tx, ty);
            const got = s.px(s.ix(w[0]), s.iy(w[1]));
            if (@abs(w[0] + 20) < 76 and @abs(w[1]) < 76) {
                covered += 1;
                if (maxDiff(got, .{ flat, flat, flat }) > 2) covered_off += 1;
            } else if (@abs(w[0] + 20) > 84 or @abs(w[1]) > 84) {
                free += 1;
                const n = texelNormal(nt);
                const want = shade(.{ .albedo = .{ 153, 153, 153 }, .ambient_level = 51.0 / 255.0, .energy = dome_sun_energy, .n = n, .to_light = dome_sun, .sp = white });
                const plain = shade(.{ .albedo = .{ 153, 153, 153 }, .ambient_level = 51.0 / 255.0, .energy = dome_sun_energy, .n = n, .to_light = dome_sun, .sp = .{} });
                if (maxDiff(got, want) > 3) free_off += 1;
                boost = @max(boost, got[0] - plain[0]);
            }
        }
    }
    log.debug("sprite2d: overlap_lit: {d} dome texels under the square, {d} off; {d} texels outside it, {d} off; highlight adds up to {d:.1}\n", .{ covered, covered_off, free, free_off, boost });
    r.range("overlap_lit: dome texels under the square that are measured", @floatFromInt(covered), 300, 5000);
    r.count("overlap_lit: texels under the sprite without maps that are not lit flat with no highlight", covered_off, 0);
    r.count("overlap_lit: dome texels outside the square more than 3 levels from the formula", free_off, 0);
    r.range("overlap_lit: the dome itself shows a highlight, the most it adds to the diffuse", boost, 20, 255);
    const a = s.px(s.ix(-80), s.iy(0));
    const b = s.px(s.ix(30), s.iy(0));
    r.near("overlap_lit: the square over the dome, against the square beside it", a[0], b[0], 1.5);
    r.near("overlap_lit: the square beside the dome against albedo * (ambient + energy)", b[0], flat, 2);
}

fn checkSpecularMesh(r: *Report, dome_n: Art) void {
    const s = Shot.load(scenePath(.specular_mesh)) orelse {
        r.failed = true;
        return;
    };
    defer s.deinit();
    const rows = [_][2]u32{ .{ 0, 0 }, .{ 1, 1 } };
    for (rows) |row| {
        const quarter = row[0];
        const y: f32 = if (quarter == 0) -200 else 200;
        var texels: u32 = 0;
        var differ: u32 = 0;
        var boost: f32 = 0;
        for (0..64) |ty| {
            for (0..64) |tx| {
                const nt = dome_n.texel(@intCast(tx), @intCast(ty));
                if (nt[3] < 128) continue;
                const a = domeAt(.{ -250, y }, 3, quarter, tx, ty);
                const b = domeAt(.{ 250, y }, 3, quarter, tx, ty);
                const ga = s.px(s.ix(a[0]), s.iy(a[1]));
                const gb = s.px(s.ix(b[0]), s.iy(b[1]));
                texels += 1;
                if (maxDiff(ga, gb) > 1.5) differ += 1;
                const inside = tx > 0 and ty > 0 and tx < 63 and ty < 63 and dome_n.texel(@intCast(tx - 1), @intCast(ty))[3] >= 128 and dome_n.texel(@intCast(tx + 1), @intCast(ty))[3] >= 128 and dome_n.texel(@intCast(tx), @intCast(ty - 1))[3] >= 128 and dome_n.texel(@intCast(tx), @intCast(ty + 1))[3] >= 128;
                if (quarter == 0 and inside) {
                    const n = texelNormal(nt);
                    const plain = shade(.{ .albedo = .{ 153, 153, 153 }, .ambient_level = 51.0 / 255.0, .energy = dome_sun_energy, .n = n, .to_light = dome_sun, .sp = .{} });
                    boost = @max(boost, gb[0] - plain[0]);
                }
            }
        }
        const what = if (quarter == 0) "upright" else "turned 90";
        log.debug("sprite2d: specular_mesh {s}: {d} texels, {d} differ between the sprite and the mesh, highlight adds up to {d:.1}\n", .{ what, texels, differ, boost });
        var nm: [128]u8 = undefined;
        r.count(std.mem.print(&nm, "specular_mesh {s}: texels where the mesh is not lit as the sprite is", .{what}) catch "differ", differ, 0);
        if (quarter == 0) {
            r.range("specular_mesh upright: the mesh shows a highlight, the most it adds to the diffuse", boost, 20, 255);
        }
    }
}
