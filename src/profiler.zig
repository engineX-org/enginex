// zlinter-disable no_empty_block - with the profiler compiled out every probe is a function that does nothing
// zlinter-disable no_global_vars - there is one profiler per process: a zone or a counter is a static of its call site, which has no run in reach, and they all read one clock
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
//! Build with `-Dprofiler=false` and every call compiles to nothing.
//!
//! The zones and counters of the frame in progress and the table of names are process-wide, because a
//! zone is opened from code that has no run to ask. What a run measured is its `Stats`, which a game
//! reads as `ctx.run.profiler`:
//!
//!     const tick = ctx.run.profiler.recentZone("tick");
//!
//! `Stats` keeps two things:
//!  * A ring of the last `ring_len` frames (per-zone totals and the frame time) for the overlay and
//!    the `recent*` queries.
//!  * Whole-run accumulators for the bench report: running sum and max, plus a log-bucketed
//!    histogram (8 sub-buckets per octave, so percentiles are within about 6% and exact below
//!    8 ns) per zone, for the frame time and for the GPU time. Percentiles therefore cover
//!    every measured frame, not just the last `ring_len`.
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

/// The spread of a frame time or a zone time, in ms.
pub const Summary = struct { avg: f64 = 0, p50: f64 = 0, p95: f64 = 0, max: f64 = 0 };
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

/// Puts the profiler back on the real clock. The app loop calls it when a run ends.
pub fn useRealClock() void {
    SokolClock.fixed_ns = null;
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

    fn statsMs(s: *const Series) Summary {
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

fn ringStats(vals: []const u32, scratch: []u32) Summary {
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
        pub inline fn lastFrame(comptime _: []const u8) ZoneFrame {
            return .{};
        }
        pub const Stats = struct {
            gpa: std.mem.Allocator,

            pub fn create(o: struct { gpa: std.mem.Allocator }) !*Self.Stats {
                const s = try o.gpa.create(Self.Stats);
                s.* = .{ .gpa = o.gpa };
                return s;
            }
            pub fn destroy(s: *Self.Stats) void {
                s.gpa.destroy(s);
            }
            pub inline fn frameBegin(_: *Self.Stats) void {}
            pub inline fn frameEnd(_: *Self.Stats) void {}
            pub inline fn reset(_: *Self.Stats) void {}
            pub inline fn gpuSample(_: *Self.Stats, _: u64) void {}
            pub inline fn measuredFrames(_: *const Self.Stats) u64 {
                return 0;
            }
            pub inline fn recentFrame(_: *const Self.Stats) Summary {
                return .{};
            }
            pub fn recentZones(_: *const Self.Stats, _: []ZoneRow) usize {
                return 0;
            }
            pub fn frameTimes(_: *const Self.Stats, _: []f32) usize {
                return 0;
            }
            pub inline fn recentZone(_: *const Self.Stats, comptime _: []const u8) Summary {
                return .{};
            }
            pub inline fn counterLast(_: *const Self.Stats, comptime _: []const u8) f64 {
                return 0;
            }
            pub inline fn toggleOverlay(_: *Self.Stats) void {}
            pub inline fn overlayVisible(_: *const Self.Stats) bool {
                return false;
            }
            pub inline fn overlayInit() void {}
            pub inline fn drawOverlay(_: *const Self.Stats, _: i32, _: i32) void {}
            pub fn writeReport(_: *const Self.Stats, _: *std.Io.Writer, _: ReportInfo) std.Io.Writer.Error!void {}
        };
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

        fn zoneId(comptime name: []const u8) u16 {
            const S = struct {
                const key = name;
                var id: u16 = unregistered;
            };
            if (S.id == unregistered) S.id = register(.zone, .{ .name = name });
            return S.id;
        }

        /// Totals of a zone in the frame in progress. After `Stats.frameEnd` they are the totals of the finished frame,
        /// until the next `Stats.frameBegin`.
        pub fn lastFrame(comptime name: []const u8) ZoneFrame {
            const id = zoneId(name);
            return .{ .ns = z_ns[id], .self_ns = z_self[id], .calls = z_calls[id] };
        }

        /// What one run measured: the last `ring_len` frames and the totals since `reset`. The zones and counters of the
        /// frame in progress are process-wide; `frameEnd` adds them to this.
        pub const Stats = struct {
            gpa: std.mem.Allocator,
            ring_z: [max_zones][ring_len]u32 = @splat(@splat(0)),
            ring_frame: [ring_len]u32 = @splat(0),
            ring_head: usize = 0,
            frame_series: Series = .{},
            gpu_series: Series = .{},
            zone_series: [max_zones]Series = @splat(.{}),
            zone_self: [max_zones]u64 = @splat(0),
            zone_calls: [max_zones]u64 = @splat(0),
            counter_sum: [max_counters]f64 = @splat(0),
            counter_max: [max_counters]f64 = @splat(-std.math.inf(f64)),
            frames: u64 = 0,
            counter_last: [max_counters]f64 = @splat(0),
            prev_end: u64 = 0,
            overlay_on: bool = false,

            /// Starts with nothing measured, and clears the frame in progress, so a run does not see the zones and
            /// counters of the run before it.
            pub fn create(o: struct { gpa: std.mem.Allocator }) !*Self.Stats {
                const s = try o.gpa.create(Self.Stats);
                s.* = .{ .gpa = o.gpa };
                @memset(&z_ns, 0);
                @memset(&z_self, 0);
                @memset(&z_calls, 0);
                @memset(&c_val, 0);
                depth = 0;
                return s;
            }

            pub fn destroy(s: *Self.Stats) void {
                s.gpa.destroy(s);
            }

            pub fn frameBegin(s: *Self.Stats) void {
                if (s.prev_end == 0) s.prev_end = Clock.now();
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
            pub fn frameEnd(s: *Self.Stats) void {
                const t = Clock.now();
                const ft = t -% s.prev_end;
                s.prev_end = t;
                const head = s.ring_head;
                s.ring_frame[head] = satU32(ft);
                s.frame_series.add(ft);
                const zones: usize = zone_count;
                for (z_ns[0..zones], s.ring_z[0..zones]) |ns, *ring| ring[head] = satU32(ns);
                for (z_ns[0..zones], z_self[0..zones], z_calls[0..zones], s.zone_series[0..zones], s.zone_self[0..zones], s.zone_calls[0..zones]) |ns, self_ns, calls, *series, *self_sum, *calls_sum| {
                    if (calls == 0) continue;
                    series.add(ns);
                    self_sum.* += self_ns;
                    calls_sum.* += calls;
                }
                const counters: usize = counter_count;
                for (c_val[0..counters], s.counter_last[0..counters], s.counter_sum[0..counters], s.counter_max[0..counters]) |v, *last, *sum, *max| {
                    last.* = v;
                    sum.* += v;
                    if (v > max.*) max.* = v;
                }
                s.frames += 1;
                s.ring_head = (head + 1) % ring_len;
            }

            /// Drops the totals (the ring stays). Bench mode calls this after warmup.
            pub fn reset(s: *Self.Stats) void {
                s.frame_series.clear();
                s.gpu_series.clear();
                for (&s.zone_series) |*z| z.clear();
                @memset(&s.zone_self, 0);
                @memset(&s.zone_calls, 0);
                @memset(&s.counter_sum, 0);
                @memset(&s.counter_max, -std.math.inf(f64));
                s.frames = 0;
            }

            pub fn measuredFrames(s: *const Self.Stats) u64 {
                return s.frames;
            }

            /// One finished GPU frame (nanoseconds), reported asynchronously by the backend.
            pub fn gpuSample(s: *Self.Stats, ns: u64) void {
                s.gpu_series.add(ns);
                Self.counter("gpu.ms", nsToMs(@floatFromInt(ns)));
            }

            /// The busiest zones over the last `ring_len` frames, by average time, most expensive first. Returns how many of `out` were filled.
            pub fn recentZones(s: *const Self.Stats, out: []ZoneRow) usize {
                var scratch: [ring_len]u32 = undefined;
                var n: usize = 0;
                for (0..zone_count) |i| {
                    const st = ringStats(&s.ring_z[i], &scratch);
                    if (st.avg <= 0) continue;
                    const row: ZoneRow = .{ .name = zone_names[i], .avg = st.avg, .p95 = st.p95, .max = st.max };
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
            pub fn frameTimes(s: *const Self.Stats, out: []f32) usize {
                const n = @min(out.len, ring_len);
                for (0..n) |i| {
                    const idx = (s.ring_head + ring_len - n + i) % ring_len;
                    out[i] = @floatCast(nsToMs(@floatFromInt(s.ring_frame[idx])));
                }
                return n;
            }

            /// Frame-time stats over the last `ring_len` frames, in ms.
            pub fn recentFrame(s: *const Self.Stats) Summary {
                var scratch: [ring_len]u32 = undefined;
                return ringStats(&s.ring_frame, &scratch);
            }

            /// Stats of one zone over the last `ring_len` frames in which it ran, in ms.
            pub fn recentZone(s: *const Self.Stats, comptime name: []const u8) Summary {
                var scratch: [ring_len]u32 = undefined;
                return ringStats(&s.ring_z[zoneId(name)], &scratch);
            }

            /// The counter's value when the last `frameEnd` ran.
            pub fn counterLast(s: *const Self.Stats, comptime name: []const u8) f64 {
                const S = struct {
                    const key = name;
                    var id: u16 = unregistered;
                };
                if (S.id == unregistered) S.id = register(.counter, .{ .name = name });
                return if (S.id == unregistered) 0 else s.counter_last[S.id];
            }

            pub fn toggleOverlay(s: *Self.Stats) void {
                s.overlay_on = !s.overlay_on;
            }

            pub fn overlayVisible(s: *const Self.Stats) bool {
                return s.overlay_on;
            }

            /// Sets up the overlay's text. `gfx` calls it when it has made the graphics device.
            pub fn overlayInit() void {
                var d = sdtx.Desc{};
                d.fonts[0] = sdtx.fontOric();
                d.logger = .{ .func = @import("sokol").log.func };
                sdtx.setup(d);
            }

            /// Draws into the current pass (the swapchain pass). No allocation.
            pub fn drawOverlay(s: *const Self.Stats, fb_w: i32, fb_h: i32) void {
                if (!s.overlay_on) return;
                const k: f32 = @max(1, @round(@as(f32, @floatFromInt(fb_h)) / 720.0));
                sdtx.canvas(@as(f32, @floatFromInt(fb_w)) / k, @as(f32, @floatFromInt(fb_h)) / k);
                sdtx.origin(1, 1);
                sdtx.font(0);
                sdtx.color3b(120, 255, 140);
                const fr = s.recentFrame();
                const tick = s.recentZone("tick");
                sdtx.print("frame {d:.2} ms avg  {d:.2} p95\n", .{ fr.avg, fr.p95 });
                sdtx.print("tick  {d:.2} ms avg  gpu {d:.2} ms\n", .{ tick.avg, s.counterLast("gpu.ms") });
                sdtx.print("draws {d:.0}  passes {d:.0}  verts {d:.0}\n", .{ s.counterLast("gpu.draws"), s.counterLast("gpu.passes"), s.counterLast("gfx.vertices") });
                sdtx.print("allocs/frame {d:.0}  live {d:.0} KB\n", .{ s.counterLast("mem.allocs"), s.counterLast("mem.live_kb") });
                var top_i: [8]u16 = undefined;
                var top_v: [8]f64 = @splat(-1);
                var scratch: [ring_len]u32 = undefined;
                for (0..zone_count) |i| {
                    const st = ringStats(&s.ring_z[i], &scratch);
                    if (st.avg <= 0) continue;
                    var j: usize = 8;
                    while (j > 0 and st.avg > top_v[j - 1]) j -= 1;
                    if (j >= 8) continue;
                    var m: usize = 7;
                    while (m > j) : (m -= 1) {
                        top_v[m] = top_v[m - 1];
                        top_i[m] = top_i[m - 1];
                    }
                    top_v[j] = st.avg;
                    top_i[j] = @intCast(i);
                }
                sdtx.color3b(255, 235, 120);
                for (0..8) |j| {
                    if (top_v[j] < 0) break;
                    sdtx.print("{d:>6.3} {s}\n", .{ top_v[j], zone_names[top_i[j]] });
                }
                sdtx.draw();
            }

            fn writeSummary(w: *std.Io.Writer, v: Summary) std.Io.Writer.Error!void {
                try w.print("{{\"avg\":{d:.6},\"p50\":{d:.6},\"p95\":{d:.6},\"max\":{d:.6}}}", .{ v.avg, v.p50, v.p95, v.max });
            }

            pub fn writeReport(s: *const Self.Stats, w: *std.Io.Writer, info: ReportInfo) std.Io.Writer.Error!void {
                const nf: f64 = @floatFromInt(@max(s.frames, 1));
                try w.print("{{\n  \"version\": 1,\n  \"build\": \"{s}\",\n  \"backend\": \"{s}\",\n  \"resolution\": [{d}, {d}],\n", .{ info.build, info.backend, info.resolution.w, info.resolution.h });
                try w.print("  \"frames\": {d},\n  \"truncated\": {s},\n  \"frame_ms\": ", .{ s.frames, if (info.truncated) "true" else "false" });
                try writeSummary(w, s.frame_series.statsMs());
                try w.writeAll(",\n  \"gpu_ms\": ");
                if (s.gpu_series.n == 0) try w.writeAll("null") else try writeSummary(w, s.gpu_series.statsMs());
                try w.writeAll(",\n  \"zones\": {");
                var first = true;
                for (0..zone_count) |i| {
                    const z = &s.zone_series[i];
                    if (z.n == 0) continue;
                    const st = z.statsMs();
                    const self_avg = nsToMs(@as(f64, @floatFromInt(s.zone_self[i])) / @as(f64, @floatFromInt(z.n)));
                    const cpf = @as(f64, @floatFromInt(s.zone_calls[i])) / nf;
                    try w.print("{s}\n    \"{s}\": {{\"avg_ms\":{d:.6},\"p50_ms\":{d:.6},\"p95_ms\":{d:.6},\"max_ms\":{d:.6},\"self_avg_ms\":{d:.6},\"calls_per_frame\":{d:.3}}}", .{ if (first) "" else ",", zone_names[i], st.avg, st.p50, st.p95, st.max, self_avg, cpf });
                    first = false;
                }
                try w.writeAll("\n  },\n  \"counters\": {");
                first = true;
                for (0..counter_count) |i| {
                    if (s.frames == 0) break;
                    try w.print("{s}\n    \"{s}\": {{\"avg\":{d:.4},\"max\":{d:.4}}}", .{ if (first) "" else ",", counter_names[i], s.counter_sum[i] / nf, s.counter_max[i] });
                    first = false;
                }
                try w.writeAll("\n  }\n}\n");
            }
        };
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
pub const lastFrame = Real.lastFrame;
pub const Stats = Real.Stats;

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
    const st = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer st.destroy();
    st.frameBegin();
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
    st.frameEnd();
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
    const st = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer st.destroy();
    // 100 frames, frame i takes i * 100 us, and a zone takes half of that.
    for (1..101) |i| {
        st.frameBegin();
        const z = P.zone("half");
        C.t += i * 50_000;
        z.end();
        C.t += i * 50_000;
        st.frameEnd();
    }
    const fr = st.recentFrame();
    try std.testing.expectApproxEqAbs(@as(f64, 5.05), fr.avg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), fr.p50, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 9.5), fr.p95, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), fr.max, 1e-9);
    const zs = st.recentZone("half");
    try std.testing.expectApproxEqAbs(@as(f64, 2.525), zs.avg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), zs.max, 1e-9);

    // Whole-run histogram: within one bucket (1/16) of the exact values, max exact.
    var buf: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try st.writeReport(&w, .{ .build = "Debug", .backend = "headless", .resolution = .{ .w = 1, .h = 1 }, .truncated = false });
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
    const st = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer st.destroy();
    st.frameBegin();
    P.counter("level", 3);
    P.counter("level", 7);
    P.add("spawned", 2);
    P.add("spawned", 5);
    st.frameEnd();
    try std.testing.expectEqual(@as(f64, 7), st.counterLast("level"));
    try std.testing.expectEqual(@as(f64, 7), st.counterLast("spawned"));
    // Next frame: level was not written, spawned restarts from zero.
    st.frameBegin();
    P.add("spawned", 1);
    st.frameEnd();
    try std.testing.expectEqual(@as(f64, 7), st.counterLast("level"));
    try std.testing.expectEqual(@as(f64, 1), st.counterLast("spawned"));

    var buf: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try st.writeReport(&w, .{ .build = "Debug", .backend = "headless", .resolution = .{ .w = 1, .h = 1 }, .truncated = true });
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
    const st = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer st.destroy();
    st.frameBegin();
    st.gpuSample(2_000_000);
    st.frameEnd();
    try std.testing.expectEqual(@as(f64, 2.0), st.counterLast("gpu.ms"));
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try st.writeReport(&w, .{ .build = "Debug", .backend = "METAL_MACOS", .resolution = .{ .w = 1, .h = 1 }, .truncated = false });
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, w.buffered(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("gpu_ms").? == .object);
}

test "a run's statistics start empty after another run in the same process" {
    const C = FakeClock(6);
    const P = Impl(true, C);
    const first = try P.Stats.create(.{ .gpa = std.testing.allocator });
    first.frameBegin();
    P.counter("enemies", 12);
    const z = P.zone("work");
    C.t += 40;
    z.end();
    first.frameEnd();
    try std.testing.expectEqual(@as(f64, 12), first.counterLast("enemies"));
    first.destroy();

    const second = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer second.destroy();
    try std.testing.expectEqual(@as(u64, 0), second.measuredFrames());
    second.frameBegin();
    second.frameEnd();
    try std.testing.expectEqual(@as(u64, 1), second.measuredFrames());
    try std.testing.expectEqual(@as(f64, 0), second.counterLast("enemies"));
    try std.testing.expectEqual(@as(u32, 0), P.lastFrame("work").calls);
    try std.testing.expectEqual(@as(f64, 0), second.recentZone("work").avg);
}

test "disabled profiler compiles to nothing" {
    const C = FakeClock(5);
    const P = Impl(false, C);
    const st = try P.Stats.create(.{ .gpa = std.testing.allocator });
    defer st.destroy();
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(P.Zone));
    st.frameBegin();
    const z = P.zone("anything");
    defer z.end();
    P.counter("c", 1);
    P.add("a", 2.5);
    st.frameEnd();
    st.reset();
    try std.testing.expectEqual(@as(u64, 0), st.measuredFrames());
}
