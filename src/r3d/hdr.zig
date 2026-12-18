//! Radiance RGBE (`.hdr`) decoder: flat and run-length encoded scanlines, either vertical order.
//! stb_image is built without its HDR loader, and a panorama needs nothing else from it.
const std = @import("std");

pub const Image = struct {
    w: u32,
    h: u32,
    /// Linear RGB, `w * h * 3` floats, row 0 on top.
    rgb: []f32,

    pub fn deinit(img: Image, gpa: std.mem.Allocator) void {
        gpa.free(img.rgb);
    }
};

pub const Error = error{ NotHdr, Truncated, Unsupported, OutOfMemory };

/// True when `bytes` starts like a Radiance file.
pub fn looksLikeHdr(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "#?RADIANCE") or std.mem.startsWith(u8, bytes, "#?RGBE");
}

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) Error!Image {
    if (!looksLikeHdr(bytes)) return error.NotHdr;
    var pos: usize = 0;
    // Header lines until the empty one.
    while (true) {
        const line = nextLine(bytes, &pos) orelse return error.Truncated;
        if (line.len == 0) break;
        if (std.mem.startsWith(u8, line, "FORMAT=") and !std.mem.eql(u8, line["FORMAT=".len..], "32-bit_rle_rgbe")) return error.Unsupported;
    }
    // Resolution line: "-Y <h> +X <w>" (top to bottom), "+Y" is bottom to top.
    const res = nextLine(bytes, &pos) orelse return error.Truncated;
    var it = std.mem.tokenizeScalar(u8, res, ' ');
    const ya = it.next() orelse return error.Unsupported;
    const hs = it.next() orelse return error.Unsupported;
    const xa = it.next() orelse return error.Unsupported;
    const ws = it.next() orelse return error.Unsupported;
    if (!std.mem.eql(u8, xa, "+X") or (!std.mem.eql(u8, ya, "-Y") and !std.mem.eql(u8, ya, "+Y"))) return error.Unsupported;
    const flip = std.mem.eql(u8, ya, "+Y");
    const h = std.fmt.parseInt(u32, hs, 10) catch return error.Unsupported;
    const w = std.fmt.parseInt(u32, ws, 10) catch return error.Unsupported;
    if (w == 0 or h == 0 or w > 32768 or h > 32768) return error.Unsupported;

    const out = try gpa.alloc(f32, @as(usize, w) * h * 3);
    errdefer gpa.free(out);
    const line_buf = try gpa.alloc(u8, @as(usize, w) * 4);
    defer gpa.free(line_buf);
    for (0..h) |row| {
        try readScanline(bytes, &pos, line_buf, w);
        const dst_row = if (flip) h - 1 - row else row;
        const dst = out[dst_row * w * 3 ..][0 .. w * 3];
        for (0..w) |x| {
            const p = line_buf[x * 4 ..][0..4];
            if (p[3] == 0) {
                dst[x * 3 ..][0..3].* = .{ 0, 0, 0 };
                continue;
            }
            const f = std.math.ldexp(@as(f32, 1), @as(i32, p[3]) - (128 + 8));
            dst[x * 3 ..][0..3].* = .{ @as(f32, @floatFromInt(p[0])) * f, @as(f32, @floatFromInt(p[1])) * f, @as(f32, @floatFromInt(p[2])) * f };
        }
    }
    return .{ .w = w, .h = h, .rgb = out };
}

fn nextLine(bytes: []const u8, pos: *usize) ?[]const u8 {
    if (pos.* >= bytes.len) return null;
    const rest = bytes[pos.*..];
    const nl = std.mem.indexOfScalar(u8, rest, '\n') orelse return null;
    pos.* += nl + 1;
    return std.mem.trimEnd(u8, rest[0..nl], "\r");
}

/// One scanline of `w` RGBE pixels into `line` (`w * 4` bytes).
fn readScanline(bytes: []const u8, pos: *usize, line: []u8, w: u32) Error!void {
    if (pos.* + 4 > bytes.len) return error.Truncated;
    const head = bytes[pos.*..][0..4];
    const new_rle = w >= 8 and w < 32768 and head[0] == 2 and head[1] == 2 and (head[2] & 0x80) == 0;
    if (new_rle) {
        if ((@as(u32, head[2]) << 8 | head[3]) != w) return error.Unsupported;
        pos.* += 4;
        // Four planes (r, g, b, e), each run-length coded.
        for (0..4) |ch| {
            var x: usize = 0;
            while (x < w) {
                if (pos.* >= bytes.len) return error.Truncated;
                const count = bytes[pos.*];
                pos.* += 1;
                if (count > 128) {
                    const n: usize = count - 128;
                    if (pos.* >= bytes.len or x + n > w) return error.Truncated;
                    const v = bytes[pos.*];
                    pos.* += 1;
                    for (0..n) |k| line[(x + k) * 4 + ch] = v;
                    x += n;
                } else {
                    const n: usize = count;
                    if (n == 0 or pos.* + n > bytes.len or x + n > w) return error.Truncated;
                    for (0..n) |k| line[(x + k) * 4 + ch] = bytes[pos.* + k];
                    pos.* += n;
                    x += n;
                }
            }
        }
        return;
    }
    // Flat pixels, with the old run marker (1, 1, 1, n): repeat the previous pixel n more times.
    var x: usize = 0;
    var shift: u5 = 0;
    while (x < w) {
        if (pos.* + 4 > bytes.len) return error.Truncated;
        const p = bytes[pos.*..][0..4];
        pos.* += 4;
        if (p[0] == 1 and p[1] == 1 and p[2] == 1 and x > 0) {
            const n = @as(usize, p[3]) << shift;
            if (x + n > w) return error.Truncated;
            for (0..n) |k| line[(x + k) * 4 ..][0..4].* = line[(x - 1) * 4 ..][0..4].*;
            x += n;
            shift +|= 8;
        } else {
            line[x * 4 ..][0..4].* = p.*;
            x += 1;
            shift = 0;
        }
    }
}

const testing = std.testing;

test "hdr: a flat file decodes to the radiance the exponent says" {
    const img = try decode(testing.allocator, @embedFile("../testdata/hdr/flat2x2.hdr"));
    defer img.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), img.w);
    try testing.expectEqual(@as(u32, 2), img.h);
    // (128, 64, 0) at exponent 129 is (1, 0.5, 0); exponent 0 is black; (64, 64, 64) at 130 is 1 each.
    try testing.expectApproxEqAbs(@as(f32, 1.0), img.rgb[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.5), img.rgb[1], 1e-6);
    try testing.expectEqual(@as(f32, 0), img.rgb[2]);
    try testing.expectEqual(@as(f32, 0), img.rgb[3]);
    try testing.expectApproxEqAbs(@as(f32, 1.0), img.rgb[6], 1e-6);
    // (128, 128, 128) at 136 is 128 each.
    try testing.expectApproxEqAbs(@as(f32, 128.0), img.rgb[9], 1e-4);
}

test "hdr: run-length scanlines decode like flat ones" {
    const img = try decode(testing.allocator, @embedFile("../testdata/hdr/rle8x2.hdr"));
    defer img.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 8), img.w);
    try testing.expectEqual(@as(u32, 2), img.h);
    // Row 0: one run of (128, 64, 32) at 129 = (1, 0.5, 0.25).
    for (0..8) |x| {
        try testing.expectApproxEqAbs(@as(f32, 1.0), img.rgb[x * 3], 1e-6);
        try testing.expectApproxEqAbs(@as(f32, 0.5), img.rgb[x * 3 + 1], 1e-6);
        try testing.expectApproxEqAbs(@as(f32, 0.25), img.rgb[x * 3 + 2], 1e-6);
    }
    // Row 1: a literal ramp of red, 16 * (x + 1) / 128.
    for (0..8) |x| {
        const want = @as(f32, @floatFromInt(16 * (x + 1))) / 128.0;
        try testing.expectApproxEqAbs(want, img.rgb[24 + x * 3], 1e-6);
        try testing.expectEqual(@as(f32, 0), img.rgb[24 + x * 3 + 1]);
    }
}

test "hdr: bad input is refused, not read past" {
    try testing.expectError(error.NotHdr, decode(testing.allocator, "P6\n1 1\n255\n"));
    const full = @embedFile("../testdata/hdr/rle8x2.hdr");
    try testing.expectError(error.Truncated, decode(testing.allocator, full[0 .. full.len - 5]));
}
