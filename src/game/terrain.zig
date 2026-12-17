//! Draws rock masses as inked, slightly irregular shapes with a lit top rim (terrain.gd).
const std = @import("std");
const e = @import("engine");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const Region = level.Region;
const alloc = e.fileio.alloc;

const T = level.T;
const INK = Color.hex("121118");

const Palette = struct { fill: Color, inner: Color, rim: Color, tuft: Color };
fn palette(r: Region) Palette {
    return switch (r) {
        .outpost => .{ .fill = Color.hex("3a404d"), .inner = Color.hex("2a2f3a"), .rim = Color.hex("9aa3b3"), .tuft = Color.hex("5d6a5f") },
        .mine => .{ .fill = Color.hex("2e333f"), .inner = Color.hex("1f232c"), .rim = Color.hex("7d8899"), .tuft = Color.hex("3f5a63") },
        .plank => .{ .fill = Color.hex("5a4b3e"), .inner = Color.hex("463a30"), .rim = Color.hex("9b8670"), .tuft = Color.transparent },
        .timber => .{ .fill = Color.hex("7a6450"), .inner = Color.hex("6a5644"), .rim = Color.hex("b39a7c"), .tuft = Color.transparent },
        .beam => .{ .fill = Color.hex("4a5468"), .inner = Color.hex("39414f"), .rim = Color.hex("aab4c6"), .tuft = Color.transparent },
    };
}

const Drip = struct { base: Vec2, length: f32, w: f32 };
pub const Shape = struct {
    r: Rect,
    region: Region,
    pal: Palette,
    poly: []Vec2,
    tufts: []Vec2,
    drips: []Drip,
};

/// A rock, plank, beam or timber of the scene: its rectangle in tiles and its look. They come in the
/// order of the scene file, and the random shapes are drawn in that order.
pub const Spec = struct { r: Rect, region: Region };

pub const Terrain = struct {
    shapes: std.ArrayList(Shape) = .empty,

    pub fn setup(specs: []const Spec) Terrain {
        var t = Terrain{};
        var rng = m.Rng.init(7);
        for (specs) |s| {
            const r = level.rpx(s.r);
            const built = s.region == .plank or s.region == .beam or s.region == .timber;
            const poly = if (built) roughPoly(r, 0, &rng) else organicPoly(r, 5.0, &rng);
            t.shapes.append(alloc, .{
                .r = r,
                .region = s.region,
                .pal = palette(s.region),
                .poly = poly,
                .tufts = tufts(r, &rng, s.region),
                .drips = drips(r, poly, &rng, s.region),
            }) catch @panic("oom");
        }
        return t;
    }

    fn roughPoly(r: Rect, amt: f32, rng: *m.Rng) []Vec2 {
        var pts: std.ArrayList(Vec2) = .empty;
        const step: f32 = 22.0;
        const corners = [4]Vec2{ r.pos, v2(r.end().x, r.pos.y), r.end(), v2(r.pos.x, r.end().y) };
        for (0..4) |i| {
            const a = corners[i];
            const b = corners[(i + 1) % 4];
            const n: usize = @max(1, @as(usize, @intFromFloat(a.dist(b) / step)));
            const inward = b.sub(a).normalized().orthogonal();
            for (0..n) |k| {
                const p = a.lerp(b, @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n)));
                var j: f32 = if (k == 0) 0 else rng.range(0, amt);
                if (i == 0) j *= 0.25;
                pts.append(alloc, p.sub(inward.scale(j))) catch @panic("oom");
            }
        }
        return pts.items;
    }

    fn organicPoly(r: Rect, amt: f32, rng: *m.Rng) []Vec2 {
        var pts: std.ArrayList(Vec2) = .empty;
        const c = @min(16.0, @min(r.size.x, r.size.y) * 0.3);
        const step: f32 = 26.0;
        const ap = struct {
            fn f(list: *std.ArrayList(Vec2), p: Vec2) void {
                list.append(alloc, p) catch @panic("oom");
            }
        }.f;
        var x = r.pos.x + c;
        while (x < r.end().x - c) : (x += step) ap(&pts, v2(x, r.pos.y));
        ap(&pts, v2(r.end().x - c, r.pos.y));
        var y = r.pos.y + c;
        while (y < r.end().y - c) : (y += step) ap(&pts, v2(r.end().x - rng.range(0, amt * 1.6), y));
        ap(&pts, v2(r.end().x - c * 0.4, r.end().y - c * 0.4));
        x = r.end().x - c;
        while (x > r.pos.x + c) : (x -= step) ap(&pts, v2(x, r.end().y - rng.range(0, amt * 1.6)));
        ap(&pts, v2(r.pos.x + c * 0.4, r.end().y - c * 0.4));
        y = r.end().y - c;
        while (y > r.pos.y + c) : (y -= step) ap(&pts, v2(r.pos.x + rng.range(0, amt * 1.6), y));
        ap(&pts, v2(r.pos.x + c * 0.3, r.pos.y + c * 0.3));
        return pts.items;
    }

    fn tufts(r: Rect, rng: *m.Rng, region: Region) []Vec2 {
        var out: std.ArrayList(Vec2) = .empty;
        if (region == .plank or region == .beam or r.size.x < 60) return out.items;
        var x = r.pos.x + rng.range(10, 40);
        while (x < r.end().x - 10) {
            out.append(alloc, v2(x, r.pos.y)) catch @panic("oom");
            x += rng.range(40, 140);
        }
        return out.items;
    }

    /// y of the polygon's lower outline at x. The outline wanders up to 8 px above the
    /// rectangle's bottom, so drips placed on the rectangle would hang in mid-air.
    fn bottomEdgeY(r: Rect, poly: []const Vec2, x: f32) f32 {
        var best: ?f32 = null;
        for (0..poly.len) |i| {
            const a = poly[i];
            const b = poly[(i + 1) % poly.len];
            if (a.y <= r.center().y or b.y <= r.center().y) continue;
            const lo = @min(a.x, b.x);
            const hi = @max(a.x, b.x);
            if (x < lo or x > hi or hi - lo < 0.001) continue;
            const y = m.lerp(a.y, b.y, (x - a.x) / (b.x - a.x));
            best = if (best) |bb| @min(bb, y) else y;
        }
        return best orelse r.end().y;
    }

    fn drips(r: Rect, poly: []const Vec2, rng: *m.Rng, region: Region) []Drip {
        var out: std.ArrayList(Drip) = .empty;
        if (region != .mine or r.size.x < 60) return out.items;
        var x = r.pos.x + rng.range(10, 40);
        while (x < r.end().x - 20) {
            const len = rng.range(14, 46);
            const w = rng.range(8, 16);
            // Start the drip just inside the rock so its wide end is covered by the outline.
            const top = @min(bottomEdgeY(r, poly, x - w * 0.5), bottomEdgeY(r, poly, x + w * 0.5));
            out.append(alloc, .{ .base = v2(x, top), .length = len + (r.end().y - top), .w = w }) catch @panic("oom");
            x += rng.range(50, 160);
        }
        return out.items;
    }

    fn drawBuilt(cv: *gfx.Canvas, region: Region, r: Rect) void {
        const wood = Color.rgb(0.92, 0.92, 0.96);
        switch (region) {
            .plank => {
                const w = gfx.texture("art/v3/walkway.png");
                cv.texRect(w, Rect.r(r.pos.x - 4, r.pos.y - 6, r.size.x + 8, w.h), true, wood, false);
                // Rope hangers up into the dark.
                const rope = gfx.texture("art/v3/rope.png");
                for ([2]f32{ r.pos.x + 12, r.end().x - 12 }) |x| {
                    const saved = cv.xf;
                    cv.xf = saved.mul(gfx.Xform.make(v2(x, r.pos.y), -m.PI * 0.5, Vec2.one));
                    cv.texRect(rope, Rect.r(0, -rope.h * 0.5, 320, rope.h), true, wood, false);
                    cv.xf = saved;
                }
            },
            .beam => {
                const g = gfx.texture("art/v3/girder.png");
                cv.texRect(g, Rect.r(r.pos.x, r.pos.y - 6, r.size.x, g.h), true, Color.white, false);
            },
            .timber => {
                if (r.size.x <= 3.2 * T and r.size.y <= 2.0 * T and r.pos.y < 20.0 * T) {
                    const cr = gfx.texture("art/props/outpost/crates.png");
                    cv.texRect(cr, Rect.r(r.pos.x - 4, r.pos.y - 8, r.size.x + 8, r.size.y + 12), false, Color.white, false);
                    return;
                }
                const post = gfx.texture("art/v3/post.png");
                if (r.size.y > r.size.x * 1.5) {
                    cv.texRect(post, Rect.r(r.center().x - post.w * 0.5, r.pos.y, post.w, r.size.y), true, wood, false);
                    return;
                }
                var x = r.pos.x + 8;
                while (x < r.end().x) {
                    cv.texRect(post, Rect.r(x - post.w * 0.5, r.pos.y + 20, post.w, r.size.y - 20), true, wood, false);
                    x += @max(60.0, (r.size.x - 16.0) / @max(1.0, @floor(r.size.x / 80.0)));
                }
                const w2 = gfx.texture("art/v3/walkway.png");
                cv.texRect(w2, Rect.r(r.pos.x - 4, r.pos.y - 6, r.size.x + 8, w2.h), true, wood, false);
            },
            else => {},
        }
    }

    /// `rects` are in pixels.
    pub fn drawBackdrops(cv: *gfx.Canvas, rects: []const Rect) void {
        for (rects) |b| cv.rect(b, Color.hex("16181f"));
    }

    /// One rock mass, plank, beam or timber.
    pub fn drawShape(cv: *gfx.Canvas, s: *const Shape) void {
        const fade_top = Color.rgba(0.035, 0.04, 0.055, 0.0);
        const fade_bot = Color.rgba(0.035, 0.04, 0.055, 0.62);
        {
            const r = s.r;
            const pal = s.pal;
            const built = s.region == .plank or s.region == .beam or s.region == .timber;
            if (built) {
                drawBuilt(cv, s.region, r);
                return;
            }
            const tex = gfx.texture(if (s.region == .outpost) "art/rock_outpost.png" else "art/rock_mine.png");
            const tint = if (s.region == .outpost) Color.rgb(0.82, 0.85, 0.92) else Color.rgb(0.78, 0.82, 0.9);
            cv.polygon(s.poly, tint, tex, 1.0 / 512.0);
            // Fade into darkness away from the lit top edge: masses read as foreground rock.
            const fade_h = @min(r.size.y - 18.0, 190.0);
            if (fade_h > 20.0 and r.size.y > 3.2 * T) {
                cv.gradientRect(Rect.r(r.pos.x + 4, r.pos.y + 18, r.size.x - 8, fade_h), fade_top, fade_bot);
                if (r.size.y - 18.0 > fade_h) {
                    cv.rect(Rect.r(r.pos.x + 4, r.pos.y + 18 + fade_h, r.size.x - 8, r.size.y - 22 - fade_h), fade_bot);
                }
            }
            cv.rect(Rect.r(r.pos.x + 2, r.pos.y + 2, r.size.x - 4, 12), Color.rgba(1, 1, 1, 0.07));
            if (r.size.y > 10.0 * T) {
                // Tall cliff faces: catch light on the exposed sides so they read as rock.
                for ([2]u1{ 0, 1 }) |side| {
                    const x = if (side == 0) r.pos.x + 3 else r.end().x - 3;
                    const dir: f32 = if (side == 0) 1 else -1;
                    for (0..5) |k| {
                        const kf: f32 = @floatFromInt(k);
                        cv.line(v2(x + dir * kf * 7, r.pos.y + 20), v2(x + dir * kf * 7, r.end().y - 4), pal.rim.withAlpha(0.16 - kf * 0.03), 7);
                    }
                }
            }
            var closed: std.ArrayList(Vec2) = .empty;
            defer closed.deinit(alloc);
            closed.appendSlice(alloc, s.poly) catch {};
            closed.append(alloc, s.poly[0]) catch {};
            cv.polyline(closed.items, INK, 3.5);
            if (r.size.x >= 90.0) {
                // Decorated lip: worn stone rim with tufts poking above the walk line.
                const et = gfx.texture(if (s.region == .outpost) "art/v3/lip_outpost.png" else "art/v3/lip_mine.png");
                const lip = if (s.region == .outpost) Color.rgb(0.9, 0.92, 0.98) else Color.rgb(0.72, 0.78, 0.9);
                cv.texRect(et, Rect.r(r.pos.x - 4, r.pos.y - 12, r.size.x + 8, et.h), true, lip, false);
                if (s.region == .mine and r.end().y <= 28.0 and r.pos.y < 30.0) {
                    // Godot compares pixel coordinates with tile numbers here, so this never fires.
                    const eb = gfx.texture("art/fg/edge_bottom.png");
                    cv.texRect(eb, Rect.r(r.pos.x - 6, r.end().y - 22, r.size.x + 12, eb.h), true, lip, false);
                }
            } else {
                cv.line(r.pos.add(v2(2, 3)), v2(r.end().x - 2, r.pos.y + 3), pal.rim, 3);
            }
            for (s.drips) |d| {
                const tri = [3]Vec2{ d.base.add(v2(-d.w * 0.5, -2)), d.base.add(v2(d.w * 0.5, -2)), d.base.add(v2(0, d.length)) };
                cv.tri(null, false, tri, .{ .{}, .{}, .{} }, .{ pal.fill, pal.fill, pal.fill });
                cv.polyline(&.{ tri[0], tri[2], tri[1] }, INK, 2.5);
            }
        }
    }

    pub fn drawHazard(cv: *gfx.Canvas, hr: Rect) void {
        {
            var x = hr.pos.x + 6;
            while (x < hr.end().x - 6) : (x += 20) {
                const tip = v2(x + 8, hr.pos.y - 10);
                const tri = [3]Vec2{ v2(x, hr.end().y), tip, v2(x + 18, hr.end().y) };
                const col = Color.hex("6fd8ee");
                cv.tri(null, false, tri, .{ .{}, .{}, .{} }, .{ col, col, col });
                cv.polyline(&tri, INK, 2);
            }
        }
    }
};
