//! Exact floating point remainders, with integer operations only (the algorithm of musl's fmod).
const std = @import("std");

/// The remainder of `x / y` with the sign of `x` (C's fmod, exact), computed with integer operations.
pub fn fmod(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    const T = @TypeOf(x);
    comptime std.debug.assert(T == f32 or T == f64);
    const bits = @typeInfo(T).float.bits;
    const U = @Int(.unsigned, bits);
    const digits = if (T == f32) 23 else 52;
    const exp_bits = if (T == f32) 9 else 12;
    const mask = if (T == f32) 0xff else 0x7ff;
    var ux: U = @bitCast(x);
    var uy: U = @bitCast(y);
    var ex: i32 = @intCast((ux >> digits) & mask);
    var ey: i32 = @intCast((uy >> digits) & mask);
    const sx: U = ux & (@as(U, 1) << (bits - 1));
    var i: U = undefined;

    if (uy << 1 == 0 or std.math.isNan(y) or ex == mask) return (x * y) / (x * y);
    if (ux << 1 <= uy << 1) {
        if (ux << 1 == uy << 1) return 0 * x;
        return x;
    }

    // Normalize x and y.
    if (ex == 0) {
        i = ux << exp_bits;
        while (i >> (bits - 1) == 0) : ({
            ex -= 1;
            i <<= 1;
        }) {}
        ux <<= @intCast(-ex + 1);
    } else {
        ux &= std.math.maxInt(U) >> exp_bits;
        ux |= @as(U, 1) << digits;
    }
    if (ey == 0) {
        i = uy << exp_bits;
        while (i >> (bits - 1) == 0) : ({
            ey -= 1;
            i <<= 1;
        }) {}
        uy <<= @intCast(-ey + 1);
    } else {
        uy &= std.math.maxInt(U) >> exp_bits;
        uy |= @as(U, 1) << digits;
    }

    // x mod y.
    while (ex > ey) : (ex -= 1) {
        i = ux -% uy;
        if (i >> (bits - 1) == 0) {
            if (i == 0) return 0 * x;
            ux = i;
        }
        ux <<= 1;
    }
    i = ux -% uy;
    if (i >> (bits - 1) == 0) {
        if (i == 0) return 0 * x;
        ux = i;
    }
    while (ux >> digits == 0) : ({
        ux <<= 1;
        ex -= 1;
    }) {}

    // Scale the result up.
    if (ex > 0) {
        ux -%= @as(U, 1) << digits;
        ux |= @as(U, @intCast(ex)) << digits;
    } else {
        ux >>= @intCast(-ex + 1);
    }
    ux |= sx;
    return @bitCast(ux);
}

/// `@mod` as LLVM lowers it: `fmod(x, y)` for `x >= 0`, `fmod(fmod(x, y) + y, y)` for `x < 0`. For a
/// positive `y` the result is in [0, y), and a tiny negative `x` gives 0 (not `y`). The builtin gives
/// this on LLVM backends and something else on Zig's own x86_64 backend; this gives it everywhere.
pub fn mod(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    const a = fmod(x, y);
    if (x < 0) return fmod(a + y, y);
    return a;
}

