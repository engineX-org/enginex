//! Tests of `enginex.math.det` through its public functions.
//!
//! The golden tables (golden.zig) hold random inputs with the bits the implementation gave when they were
//! made. A machine that gives other bits fails, so the same tests running on x86_64 and arm64 are the
//! cross-machine check. The tables also hold the correctly rounded result, to keep the accuracy honest.
const std = @import("std");
const det = @import("../det.zig");
const golden = @import("golden.zig");

fn Bits(comptime T: type) type {
    return if (T == f32) u32 else u64;
}

/// Distance in representable numbers (0 for equal values and for two NaNs).
fn ulps(comptime T: type, a: T, b: T) u64 {
    if (std.math.isNan(a) and std.math.isNan(b)) return 0;
    if (a == b) return 0;
    const U = Bits(T);
    const sign_bit: U = @as(U, 1) << (@bitSizeOf(U) - 1);
    const ka = key(U, @bitCast(a), sign_bit);
    const kb = key(U, @bitCast(b), sign_bit);
    return @intCast(@abs(ka - kb));
}

fn key(comptime U: type, bits: U, sign_bit: U) i128 {
    const mag: i128 = bits & ~sign_bit;
    return if (bits & sign_bit != 0) -mag else mag;
}

fn run(comptime name: []const u8, comptime T: type, table: anytype, comptime max_ulps: u64, comptime f: anytype) !void {
    var worst: u64 = 0;
    for (table, 0..) |c, i| {
        var args: [c.x.len]T = undefined;
        inline for (0..c.x.len) |k| args[k] = @bitCast(c.x[k]);
        const got: T = if (args.len == 1) f(args[0]) else f(args[0], args[1]);
        const got_bits: Bits(T) = @bitCast(got);
        if (got_bits != c.det) {
            std.debug.print("det: {s}{d}[{d}] args {any} gave 0x{x}, golden 0x{x}\n", .{ name, @bitSizeOf(T), i, args, got_bits, c.det });
            return error.GoldenMismatch;
        }
        const want: T = @bitCast(c.ref);
        // A tiny negative x rounds x + y up to y, which is 0 modulo y.
        if (comptime std.mem.eql(u8, name, "mod")) if (got == 0 and want == args[1]) continue;
        const d = ulps(T, got, want);
        worst = @max(worst, d);
        if (d > max_ulps) {
            std.debug.print("det: {s}{d}[{d}] args {any} is {d} ulp from the correctly rounded value\n", .{ name, @bitSizeOf(T), i, args, d });
            return error.Inaccurate;
        }
    }
}

const I = det.impl;

test "det: golden tables, f32: bit identical and within 1 ulp" {
    try run("sin", f32, golden.sin32, 1, I.sin32);
    try run("cos", f32, golden.cos32, 1, I.cos32);
    try run("tan", f32, golden.tan32, 1, I.tan32);
    try run("atan", f32, golden.atan32, 1, I.atan32);
    try run("atan2", f32, golden.atan232, 1, I.atan2_32);
    try run("asin", f32, golden.asin32, 1, I.asin32);
    try run("acos", f32, golden.acos32, 1, I.acos32);
    try run("exp", f32, golden.exp32, 1, I.exp32);
    try run("log", f32, golden.log32, 1, I.log32);
    try run("pow", f32, golden.pow32, 1, I.pow32);
    try run("fmod", f32, golden.fmod32, 0, det.fmod);
    try run("mod", f32, golden.mod32, 1, det.mod);
}

test "det: golden tables, f64: bit identical and within 1 ulp" {
    try run("sin", f64, golden.sin64, 1, I.sin64);
    try run("cos", f64, golden.cos64, 1, I.cos64);
    try run("tan", f64, golden.tan64, 1, I.tan64);
    try run("atan", f64, golden.atan64, 1, I.atan64);
    try run("atan2", f64, golden.atan264, 1, I.atan2_64);
    try run("asin", f64, golden.asin64, 1, I.asin64);
    try run("acos", f64, golden.acos64, 1, I.acos64);
    try run("exp", f64, golden.exp64, 1, I.exp64);
    try run("log", f64, golden.log64, 1, I.log64);
    try run("pow", f64, golden.pow64, 1, I.pow64);
    try run("fmod", f64, golden.fmod64, 0, det.fmod);
    try run("mod", f64, golden.mod64, 1, det.mod);
}

test "det: the public functions are the implementation unless built with -Ddet-math=false" {
    if (!det.enabled) return error.SkipZigTest;
    const xs = [_]f32{ 0.3, -2.5, 100.25, 1e-3, 7.7 };
    for (xs) |x| {
        try std.testing.expectEqual(I.sin32(x), det.sin(x));
        try std.testing.expectEqual(I.cos32(x), det.cos(x));
        try std.testing.expectEqual(I.exp32(@mod(x, 50)), det.exp(@mod(x, 50)));
        try std.testing.expectEqual(I.atan2_32(x, 1.5), det.atan2(x, 1.5));
        try std.testing.expectEqual(I.pow32(@abs(x), 1.5), det.pow(@abs(x), 1.5));
    }
    try std.testing.expectEqual(I.sin64(0.3), det.sin(@as(f64, 0.3)));
}

fn bitsOf(x: f32) u32 {
    return @bitCast(x);
}

test "det: special values follow C" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    try std.testing.expect(std.math.isNan(I.sin32(inf)) and std.math.isNan(I.cos32(-inf)) and std.math.isNan(I.tan32(nan)));
    try std.testing.expectEqual(@as(u32, 0x80000000), bitsOf(I.sin32(-0.0)));
    try std.testing.expectEqual(@as(f32, 1), I.cos32(0));
    try std.testing.expectEqual(@as(f32, 1), I.exp32(0));
    try std.testing.expectEqual(@as(f32, 0), I.exp32(-inf));
    try std.testing.expectEqual(inf, I.exp32(89));
    try std.testing.expectEqual(@as(f32, 0), I.log32(1));
    try std.testing.expectEqual(-inf, I.log32(0));
    try std.testing.expect(std.math.isNan(I.log32(-1)));
    try std.testing.expectEqual(@as(f32, std.math.pi / 2.0), I.atan2_32(1, 0));
    try std.testing.expectEqual(@as(f32, std.math.pi), I.atan2_32(0, -1));
    try std.testing.expectEqual(@as(f32, 0), I.atan2_32(0, 1));
    try std.testing.expect(std.math.isNan(I.asin32(1.5)) and std.math.isNan(I.acos32(-2)));
    try std.testing.expectEqual(@as(f32, 0), I.acos32(1));
    try std.testing.expectEqual(@as(f64, 1), I.pow64(123.5, 0));
    try std.testing.expectEqual(@as(f64, 8), I.pow64(2, 3));
    try std.testing.expectEqual(@as(f64, -8), I.pow64(-2, 3));
    try std.testing.expectEqual(@as(f64, 0.25), I.pow64(2, -2));
    try std.testing.expect(std.math.isNan(I.pow64(-2, 0.5)));
    try std.testing.expectEqual(@as(f32, 1024), det.pow(@as(f32, 2), 10));
    try std.testing.expectEqual(@as(f32, 3), det.sqrt(@as(f32, 9)));
}

test "det: mod gives the LLVM @mod bits on every backend, in [0, y)" {
    // The case that made two machines differ: a one ulp negative angle difference.
    const tau: f32 = std.math.tau;
    try std.testing.expectEqual(@as(f32, 0), det.mod(@as(f32, -1e-8), tau));
    try std.testing.expectEqual(@as(f32, 0), det.mod(@as(f32, -0x1p-24), tau));
    try std.testing.expectEqual(@as(f32, 2.5), det.mod(@as(f32, 2.5), tau));
    try std.testing.expectEqual(@as(f32, -2.0), det.fmod(@as(f32, -32), 10));
    try std.testing.expectEqual(@as(f32, 8.0), det.mod(@as(f32, -32), 10));
    // Shortest way around the circle: tiny differences stay tiny.
    try std.testing.expectEqual(@as(f32, 0), det.angleDifference(1.6844, 1.6844));
    const one_ulp_back = std.math.nextAfter(f32, 1.6844, 0);
    try std.testing.expect(@abs(det.angleDifference(1.6844, one_ulp_back)) < 1e-6);
    try std.testing.expect(@abs(det.angleDifference(one_ulp_back, 1.6844)) < 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.2), det.angleDifference(0.1, -0.1), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.08318531), det.angleDifference(-3.1, 3.1), 1e-5);
}
