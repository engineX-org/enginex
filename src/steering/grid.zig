//! Uniform spatial grid for neighbour search, rebuilt every tick by a counting sort.
//!
//! `Grid(D, T)` holds items of type `T` at points of `D` dimensions (2 or 3). The cell edge is at
//! least the query radius, so every neighbour of a point lies in the block of 3^D cells around it.
//! The items are stored sorted by cell in one flat array, and the cells along x are adjacent, so the
//! block is 3^(D-1) contiguous ranges of `items`, one per row.
//!
//! The grid covers a box that `fit` sets each tick, so the world needs no fixed size: it may hold
//! negative coordinates and may grow. A point outside the box counts as in the nearest edge cell,
//! and a query still finds every neighbour within the cell edge. When the box needs more cells
//! than `configure` made room for, the cell edge grows until it fits.
//!
//! Build in two passes over the points, in the same order both times:
//! `begin()`, then `count`/`countAtomic` for every point, `finishCount()`, then
//! `place`/`placeAtomic` for every point.
//! The plain calls give the same layout on every run. The atomic ones may run on many threads, and
//! the order of items inside a cell then depends on thread timing. No call allocates after
//! `configure`.
const std = @import("std");

pub const Range = struct { lo: u32, hi: u32 };

pub fn Grid(comptime dim_count: u2, T: type) type {
    if (dim_count < 2) @compileError("steering.Grid: D is 2 or 3");
    return struct {
        const Self = @This();
        pub const dims = dim_count;
        pub const Point = [dims]f32;
        pub const rows = if (dims == 2) 3 else 9;

        origin: Point = @splat(0),
        cell: f32 = 1,
        inv: f32 = 1,
        size: [dims]u32 = @splat(1),
        start: []u32 = &.{},
        cursor: []u32 = &.{},
        items: []T = &.{},
        n: u32 = 0,

        cap_cells: usize = 0,
        cap_items: usize = 0,

        pub fn deinit(g: *Self, alloc: std.mem.Allocator) void {
            if (g.cap_cells > 0) {
                alloc.free(g.start.ptr[0 .. g.cap_cells + 1]);
                alloc.free(g.cursor.ptr[0..g.cap_cells]);
            }
            if (g.cap_items > 0) alloc.free(g.items.ptr[0..g.cap_items]);
            g.* = .{};
        }

        /// Makes room for `max_cells` cells and `max_items` points. Allocates only when a buffer has
        /// to grow. Call it when the capacity changes, not per tick. `fit` must follow before the
        /// next build.
        pub fn configure(g: *Self, alloc: std.mem.Allocator, max_cells: usize, max_items: usize) !void {
            const cells = @max(max_cells, 1);
            if (cells > g.cap_cells) {
                const start = try alloc.alloc(u32, cells + 1);
                errdefer alloc.free(start);
                const cursor = try alloc.alloc(u32, cells);
                if (g.cap_cells > 0) {
                    alloc.free(g.start.ptr[0 .. g.cap_cells + 1]);
                    alloc.free(g.cursor.ptr[0..g.cap_cells]);
                }
                g.start.ptr = start.ptr;
                g.cursor.ptr = cursor.ptr;
                g.cap_cells = cells;
            }
            if (max_items > g.cap_items) {
                const items = try alloc.alloc(T, max_items);
                if (g.cap_items > 0) alloc.free(g.items.ptr[0..g.cap_items]);
                g.items.ptr = items.ptr;
                g.cap_items = max_items;
            }
            g.items.len = max_items;
            g.start.len = 1;
            g.cursor.len = 0;
            g.n = 0;
        }

        /// Covers the box `lo` to `hi` with cells of edge `cell` or more. If that needs more than the
        /// cells `configure` made room for, the edge grows by a fixed factor until it fits. Does not
        /// allocate.
        pub fn fit(g: *Self, lo: Point, hi: Point, cell: f32) void {
            std.debug.assert(g.cap_cells > 0 and cell > 0);
            var edge = cell;
            const cap: f32 = @floatFromInt(g.cap_cells);
            while (true) {
                var cells: f32 = 1;
                inline for (0..dims) |a| {
                    const extent = @max(hi[a] - lo[a], 0);
                    const n = @min(@max(@ceil(extent / edge), 1), cap + 1);
                    g.size[a] = @intFromFloat(n);
                    cells *= n;
                }
                if (cells <= cap) break;
                edge *= 1.25;
            }
            g.origin = lo;
            g.cell = edge;
            g.inv = 1.0 / edge;
            var total: usize = 1;
            inline for (0..dims) |a| total *= g.size[a];
            g.start.len = total + 1;
            g.cursor.len = total;
            g.n = 0;
        }

        pub inline fn cellAt(g: *const Self, comptime axis: usize, v: f32) u32 {
            const f = @max(0.0, @min((v - g.origin[axis]) * g.inv, @as(f32, @floatFromInt(g.size[axis] - 1))));
            return @intFromFloat(f);
        }

        inline fn cellOf(g: *const Self, p: Point) usize {
            if (dims == 2) return @as(usize, g.cellAt(1, p[1])) * g.size[0] + g.cellAt(0, p[0]);
            return (@as(usize, g.cellAt(2, p[2])) * g.size[1] + g.cellAt(1, p[1])) * g.size[0] + g.cellAt(0, p[0]);
        }

        pub fn begin(g: *Self) void {
            @memset(g.cursor, 0);
            g.n = 0;
        }

        pub inline fn count(g: *Self, p: Point) void {
            g.cursor[g.cellOf(p)] += 1;
        }

        pub inline fn countAtomic(g: *Self, p: Point) void {
            _ = @atomicRmw(u32, &g.cursor[g.cellOf(p)], .Add, 1, .monotonic);
        }

        pub fn finishCount(g: *Self) void {
            var sum: u32 = 0;
            for (g.cursor, 0..) |*c, i| {
                g.start[i] = sum;
                sum += c.*;
                c.* = g.start[i];
            }
            g.start[g.cursor.len] = sum;
            g.n = sum;
        }

        pub inline fn place(g: *Self, p: Point, item: T) void {
            const c = g.cellOf(p);
            const slot = g.cursor[c];
            g.cursor[c] = slot + 1;
            g.items[slot] = item;
        }

        pub inline fn placeAtomic(g: *Self, p: Point, item: T) void {
            const c = g.cellOf(p);
            const slot = @atomicRmw(u32, &g.cursor[c], .Add, 1, .monotonic);
            g.items[slot] = item;
        }

        /// Serial build from parallel slices, the same layout on every run.
        pub fn build(g: *Self, points: []const Point, items: []const T) void {
            g.begin();
            for (points) |p| g.count(p);
            g.finishCount();
            for (points, items) |p, it| g.place(p, it);
        }

        /// The items of the block of cells around `p` as `rows` ranges of `items`, one per row of x.
        /// Rows outside the grid come back empty.
        pub inline fn ranges(g: *const Self, p: Point) [rows]Range {
            const cx = g.cellAt(0, p[0]);
            const x0 = if (cx > 0) cx - 1 else 0;
            const x1 = @min(cx + 1, g.size[0] - 1);
            var out: [rows]Range = undefined;
            const cy = g.cellAt(1, p[1]);
            if (dims == 2) {
                inline for (0..3) |i| {
                    const row: i64 = @as(i64, cy) + @as(i64, i) - 1;
                    out[i] = g.rowRange(row, 0, x0, x1);
                }
            } else {
                const cz = g.cellAt(2, p[2]);
                inline for (0..3) |k| {
                    const slab: i64 = @as(i64, cz) + @as(i64, k) - 1;
                    inline for (0..3) |i| {
                        const row: i64 = @as(i64, cy) + @as(i64, i) - 1;
                        out[k * 3 + i] = if (slab < 0 or slab >= g.size[2])
                            .{ .lo = 0, .hi = 0 }
                        else
                            g.rowRange(row, @as(usize, @intCast(slab)) * g.size[1], x0, x1);
                    }
                }
            }
            return out;
        }

        inline fn rowRange(g: *const Self, row: i64, slab_base: usize, x0: u32, x1: u32) Range {
            if (row < 0 or row >= g.size[1]) return .{ .lo = 0, .hi = 0 };
            const base = (slab_base + @as(usize, @intCast(row))) * g.size[0];
            return .{ .lo = g.start[base + x0], .hi = g.start[base + x1 + 1] };
        }

        /// Sum over items of the candidates its block holds, for reports.
        pub fn candidatePairs(g: *const Self) u64 {
            var total: u64 = 0;
            var c: usize = 0;
            const cells = g.cursor.len;
            while (c < cells) : (c += 1) {
                const here = g.start[c + 1] - g.start[c];
                if (here == 0) continue;
                var p: Point = undefined;
                var rest = c;
                inline for (0..dims) |a| {
                    const i = rest % g.size[a];
                    rest /= g.size[a];
                    p[a] = g.origin[a] + (@as(f32, @floatFromInt(i)) + 0.5) * g.cell;
                }
                var cand: u64 = 0;
                for (g.ranges(p)) |r| cand += r.hi - r.lo;
                total += cand * here;
            }
            return total;
        }
    };
}

const Item = struct { p: [3]f32, id: u32 };

// zlinter-disable-next-line max_positional_args - the comptime dimension types the other parameters, so it stays positional
fn expectNeighbours(comptime dims: u2, alloc: std.mem.Allocator, seed: u64, lo: [dims]f32, hi: [dims]f32, n: usize, cell: f32, max_cells: usize) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    const pts = try alloc.alloc([dims]f32, n);
    defer alloc.free(pts);
    const items = try alloc.alloc(Item, n);
    defer alloc.free(items);
    for (pts, items, 0..) |*p, *it, i| {
        it.* = .{ .p = @splat(0), .id = @intCast(i) };
        inline for (0..dims) |a| {
            p[a] = lo[a] + rnd.float(f32) * (hi[a] - lo[a]);
            it.p[a] = p[a];
        }
    }
    var g: Grid(dims, Item) = .{};
    defer g.deinit(alloc);
    try g.configure(alloc, max_cells, n);
    g.fit(lo, hi, cell);
    try std.testing.expect(g.cell >= cell);
    g.build(pts, items);
    try std.testing.expectEqual(@as(u32, @intCast(n)), g.n);

    for (0..150) |_| {
        var q: [dims]f32 = undefined;
        inline for (0..dims) |a| q[a] = switch (rnd.uintLessThan(u8, 4)) {
            0 => lo[a],
            1 => hi[a],
            else => lo[a] + rnd.float(f32) * (hi[a] - lo[a]),
        };
        var found: usize = 0;
        for (g.ranges(q)) |r| {
            for (g.items[r.lo..r.hi]) |it| {
                var d2: f32 = 0;
                inline for (0..dims) |a| d2 += (it.p[a] - q[a]) * (it.p[a] - q[a]);
                if (d2 <= cell * cell) found += 1;
            }
        }
        var expect: usize = 0;
        for (pts) |p| {
            var d2: f32 = 0;
            inline for (0..dims) |a| d2 += (p[a] - q[a]) * (p[a] - q[a]);
            if (d2 <= cell * cell) expect += 1;
        }
        try std.testing.expectEqual(expect, found);
    }
}

test "steering: grid: a block query finds every point within the cell size, in 2D and 3D, at negative coordinates" {
    const alloc = std.testing.allocator;
    try expectNeighbours(2, alloc, 7, .{ 0, 0 }, .{ 500, 300 }, 3000, 25, 20 * 12 + 40);
    try expectNeighbours(2, alloc, 8, .{ -400, -250 }, .{ -100, 50 }, 3000, 20, 1000);
    try expectNeighbours(3, alloc, 9, .{ -30, -5, -30 }, .{ 30, 5, 30 }, 3000, 4, 4000);
}

test "steering: grid: a box needing more cells than the capacity gets larger cells and still finds every neighbour" {
    const alloc = std.testing.allocator;
    try expectNeighbours(2, alloc, 21, .{ -50000, -50000 }, .{ 50000, 50000 }, 2000, 10, 4096);
    try expectNeighbours(3, alloc, 22, .{ -1000, -1000, -1000 }, .{ 1000, 1000, 1000 }, 2000, 5, 2048);
}

test "steering: grid: points outside the fitted box land in the edge cells and are still found" {
    const alloc = std.testing.allocator;
    var g: Grid(2, Item) = .{};
    defer g.deinit(alloc);
    try g.configure(alloc, 64, 8);
    g.fit(.{ 0, 0 }, .{ 10, 10 }, 2);
    const pts = [_][2]f32{ .{ -1000, -1000 }, .{ -1001, -999 }, .{ 5, 5 }, .{ 1e9, 3 }, .{ 1e9 + 100, 4 } };
    var items: [pts.len]Item = undefined;
    for (&items, 0..) |*it, i| it.* = .{ .p = .{ pts[i][0], pts[i][1], 0 }, .id = @intCast(i) };
    g.build(&pts, &items);
    var seen: usize = 0;
    for (g.ranges(.{ -1000, -1000 })) |r| seen += r.hi - r.lo;
    try std.testing.expect(seen >= 2);
    seen = 0;
    for (g.ranges(.{ 1e9, 3 })) |r| seen += r.hi - r.lo;
    try std.testing.expect(seen >= 2);
}

test "steering: grid: the serial build is the same on every run and the atomic one holds the same items" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(11);
    const rnd = prng.random();
    const n = 1000;
    var pts: [n][2]f32 = undefined;
    var items: [n]Item = undefined;
    for (&pts, &items, 0..) |*p, *it, i| {
        p.* = .{ rnd.float(f32) * 200 - 100, rnd.float(f32) * 200 - 100 };
        it.* = .{ .p = .{ p[0], p[1], 0 }, .id = @intCast(i) };
    }
    var a: Grid(2, Item) = .{};
    var b: Grid(2, Item) = .{};
    var c: Grid(2, Item) = .{};
    defer a.deinit(alloc);
    defer b.deinit(alloc);
    defer c.deinit(alloc);
    for ([_]*Grid(2, Item){ &a, &b, &c }) |g| {
        try g.configure(alloc, 400, n);
        g.fit(.{ -100, -100 }, .{ 100, 100 }, 20);
    }
    a.build(&pts, &items);
    b.build(&pts, &items);
    c.begin();
    for (pts) |p| c.countAtomic(p);
    c.finishCount();
    for (pts, items) |p, it| c.placeAtomic(p, it);
    try std.testing.expectEqualSlices(u32, a.start, b.start);
    try std.testing.expectEqualSlices(Item, a.items[0..n], b.items[0..n]);
    try std.testing.expectEqualSlices(u32, a.start, c.start);
    try std.testing.expectEqualSlices(Item, a.items[0..n], c.items[0..n]);
}

test "steering: grid: refitting and rebuilding does not allocate" {
    var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const alloc = fa.allocator();
    var g: Grid(2, Item) = .{};
    defer g.deinit(alloc);
    try g.configure(alloc, 100, 50);
    const allocs = fa.allocations;
    var pts: [50][2]f32 = undefined;
    var items: [50]Item = undefined;
    for (&pts, &items, 0..) |*p, *it, i| {
        p.* = .{ @floatFromInt(i * 7 % 31), @floatFromInt(i * 3 % 17) };
        it.* = .{ .p = .{ p[0], p[1], 0 }, .id = @intCast(i) };
    }
    for (0..5) |k| {
        const s: f32 = @floatFromInt(k * 100);
        g.fit(.{ -s, -s }, .{ 40 + s * 3, 40 + s * 3 }, 5);
        g.build(&pts, &items);
    }
    try std.testing.expectEqual(allocs, fa.allocations);
}
