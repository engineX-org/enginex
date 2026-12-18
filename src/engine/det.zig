//! Deterministic math for game simulation: the same bits on every target.
//!
//! The builtins `@sin`, `@cos`, `@exp`, `@log` and `@mod` (and `std.math` functions that call them) are
//! not the same function everywhere. They reach the C library of the target (libm on macOS, glibc,
//! musl, the Windows CRT) or a compiler-rt copy, and the compiler's backends lower `@mod` of floats in
//! different ways. Two machines then disagree in the last bit for some inputs, and a simulation that
//! feeds those bits back (a steering angle, a camera yaw, a quaternion) drifts apart within seconds.
//!
//! Everything here is plain Zig on IEEE-754 operations: add, subtract, multiply, divide, square root,
//! comparisons and bit tricks. Zig's float mode is strict (no fused multiply-add, no reassociation) on
//! every target, so the same operations in the same order give the same bits on x86_64, arm64 and
//! anything else with IEEE floats. The results are within 1 ulp of the exact value (sin, cos, tan, atan,
//! asin, acos, atan2, exp, log: well below 1 ulp; pow: 0.54 ulp for f64, f32 is the f64 result rounded).
//!
//! The rule: simulation uses `engine.math.det`; rendering may use the builtins, because it is faster
//! and its last bit does not matter. Build with `-Ddet-math=false` to make these functions the builtins
//! (for a game that never needs cross-machine determinism); the names stay the same.
//!
//!     const det = engine.math.det;
//!     const s = det.sin(angle);          // f32 in, f32 out; f64 works the same
//!     const a = det.atan2(dir.x, dir.z);
//!     const k = 1 - det.exp(-rate * dt);
//!
//! `det.impl` has the functions without the switch; the golden tests use it.
const std = @import("std");
const build_options = @import("build_options");

/// False when built with `-Ddet-math=false`: the functions below are then the builtins.
pub const enabled: bool = build_options.det_math;

pub const impl = struct {
    pub const trig = @import("det/trig.zig");
    pub const explog = @import("det/explog.zig");
    pub const invtrig = @import("det/invtrig.zig");
    pub const powmod = @import("det/pow.zig");

    pub const sin32 = trig.sin32;
    pub const sin64 = trig.sin64;
    pub const cos32 = trig.cos32;
    pub const cos64 = trig.cos64;
    pub const tan32 = trig.tan32;
    pub const tan64 = trig.tan64;
    pub const atan32 = invtrig.atan32;
    pub const atan64 = invtrig.atan64;
    pub const atan2_32 = invtrig.atan2_32;
    pub const atan2_64 = invtrig.atan2_64;
    pub const asin32 = invtrig.asin32;
    pub const asin64 = invtrig.asin64;
    pub const acos32 = invtrig.acos32;
    pub const acos64 = invtrig.acos64;
    pub const exp32 = explog.exp32;
    pub const exp64 = explog.exp64;
    pub const log32 = explog.log32;
    pub const log64 = explog.log64;
    pub const pow64 = powmod.pow64;

    /// x^y in f32: the f64 result rounded once.
    pub fn pow32(x: f32, y: f32) f32 {
        return @floatCast(powmod.pow64(x, y));
    }
};

inline fn check(comptime T: type) void {
    if (T != f32 and T != f64) @compileError("engine.math.det works on f32 and f64, not " ++ @typeName(T));
}

pub inline fn sin(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return @sin(x);
    return if (T == f32) impl.sin32(x) else impl.sin64(x);
}

pub inline fn cos(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return @cos(x);
    return if (T == f32) impl.cos32(x) else impl.cos64(x);
}

pub inline fn tan(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return @tan(x);
    return if (T == f32) impl.tan32(x) else impl.tan64(x);
}

/// Sine and cosine of the same angle.
pub inline fn sincos(x: anytype) struct { sin: @TypeOf(x), cos: @TypeOf(x) } {
    return .{ .sin = sin(x), .cos = cos(x) };
}

/// Arc tangent of `y / x` in (-pi, pi], using the signs of both. Note the argument order: `y` first.
pub inline fn atan2(y: anytype, x: @TypeOf(y)) @TypeOf(y) {
    const T = @TypeOf(y);
    check(T);
    if (!enabled) return std.math.atan2(y, x);
    return if (T == f32) impl.atan2_32(y, x) else impl.atan2_64(y, x);
}

pub inline fn atan(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return std.math.atan(x);
    return if (T == f32) impl.atan32(x) else impl.atan64(x);
}

/// Arc sine; NaN outside [-1, 1].
pub inline fn asin(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return std.math.asin(x);
    return if (T == f32) impl.asin32(x) else impl.asin64(x);
}

/// Arc cosine; NaN outside [-1, 1].
pub inline fn acos(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return std.math.acos(x);
    return if (T == f32) impl.acos32(x) else impl.acos64(x);
}

pub inline fn exp(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return @exp(x);
    return if (T == f32) impl.exp32(x) else impl.exp64(x);
}

/// Natural logarithm.
pub inline fn log(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return @log(x);
    return if (T == f32) impl.log32(x) else impl.log64(x);
}

/// x to the power y.
pub inline fn pow(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    const T = @TypeOf(x);
    check(T);
    if (!enabled) return std.math.pow(T, x, y);
    return if (T == f32) impl.pow32(x, y) else impl.pow64(x, y);
}

/// Square root. IEEE-754 requires it correctly rounded, so the hardware instruction is the same
/// everywhere and nothing needs to be emulated.
pub inline fn sqrt(x: anytype) @TypeOf(x) {
    check(@TypeOf(x));
    return @sqrt(x);
}

/// Hashes simulation state to find the first tick two runs differ (see statehash.zig).
pub const StateHash = @import("det/statehash.zig").StateHash;

pub const fmod = @import("det/fmod.zig").fmod;
pub const mod = @import("det/fmod.zig").mod;

/// Godot's `fposmod`: `mod` with a result of the sign of `y`.
pub inline fn fposmod(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    return mod(x, y);
}

/// The shortest signed angle from `from` to `to`, in (-pi, pi].
pub fn angleDifference(from: f32, to: f32) f32 {
    const tau: f32 = std.math.tau;
    const diff = mod(to - from, tau);
    return mod(2.0 * diff, tau) - diff;
}

/// `from` turned towards `to` by the fraction `t` of the shortest way.
pub fn lerpAngle(from: f32, to: f32, t: f32) f32 {
    return from + angleDifference(from, to) * t;
}

/// The angle in radians of the direction (x, y), as `atan2(y, x)`.
pub inline fn angleOf(x: f32, y: f32) f32 {
    return atan2(y, x);
}
