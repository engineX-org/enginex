//! `zig build -Doptimize=ReleaseFast det-bench`: ns per call of the portable math and the builtins (libm or
//! compiler-rt, whatever the target links) on 4096 inputs. Throughput of independent calls, best of 5 runs.
const explog = @import("explog.zig");
const fm = @import("fmod.zig");
const invtrig = @import("invtrig.zig");
const log = @import("log");
const pow = @import("pow.zig");
const std = @import("std");
const trig = @import("trig.zig");
const c = std.c;

fn now() f64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) * 1e9 + @as(f64, @floatFromInt(ts.nsec));
}

const count = 4096;

fn libpow32(x: f32, y: f32) f32 {
    return std.math.pow(f32, x, y);
}

fn bench(comptime name: []const u8, comptime f: anytype, T: type, a: []const T, b: []const T, reps: usize) void {
    var best: f64 = 1e18;
    var sink: T = 0;
    for (0..5) |_| {
        const t0 = now();
        for (0..reps) |_| {
            for (a, b) |x, y| sink += f(x, y);
        }
        const t1 = now();
        best = @min(best, (t1 - t0) / @as(f64, @floatFromInt(reps * a.len)));
    }
    std.mem.doNotOptimizeAway(sink);
    log.out("{s:<24} {d:>7.2} ns/op\n", .{ name, best });
}

fn w1(comptime f: anytype, T: type) fn (T, T) T {
    return struct {
        fn g(x: T, _: T) T {
            return f(x);
        }
    }.g;
}

pub fn main() void {
    var xs: [count]f32 = undefined;
    var ys: [count]f32 = undefined;
    var pos: [count]f32 = undefined;
    var unit: [count]f32 = undefined;
    var xd: [count]f64 = undefined;
    var yd: [count]f64 = undefined;
    var posd: [count]f64 = undefined;
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    for (0..count) |i| {
        xs[i] = r.float(f32) * 20 - 10;
        ys[i] = r.float(f32) * 20 - 10;
        pos[i] = r.float(f32) * 9.9 + 0.1;
        unit[i] = r.float(f32) * 2 - 1;
        xd[i] = xs[i];
        yd[i] = ys[i];
        posd[i] = pos[i];
    }
    const reps = 2000;
    log.out("--- f32, det vs builtin\n", .{});
    bench("sin det", w1(trig.sin32, f32), f32, &xs, &xs, reps);
    bench("sin builtin", w1(sinB, f32), f32, &xs, &xs, reps);
    bench("cos det", w1(trig.cos32, f32), f32, &xs, &xs, reps);
    bench("cos builtin", w1(cosB, f32), f32, &xs, &xs, reps);
    bench("tan det", w1(trig.tan32, f32), f32, &xs, &xs, reps);
    bench("tan builtin", w1(tanB, f32), f32, &xs, &xs, reps);
    bench("atan2 det", invtrig.atan2F32, f32, &xs, &ys, reps);
    bench("atan2 std.math", std.math.atan2, f32, &xs, &ys, reps);
    bench("asin det", w1(invtrig.asin32, f32), f32, &unit, &unit, reps);
    bench("asin std.math", w1(asinS, f32), f32, &unit, &unit, reps);
    bench("acos det", w1(invtrig.acos32, f32), f32, &unit, &unit, reps);
    bench("exp det", w1(explog.exp32, f32), f32, &xs, &xs, reps);
    bench("exp builtin", w1(expB, f32), f32, &xs, &xs, reps);
    bench("log det", w1(explog.log32, f32), f32, &pos, &pos, reps);
    bench("log builtin", w1(logB, f32), f32, &pos, &pos, reps);
    bench("pow det", pow32d, f32, &pos, &ys, reps);
    bench("pow std.math", libpow32, f32, &pos, &ys, reps);
    bench("mod det", modD, f32, &xs, &pos, reps);
    bench("mod builtin @mod", modB, f32, &xs, &pos, reps);
    bench("sqrt", w1(sqrtB, f32), f32, &pos, &pos, reps);
    log.out("--- f64, det vs builtin\n", .{});
    bench("sin det", w1(trig.sin64, f64), f64, &xd, &xd, reps);
    bench("sin builtin", w1(sinB64, f64), f64, &xd, &xd, reps);
    bench("exp det", w1(explog.exp64, f64), f64, &xd, &xd, reps);
    bench("exp builtin", w1(expB64, f64), f64, &xd, &xd, reps);
    bench("log det", w1(explog.log64, f64), f64, &posd, &posd, reps);
    bench("pow det", pow.pow64, f64, &posd, &yd, reps);
}

fn sinB(x: f32) f32 {
    return @sin(x);
}
fn cosB(x: f32) f32 {
    return @cos(x);
}
fn tanB(x: f32) f32 {
    return @tan(x);
}
fn expB(x: f32) f32 {
    return @exp(x);
}
fn logB(x: f32) f32 {
    return @log(x);
}
fn sqrtB(x: f32) f32 {
    return @sqrt(x);
}
fn asinS(x: f32) f32 {
    return std.math.asin(x);
}
fn sinB64(x: f64) f64 {
    return @sin(x);
}
fn expB64(x: f64) f64 {
    return @exp(x);
}
fn pow32d(x: f32, y: f32) f32 {
    return @floatCast(pow.pow64(x, y));
}
fn modB(x: f32, y: f32) f32 {
    return @mod(x, y);
}
fn modD(x: f32, y: f32) f32 {
    return fm.mod(x, y);
}
