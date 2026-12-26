//! 2D math: pixels, y grows downward.
const std = @import("std");

/// Deterministic sin, cos, atan2, exp, pow, ...: the same bits on every machine. Simulation uses
/// these; rendering may use the builtins.
pub const det = @import("det.zig");

pub const tau: f32 = std.math.tau;
pub const pi: f32 = std.math.pi;

pub const Vec2 = extern struct {
    x: f32 = 0,
    y: f32 = 0,

    pub const zero: Vec2 = .{};
    pub const one: Vec2 = .{ .x = 1, .y = 1 };
    pub const up: Vec2 = .{ .x = 0, .y = -1 };
    pub const down: Vec2 = .{ .x = 0, .y = 1 };
    pub const right: Vec2 = .{ .x = 1, .y = 0 };

    pub inline fn v(x: f32, y: f32) Vec2 {
        return .{ .x = x, .y = y };
    }
    pub inline fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub inline fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub inline fn scale(a: Vec2, k: f32) Vec2 {
        return .{ .x = a.x * k, .y = a.y * k };
    }
    pub inline fn mul(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x * b.x, .y = a.y * b.y };
    }
    pub inline fn neg(a: Vec2) Vec2 {
        return .{ .x = -a.x, .y = -a.y };
    }
    pub inline fn dot(a: Vec2, b: Vec2) f32 {
        return a.x * b.x + a.y * b.y;
    }
    pub inline fn length(a: Vec2) f32 {
        return @sqrt(a.x * a.x + a.y * a.y);
    }
    pub inline fn lengthSq(a: Vec2) f32 {
        return a.x * a.x + a.y * a.y;
    }
    pub inline fn dist(a: Vec2, b: Vec2) f32 {
        return a.sub(b).length();
    }
    pub fn normalized(a: Vec2) Vec2 {
        const l = a.length();
        return if (l > 0) a.scale(1.0 / l) else .{};
    }
    /// Perpendicular vector: (y, -x).
    pub inline fn orthogonal(a: Vec2) Vec2 {
        return .{ .x = a.y, .y = -a.x };
    }
    pub inline fn angle(a: Vec2) f32 {
        return det.atan2(a.y, a.x);
    }
    pub inline fn fromAngle(a: f32) Vec2 {
        return .{ .x = det.cos(a), .y = det.sin(a) };
    }
    pub fn lerp(a: Vec2, b: Vec2, t: f32) Vec2 {
        return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
    }
    pub fn limitLength(a: Vec2, max_len: f32) Vec2 {
        const l = a.length();
        return if (l > max_len and l > 0) a.scale(max_len / l) else a;
    }
    pub fn clampTo(a: Vec2, lo: Vec2, hi: Vec2) Vec2 {
        return .{ .x = std.math.clamp(a.x, lo.x, hi.x), .y = std.math.clamp(a.y, lo.y, hi.y) };
    }
    pub fn eql(a: Vec2, b: Vec2) bool {
        return a.x == b.x and a.y == b.y;
    }
};

pub inline fn v2(x: f32, y: f32) Vec2 {
    return .{ .x = x, .y = y };
}

pub fn SizeOf(T: type) type {
    return struct { w: T, h: T };
}

pub const Size = SizeOf(i32);

pub const Rect = struct {
    pos: Vec2 = .{},
    size: Vec2 = .{},

    pub fn r(x: f32, y: f32, w: f32, h: f32) Rect {
        return .{ .pos = v2(x, y), .size = v2(w, h) };
    }
    pub fn end(a: Rect) Vec2 {
        return a.pos.add(a.size);
    }
    pub fn center(a: Rect) Vec2 {
        return a.pos.add(a.size.scale(0.5));
    }
    pub fn hasPoint(a: Rect, p: Vec2) bool {
        return p.x >= a.pos.x and p.y >= a.pos.y and p.x < a.pos.x + a.size.x and p.y < a.pos.y + a.size.y;
    }
    /// True when the rects overlap: touching edges do not count.
    pub fn intersects(a: Rect, b: Rect) bool {
        if (a.pos.x >= b.pos.x + b.size.x) return false;
        if (a.pos.x + a.size.x <= b.pos.x) return false;
        if (a.pos.y >= b.pos.y + b.size.y) return false;
        if (a.pos.y + a.size.y <= b.pos.y) return false;
        return true;
    }
    pub fn grow(a: Rect, by: f32) Rect {
        return .{ .pos = a.pos.sub(v2(by, by)), .size = a.size.add(v2(by * 2, by * 2)) };
    }
    pub fn scaled(a: Rect, k: f32) Rect {
        return .{ .pos = a.pos.scale(k), .size = a.size.scale(k) };
    }
    pub fn eql(a: Rect, b: Rect) bool {
        return a.pos.eql(b.pos) and a.size.eql(b.size);
    }
};

/// sRGB to linear light for one channel. Values above 1 follow the same curve, so an HDR colour
/// keeps its hue; a negative value mirrors the positive side.
pub fn srgbToLinear(c: f32) f32 {
    if (c < 0) return -srgbToLinear(-c);
    if (c <= 0.04045) return c / 12.92;
    return std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
}

/// The inverse of `srgbToLinear`.
pub fn linearToSrgb(c: f32) f32 {
    if (c < 0) return -linearToSrgb(-c);
    if (c <= 0.0031308) return c * 12.92;
    return 1.055 * std.math.pow(f32, c, 1.0 / 2.4) - 0.055;
}

/// A colour as written: its channels are sRGB, as in an image editor or a hex code, and 2D drawing
/// shows them as they are. The 3D renderer lights with `toLinear()` of a colour (lights, sky, ambient
/// and fog colours), converting each one once when it uploads it.
pub const Color = extern struct {
    r: f32 = 1,
    g: f32 = 1,
    b: f32 = 1,
    a: f32 = 1,

    pub const white: Color = .{};
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };
    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    pub fn rgba(r_: f32, g_: f32, b_: f32, a_: f32) Color {
        return .{ .r = r_, .g = g_, .b = b_, .a = a_ };
    }
    pub fn rgb(r_: f32, g_: f32, b_: f32) Color {
        return .{ .r = r_, .g = g_, .b = b_, .a = 1 };
    }
    /// "14131a" style hex.
    pub fn hex(comptime s: []const u8) Color {
        const p = comptime std.fmt.parseInt(u32, s, 16) catch @compileError("Color.hex: " ++ s ++ " is not a hex number");
        return .{
            .r = @as(f32, @floatFromInt((p >> 16) & 0xff)) / 255.0,
            .g = @as(f32, @floatFromInt((p >> 8) & 0xff)) / 255.0,
            .b = @as(f32, @floatFromInt(p & 0xff)) / 255.0,
            .a = 1,
        };
    }
    /// The colour whose linear value is `r`, `g`, `b`: stores their sRGB encoding.
    pub fn fromLinear(r_: f32, g_: f32, b_: f32) Color {
        return .{ .r = linearToSrgb(r_), .g = linearToSrgb(g_), .b = linearToSrgb(b_), .a = 1 };
    }
    /// The same colour in linear light: the sRGB transfer function on each channel, alpha as it is.
    /// Channels above 1 follow the same curve.
    pub fn toLinear(a: Color) Color {
        return .{ .r = srgbToLinear(a.r), .g = srgbToLinear(a.g), .b = srgbToLinear(a.b), .a = a.a };
    }
    pub fn lerp(a: Color, b: Color, t: f32) Color {
        return .{ .r = a.r + (b.r - a.r) * t, .g = a.g + (b.g - a.g) * t, .b = a.b + (b.b - a.b) * t, .a = a.a + (b.a - a.a) * t };
    }
    pub fn mul(a: Color, b: Color) Color {
        return .{ .r = a.r * b.r, .g = a.g * b.g, .b = a.b * b.b, .a = a.a * b.a };
    }
    pub fn withAlpha(a: Color, alpha: f32) Color {
        return .{ .r = a.r, .g = a.g, .b = a.b, .a = alpha };
    }
    pub fn fade(a: Color, k: f32) Color {
        return .{ .r = a.r, .g = a.g, .b = a.b, .a = a.a * k };
    }
};

pub inline fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}
pub inline fn clamp(x: f32, lo: f32, hi: f32) f32 {
    return std.math.clamp(x, lo, hi);
}
pub inline fn clamp01(x: f32) f32 {
    return std.math.clamp(x, 0.0, 1.0);
}
pub fn moveToward(from: f32, to: f32, delta: f32) f32 {
    if (@abs(to - from) <= delta) return to;
    return from + std.math.sign(to - from) * delta;
}
pub fn fposmod(x: f32, y: f32) f32 {
    return det.fposmod(x, y);
}
pub fn sign(x: f32) f32 {
    return if (x > 0) 1 else if (x < 0) -1 else 0;
}
/// Shortest signed angle from -> to.
pub fn angleDifference(from: f32, to: f32) f32 {
    return det.angleDifference(from, to);
}
pub fn lerpAngle(from: f32, to: f32, t: f32) f32 {
    return det.lerpAngle(from, to, t);
}
pub fn linearToDb(x: f32) f32 {
    return @log(x) * 8.6858896380650365530225783783321;
}
pub fn dbToLinear(db: f32) f32 {
    return @exp(db * 0.11512925464970228420089957273422);
}
pub fn smoothstep(e0: f32, e1: f32, x: f32) f32 {
    const t = clamp01((x - e0) / (e1 - e0));
    return t * t * (3.0 - 2.0 * t);
}

/// Process-wide random source.
pub const Rng = struct {
    prng: std.Random.DefaultPrng,

    pub fn init(seed: u64) Rng {
        return .{ .prng = std.Random.DefaultPrng.init(seed) };
    }
    pub fn randf(self: *Rng) f32 {
        return self.prng.random().float(f32);
    }
    pub fn range(self: *Rng, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * self.randf();
    }
    pub fn randi(self: *Rng) u32 {
        return self.prng.random().int(u32);
    }
    pub fn below(self: *Rng, n: usize) usize {
        return self.prng.random().uintLessThan(usize, n);
    }
};

/// Smooth 1D value noise, for idle sway.
pub fn valueNoise1(x: f32, seed: u32) f32 {
    const i = @floor(x);
    const f = x - i;
    const u = f * f * (3.0 - 2.0 * f);
    const a = hash1(@as(i32, @intFromFloat(i)), seed);
    const b = hash1(@as(i32, @intFromFloat(i)) + 1, seed);
    return lerp(a, b, u) * 2.0 - 1.0;
}
fn hash1(i: i32, seed: u32) f32 {
    var h: u32 = @bitCast(i);
    h = h *% 0x27d4eb2d +% seed *% 0x165667b1;
    h ^= h >> 15;
    h *%= 0x85ebca6b;
    h ^= h >> 13;
    return @as(f32, @floatFromInt(h & 0xffffff)) / 16777215.0;
}

test "Color.toLinear: the sRGB curve, extended above 1" {
    const t = std.testing;
    const c = Color.rgba(0.5, 1, 0, 0.25).toLinear();
    try t.expectApproxEqAbs(@as(f32, 0.21404114), c.r, 1e-6);
    try t.expectEqual(@as(f32, 1), c.g);
    try t.expectEqual(@as(f32, 0), c.b);
    try t.expectEqual(@as(f32, 0.25), c.a);
    try t.expectApproxEqAbs(@as(f32, 0.04045 / 12.92), srgbToLinear(0.04045), 1e-7);
    try t.expect(srgbToLinear(2) > srgbToLinear(1.5) and srgbToLinear(1.5) > 1);
    for ([_]f32{ 0, 0.001, 0.2, 0.7, 1, 3 }) |v| try t.expectApproxEqRel(v, linearToSrgb(srgbToLinear(v)), 1e-5);
}
