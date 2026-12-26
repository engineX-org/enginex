//! Draws rock masses as inked, slightly irregular shapes with a lit top rim.
//!
//! What a rock, plank, beam or timber looks like is data: a `Terrain` component names a style file
//! (`styles/rock_outpost.style`), and the palette, the textures and the shape parameters come from it.
const e = @import("enginex");
const std = @import("std");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const level = @import("level.zig");
const alloc = e.fileio.alloc;

const tile = level.tile;

/// What gets drawn: an organic rock mass, or one of the built things.
pub const Kind = enum { rock, plank, beam, timber };
/// Which set of near-lens silhouettes the foreground puts along the floor (foreground.zig).
pub const Lens = enum { none, outpost, mine };

/// The look of a terrain piece, read from a `.style` file. A field left out of the file is the
/// default below, which draws nothing in particular: every style file says what it needs.
pub const Style = struct {
    kind: Kind = .rock,
    fill: Color = Color.hex("808080"),
    inner: Color = Color.hex("808080"),
    rim: Color = Color.hex("808080"),
    tuft: Color = Color.transparent,
    ink: Color = Color.hex("121118"),
    /// Rock mass texture and its tint.
    rock: []const u8 = "",
    rock_tint: Color = Color.white,
    /// Worn lip along the top of a wide rock, and its tint.
    lip: []const u8 = "",
    lip_tint: Color = Color.white,
    /// Lip along the bottom of a rock that hangs from the top of the level.
    edge: []const u8 = "",
    /// How far the outline wanders from the rectangle, in pixels (rock only).
    roughness: f32 = 0,
    /// The dark that tall masses fade into, and how far down it takes to get there.
    shade: Color = Color.transparent,
    shade_height: f32 = 190.0,
    tufts: bool = false,
    drips: bool = false,
    lens: Lens = .none,
    /// Built things: tint of the wood, and the textures of walkway, rope, girder, post and crates.
    wood: Color = Color.white,
    walkway: []const u8 = "",
    rope: []const u8 = "",
    girder: []const u8 = "",
    post: []const u8 = "",
    crates: []const u8 = "",

    /// The inspector shows a field only for the kinds that use it (`.when`, see `scene.Hint`).
    pub const scene_hints = .{
        .rock = .{ .asset = .texture, .when = .{ .kind = .{.rock} } },
        .rock_tint = .{ .when = .{ .kind = .{.rock} } },
        .lip = .{ .asset = .texture, .when = .{ .kind = .{.rock} } },
        .lip_tint = .{ .when = .{ .kind = .{.rock} } },
        .edge = .{ .asset = .texture, .when = .{ .kind = .{.rock} } },
        .roughness = .{ .min = 0, .max = 20, .step = 0.1, .when = .{ .kind = .{.rock} } },
        .shade = .{ .when = .{ .kind = .{.rock} } },
        .shade_height = .{ .min = 0, .max = 600, .step = 1, .when = .{ .kind = .{.rock} } },
        .drips = .{ .when = .{ .kind = .{.rock} } },
        .lens = .{ .when = .{ .kind = .{.rock} } },
        .wood = .{ .when = .{ .kind = .{ .plank, .beam, .timber } } },
        .walkway = .{ .asset = .texture, .when = .{ .kind = .{ .plank, .timber } } },
        .rope = .{ .asset = .texture, .when = .{ .kind = .{.plank} } },
        .girder = .{ .asset = .texture, .when = .{ .kind = .{.beam} } },
        .post = .{ .asset = .texture, .when = .{ .kind = .{.timber} } },
        .crates = .{ .asset = .texture, .when = .{ .kind = .{.timber} } },
    };

    pub fn built(st: *const Style) bool {
        return st.kind != .rock;
    }
};

/// The styles read so far. They stay in memory for the whole run, which is how the editor keeps an
/// unsaved edit through a rebuild of the scene.
var style_store: ?e.scene.Store(Style) = null;

pub fn styles() *e.scene.Store(Style) {
    if (style_store == null) style_store = e.scene.Store(Style).init(alloc, e.scene.Source.none);
    return &style_store.?;
}

/// Where style files are read from (the scene's source).
pub fn useSource(src: e.scene.Source) void {
    styles().source = src;
}

/// The style at `path`; stops with the message when the file is missing or wrong, like a scene.
pub fn style(path: []const u8) *const Style {
    var diag: e.scene.Diag = .{};
    return styles().get(path, &diag) catch |err|
        std.debug.panic("cannot load style {s}: {s}\n{s}", .{ path, @errorName(err), diag.message() });
}

const Drip = struct { base: Vec2, length: f32, w: f32 };
pub const Shape = struct {
    r: Rect,
    style: *const Style,
    poly: []Vec2,
    tufts: []Vec2,
    drips: []Drip,
};

/// A rock, plank, beam or timber of the scene: its rectangle in tiles and its look. They come in the
/// order of the scene file, and the random shapes are drawn in that order.
pub const Spec = struct { r: Rect, style: *const Style };

pub const Terrain = struct {
    shapes: std.ArrayList(Shape) = .empty,

    pub fn setup(specs: []const Spec) Terrain {
        var t = Terrain{};
        var rng = m.Rng.init(7);
        for (specs) |s| {
            const r = level.rpx(s.r);
            const poly = if (s.style.built()) roughPoly(r, 0, &rng) else organicPoly(r, s.style.roughness, &rng);
            t.shapes.append(alloc, .{
                .r = r,
                .style = s.style,
                .poly = poly,
                .tufts = tufts(r, &rng, s.style),
                .drips = drips(r, poly, &rng, s.style),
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

    fn tufts(r: Rect, rng: *m.Rng, st: *const Style) []Vec2 {
        var out: std.ArrayList(Vec2) = .empty;
        if (!st.tufts or r.size.x < 60) return out.items;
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

    fn drips(r: Rect, poly: []const Vec2, rng: *m.Rng, st: *const Style) []Drip {
        var out: std.ArrayList(Drip) = .empty;
        if (!st.drips or r.size.x < 60) return out.items;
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

    fn drawBuilt(cv: *gfx.Canvas, st: *const Style, r: Rect) void {
        const wood = st.wood;
        switch (st.kind) {
            .plank => {
                const w = gfx.texture(st.walkway);
                cv.texRect(.{ .tex = w, .r = Rect.r(r.pos.x - 4, r.pos.y - 6, r.size.x + 8, w.h), .tile = true, .col = wood, .flip_h = false });
                // Rope hangers up into the dark.
                const rope = gfx.texture(st.rope);
                for ([2]f32{ r.pos.x + 12, r.end().x - 12 }) |x| {
                    const saved = cv.xf;
                    cv.xf = saved.mul(gfx.Xform.make(v2(x, r.pos.y), -m.pi * 0.5, Vec2.one));
                    cv.texRect(.{ .tex = rope, .r = Rect.r(0, -rope.h * 0.5, 320, rope.h), .tile = true, .col = wood, .flip_h = false });
                    cv.xf = saved;
                }
            },
            .beam => {
                const g = gfx.texture(st.girder);
                cv.texRect(.{ .tex = g, .r = Rect.r(r.pos.x, r.pos.y - 6, r.size.x, g.h), .tile = true, .col = wood, .flip_h = false });
            },
            .timber => {
                if (r.size.x <= 3.2 * tile and r.size.y <= 2.0 * tile and r.pos.y < 20.0 * tile) {
                    const cr = gfx.texture(st.crates);
                    cv.texRect(.{ .tex = cr, .r = Rect.r(r.pos.x - 4, r.pos.y - 8, r.size.x + 8, r.size.y + 12), .tile = false, .col = Color.white, .flip_h = false });
                    return;
                }
                const post = gfx.texture(st.post);
                if (r.size.y > r.size.x * 1.5) {
                    cv.texRect(.{ .tex = post, .r = Rect.r(r.center().x - post.w * 0.5, r.pos.y, post.w, r.size.y), .tile = true, .col = wood, .flip_h = false });
                    return;
                }
                var x = r.pos.x + 8;
                while (x < r.end().x) {
                    cv.texRect(.{ .tex = post, .r = Rect.r(x - post.w * 0.5, r.pos.y + 20, post.w, r.size.y - 20), .tile = true, .col = wood, .flip_h = false });
                    x += @max(60.0, (r.size.x - 16.0) / @max(1.0, @floor(r.size.x / 80.0)));
                }
                const w2 = gfx.texture(st.walkway);
                cv.texRect(.{ .tex = w2, .r = Rect.r(r.pos.x - 4, r.pos.y - 6, r.size.x + 8, w2.h), .tile = true, .col = wood, .flip_h = false });
            },
            .rock => {},
        }
    }

    /// `rects` are in pixels.
    pub fn drawBackdrops(cv: *gfx.Canvas, rects: []const Rect) void {
        for (rects) |b| cv.rect(b, Color.hex("16181f"));
    }

    /// One rock mass, plank, beam or timber.
    pub fn drawShape(cv: *gfx.Canvas, s: *const Shape) void {
        const st = s.style;
        const fade_top = st.shade.withAlpha(0.0);
        const fade_bot = st.shade;
        {
            const r = s.r;
            if (st.built()) {
                drawBuilt(cv, st, r);
                return;
            }
            const tex = gfx.texture(st.rock);
            cv.polygon(s.poly, st.rock_tint, tex, 1.0 / 512.0);
            // Fade into darkness away from the lit top edge: masses read as foreground rock.
            const fade_h = @min(r.size.y - 18.0, st.shade_height);
            if (fade_h > 20.0 and r.size.y > 3.2 * tile) {
                cv.gradientRect(Rect.r(r.pos.x + 4, r.pos.y + 18, r.size.x - 8, fade_h), fade_top, fade_bot);
                if (r.size.y - 18.0 > fade_h) {
                    cv.rect(Rect.r(r.pos.x + 4, r.pos.y + 18 + fade_h, r.size.x - 8, r.size.y - 22 - fade_h), fade_bot);
                }
            }
            cv.rect(Rect.r(r.pos.x + 2, r.pos.y + 2, r.size.x - 4, 12), Color.rgba(1, 1, 1, 0.07));
            if (r.size.y > 10.0 * tile) {
                // Tall cliff faces: catch light on the exposed sides so they read as rock.
                for ([2]u1{ 0, 1 }) |side| {
                    const x = if (side == 0) r.pos.x + 3 else r.end().x - 3;
                    const dir: f32 = if (side == 0) 1 else -1;
                    for (0..5) |k| {
                        const kf: f32 = @floatFromInt(k);
                        cv.line(v2(x + dir * kf * 7, r.pos.y + 20), v2(x + dir * kf * 7, r.end().y - 4), st.rim.withAlpha(0.16 - kf * 0.03), 7);
                    }
                }
            }
            var closed: std.ArrayList(Vec2) = .empty;
            defer closed.deinit(alloc);
            closed.appendSlice(alloc, s.poly) catch @panic("oom");
            closed.append(alloc, s.poly[0]) catch @panic("oom");
            cv.polyline(closed.items, st.ink, 3.5);
            if (r.size.x >= 90.0) {
                // Decorated lip: worn stone rim with tufts poking above the walk line.
                const et = gfx.texture(st.lip);
                cv.texRect(.{ .tex = et, .r = Rect.r(r.pos.x - 4, r.pos.y - 12, r.size.x + 8, et.h), .tile = true, .col = st.lip_tint, .flip_h = false });
                if (st.edge.len > 0 and r.end().y <= 28.0 and r.pos.y < 30.0) {
                    // This compares pixel coordinates with tile numbers, so it never holds.
                    const eb = gfx.texture(st.edge);
                    cv.texRect(.{ .tex = eb, .r = Rect.r(r.pos.x - 6, r.end().y - 22, r.size.x + 12, eb.h), .tile = true, .col = st.lip_tint, .flip_h = false });
                }
            } else {
                cv.line(r.pos.add(v2(2, 3)), v2(r.end().x - 2, r.pos.y + 3), st.rim, 3);
            }
            for (s.drips) |d| {
                const tri = [3]Vec2{ d.base.add(v2(-d.w * 0.5, -2)), d.base.add(v2(d.w * 0.5, -2)), d.base.add(v2(0, d.length)) };
                cv.tri(.{ .tex = null, .repeat = false, .p = tri, .uv = .{ .{}, .{}, .{} }, .col = .{ st.fill, st.fill, st.fill } });
                cv.polyline(&.{ tri[0], tri[2], tri[1] }, st.ink, 2.5);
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
                cv.tri(.{ .tex = null, .repeat = false, .p = tri, .uv = .{ .{}, .{}, .{} }, .col = .{ col, col, col } });
                cv.polyline(&tri, Color.hex("121118"), 2);
            }
        }
    }
};
