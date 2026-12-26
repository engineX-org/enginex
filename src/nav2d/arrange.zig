//! Turns the outline segments of all grown shapes into one list of segments that meet only at their end
//! points, by snap rounding on the 2^-8 pixel grid of `cdt.zig`.
//!
//! 1. Every proper crossing of two input segments is found once (a grid of buckets finds the pairs, the
//!    test is exact integer arithmetic) and rounded to the grid.
//! 2. The end points and the rounded crossings are the hot pixels. Each segment is cut at every hot
//!    pixel it touches, in order along the segment, and becomes a chain of segments between pixel centers.
//!
//! Two chains never cross, and two outlines that run side by side, one grid step apart or on top of
//! each other, are cut at the same pixels, so they cannot split each other again. The triangulation
//! then needs no crossing code.
const cdt = @import("cdt.zig");
const std = @import("std");

const P = cdt.P;
const I = [2]i64;

pub const Arrangement = struct {
    /// Hot pixel centers, sorted by x then y.
    pts: std.ArrayList(P) = .empty,
    /// Pairs of indices into `pts`, each pair once.
    segs: std.ArrayList([2]u32) = .empty,
    crossings: u32 = 0,

    pub fn deinit(a: *Arrangement, gpa: std.mem.Allocator) void {
        a.pts.deinit(gpa);
        a.segs.deinit(gpa);
    }
};

const cell: i64 = 64 * 256;

fn units(v: f64) i64 {
    return @intFromFloat(@round(v * cdt.grid));
}

fn side(a: I, b: I, c: I) i64 {
    const v = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
    return std.math.sign(v);
}

fn lessI(_: void, a: I, b: I) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

fn eqlI(a: I, b: I) bool {
    return a[0] == b[0] and a[1] == b[1];
}

fn touches(a: I, b: I, h: I) ?[2]f64 {
    var lo_v: f64 = 0;
    var lo_closed = true;
    var hi_v: f64 = 1;
    var hi_closed = true;
    inline for (0..2) |k| {
        const d = b[k] - a[k];
        const base = h[k] - a[k];
        if (d == 0) {
            if (base != 0) return null;
        } else {
            const den: f64 = @floatFromInt(2 * d);
            const n_lo: f64 = @floatFromInt(2 * base - 1);
            const n_hi: f64 = @floatFromInt(2 * base + 1);
            const l = if (d > 0) n_lo / den else n_hi / den;
            const l_closed = d > 0;
            const u = if (d > 0) n_hi / den else n_lo / den;
            const u_closed = d < 0;
            if (l > lo_v or (l == lo_v and !l_closed)) {
                lo_v = l;
                lo_closed = l_closed;
            }
            if (u < hi_v or (u == hi_v and !u_closed)) {
                hi_v = u;
                hi_closed = u_closed;
            }
        }
    }
    if (lo_v > hi_v) return null;
    if (lo_v == hi_v and !(lo_closed and hi_closed)) return null;
    return .{ lo_v, hi_v };
}

fn crossingPixel(a1: I, b1: I, a2: I, b2: I) I {
    const e1: i128 = (b1[0] - a1[0]);
    const f1: i128 = (b1[1] - a1[1]);
    var d1: i128 = e1 * (a2[1] - a1[1]) - f1 * (a2[0] - a1[0]);
    var d2: i128 = e1 * (b2[1] - a1[1]) - f1 * (b2[0] - a1[0]);
    var den = d1 - d2;
    if (den < 0) {
        den = -den;
        d1 = -d1;
        d2 = -d2;
    }
    const nx: i128 = @as(i128, a2[0]) * den + @as(i128, b2[0] - a2[0]) * d1;
    const ny: i128 = @as(i128, a2[1]) * den + @as(i128, b2[1] - a2[1]) * d1;
    return .{
        @intCast(@divFloor(2 * nx + den, 2 * den)),
        @intCast(@divFloor(2 * ny + den, 2 * den)),
    };
}

const Hit = struct { t0: f64, t1: f64, id: u32 };

fn lessHit(_: void, a: Hit, b: Hit) bool {
    if (a.t0 != b.t0) return a.t0 < b.t0;
    if (a.t1 != b.t1) return a.t1 < b.t1;
    return a.id < b.id;
}

const Buckets = struct {
    origin: I,
    cols: i64,
    rows: i64,
    start: []u32,
    items: []u32,

    fn deinit(b: *Buckets, gpa: std.mem.Allocator) void {
        gpa.free(b.start);
        gpa.free(b.items);
    }

    fn cellX(b: *const Buckets, x: i64) i64 {
        return std.math.clamp(@divFloor(x - b.origin[0], cell), 0, b.cols - 1);
    }

    fn cellY(b: *const Buckets, y: i64) i64 {
        return std.math.clamp(@divFloor(y - b.origin[1], cell), 0, b.rows - 1);
    }
};

fn bucketize(gpa: std.mem.Allocator, lo: []const I, hi: []const I, origin: I, extent: I) !Buckets {
    var b: Buckets = .{
        .origin = origin,
        .cols = @divFloor(extent[0], cell) + 1,
        .rows = @divFloor(extent[1], cell) + 1,
        .start = &.{},
        .items = &.{},
    };
    const n: usize = @intCast(b.cols * b.rows);
    b.start = try gpa.alloc(u32, n + 1);
    errdefer gpa.free(b.start);
    @memset(b.start, 0);
    var cursor: []u32 = &.{};
    defer if (cursor.len > 0) gpa.free(cursor);
    for (0..2) |pass| {
        if (pass == 1) {
            var sum: u32 = 0;
            for (b.start) |*c| {
                const k = c.*;
                c.* = sum;
                sum += k;
            }
            b.items = try gpa.alloc(u32, sum);
            cursor = try gpa.dupe(u32, b.start);
        }
        for (lo, hi, 0..) |l, h, i| {
            var y = b.cellY(l[1]);
            const y1 = b.cellY(h[1]);
            while (y <= y1) : (y += 1) {
                var x = b.cellX(l[0]);
                const x1 = b.cellX(h[0]);
                while (x <= x1) : (x += 1) {
                    const ci: usize = @intCast(y * b.cols + x);
                    if (pass == 0) {
                        b.start[ci] += 1;
                    } else {
                        b.items[cursor[ci]] = @intCast(i);
                        cursor[ci] += 1;
                    }
                }
            }
        }
    }
    return b;
}

/// `input` holds segments with both end points on the grid.
pub fn build(gpa: std.mem.Allocator, input: []const [2]P) !Arrangement {
    var out: Arrangement = .{};
    errdefer out.deinit(gpa);

    var segs: std.ArrayList([2]I) = .empty;
    defer segs.deinit(gpa);
    for (input) |s| {
        const a: I = .{ units(s[0].x), units(s[0].y) };
        const b: I = .{ units(s[1].x), units(s[1].y) };
        if (!eqlI(a, b)) try segs.append(gpa, .{ a, b });
    }
    if (segs.items.len == 0) return out;

    const n = segs.items.len;
    const lo = try gpa.alloc(I, n);
    defer gpa.free(lo);
    const hi = try gpa.alloc(I, n);
    defer gpa.free(hi);
    var min_p: I = segs.items[0][0];
    var max_p: I = segs.items[0][0];
    for (segs.items, 0..) |s, i| {
        lo[i] = .{ @min(s[0][0], s[1][0]), @min(s[0][1], s[1][1]) };
        hi[i] = .{ @max(s[0][0], s[1][0]), @max(s[0][1], s[1][1]) };
        min_p = .{ @min(min_p[0], lo[i][0]), @min(min_p[1], lo[i][1]) };
        max_p = .{ @max(max_p[0], hi[i][0]), @max(max_p[1], hi[i][1]) };
    }
    const extent: I = .{ max_p[0] - min_p[0], max_p[1] - min_p[1] };

    var hot: std.ArrayList(I) = .empty;
    defer hot.deinit(gpa);
    for (segs.items) |s| {
        try hot.append(gpa, s[0]);
        try hot.append(gpa, s[1]);
    }

    var seg_buckets = try bucketize(gpa, lo, hi, min_p, extent);
    defer seg_buckets.deinit(gpa);
    var cy: i64 = 0;
    while (cy < seg_buckets.rows) : (cy += 1) {
        var cx: i64 = 0;
        while (cx < seg_buckets.cols) : (cx += 1) {
            const ci: usize = @intCast(cy * seg_buckets.cols + cx);
            const list = seg_buckets.items[seg_buckets.start[ci]..seg_buckets.start[ci + 1]];
            for (list, 0..) |i, k| {
                for (list[k + 1 ..]) |j| {
                    const first_x = @max(seg_buckets.cellX(lo[i][0]), seg_buckets.cellX(lo[j][0]));
                    const first_y = @max(seg_buckets.cellY(lo[i][1]), seg_buckets.cellY(lo[j][1]));
                    if (first_x != cx or first_y != cy) continue;
                    if (hi[i][0] < lo[j][0] or hi[j][0] < lo[i][0] or hi[i][1] < lo[j][1] or hi[j][1] < lo[i][1]) continue;
                    const a1 = segs.items[i][0];
                    const b1 = segs.items[i][1];
                    const a2 = segs.items[j][0];
                    const b2 = segs.items[j][1];
                    const o1 = side(a1, b1, a2);
                    const o2 = side(a1, b1, b2);
                    const o3 = side(a2, b2, a1);
                    const o4 = side(a2, b2, b1);
                    if (o1 * o2 >= 0 or o3 * o4 >= 0) continue;
                    try hot.append(gpa, crossingPixel(a1, b1, a2, b2));
                    out.crossings += 1;
                }
            }
        }
    }

    std.mem.sort(I, hot.items, {}, lessI);
    var m: usize = 0;
    for (hot.items) |h| {
        if (m == 0 or !eqlI(hot.items[m - 1], h)) {
            hot.items[m] = h;
            m += 1;
        }
    }
    hot.shrinkRetainingCapacity(m);
    for (hot.items) |h| try out.pts.append(gpa, .{ .x = @as(f64, @floatFromInt(h[0])) / cdt.grid, .y = @as(f64, @floatFromInt(h[1])) / cdt.grid });

    const hlo = try gpa.dupe(I, hot.items);
    defer gpa.free(hlo);
    var all_min = min_p;
    var all_max = max_p;
    for (hot.items) |h| {
        all_min = .{ @min(all_min[0], h[0]), @min(all_min[1], h[1]) };
        all_max = .{ @max(all_max[0], h[0]), @max(all_max[1], h[1]) };
    }
    var hot_buckets = try bucketize(gpa, hlo, hlo, all_min, .{ all_max[0] - all_min[0], all_max[1] - all_min[1] });
    defer hot_buckets.deinit(gpa);

    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(gpa);
    var keys: std.ArrayList(u64) = .empty;
    defer keys.deinit(gpa);
    for (segs.items, 0..) |s, si| {
        hits.clearRetainingCapacity();
        const a = s[0];
        const b = s[1];
        var y = hot_buckets.cellY(lo[si][1] - 1);
        const y1 = hot_buckets.cellY(hi[si][1] + 1);
        while (y <= y1) : (y += 1) {
            var x = hot_buckets.cellX(lo[si][0] - 1);
            const x1 = hot_buckets.cellX(hi[si][0] + 1);
            while (x <= x1) : (x += 1) {
                const ci: usize = @intCast(y * hot_buckets.cols + x);
                for (hot_buckets.items[hot_buckets.start[ci]..hot_buckets.start[ci + 1]]) |h| {
                    const hp = hot.items[h];
                    const span = touches(a, b, hp) orelse continue;
                    try hits.append(gpa, .{ .t0 = span[0], .t1 = span[1], .id = h });
                }
            }
        }
        std.mem.sort(Hit, hits.items, {}, lessHit);
        var prev: ?u32 = null;
        for (hits.items) |hit| {
            if (prev) |p| {
                if (p != hit.id) try keys.append(gpa, (@as(u64, @min(p, hit.id)) << 32) | @max(p, hit.id));
            }
            prev = hit.id;
        }
    }
    std.mem.sort(u64, keys.items, {}, std.sort.asc(u64));
    var last: ?u64 = null;
    for (keys.items) |k| {
        if (last != null and last.? == k) continue;
        last = k;
        try out.segs.append(gpa, .{ @intCast(k >> 32), @intCast(k & 0xffff_ffff) });
    }
    return out;
}
