const e = @import("enginex");
const std = @import("std");

pub const Body = extern struct { px: f32, py: f32, vx: f32, vy: f32 };

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const Grid = e.steering.Grid(2, Body);

pub fn configure(o: struct { g: *Grid, alloc: std.mem.Allocator, w: f32, h: f32, cell: f32, max_bodies: usize }) !void {
    const cells: usize = @as(usize, @intFromFloat(@ceil(o.w / o.cell))) * @as(usize, @intFromFloat(@ceil(o.h / o.cell)));
    try o.g.configure(o.alloc, cells, o.max_bodies);
    o.g.fit(.{ 0, 0 }, .{ o.w, o.h }, o.cell);
}

test "grid: the 3x3 block finds every body within the cell size and none outside the block" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    const n = 3000;
    const w: f32 = 500;
    const h: f32 = 300;
    const cell: f32 = 25;
    var pos: [n][2]f32 = undefined;
    var bodies: [n]Body = undefined;
    for (&pos, &bodies) |*p, *b| {
        p.* = .{ rnd.float(f32) * w, rnd.float(f32) * h };
        b.* = .{ .px = p[0], .py = p[1], .vx = rnd.float(f32), .vy = rnd.float(f32) };
    }
    var g: Grid = .{};
    defer g.deinit(alloc);
    try configure(.{ .g = &g, .alloc = alloc, .w = w, .h = h, .cell = cell, .max_bodies = n });
    try std.testing.expectEqual(cell, g.cell);
    g.build(&pos, &bodies);
    try std.testing.expectEqual(@as(u32, n), g.n);

    for (0..200) |_| {
        const qx: f32 = switch (rnd.uintLessThan(u8, 4)) {
            0 => 0,
            1 => w,
            else => rnd.float(f32) * w,
        };
        const qy: f32 = switch (rnd.uintLessThan(u8, 4)) {
            0 => 0,
            1 => h,
            else => rnd.float(f32) * h,
        };
        var found: usize = 0;
        for (g.ranges(.{ qx, qy })) |r| {
            for (g.items[r.lo..r.hi]) |b| {
                const d2 = (b.px - qx) * (b.px - qx) + (b.py - qy) * (b.py - qy);
                if (d2 <= cell * cell) found += 1;
                try std.testing.expect(@abs(b.px - qx) <= 2 * cell and @abs(b.py - qy) <= 2 * cell);
            }
        }
        var expect: usize = 0;
        for (pos) |p| {
            const d2 = (p[0] - qx) * (p[0] - qx) + (p[1] - qy) * (p[1] - qy);
            if (d2 <= cell * cell) expect += 1;
        }
        try std.testing.expectEqual(expect, found);
    }
}

test "grid: atomic build holds the same bodies as the serial one" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(11);
    const rnd = prng.random();
    const n = 1000;
    var pos: [n][2]f32 = undefined;
    var bodies: [n]Body = undefined;
    for (&pos, &bodies) |*p, *b| {
        p.* = .{ rnd.float(f32) * 200, rnd.float(f32) * 200 };
        b.* = .{ .px = p[0], .py = p[1], .vx = p[0], .vy = p[1] };
    }
    var a: Grid = .{};
    var b: Grid = .{};
    defer a.deinit(alloc);
    defer b.deinit(alloc);
    try configure(.{ .g = &a, .alloc = alloc, .w = 200, .h = 200, .cell = 20, .max_bodies = n });
    try configure(.{ .g = &b, .alloc = alloc, .w = 200, .h = 200, .cell = 20, .max_bodies = n });
    a.build(&pos, &bodies);
    b.begin();
    for (pos) |p| b.countAtomic(p);
    b.finishCount();
    for (pos, bodies) |p, body| b.placeAtomic(p, body);
    try std.testing.expectEqualSlices(u32, a.start, b.start);
    try std.testing.expectEqualSlices(Body, a.items[0..n], b.items[0..n]);
}
