//! Checks that a screenshot of a generated game shows what its scene holds.
//!
//!   pixel-probe 2d <shot.png>    the hint text in the top left corner, and the crate of a 2D template, lit or
//!                                unlit: brown and bright against a black world, at the brightness of its art
//!   pixel-probe 2d-lamp <shot.png>  the hint text and the brown crate, with the lamp on: the side of the crate that faces the lamp is lighter
//!   pixel-probe 3d <shot.png>    the hint text, and the cube of the 3D template: a near white block above the
//!                                lit floor and under a sky that is bluer than the floor
//!   pixel-probe stats <shot.png> prints the measures and exits 0
//!   pixel-probe <W>x<H> <shot.png> the picture is W by H pixels
//!
//! Exits 0 when the picture is right, 1 when not and 2 when the file cannot be read or the command line is wrong.
const std = @import("std");

extern "c" fn stbi_load(path: [*:0]const u8, x: *c_int, y: *c_int, comp: *c_int, want: c_int) ?[*]u8;
extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch return;
    _ = write(2, s.ptr, s.len);
}

const Image = struct {
    w: usize,
    h: usize,
    px: []const u8,

    fn at(im: Image, x: usize, y: usize) [3]u32 {
        const i = (y * im.w + x) * 4;
        return .{ im.px[i], im.px[i + 1], im.px[i + 2] };
    }

    fn luma(im: Image, x: usize, y: usize) u32 {
        const p = im.at(x, y);
        return (p[0] * 3 + p[1] * 6 + p[2]) / 10;
    }
};

const Region = struct { x0: usize, y0: usize, x1: usize, y1: usize };

fn region(im: Image, fx0: f32, fy0: f32, fx1: f32, fy1: f32) Region {
    const w: f32 = @floatFromInt(im.w);
    const h: f32 = @floatFromInt(im.h);
    return .{ .x0 = @intFromFloat(fx0 * w), .y0 = @intFromFloat(fy0 * h), .x1 = @intFromFloat(fx1 * w), .y1 = @intFromFloat(fy1 * h) };
}

const Sum = struct { n: u64 = 0, r: u64 = 0, g: u64 = 0, b: u64 = 0, l: u64 = 0 };

fn sum(im: Image, r: Region, comptime pred: fn (Image, usize, usize) bool) Sum {
    var s: Sum = .{};
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            if (!pred(im, x, y)) continue;
            const p = im.at(x, y);
            s.n += 1;
            s.r += p[0];
            s.g += p[1];
            s.b += p[2];
            s.l += im.luma(x, y);
        }
    }
    return s;
}

fn anything(_: Image, _: usize, _: usize) bool {
    return true;
}

fn lit(im: Image, x: usize, y: usize) bool {
    return im.luma(x, y) >= 40;
}

fn mean(total: u64, n: u64) f32 {
    return if (n == 0) 0 else @as(f32, @floatFromInt(total)) / @as(f32, @floatFromInt(n));
}

fn inkish(im: Image, x: usize, y: usize) bool {
    const p = im.at(x, y);
    return p[0] >= 180 and p[0] >= p[2] + 10;
}

fn whiteish(im: Image, x: usize, y: usize) bool {
    const p = im.at(x, y);
    const hi = @max(p[0], @max(p[1], p[2]));
    const lo = @min(p[0], @min(p[1], p[2]));
    return lo >= 190 and hi - lo <= 40;
}

const Probe = struct {
    im: Image,
    verbose: bool,
    failed: bool = false,

    fn value(p: *const Probe, comptime fmt: []const u8, args: anytype) void {
        if (p.verbose) say(fmt, args);
    }

    fn fail(p: *Probe, comptime what: []const u8, args: anytype) void {
        say("pixel-probe: FAIL " ++ what ++ "\n", args);
        p.failed = true;
    }

    fn expect(p: *Probe, ok: bool, comptime what: []const u8, args: anytype) void {
        if (ok) return p.value("pixel-probe: ok   " ++ what ++ "\n", args);
        p.fail(what, args);
    }

    fn checkText(p: *Probe) void {
        const im = p.im;
        const line = region(im, 0.02, 0.03, 0.45, 0.12);
        const ink = sum(im, line, inkish);
        p.value("pixel-probe: text {d} ink pixels\n", .{ink.n});
        p.expect(ink.n >= 150, "the hint text shows on the first frame: {d} ink pixels", .{ink.n});
    }

    fn check2d(p: *Probe, o: struct { print_only: bool, lamp: bool = false }) void {
        const im = p.im;
        const world = region(im, 0, 0.2, 1, 1);
        const bright = sum(im, world, lit);
        const area: u64 = (world.x1 - world.x0) * (world.y1 - world.y0);
        const crate_r = mean(bright.r, bright.n);
        const crate_b = mean(bright.b, bright.n);
        p.value("pixel-probe: crate {d} lit pixels of {d} (red {d:.0}, blue {d:.0})\n", .{ bright.n, area, crate_r, crate_b });
        if (o.print_only) return;
        p.checkText();
        p.expect(bright.n > area / 200 and bright.n < area / 6, "the crate shows: {d} lit pixels of {d}", .{ bright.n, area });
        p.expect(crate_r > crate_b * 1.3, "the crate is brown: red {d:.0}, blue {d:.0}", .{ crate_r, crate_b });
        const crate_l = mean(bright.l, bright.n);
        p.value("pixel-probe: crate mean luma {d:.1}\n", .{crate_l});
        if (!o.lamp) return p.expect(crate_l >= 110, "the crate shows at the brightness of its art: mean luma {d:.1}", .{crate_l});
        var lo_x: usize = im.w;
        var hi_x: usize = 0;
        var y = world.y0;
        while (y < world.y1) : (y += 1) {
            var x: usize = 0;
            while (x < im.w) : (x += 1) {
                if (!lit(im, x, y)) continue;
                lo_x = @min(lo_x, x);
                hi_x = @max(hi_x, x);
            }
        }
        if (hi_x <= lo_x) return p.fail("no crate to measure", .{});
        const mid = (lo_x + hi_x) / 2;
        const left = sum(im, .{ .x0 = lo_x, .y0 = world.y0, .x1 = mid, .y1 = world.y1 }, lit);
        const right = sum(im, .{ .x0 = mid, .y0 = world.y0, .x1 = hi_x + 1, .y1 = world.y1 }, lit);
        const ll = mean(left.l, left.n);
        const rl = mean(right.l, right.n);
        p.expect(rl > ll + 2, "the side that faces the lamp is lighter: left {d:.1}, right {d:.1}", .{ ll, rl });
    }

    fn check3d(p: *Probe, o: struct { print_only: bool }) void {
        const im = p.im;
        const block = region(im, 0.46, 0.34, 0.54, 0.46);
        const area: u64 = (block.x1 - block.x0) * (block.y1 - block.y0);
        const white = sum(im, block, whiteish);
        const sky = sum(im, region(im, 0, 0, 1, 0.1), anything);
        const floor = sum(im, region(im, 0, 0.8, 1, 1), anything);
        const sky_blue = mean(sky.b, sky.n) - mean(sky.r, sky.n);
        const floor_blue = mean(floor.b, floor.n) - mean(floor.r, floor.n);
        p.value("pixel-probe: cube {d} white pixels of {d}; sky blue minus red {d:.1}, floor {d:.1}\n", .{ white.n, area, sky_blue, floor_blue });
        if (o.print_only) return;
        p.checkText();
        p.expect(white.n * 100 >= area * 40, "the cube shows in the middle: {d} white pixels of {d}", .{ white.n, area });
        p.expect(sky_blue > 8 and sky_blue > floor_blue + 10, "the sky is bluer than the floor: {d:.1} against {d:.1}", .{ sky_blue, floor_blue });
    }
};

pub fn main(init: std.process.Init) u8 {
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch return 2;
    if (args.len != 3) {
        say("usage: pixel-probe 2d|2d-lamp|3d|stats|<W>x<H> <shot.png>\n", .{});
        return 2;
    }
    var verbose = false;
    if (getenv("ENGINEX_VERBOSITY")) |level| verbose = std.mem.eql(u8, std.mem.span(level), "debug");
    if (std.mem.eql(u8, args[1], "stats")) verbose = true;
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = stbi_load(args[2], &w, &h, &comp, 4) orelse {
        say("pixel-probe: cannot read {s}\n", .{args[2]});
        return 2;
    };
    const im: Image = .{ .w = @intCast(w), .h = @intCast(h), .px = px[0..@intCast(w * h * 4)] };
    var probe: Probe = .{ .im = im, .verbose = verbose };
    if (std.mem.eql(u8, args[1], "2d")) {
        probe.check2d(.{ .print_only = false });
    } else if (std.mem.eql(u8, args[1], "2d-lamp")) {
        probe.check2d(.{ .print_only = false, .lamp = true });
    } else if (std.mem.eql(u8, args[1], "3d")) {
        probe.check3d(.{ .print_only = false });
    } else if (std.mem.eql(u8, args[1], "stats")) {
        probe.check2d(.{ .print_only = true });
        probe.check3d(.{ .print_only = true });
        const ink = sum(im, region(im, 0.02, 0.03, 0.45, 0.12), inkish);
        probe.value("pixel-probe: text {d} ink pixels\n", .{ink.n});
    } else if (std.mem.findScalar(u8, args[1], 'x')) |x| {
        const want_w = std.fmt.parseInt(usize, args[1][0..x], 10) catch return 2;
        const want_h = std.fmt.parseInt(usize, args[1][x + 1 ..], 10) catch return 2;
        probe.expect(im.w == want_w and im.h == want_h, "the picture is {d}x{d}: {d}x{d}", .{ want_w, want_h, im.w, im.h });
    } else {
        say("usage: pixel-probe 2d|2d-lamp|3d|stats|<W>x<H> <shot.png>\n", .{});
        return 2;
    }
    return if (probe.failed) 1 else 0;
}
