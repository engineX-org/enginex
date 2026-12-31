//! The image file of a material's texture on the GPU: a PNG or JPEG as RGBA8, or as sRGB when it holds colour, and a
//! Radiance `.hdr` as RGBA16F. The mip chain is a box filter of linear values, so an sRGB image keeps its brightness
//! from level to level; level 0 is the file's pixels.
const c = @import("cdeps");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const hdr = @import("../render3d/hdr.zig");
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;

const alloc = fileio.alloc;

/// Makes the texture of the bytes of an image file. Null when they do not decode; `label` names the file in the
/// message.
pub fn texture(o: struct { bytes: []const u8, label: []const u8, srgb: bool, mips: bool }) ?gfx.Texture {
    if (hdr.looksLikeHdr(o.bytes)) {
        const img = hdr.decode(alloc, o.bytes) catch |err| {
            log.err("gfx: cannot decode {s}: {s}\n", .{ o.label, @errorName(err) });
            return null;
        };
        defer img.deinit(alloc);
        const n = @as(usize, img.w) * img.h;
        const base = alloc.alloc(f32, n * 4) catch return null;
        defer alloc.free(base);
        for (0..n) |i| base[i * 4 ..][0..4].* = .{ img.rgb[i * 3], img.rgb[i * 3 + 1], img.rgb[i * 3 + 2], 1 };
        const chain = Chain.make(.{ .base = base, .w = img.w, .h = img.h, .mips = o.mips }) orelse return null;
        defer alloc.free(chain.linear);
        const halves = alloc.alloc(u16, chain.linear.len) catch return null;
        defer alloc.free(halves);
        for (halves, chain.linear) |*h, v| h.* = @bitCast(@as(f16, @floatCast(std.math.clamp(v, 0, std.math.floatMax(f16)))));
        var t = upload(.{ .w = img.w, .h = img.h, .levels = chain.levels, .format = .RGBA16F, .bytes = std.mem.sliceAsBytes(halves) });
        t.average = meanOf(base);
        return t;
    }
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(o.bytes.ptr, @intCast(o.bytes.len), &w, &h, &comp, 4) orelse {
        log.err("gfx: cannot decode {s}\n", .{o.label});
        return null;
    };
    defer c.stbi_image_free(px);
    const uw: u32 = @intCast(w);
    const uh: u32 = @intCast(h);
    const rgba = px[0 .. @as(usize, uw) * uh * 4];
    const format: sg.PixelFormat = if (o.srgb) .SRGB8A8 else .RGBA8;
    if (!o.mips) {
        var lut: [256]f32 = undefined;
        for (&lut, 0..) |*v, b| {
            const unit = @as(f32, @floatFromInt(b)) / 255;
            v.* = if (o.srgb) srgbToLinear(unit) else unit;
        }
        var sum: [3]f64 = .{ 0, 0, 0 };
        for (rgba, 0..) |b, i| {
            if (i % 4 != 3) sum[i % 4] += lut[b];
        }
        const n: f64 = @floatFromInt(@max(rgba.len / 4, 1));
        var t = upload(.{ .w = uw, .h = uh, .levels = 1, .format = format, .bytes = rgba });
        t.average = .{ @floatCast(sum[0] / n), @floatCast(sum[1] / n), @floatCast(sum[2] / n) };
        return t;
    }
    const base = alloc.alloc(f32, rgba.len) catch return null;
    defer alloc.free(base);
    for (base, rgba, 0..) |*v, b, i| {
        const unit = @as(f32, @floatFromInt(b)) / 255;
        v.* = if (o.srgb and i % 4 != 3) srgbToLinear(unit) else unit;
    }
    const chain = Chain.make(.{ .base = base, .w = uw, .h = uh, .mips = true }) orelse return null;
    defer alloc.free(chain.linear);
    const bytes = alloc.alloc(u8, chain.linear.len) catch return null;
    defer alloc.free(bytes);
    @memcpy(bytes[0..rgba.len], rgba);
    for (bytes[rgba.len..], chain.linear[rgba.len..], rgba.len..) |*b, v, i| {
        const unit = if (o.srgb and i % 4 != 3) linearToSrgb(v) else v;
        b.* = @intFromFloat(@round(std.math.clamp(unit, 0, 1) * 255));
    }
    var t = upload(.{ .w = uw, .h = uh, .levels = chain.levels, .format = format, .bytes = bytes });
    t.average = meanOf(base);
    return t;
}

fn meanOf(rgba: []const f32) [3]f32 {
    var sum: [3]f64 = .{ 0, 0, 0 };
    var i: usize = 0;
    while (i + 3 < rgba.len) : (i += 4) {
        for (0..3) |k| sum[k] += rgba[i + k];
    }
    const n: f64 = @floatFromInt(@max(rgba.len / 4, 1));
    return .{ @floatCast(sum[0] / n), @floatCast(sum[1] / n), @floatCast(sum[2] / n) };
}

const Chain = struct {
    linear: []f32,
    levels: u32,

    fn make(o: struct { base: []const f32, w: u32, h: u32, mips: bool }) ?Chain {
        var levels: u32 = 1;
        var total: usize = o.base.len;
        if (o.mips) {
            var lw = o.w;
            var lh = o.h;
            while (lw > 1 or lh > 1) {
                lw = @max(1, lw / 2);
                lh = @max(1, lh / 2);
                total += @as(usize, lw) * lh * 4;
                levels += 1;
            }
        }
        const out = alloc.alloc(f32, total) catch return null;
        @memcpy(out[0..o.base.len], o.base);
        var src: usize = 0;
        var dst: usize = o.base.len;
        var w: usize = o.w;
        var h: usize = o.h;
        for (1..levels) |_| {
            const nw = @max(1, w / 2);
            const nh = @max(1, h / 2);
            for (0..nh) |y| for (0..nw) |x| for (0..4) |k| {
                var sum: f32 = 0;
                for ([_]usize{ @min(y * 2, h - 1), @min(y * 2 + 1, h - 1) }) |sy| for ([_]usize{ @min(x * 2, w - 1), @min(x * 2 + 1, w - 1) }) |sx| {
                    sum += out[src + (sy * w + sx) * 4 + k];
                };
                out[dst + (y * nw + x) * 4 + k] = sum / 4;
            };
            src = dst;
            dst += nw * nh * 4;
            w = nw;
            h = nh;
        }
        return .{ .linear = out, .levels = levels };
    }
};

fn upload(o: struct { w: u32, h: u32, levels: u32, format: sg.PixelFormat, bytes: []const u8 }) gfx.Texture {
    const img = sg.makeImage(.{
        .width = @intCast(o.w),
        .height = @intCast(o.h),
        .num_mipmaps = @intCast(o.levels),
        .pixel_format = o.format,
        .data = .{ .ptr = o.bytes.ptr, .size = o.bytes.len },
    });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }), .w = @floatFromInt(o.w), .h = @floatFromInt(o.h) };
}

fn srgbToLinear(x: f32) f32 {
    return if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
}

fn linearToSrgb(x: f32) f32 {
    return if (x <= 0.0031308) x * 12.92 else 1.055 * std.math.pow(f32, x, 1.0 / 2.4) - 0.055;
}
