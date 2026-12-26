// zlinter-disable no_empty_block - with the profiler compiled out every probe is a function that does nothing
//! Built-in profiler: named CPU zones, per-frame counters, GPU time, an F3 overlay and a JSON
//! bench report.
//!
//!     const prof = enginex.profiler;
//!     const z = prof.zone("physics");   // name must be comptime-known
//!     defer z.end();
//!     prof.counter("enemies", 12);       // per-frame value, last write wins (sticky across frames)
//!     prof.add("particles_spawned", 3);  // per-frame sum, reset every frame
//!
//! Main thread only. Nothing here allocates or hashes in a hot path: a zone call site
//! registers its name once into a fixed table and then keeps a plain index in a per-site static.
//! Build with `-Dprofile=false` and every call compiles to nothing.
//!
//! Statistics come from two places:
//!  * A ring of the last 240 frames (per-zone totals and the frame time) for the overlay and
//!    the `recent*` queries.
//!  * Whole-run accumulators for the bench report: running sum and max, plus a log-bucketed
//!    histogram (8 sub-buckets per octave, so percentiles are within about 6% and exact below
//!    8 ns) per zone, for the frame time and for the GPU time. Percentiles therefore cover
//!    every measured frame, not just the last 240.
//!
//! Per-zone numbers are per frame in which the zone ran at least once. `calls_per_frame` is
//! total calls divided by all measured frames.
const build_options = @import("build_options");
const builtin = @import("builtin");
const clock = @import("clock.zig");
const fileio = @import("fileio.zig");
const math = @import("math.zig");
const sdtx = @import("sokol").debugtext;
const std = @import("std");
const stm = @import("sokol").time;

pub const enabled = build_options.profiler;

pub const max_zones = 256;
pub const max_counters = 64;
pub const max_depth = 32;
pub const ring_len = 240;

pub const Stats = struct { avg: f64 = 0, p50: f64 = 0, p95: f64 = 0, max: f64 = 0 };
pub const ZoneFrame = struct { ns: u64 = 0, self_ns: u64 = 0, calls: u32 = 0 };
pub const ReportInfo = struct {
    build: []const u8,
    backend: []const u8,
    resolution: math.Size,
    truncated: bool,
};

/// Monotonic nanoseconds from sokol_time, started by `clock.ensure`.
pub const SokolClock = struct {
    /// Lockstep runs (`app.Config.lockstep`) set this to a tick counter in nanoseconds, so the
    /// profiler reads the same times on every run.
    pub var fixed_ns: ?u64 = null;

    pub fn now() u64 {
        if (fixed_ns) |t| return t;
        clock.ensure();
        return @intFromFloat(stm.ns(stm.now()));
    }
};

/// Puts the profiler on a manual clock that starts at `start_ns`; advance it with `advanceClock`.
pub fn useFixedClock(start_ns: u64) void {
    SokolClock.fixed_ns = start_ns;
}

pub fn advanceClock(ns: u64) void {
    if (SokolClock.fixed_ns) |t| SokolClock.fixed_ns = t + ns;
}

const buckets = 312;
const max_v: u64 = (1 << 41) - 1;

fn bucketIndex(v: u64) usize {
    const c = @min(v, max_v);
    if (c < 8) return @intCast(c);
    const msb: u6 = std.math.log2_int(u64, c);
    const sub = (c >> (msb - 3)) & 7;
    return @as(usize, msb - 2) * 8 + @as(usize, @intCast(sub));
}

fn bucketMid(i: usize) u64 {
    if (i < 8) return i;
    const msb: u6 = @intCast(i / 8 + 2);
    const sub: u64 = i % 8;
    const w: u64 = @as(u64, 1) << (msb - 3);
    return ((8 + sub) << (msb - 3)) + w / 2;
}

const Series = struct {
    n: u64 = 0,
    sum: u64 = 0,
    max: u64 = 0,
    hist: [buckets]u32 = @splat(0),

    fn add(s: *Series, v: u64) void {
        s.n += 1;
        s.sum += v;
        if (v > s.max) s.max = v;
        s.hist[bucketIndex(v)] += 1;
    }

    fn clear(s: *Series) void {
        s.n = 0;
        s.sum = 0;
        s.max = 0;
        @memset(&s.hist, 0);
    }

    fn percentile(s: *const Series, p: u64) u64 {
        if (s.n == 0) return 0;
        const rank = (s.n * p + 99) / 100;
        var acc: u64 = 0;
        for (s.hist, 0..) |c, i| {
            acc += c;
            if (acc >= @max(rank, 1)) return @min(bucketMid(i), s.max);
        }
        return s.max;
    }

    fn statsMs(s: *const Series) Stats {
        if (s.n == 0) return .{};
        return .{
            .avg = nsToMs(@as(f64, @floatFromInt(s.sum)) / @as(f64, @floatFromInt(s.n))),
            .p50 = nsToMs(@floatFromInt(s.percentile(50))),
            .p95 = nsToMs(@floatFromInt(s.percentile(95))),
            .max = nsToMs(@floatFromInt(s.max)),
        };
    }
};

fn nsToMs(ns: f64) f64 {
    return ns / 1.0e6;
}

fn satU32(v: u64) u32 {
    return @intCast(@min(v, std.math.maxInt(u32)));
}

fn ringStats(vals: []const u32, scratch: []u32) Stats {
    var n: usize = 0;
    var sum: u64 = 0;
    for (vals) |v| {
        if (v == 0) continue;
        scratch[n] = v;
        n += 1;
        sum += v;
    }
    if (n == 0) return .{};
    const s = scratch[0..n];
    std.mem.sort(u32, s, {}, std.sort.asc(u32));
    return .{
        .avg = nsToMs(@as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(n))),
        .p50 = nsToMs(@floatFromInt(s[(n - 1) * 50 / 100])),
        .p95 = nsToMs(@floatFromInt(s[(n - 1) * 95 / 100])),
        .max = nsToMs(@floatFromInt(s[n - 1])),
    };
}

fn checkName(comptime name: []const u8) void {
    comptime {
        if (name.len == 0) @compileError("profiler name is empty");
        for (name) |ch| if (ch == '"' or ch == '\\' or ch < 32) @compileError("profiler name has a character that needs JSON escaping: " ++ name);
    }
}

fn toF64(v: anytype) f64 {
    return switch (@typeInfo(@TypeOf(v))) {
        .int, .comptime_int => @floatFromInt(v),
        .float, .comptime_float => @floatCast(v),
        else => @compileError("profiler counters take numbers"),
    };
}

/// The profiler is a generic so tests can inject a fake clock and instantiate the disabled variant.
/// One line of the profiler's table: a zone and its time per frame in ms.
pub const ZoneRow = struct { name: []const u8, avg: f64, p95: f64, max: f64 };

pub fn Impl(comptime on: bool, Clock: type) type {
    if (!on) return struct {
        const Self = @This();
        pub const Zone = struct {
            pub inline fn end(_: Self.Zone) void {}
        };
        pub inline fn zone(comptime name: []const u8) Self.Zone {
            checkName(name);
            return .{};
        }
        pub inline fn zoneNamed(_: u16) Self.Zone {
            return .{};
        }
        pub inline fn nowNs() u64 {
            return 0;
        }
        pub inline fn zoneAdd(_: u16, _: u64) void {}
        pub fn zoneIdFor(_: []const u8) u16 {
            return 0;
        }
        pub inline fn counter(comptime name: []const u8, value: anytype) void {
            checkName(name);
            _ = value;
        }
        pub inline fn add(comptime name: []const u8, value: anytype) void {
            checkName(name);
            _ = value;
        }
        pub inline fn frameBegin() void {}
        pub inline fn frameEnd() void {}
        pub inline fn resetStats() void {}
        pub inline fn gpuSample(_: u64) void {}
        pub inline fn measuredFrames() u64 {
            return 0;
        }
        pub inline fn recentFrame() Stats {
            return .{};
        }
        pub fn recentZones(_: []ZoneRow) usize {
            return 0;
        }
        pub fn frameTimes(_: []f32) usize {
            return 0;
        }
        pub inline fn recentZone(comptime _: []const u8) Stats {
            return .{};
        }
        pub inline fn lastFrame(comptime _: []const u8) ZoneFrame {
            return .{};
        }
        pub inline fn counterLast(comptime _: []const u8) f64 {
            return 0;
        }
        pub inline fn toggleOverlay() void {}
        pub inline fn overlayVisible() bool {
            return false;
        }
        pub inline fn overlayInit() void {}
        pub inline fn drawOverlay(_: i32, _: i32) void {}
        pub fn writeReport(_: *std.Io.Writer, _: ReportInfo) std.Io.Writer.Error!void {}
    };

    return struct {
        const Self = @This();
        const unregistered: u16 = std.math.maxInt(u16);
        const overflow_id: u16 = max_zones - 1;

        // Registration tables (written once per call site).
        var zone_names: [max_zones][]const u8 = undefined;
        var zone_count: u16 = 0;
        var counter_names: [max_counters][]const u8 = undefined;
        var counter_sum_kind: [max_counters]bool = @splat(false);
        var counter_count: u16 = 0;

        // Current frame.
        var z_ns: [max_zones]u64 = @splat(0);
        var z_self: [max_zones]u64 = @splat(0);
        var z_calls: [max_zones]u32 = @splat(0);
        var child_ns: [max_depth]u64 = @splat(0);
        var depth: u32 = 0;
        var c_val: [max_counters]f64 = @splat(0);
        var c_last: [max_counters]f64 = @splat(0);

        // Ring of recent frames.
        var ring_z: [max_zones][ring_len]u32 = @splat(@splat(0));
        var ring_frame: [ring_len]u32 = @splat(0);
        var ring_head: usize = 0;

        // Whole run (since resetStats).
        var s_frame: Series = .{};
        var s_gpu: Series = .{};
        var s_zone: [max_zones]Series = @splat(.{});
        var s_zone_self: [max_zones]u64 = @splat(0);
        var s_zone_calls: [max_zones]u64 = @splat(0);
        var s_counter_sum: [max_counters]f64 = @splat(0);
        var s_counter_max: [max_counters]f64 = @splat(-std.math.inf(f64));
        var s_frames: u64 = 0;

        var t_begin: u64 = 0;
        var t_prev_end: u64 = 0;
        var overlay_on = false;
        var overlay_ready = false;

        pub const Zone = struct {
            id: u16,
            t0: u64,

            pub inline fn end(z: Self.Zone) void {
                const t = Clock.now();
                const elapsed = t -% z.t0;
                depth -= 1;
                const d = depth;
                var self = elapsed;
                if (d < max_depth) {
                    self -|= child_ns[d];
                    if (d > 0) child_ns[d - 1] += elapsed;
                }
                z_ns[z.id] += elapsed;
                z_self[z.id] += self;
                z_calls[z.id] += 1;
            }
        };

        fn register(comptime kind: enum { zone, counter }, o: struct { name: []const u8, sum_kind: bool = false }) u16 {
            const names = if (kind == .zone) &zone_names else &counter_names;
            const count: *u16 = if (kind == .zone) &zone_count else &counter_count;
            const cap: u16 = if (kind == .zone) max_zones - 1 else max_counters;
            var i: u16 = 0;
            while (i < count.*) : (i += 1) {
                if (std.mem.eql(u8, names[i], o.name)) {
                    if (kind == .counter and o.sum_kind) counter_sum_kind[i] = true;
                    return i;
                }
            }
            if (count.* >= cap) {
                if (kind == .zone) {
                    if (zone_count == overflow_id) return overflow_id;
                    zone_names[overflow_id] = "(zone table full)";
                    zone_count = overflow_id + 1;
                    return overflow_id;
                }
                return unregistered;
            }
            names[count.*] = o.name;
            if (kind == .counter) counter_sum_kind[count.*] = o.sum_kind;
            count.* += 1;
            return count.* - 1;
        }

        pub inline fn zone(comptime name: []const u8) Self.Zone {
            checkName(name);
            const S = struct {
                const key = name; // captures the name so every name gets its own static
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.zone, .{ .name = name });
            const d = depth;
            depth = d + 1;
            if (d < max_depth) child_ns[d] = 0;
            return .{ .id = S.id, .t0 = Clock.now() };
        }

        /// Zone id for a name known only at run time (a render graph pass). Call it when the name
        /// appears, not per frame, then start the zone with `zoneNamed`. The name is copied.
        pub fn zoneIdFor(name: []const u8) u16 {
            var i: u16 = 0;
            while (i < zone_count) : (i += 1) {
                if (std.mem.eql(u8, zone_names[i], name)) return i;
            }
            if (zone_count >= overflow_id) return register(.zone, .{ .name = name });
            const copy = fileio.uncounted.dupe(u8, name) catch return overflow_id;
            return register(.zone, .{ .name = copy });
        }

        pub inline fn zoneNamed(id: u16) Self.Zone {
            const d = depth;
            depth = d + 1;
            if (d < max_depth) child_ns[d] = 0;
            return .{ .id = id, .t0 = Clock.now() };
        }

        /// The profiler's clock, for time taken on other threads (see `zoneAdd`).
        pub inline fn nowNs() u64 {
            return Clock.now();
        }

        /// Adds `ns` measured elsewhere (a worker thread) to the zone `id` of this frame as one call.
        /// Main thread only, like the zones. The time counts as self time of the zone, and the
        /// enclosing zone's self time is not reduced, since the work may have run in parallel.
        pub fn zoneAdd(id: u16, ns: u64) void {
            z_ns[id] += ns;
            z_self[id] += ns;
            z_calls[id] += 1;
        }

        pub inline fn counter(comptime name: []const u8, value: anytype) void {
            checkName(name);
            const S = struct {
                const key = name; // captures the name so every name gets its own static
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.counter, .{ .name = name });
            if (S.id != unregistered) c_val[S.id] = toF64(value);
        }

        pub inline fn add(comptime name: []const u8, value: anytype) void {
            checkName(name);
            const S = struct {
                const key = name; // captures the name so every name gets its own static
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.counter, .{ .name = name, .sum_kind = true });
            if (S.id != unregistered) c_val[S.id] += toF64(value);
        }

        pub fn frameBegin() void {
            t_begin = Clock.now();
            if (t_prev_end == 0) t_prev_end = t_begin;
            @memset(z_ns[0..zone_count], 0);
            @memset(z_self[0..zone_count], 0);
            @memset(z_calls[0..zone_count], 0);
            depth = 0;
            for (0..counter_count) |i| if (counter_sum_kind[i]) {
                c_val[i] = 0;
            };
        }

        /// The frame time is the interval between consecutive frameEnd calls, so in a windowed run it
        /// includes waiting for vsync; the "frame" zone is the CPU work.
        pub fn frameEnd() void {
            const t = Clock.now();
            const ft = t -% t_prev_end;
            t_prev_end = t;
            ring_frame[ring_head] = satU32(ft);
            s_frame.add(ft);
            for (0..zone_count) |i| {
                const ns = z_ns[i];
                ring_z[i][ring_head] = satU32(ns);
                if (z_calls[i] > 0) {
                    s_zone[i].add(ns);
                    s_zone_self[i] += z_self[i];
                    s_zone_calls[i] += z_calls[i];
                }
            }
            for (0..counter_count) |i| {
                const v = c_val[i];
                c_last[i] = v;
                s_counter_sum[i] += v;
                if (v > s_counter_max[i]) s_counter_max[i] = v;
            }
            s_frames += 1;
            ring_head = (ring_head + 1) % ring_len;
        }

        /// Drops the whole-run statistics (the ring stays). Bench mode calls this after warmup.
        pub fn resetStats() void {
            s_frame.clear();
            s_gpu.clear();
            for (&s_zone) |*s| s.clear();
            @memset(&s_zone_self, 0);
            @memset(&s_zone_calls, 0);
            @memset(&s_counter_sum, 0);
            @memset(&s_counter_max, -std.math.inf(f64));
            s_frames = 0;
        }

        pub fn measuredFrames() u64 {
            return s_frames;
        }

        /// One finished GPU frame (nanoseconds), reported asynchronously by the backend.
        pub fn gpuSample(ns: u64) void {
            s_gpu.add(ns);
            Self.counter("gpu.ms", nsToMs(@floatFromInt(ns)));
        }

        fn zoneId(comptime name: []const u8) u16 {
            const S = struct {
                const key = name; // captures the name so every name gets its own static
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.zone, .{ .name = name });
            return S.id;
        }

        /// The busiest zones over the last 240 frames, by average time, most expensive first. Returns how many of `out` were filled.
        pub fn recentZones(out: []ZoneRow) usize {
            var scratch: [ring_len]u32 = undefined;
            var n: usize = 0;
            for (0..zone_count) |i| {
                const s = ringStats(&ring_z[i], &scratch);
                if (s.avg <= 0) continue;
                const row: ZoneRow = .{ .name = zone_names[i], .avg = s.avg, .p95 = s.p95, .max = s.max };
                var j = @min(n, out.len);
                if (j == out.len and row.avg <= out[j - 1].avg) continue;
                if (n < out.len) n += 1 else j -= 1;
                while (j > 0 and out[j - 1].avg < row.avg) : (j -= 1) {
                    if (j < out.len) out[j] = out[j - 1];
                }
                out[j] = row;
            }
            return n;
        }

        /// Frame times of the recent frames in ms, oldest first (for a plot). Returns how many were written.
        pub fn frameTimes(out: []f32) usize {
            const n = @min(out.len, ring_len);
            for (0..n) |i| {
                const idx = (ring_head + ring_len - n + i) % ring_len;
                out[i] = @floatCast(nsToMs(@floatFromInt(ring_frame[idx])));
            }
            return n;
        }

        /// Frame-time stats over the last 240 frames, in ms.
        pub fn recentFrame() Stats {
            var scratch: [ring_len]u32 = undefined;
            return ringStats(&ring_frame, &scratch);
        }

        /// Stats of one zone over the last 240 frames in which it ran, in ms.
        pub fn recentZone(comptime name: []const u8) Stats {
            var scratch: [ring_len]u32 = undefined;
            return ringStats(&ring_z[zoneId(name)], &scratch);
        }

        /// Totals of the most recently finished frame (valid until the next frameBegin).
        pub fn lastFrame(comptime name: []const u8) ZoneFrame {
            const id = zoneId(name);
            return .{ .ns = z_ns[id], .self_ns = z_self[id], .calls = z_calls[id] };
        }

        pub fn counterLast(comptime name: []const u8) f64 {
            const S = struct {
                const key = name; // captures the name so every name gets its own static
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.counter, .{ .name = name });
            return if (S.id == unregistered) 0 else c_last[S.id];
        }

        // ------------------------------------------------------------------ overlay

        pub fn toggleOverlay() void {
            overlay_on = !overlay_on;
        }

        pub fn overlayVisible() bool {
            return overlay_on;
        }

        pub fn overlayInit() void {
            var d = sdtx.Desc{};
            d.fonts[0] = sdtx.fontOric();
            d.logger = .{ .func = @import("sokol").log.func };
            sdtx.setup(d);
            overlay_ready = true;
        }

        /// Draws into the current pass (the swapchain pass). No allocation.
        pub fn drawOverlay(fb_w: i32, fb_h: i32) void {
            if (!overlay_on or !overlay_ready) return;
            const k: f32 = @max(1, @round(@as(f32, @floatFromInt(fb_h)) / 720.0));
            sdtx.canvas(@as(f32, @floatFromInt(fb_w)) / k, @as(f32, @floatFromInt(fb_h)) / k);
            sdtx.origin(1, 1);
            sdtx.font(0);
            sdtx.color3b(120, 255, 140);
            const fr = Self.recentFrame();
            const tick = Self.recentZone("tick");
            sdtx.print("frame {d:.2} ms avg  {d:.2} p95\n", .{ fr.avg, fr.p95 });
            sdtx.print("tick  {d:.2} ms avg  gpu {d:.2} ms\n", .{ tick.avg, Self.counterLast("gpu.ms") });
            sdtx.print("draws {d:.0}  passes {d:.0}  verts {d:.0}\n", .{ Self.counterLast("gpu.draws"), Self.counterLast("gpu.passes"), Self.counterLast("gfx.vertices") });
            sdtx.print("allocs/frame {d:.0}  live {d:.0} KB\n", .{ Self.counterLast("mem.allocs"), Self.counterLast("mem.live_kb") });
            var top_i: [8]u16 = undefined;
            var top_v: [8]f64 = @splat(-1);
            var scratch: [ring_len]u32 = undefined;
            for (0..zone_count) |i| {
                const s = ringStats(&ring_z[i], &scratch);
                if (s.avg <= 0) continue;
                var j: usize = 8;
                while (j > 0 and s.avg > top_v[j - 1]) j -= 1;
                if (j >= 8) continue;
                var m: usize = 7;
                while (m > j) : (m -= 1) {
                    top_v[m] = top_v[m - 1];
                    top_i[m] = top_i[m - 1];
                }
                top_v[j] = s.avg;
                top_i[j] = @intCast(i);
            }
            sdtx.color3b(255, 235, 120);
            for (0..8) |j| {
                if (top_v[j] < 0) break;
                sdtx.print("{d:>6.3} {s}\n", .{ top_v[j], zone_names[top_i[j]] });
            }
            sdtx.draw();
        }

        // ------------------------------------------------------------------ report

        fn writeStats(w: *std.Io.Writer, s: Stats) std.Io.Writer.Error!void {
            try w.print("{{\"avg\":{d:.6},\"p50\":{d:.6},\"p95\":{d:.6},\"max\":{d:.6}}}", .{ s.avg, s.p50, s.p95, s.max });
        }

        pub fn writeReport(w: *std.Io.Writer, info: ReportInfo) std.Io.Writer.Error!void {
            const nf: f64 = @floatFromInt(@max(s_frames, 1));
            try w.print("{{\n  \"version\": 1,\n  \"build\": \"{s}\",\n  \"backend\": \"{s}\",\n  \"resolution\": [{d}, {d}],\n", .{ info.build, info.backend, info.resolution.w, info.resolution.h });
            try w.print("  \"frames\": {d},\n  \"truncated\": {s},\n  \"frame_ms\": ", .{ s_frames, if (info.truncated) "true" else "false" });
            try writeStats(w, s_frame.statsMs());
            try w.writeAll(",\n  \"gpu_ms\": ");
            if (s_gpu.n == 0) try w.writeAll("null") else try writeStats(w, s_gpu.statsMs());
            try w.writeAll(",\n  \"zones\": {");
            var first = true;
            for (0..zone_count) |i| {
                const s = &s_zone[i];
                if (s.n == 0) continue;
                const st = s.statsMs();
                const self_avg = nsToMs(@as(f64, @floatFromInt(s_zone_self[i])) / @as(f64, @floatFromInt(s.n)));
                const cpf = @as(f64, @floatFromInt(s_zone_calls[i])) / nf;
                try w.print("{s}\n    \"{s}\": {{\"avg_ms\":{d:.6},\"p50_ms\":{d:.6},\"p95_ms\":{d:.6},\"max_ms\":{d:.6},\"self_avg_ms\":{d:.6},\"calls_per_frame\":{d:.3}}}", .{ if (first) "" else ",", zone_names[i], st.avg, st.p50, st.p95, st.max, self_avg, cpf });
                first = false;
            }
            try w.writeAll("\n  },\n  \"counters\": {");
            first = true;
            for (0..counter_count) |i| {
                if (s_frames == 0) break;
                try w.print("{s}\n    \"{s}\": {{\"avg\":{d:.4},\"max\":{d:.4}}}", .{ if (first) "" else ",", counter_names[i], s_counter_sum[i] / nf, s_counter_max[i] });
                first = false;
            }
            try w.writeAll("\n  }\n}\n");
        }
    };
}

const Real = Impl(enabled, SokolClock);

pub const Zone = Real.Zone;
pub const zone = Real.zone;
pub const zoneNamed = Real.zoneNamed;
pub const zoneIdFor = Real.zoneIdFor;
pub const nowNs = Real.nowNs;
pub const zoneAdd = Real.zoneAdd;
pub const counter = Real.counter;
pub const add = Real.add;
pub const frameBegin = Real.frameBegin;
pub const frameEnd = Real.frameEnd;
pub const resetStats = Real.resetStats;
pub const measuredFrames = Real.measuredFrames;
pub const gpuSample = Real.gpuSample;
pub const recentFrame = Real.recentFrame;
pub const recentZones = Real.recentZones;
pub const frameTimes = Real.frameTimes;
pub const recentZone = Real.recentZone;
pub const lastFrame = Real.lastFrame;
pub const counterLast = Real.counterLast;
pub const toggleOverlay = Real.toggleOverlay;
pub const overlayVisible = Real.overlayVisible;
pub const overlayInit = Real.overlayInit;
pub const drawOverlay = Real.drawOverlay;
pub const writeReport = Real.writeReport;

// ----------------------------------------------------------------------------- tests

fn FakeClock(comptime tag: u8) type {
    return struct {
        const unique = tag;
        var t: u64 = 1000;
        pub fn now() u64 {
            return t;
        }
    };
}

test "nested zones aggregate inclusive and self time" {
    const C = FakeClock(1);
    const P = Impl(true, C);
    P.frameBegin();
    const outer = P.zone("outer");
    C.t += 10;
    const inner = P.zone("inner");
    C.t += 30;
    inner.end();
    C.t += 5;
    const inner2 = P.zone("inner");
    C.t += 7;
    inner2.end();
    outer.end();
    P.frameEnd();
    const o = P.lastFrame("outer");
    const i = P.lastFrame("inner");
    try std.testing.expectEqual(@as(u64, 52), o.ns);
    try std.testing.expectEqual(@as(u64, 15), o.self_ns);
    try std.testing.expectEqual(@as(u32, 1), o.calls);
    try std.testing.expectEqual(@as(u64, 37), i.ns);
    try std.testing.expectEqual(@as(u64, 37), i.self_ns);
    try std.testing.expectEqual(@as(u32, 2), i.calls);
}

test "frame and zone percentiles" {
    const C = FakeClock(2);
    const P = Impl(true, C);
    // 100 frames, frame i takes i * 100 us, and a zone takes half of that.
    for (1..101) |i| {
        P.frameBegin();
        const z = P.zone("half");
        C.t += i * 50_000;
        z.end();
        C.t += i * 50_000;
        P.frameEnd();
    }
    const fr = P.recentFrame();
    try std.testing.expectApproxEqAbs(@as(f64, 5.05), fr.avg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), fr.p50, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 9.5), fr.p95, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), fr.max, 1e-9);
    const zs = P.recentZone("half");
    try std.testing.expectApproxEqAbs(@as(f64, 2.525), zs.avg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), zs.max, 1e-9);

    // Whole-run histogram: within one bucket (1/16) of the exact values, max exact.
    var buf: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try P.writeReport(&w, .{ .build = "Debug", .backend = "headless", .resolution = .{ .w = 1, .h = 1 }, .truncated = false });
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, w.buffered(), .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    const fm = root.get("frame_ms").?.object;
    try std.testing.expect(@abs(fm.get("p50").?.float - 5.0) < 5.0 / 16.0);
    try std.testing.expect(@abs(fm.get("p95").?.float - 9.5) < 9.5 / 16.0);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), fm.get("max").?.float, 1e-3);
    try std.testing.expect(root.get("gpu_ms").? == .null);
    try std.testing.expectEqual(@as(i64, 100), root.get("frames").?.integer);
}

test "histogram buckets are monotonic and bounded" {
    var prev: usize = 0;
    var v: u64 = 0;
    while (v < 1 << 20) : (v += 1) {
        const b = bucketIndex(v);
        try std.testing.expect(b >= prev and b < buckets);
        const mid = bucketMid(b);
        if (v >= 8) try std.testing.expect(@abs(@as(f64, @floatFromInt(mid)) - @as(f64, @floatFromInt(v))) <= @as(f64, @floatFromInt(v)) / 16.0 + 1);
        prev = b;
    }
    try std.testing.expect(bucketIndex(std.math.maxInt(u64)) == buckets - 1);
}

test "counter keeps its last value and add sums per frame" {
    const C = FakeClock(3);
    const P = Impl(true, C);
    P.frameBegin();
    P.counter("level", 3);
    P.counter("level", 7);
    P.add("spawned", 2);
    P.add("spawned", 5);
    P.frameEnd();
    try std.testing.expectEqual(@as(f64, 7), P.counterLast("level"));
    try std.testing.expectEqual(@as(f64, 7), P.counterLast("spawned"));
    // Next frame: level was not written, spawned restarts from zero.
    P.frameBegin();
    P.add("spawned", 1);
    P.frameEnd();
    try std.testing.expectEqual(@as(f64, 7), P.counterLast("level"));
    try std.testing.expectEqual(@as(f64, 1), P.counterLast("spawned"));

    var buf: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try P.writeReport(&w, .{ .build = "Debug", .backend = "headless", .resolution = .{ .w = 1, .h = 1 }, .truncated = true });
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, w.buffered(), .{});
    defer parsed.deinit();
    const cs = parsed.value.object.get("counters").?.object;
    try std.testing.expectEqual(@as(f64, 4.0), cs.get("spawned").?.object.get("avg").?.float);
    try std.testing.expectEqual(@as(f64, 7), cs.get("spawned").?.object.get("max").?.float);
    try std.testing.expect(parsed.value.object.get("truncated").?.bool);
}

test "gpu samples fill gpu_ms" {
    const C = FakeClock(4);
    const P = Impl(true, C);
    P.frameBegin();
    P.gpuSample(2_000_000);
    P.frameEnd();
    try std.testing.expectEqual(@as(f64, 2.0), P.counterLast("gpu.ms"));
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try P.writeReport(&w, .{ .build = "Debug", .backend = "METAL_MACOS", .resolution = .{ .w = 1, .h = 1 }, .truncated = false });
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, w.buffered(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("gpu_ms").? == .object);
}

test "disabled profiler compiles to nothing" {
    const C = FakeClock(5);
    const P = Impl(false, C);
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(P.Zone));
    P.frameBegin();
    const z = P.zone("anything");
    defer z.end();
    P.counter("c", 1);
    P.add("a", 2.5);
    P.frameEnd();
    P.resetStats();
    try std.testing.expectEqual(@as(u64, 0), P.measuredFrames());
}
