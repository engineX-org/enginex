//! Uniform spatial grid for neighbour search, rebuilt every tick by a counting sort.
//!
//! The cell size is the perception radius, so every neighbour of a point lies in the 3x3 cells
//! around it. The bodies are stored sorted by cell in one flat array, and the cells of one row
//! are adjacent, so the three rows of a 3x3 block are three contiguous ranges of `bodies`.
//!
//! Build in two passes over the points, the same order both times:
//!   `begin()`, then `count`/`countAtomic` for every point, `finishCount()`, then
//!   `place`/`placeAtomic` for every point.
//! The atomic variants may run on many threads; the layout inside a cell then depends on thread
//! timing. The plain ones are deterministic. No call allocates after `configure`.
const std = @import("std");

/// One point with its velocity, 16 bytes, sorted by cell.
pub const Body = extern struct { px: f32, py: f32, vx: f32, vy: f32 };

pub const Range = struct { lo: u32, hi: u32 };

pub const Grid = struct {
    /// Cell edge length (= perception radius) and its inverse.
    cell: f32 = 1,
    inv: f32 = 1,
    nx: u32 = 1,
    ny: u32 = 1,
    /// `start[c]..start[c + 1]` is cell `c` in `bodies`. Length cells + 1.
    start: []u32 = &.{},
    /// Counts during the first pass, the next free slot of each cell during the second.
    cursor: []u32 = &.{},
    bodies: []Body = &.{},
    n: u32 = 0,

    cap_cells: usize = 0,
    cap_bodies: usize = 0,

    pub fn deinit(g: *Grid, alloc: std.mem.Allocator) void {
        if (g.cap_cells > 0) {
            alloc.free(g.start.ptr[0 .. g.cap_cells + 1]);
            alloc.free(g.cursor.ptr[0..g.cap_cells]);
        }
        if (g.cap_bodies > 0) alloc.free(g.bodies.ptr[0..g.cap_bodies]);
        g.* = .{};
    }

    /// Sizes the grid for a world of `w` x `h` units and at most `max_bodies` points. Allocates
    /// only when a buffer has to grow. Call it when the world changes, not per tick.
    pub fn configure(g: *Grid, alloc: std.mem.Allocator, w: f32, h: f32, cell: f32, max_bodies: usize) !void {
        const nx: u32 = @max(1, @as(u32, @intFromFloat(@ceil(w / cell))));
        const ny: u32 = @max(1, @as(u32, @intFromFloat(@ceil(h / cell))));
        const cells: usize = @as(usize, nx) * ny;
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
        if (max_bodies > g.cap_bodies) {
            const bodies = try alloc.alloc(Body, max_bodies);
            if (g.cap_bodies > 0) alloc.free(g.bodies.ptr[0..g.cap_bodies]);
            g.bodies.ptr = bodies.ptr;
            g.cap_bodies = max_bodies;
        }
        g.cell = cell;
        g.inv = 1.0 / cell;
        g.nx = nx;
        g.ny = ny;
        g.bodies.len = max_bodies;
        g.start.len = cells + 1;
        g.cursor.len = cells;
        g.n = 0;
    }

    pub inline fn cellX(g: *const Grid, x: f32) u32 {
        const f = @max(0.0, @min(x * g.inv, @as(f32, @floatFromInt(g.nx - 1))));
        return @intFromFloat(f);
    }

    pub inline fn cellY(g: *const Grid, y: f32) u32 {
        const f = @max(0.0, @min(y * g.inv, @as(f32, @floatFromInt(g.ny - 1))));
        return @intFromFloat(f);
    }

    inline fn cellOf(g: *const Grid, x: f32, y: f32) usize {
        return @as(usize, g.cellY(y)) * g.nx + g.cellX(x);
    }

    pub fn begin(g: *Grid) void {
        @memset(g.cursor, 0);
        g.n = 0;
    }

    pub inline fn count(g: *Grid, x: f32, y: f32) void {
        g.cursor[g.cellOf(x, y)] += 1;
    }

    pub inline fn countAtomic(g: *Grid, x: f32, y: f32) void {
        _ = @atomicRmw(u32, &g.cursor[g.cellOf(x, y)], .Add, 1, .monotonic);
    }

    /// Turns the counts into cell starts. Serial, one pass over the cells.
    pub fn finishCount(g: *Grid) void {
        var sum: u32 = 0;
        for (g.cursor, 0..) |*c, i| {
            g.start[i] = sum;
            sum += c.*;
            c.* = g.start[i];
        }
        g.start[g.cursor.len] = sum;
        g.n = sum;
    }

    pub inline fn place(g: *Grid, b: Body) void {
        const c = g.cellOf(b.px, b.py);
        const slot = g.cursor[c];
        g.cursor[c] = slot + 1;
        g.bodies[slot] = b;
    }

    pub inline fn placeAtomic(g: *Grid, b: Body) void {
        const c = g.cellOf(b.px, b.py);
        const slot = @atomicRmw(u32, &g.cursor[c], .Add, 1, .monotonic);
        g.bodies[slot] = b;
    }

    /// Serial build from parallel slices.
    pub fn build(g: *Grid, pos: []const [2]f32, vel: []const [2]f32) void {
        g.begin();
        for (pos) |p| g.count(p[0], p[1]);
        g.finishCount();
        for (pos, vel) |p, v| g.place(.{ .px = p[0], .py = p[1], .vx = v[0], .vy = v[1] });
    }

    /// The bodies of the 3x3 cells around (x, y) as three ranges of `bodies`, one per row.
    /// Rows outside the grid come back empty.
    pub inline fn ranges(g: *const Grid, x: f32, y: f32) [3]Range {
        const cx = g.cellX(x);
        const cy = g.cellY(y);
        const x0 = if (cx > 0) cx - 1 else 0;
        const x1 = @min(cx + 1, g.nx - 1);
        var out: [3]Range = undefined;
        inline for (0..3) |i| {
            const row: i64 = @as(i64, cy) + @as(i64, i) - 1;
            if (row < 0 or row >= g.ny) {
                out[i] = .{ .lo = 0, .hi = 0 };
            } else {
                const base = @as(usize, @intCast(row)) * g.nx;
                out[i] = .{ .lo = g.start[base + x0], .hi = g.start[base + x1 + 1] };
            }
        }
        return out;
    }

    /// Sum over bodies of the candidates its 3x3 block holds, for reports.
    pub fn candidatePairs(g: *const Grid) u64 {
        var total: u64 = 0;
        var cy: u32 = 0;
        while (cy < g.ny) : (cy += 1) {
            var cx: u32 = 0;
            while (cx < g.nx) : (cx += 1) {
                const c = @as(usize, cy) * g.nx + cx;
                const here = g.start[c + 1] - g.start[c];
                if (here == 0) continue;
                const x = (@as(f32, @floatFromInt(cx)) + 0.5) * g.cell;
                const y = (@as(f32, @floatFromInt(cy)) + 0.5) * g.cell;
                var cand: u64 = 0;
                for (g.ranges(x, y)) |r| cand += r.hi - r.lo;
                total += cand * here;
            }
        }
        return total;
    }
};

test "grid: the 3x3 block finds every body within the cell size and none outside the block" {
    // The public contract of the grid is that a query with radius = cell size misses nothing.
    // A table of random point sets is the cheapest way to cover the clamped edge cells.
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    const n = 3000;
    const w: f32 = 500;
    const h: f32 = 300;
    const cell: f32 = 25;
    var pos: [n][2]f32 = undefined;
    var vel: [n][2]f32 = undefined;
    for (&pos, &vel) |*p, *v| {
        p.* = .{ rnd.float(f32) * w, rnd.float(f32) * h };
        v.* = .{ rnd.float(f32), rnd.float(f32) };
    }
    var g: Grid = .{};
    defer g.deinit(alloc);
    try g.configure(alloc, w, h, cell, n);
    g.build(&pos, &vel);
    try std.testing.expectEqual(@as(u32, n), g.n);

    for (0..200) |_| {
        // Query points include the world corners and edges.
        const qx = switch (rnd.uintLessThan(u8, 4)) {
            0 => 0,
            1 => w,
            else => rnd.float(f32) * w,
        };
        const qy = switch (rnd.uintLessThan(u8, 4)) {
            0 => 0,
            1 => h,
            else => rnd.float(f32) * h,
        };
        var found: usize = 0;
        var in_block: usize = 0;
        for (g.ranges(qx, qy)) |r| {
            for (g.bodies[r.lo..r.hi]) |b| {
                in_block += 1;
                const d2 = (b.px - qx) * (b.px - qx) + (b.py - qy) * (b.py - qy);
                if (d2 <= cell * cell) found += 1;
            }
        }
        var expect: usize = 0;
        for (pos) |p| {
            const d2 = (p[0] - qx) * (p[0] - qx) + (p[1] - qy) * (p[1] - qy);
            if (d2 <= cell * cell) expect += 1;
        }
        try std.testing.expectEqual(expect, found);
        // Nothing beyond two cells away can be in the block.
        for (g.ranges(qx, qy)) |r| for (g.bodies[r.lo..r.hi]) |b| {
            try std.testing.expect(@abs(b.px - qx) <= 2 * cell and @abs(b.py - qy) <= 2 * cell);
        };
    }
}

test "grid: atomic build holds the same bodies as the serial one" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(11);
    const rnd = prng.random();
    const n = 1000;
    var pos: [n][2]f32 = undefined;
    var vel: [n][2]f32 = undefined;
    for (&pos, &vel) |*p, *v| {
        p.* = .{ rnd.float(f32) * 200, rnd.float(f32) * 200 };
        v.* = .{ p[0], p[1] };
    }
    var a: Grid = .{};
    var b: Grid = .{};
    defer a.deinit(alloc);
    defer b.deinit(alloc);
    try a.configure(alloc, 200, 200, 20, n);
    try b.configure(alloc, 200, 200, 20, n);
    a.build(&pos, &vel);
    b.begin();
    for (pos) |p| b.countAtomic(p[0], p[1]);
    b.finishCount();
    for (pos, vel) |p, v| b.placeAtomic(.{ .px = p[0], .py = p[1], .vx = v[0], .vy = v[1] });
    try std.testing.expectEqualSlices(u32, a.start, b.start);
    // Single-threaded, the atomic path places in the same order.
    try std.testing.expectEqualSlices(Body, a.bodies[0..n], b.bodies[0..n]);
}
