// zlinter-disable declaration_naming - the names match the upstream musl and FreeBSD sources, so the code can be compared with them
// Ported from musl's pow.c (MIT), which has it from the ARM optimized-routines
// (Copyright (c) 2018, Arm Limited. SPDX-License-Identifier: MIT). Only the path without fused
// multiply-add: the same operations in the same order on every target.
//! x^y for f64. Worst-case error about 0.54 ULP.
const data = @import("pow_data.zig");
const std = @import("std");

const exp_table_bits = 7;
const log_table_bits = 7;
const off: u64 = 0x3fe6955500000000;
const sign_bias_bit: u32 = 0x800 << exp_table_bits;

inline fn top12(x: f64) u32 {
    return @intCast(@as(u64, @bitCast(x)) >> 52);
}

/// y + tail = log(x), y rounded, tail with about 15 more bits. `ix` is the bit pattern of x, normalized
/// in the subnormal range using the sign bit for the exponent.
fn logInline(ix: u64, tail: *f64) f64 {
    const tmp = ix -% off;
    const i: usize = @intCast((tmp >> (52 - log_table_bits)) % (1 << log_table_bits));
    const k: i64 = @as(i64, @bitCast(tmp)) >> 52;
    const iz = ix -% (tmp & (@as(u64, 0xfff) << 52));
    const z: f64 = @bitCast(iz);
    const kd: f64 = @floatFromInt(k);

    const e = data.log_tab[i];
    const invc = e.invc;
    const logc = e.logc;
    const logctail = e.logctail;
    const A = data.log_poly;

    // Split z such that rhi, rlo and rhi*rhi are exact and |rlo| <= |r|.
    const zhi: f64 = @bitCast((iz +% (@as(u64, 1) << 31)) & (~@as(u64, 0) << 32));
    const zlo = z - zhi;
    const rhi = zhi * invc - 1.0;
    const rlo = zlo * invc;
    const r = rhi + rlo;

    // k*Ln2 + log(c) + r.
    const t1 = kd * data.log_ln2hi + logc;
    const t2 = t1 + r;
    const lo1 = kd * data.log_ln2lo + logctail;
    const lo2 = t1 - t2 + r;

    const ar = A[0] * r;
    const ar2 = r * ar;
    const ar3 = r * ar2;
    // k*Ln2 + log(c) + r + A[0]*r*r.
    const arhi = A[0] * rhi;
    const arhi2 = rhi * arhi;
    const hi = t2 + arhi2;
    const lo3 = rlo * (ar + arhi);
    const lo4 = t2 - hi + arhi2;
    // p = log1p(r) - r - A[0]*r*r.
    const p = (ar3 * (A[1] + r * A[2] + ar2 * (A[3] + r * A[4] + ar2 * (A[5] + r * A[6]))));
    const lo = lo1 + lo2 + lo3 + lo4 + p;
    const y = hi + lo;
    tail.* = hi - y + lo;
    return y;
}

fn xflow(sign: bool, y: f64) f64 {
    return (if (sign) -y else y) * y;
}
fn oflow(sign: bool) f64 {
    return xflow(sign, 0x1p769);
}
fn uflow(sign: bool) f64 {
    return xflow(sign, 0x1p-767);
}

/// Result is scale*(1+tmp) without intermediate rounding, for results that may overflow or underflow.
fn specialcase(tmp: f64, sbits_in: u64, ki: u64) f64 {
    var sbits = sbits_in;
    if ((ki & 0x80000000) == 0) {
        // k > 0, the exponent of scale might have overflowed by <= 460.
        sbits -%= @as(u64, 1009) << 52;
        const scale: f64 = @bitCast(sbits);
        return 0x1p1009 * (scale + scale * tmp);
    }
    // k < 0, need special care in the subnormal range.
    sbits +%= @as(u64, 1022) << 52;
    const scale: f64 = @bitCast(sbits);
    var y = scale + scale * tmp;
    if (@abs(y) < 1.0) {
        // Round y to the right precision before scaling it into the subnormal range.
        var one: f64 = 1.0;
        if (y < 0.0) one = -1.0;
        var lo = scale - y + scale * tmp;
        const hi = one + y;
        lo = one - hi + y + lo;
        y = (hi + lo) - one;
        // Fix the sign of 0.
        if (y == 0.0) y = @bitCast(sbits & 0x8000000000000000);
    }
    return 0x1p-1022 * y;
}

/// sign * exp(x + xtail), |xtail| < 2^-8/N and |xtail| <= |x|.
fn expInline(x: f64, xtail: f64, sign_bias: u32) f64 {
    var abstop: u32 = top12(x) & 0x7ff;
    if (abstop -% top12(0x1p-54) >= top12(512.0) - top12(0x1p-54)) {
        if (abstop -% top12(0x1p-54) >= 0x80000000) {
            // Tiny x.
            const one = 1.0 + x;
            return if (sign_bias != 0) -one else one;
        }
        if (abstop >= top12(1024.0)) {
            // inf and nan are already handled.
            if (@as(u64, @bitCast(x)) >> 63 != 0) return uflow(sign_bias != 0);
            return oflow(sign_bias != 0);
        }
        // Large x is special cased below.
        abstop = 0;
    }

    // exp(x) = 2^(k/N) * exp(r), with exp(r) in [2^(-1/2N),2^(1/2N)].
    // x = ln2/N*k + r, with int k and r in [-ln2/2N, ln2/2N].
    const z = data.exp_invln2N * x;
    var kd = z + data.exp_shift;
    const ki: u64 = @bitCast(kd);
    kd -= data.exp_shift;
    var r = x + kd * data.exp_negln2hiN + kd * data.exp_negln2loN;
    // The code assumes 2^-200 < |xtail| < 2^-8/N.
    r += xtail;
    // 2^(k/N) ~= scale * (1 + tail).
    const idx: usize = @intCast(2 * (ki % (1 << exp_table_bits)));
    const top = (ki +% sign_bias) << (52 - exp_table_bits);
    const tail: f64 = @bitCast(data.exp_tab[idx]);
    // This is only a valid scale when -1023*N < k < 1024*N.
    const sbits = data.exp_tab[idx + 1] +% top;
    // exp(x) = 2^(k/N) * exp(r) ~= scale + scale * (tail + exp(r) - 1).
    const r2 = r * r;
    const C = data.exp_poly;
    const tmp = tail + r + r2 * (C[0] + r * C[1]) + r2 * r2 * (C[2] + r * C[3]);
    if (abstop == 0) return specialcase(tmp, sbits, ki);
    const scale: f64 = @bitCast(sbits);
    return scale + scale * tmp;
}

/// 0 if not an integer, 1 if odd, 2 if even. `iy` is the bit pattern of a non-zero finite value.
fn checkint(iy: u64) u32 {
    const e: u32 = @intCast(iy >> 52 & 0x7ff);
    if (e < 0x3ff) return 0;
    if (e > 0x3ff + 52) return 2;
    if (iy & ((@as(u64, 1) << @intCast(0x3ff + 52 - e)) - 1) != 0) return 0;
    if (iy & (@as(u64, 1) << @intCast(0x3ff + 52 - e)) != 0) return 1;
    return 2;
}

/// True if the bit pattern is that of 0, infinity or nan.
fn zeroinfnan(i: u64) bool {
    const inf_bits: u64 = @bitCast(std.math.inf(f64));
    return 2 *% i -% 1 >= 2 *% inf_bits -% 1;
}

pub fn pow64(x: f64, y: f64) f64 {
    var sign_bias: u32 = 0;
    var ix: u64 = @bitCast(x);
    const iy: u64 = @bitCast(y);
    var topx = top12(x);
    const topy = top12(y);
    const one_bits: u64 = @bitCast(@as(f64, 1.0));
    const inf_bits: u64 = @bitCast(std.math.inf(f64));
    if (topx -% 0x001 >= 0x7ff - 0x001 or (topy & 0x7ff) -% 0x3be >= 0x43e - 0x3be) {
        // Special cases: (x < 0x1p-126 or inf or nan) or (|y| < 0x1p-65 or |y| >= 0x1p63 or nan).
        if (zeroinfnan(iy)) {
            if (2 *% iy == 0) return 1.0;
            if (ix == one_bits) return 1.0;
            if (2 *% ix > 2 *% inf_bits or 2 *% iy > 2 *% inf_bits) return x + y;
            if (2 *% ix == 2 *% one_bits) return 1.0;
            if ((2 *% ix < 2 *% one_bits) == ((iy >> 63) == 0)) return 0.0; // |x|<1 && y==inf or |x|>1 && y==-inf.
            return y * y;
        }
        if (zeroinfnan(ix)) {
            var x2 = x * x;
            if (ix >> 63 != 0 and checkint(iy) == 1) x2 = -x2;
            return if (iy >> 63 != 0) 1 / x2 else x2;
        }
        // Here x and y are non-zero finite.
        if (ix >> 63 != 0) {
            // Finite x < 0.
            const yint = checkint(iy);
            if (yint == 0) return std.math.nan(f64);
            if (yint == 1) sign_bias = sign_bias_bit;
            ix &= 0x7fffffffffffffff;
            topx &= 0x7ff;
        }
        if ((topy & 0x7ff) -% 0x3be >= 0x43e - 0x3be) {
            if (ix == one_bits) return 1.0;
            if ((topy & 0x7ff) < 0x3be) {
                // |y| < 2^-65, x^y ~= 1 + y*log(x).
                return if (ix > one_bits) 1.0 + y else 1.0 - y;
            }
            // zlinter-disable-next-line no_literal_args - oflow and uflow keep the musl signature so the code can be compared with it
            return if ((ix > one_bits) == (topy < 0x800)) oflow(false) else uflow(false);
        }
        if (topx == 0) {
            // Normalize subnormal x so exponent becomes negative.
            ix = @bitCast(x * 0x1p52);
            ix &= 0x7fffffffffffffff;
            ix -%= @as(u64, 52) << 52;
        }
    }

    var lo: f64 = 0;
    const hi = logInline(ix, &lo);
    const yhi: f64 = @bitCast(iy & (~@as(u64, 0) << 27));
    const ylo = y - yhi;
    const lhi: f64 = @bitCast(@as(u64, @bitCast(hi)) & (~@as(u64, 0) << 27));
    const llo = hi - lhi + lo;
    const ehi = yhi * lhi;
    const elo = ylo * lhi + y * llo; // |elo| < |ehi| * 2^-25.
    return expInline(ehi, elo, sign_bias);
}
