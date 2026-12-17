//! Models loaded once and shared: the CPU data (`model.Model`) and, when there is a GPU, vertex and
//! index buffers and the textures of their materials (decoded, scaled down to
//! `max_texture_size`, with a full mip chain).
//!
//!     const h = try assets.load("art/hero.glb");   // cached by path
//!     const a = assets.get(h);
//!
//! A `MeshRenderer` names its model by path; the renderer's `resolve` loads it on first sight.
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;
const c = @import("cdeps");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const model_mod = @import("model.zig");

pub const Model = model_mod.Model;
pub const Vertex = model_mod.Vertex;
pub const SkinVertex = model_mod.SkinVertex;

const alloc = fileio.alloc;

/// Textures larger than this are halved until they fit. Set it before the first model loads.
pub var max_texture_size: u32 = 2048;

pub const Handle = u32;
pub const invalid: Handle = std.math.maxInt(u32);

pub const Tex = struct {
    img: sg.Image = .{},
    view: sg.View = .{},
};

/// A draw range of a mesh with everything the pixel shader needs from its material.
pub const Prim = struct {
    first_index: u32,
    index_count: u32,
    base_color: [4]f32,
    metallic: f32,
    roughness: f32,
    emissive: [3]f32,
    normal_scale: f32,
    alpha_cutoff: f32,
    double_sided: bool,
    blend: bool,
    /// Textures: base colour (sRGB), normal, occlusion-roughness-metalness, emissive.
    views: [4]sg.View,
};

pub const MeshGpu = struct {
    vb: sg.Buffer = .{},
    skin_vb: sg.Buffer = .{},
    ib: sg.Buffer = .{},
    prims: []Prim = &.{},
};

pub const Asset = struct {
    path: []u8,
    model: Model,
    meshes: []MeshGpu,
    /// Created on demand, per image of the model, once as sRGB and once as linear.
    tex_srgb: []Tex,
    tex_linear: []Tex,
    has_gpu: bool,

    pub fn skinned(a: *const Asset) bool {
        return a.model.skin != null;
    }
};

var assets: std.ArrayList(*Asset) = .empty;
var white: Tex = .{};
var flat_normal: Tex = .{};
var black: Tex = .{};

pub fn get(h: Handle) *Asset {
    return assets.items[h];
}

pub fn count() usize {
    return assets.items.len;
}

pub fn find(path: []const u8) ?Handle {
    for (assets.items, 0..) |a, i| if (std.mem.eql(u8, a.path, path)) return @intCast(i);
    return null;
}

pub const LoadError = model_mod.LoadError;

/// Loads `path` (relative to the asset root) or returns the handle it already has.
pub fn load(path: []const u8) LoadError!Handle {
    if (find(path)) |h| return h;
    var md = try Model.load(alloc, path);
    errdefer md.deinit();
    const a = try alloc.create(Asset);
    errdefer alloc.destroy(a);
    a.* = .{
        .path = try alloc.dupe(u8, path),
        .model = md,
        .meshes = try alloc.alloc(MeshGpu, md.meshes.len),
        .tex_srgb = try alloc.alloc(Tex, md.images.len),
        .tex_linear = try alloc.alloc(Tex, md.images.len),
        .has_gpu = !gfx.headless,
    };
    @memset(a.tex_srgb, .{});
    @memset(a.tex_linear, .{});
    for (a.meshes) |*m| m.* = .{};
    if (a.has_gpu) try uploadModel(a);
    try buildPrims(a);
    try assets.append(alloc, a);
    return @intCast(assets.items.len - 1);
}

/// Frees every model and texture (shutdown, tests).
pub fn unloadAll() void {
    for (file_textures.items) |f| {
        destroyTex(f.tex);
        alloc.free(f.path);
    }
    file_textures.clearAndFree(alloc);
    for (assets.items) |a| {
        if (a.has_gpu) {
            for (a.meshes) |m| {
                if (m.vb.id != 0) sg.destroyBuffer(m.vb);
                if (m.skin_vb.id != 0) sg.destroyBuffer(m.skin_vb);
                if (m.ib.id != 0) sg.destroyBuffer(m.ib);
            }
            for (a.tex_srgb) |t| destroyTex(t);
            for (a.tex_linear) |t| destroyTex(t);
        }
        for (a.meshes) |m| alloc.free(m.prims);
        alloc.free(a.meshes);
        alloc.free(a.tex_srgb);
        alloc.free(a.tex_linear);
        alloc.free(a.path);
        a.model.deinit();
        alloc.destroy(a);
    }
    assets.clearAndFree(alloc);
}

fn destroyTex(t: Tex) void {
    if (t.img.id == 0) return;
    sg.destroyView(t.view);
    sg.destroyImage(t.img);
}

fn defaults() void {
    if (white.img.id != 0) return;
    white = pixelTex(&.{ 255, 255, 255, 255 }, .RGBA8);
    flat_normal = pixelTex(&.{ 128, 128, 255, 255 }, .RGBA8);
    black = pixelTex(&.{ 0, 0, 0, 255 }, .RGBA8);
}

fn pixelTex(px: *const [4]u8, fmt: sg.PixelFormat) Tex {
    const img = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = fmt, .data = .{ .ptr = px, .size = 4 } });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }) };
}

/// The 1x1 stand-ins for a material without that texture.
pub fn defaultView(slot: usize) sg.View {
    defaults();
    return switch (slot) {
        0, 2 => white.view,
        1 => flat_normal.view,
        else => black.view,
    };
}

fn uploadModel(a: *Asset) LoadError!void {
    defaults();
    for (a.model.meshes, a.meshes) |mesh, *g| {
        g.vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = .{ .ptr = mesh.vertices.ptr, .size = mesh.vertices.len * @sizeOf(Vertex) } });
        if (mesh.skinned()) g.skin_vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true }, .data = .{ .ptr = mesh.skin_vertices.ptr, .size = mesh.skin_vertices.len * @sizeOf(SkinVertex) } });
        g.ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = .{ .ptr = mesh.indices.ptr, .size = mesh.indices.len * 4 } });
    }
}

/// The draw ranges of every mesh with their material numbers. With a GPU the textures are made
/// too; without one (tests, headless runs) the views stay empty.
fn buildPrims(a: *Asset) LoadError!void {
    const md = &a.model;
    for (md.meshes, a.meshes) |mesh, *g| {
        g.prims = try alloc.alloc(Prim, mesh.primitives.len);
        for (mesh.primitives, g.prims) |p, *out| {
            const mt = md.materials[p.material];
            out.* = .{
                .first_index = p.first_index,
                .index_count = p.index_count,
                .base_color = mt.base_color,
                .metallic = mt.metallic,
                .roughness = mt.roughness,
                .emissive = .{ mt.emissive[0] * mt.emissive_strength, mt.emissive[1] * mt.emissive_strength, mt.emissive[2] * mt.emissive_strength },
                .normal_scale = mt.normal_scale,
                .alpha_cutoff = if (mt.alpha_mode == .mask) mt.alpha_cutoff else -1,
                .double_sided = mt.double_sided,
                .blend = mt.alpha_mode == .blend,
                .views = if (a.has_gpu) .{
                    imageView(a, mt.base_color_image, true, 0),
                    imageView(a, mt.normal_image, false, 1),
                    imageView(a, mt.orm_image, false, 2),
                    imageView(a, mt.emissive_image, true, 3),
                } else @splat(.{}),
            };
        }
    }
}

fn imageView(a: *Asset, image: u32, srgb: bool, slot: usize) sg.View {
    if (image == model_mod.none) return defaultView(slot);
    const list = if (srgb) a.tex_srgb else a.tex_linear;
    if (list[image].img.id == 0) {
        const im = a.model.images[image];
        list[image] = makeTexture(a, im, srgb);
    }
    const t = list[image];
    return if (t.img.id != 0) t.view else defaultView(slot);
}

const FileTex = struct { path: []u8, srgb: bool, tex: Tex };
var file_textures: std.ArrayList(FileTex) = .empty;

/// A texture file of the asset root (PNG or JPEG) as a texture with mips; cached by path and
/// colour space. `srgb` for colours, false for data. A file that is missing gives a white texture.
pub fn fileTexture(path: []const u8, srgb: bool) sg.View {
    for (file_textures.items) |f| if (f.srgb == srgb and std.mem.eql(u8, f.path, path)) return if (f.tex.img.id != 0) f.tex.view else defaultView(0);
    defaults();
    var tex: Tex = .{};
    if (fileio.readAsset(path)) |bytes| {
        defer alloc.free(bytes);
        tex = makeTextureBytes(path, bytes, srgb);
    } else std.debug.print("r3d: missing texture {s}\n", .{path});
    file_textures.append(alloc, .{ .path = alloc.dupe(u8, path) catch @panic("oom"), .srgb = srgb, .tex = tex }) catch @panic("oom");
    return if (tex.img.id != 0) tex.view else defaultView(0);
}

fn makeTexture(a: *Asset, im: model_mod.Image, srgb: bool) Tex {
    var file: ?[]u8 = null;
    defer if (file) |f| alloc.free(f);
    if (im.raw.len > 0) return makeTexturePixels(im.raw, im.raw_w, im.raw_h, srgb);
    var bytes: []const u8 = im.bytes;
    if (bytes.len == 0 and im.path.len > 0) {
        file = fileio.readAsset(im.path);
        if (file) |f| bytes = f;
    }
    if (bytes.len == 0) {
        std.debug.print("r3d: {s}: image '{s}' has no data\n", .{ a.path, im.name });
        return .{};
    }
    return makeTextureBytes(im.name, bytes, srgb);
}

fn makeTextureBytes(label: []const u8, bytes: []const u8, srgb: bool) Tex {
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4);
    if (px == null) {
        std.debug.print("r3d: cannot decode image '{s}'\n", .{label});
        return .{};
    }
    defer c.stbi_image_free(px);
    const n: usize = @intCast(w * h * 4);
    return makeTexturePixels(px[0..n], @intCast(w), @intCast(h), srgb);
}

/// A texture from decoded RGBA8 pixels: scaled down to `max_texture_size`, with a full mip chain.
pub fn makeTexturePixels(rgba: []const u8, width: usize, height: usize, srgb: bool) Tex {
    var cur_w: usize = width;
    var cur_h: usize = height;
    var level = alloc.alloc(u8, cur_w * cur_h * 4) catch return .{};
    @memcpy(level, rgba[0 .. cur_w * cur_h * 4]);
    defer alloc.free(level);
    while (cur_w > max_texture_size or cur_h > max_texture_size) {
        const next = downsample(level, cur_w, cur_h) orelse return .{};
        alloc.free(level);
        level = next.data;
        cur_w = next.w;
        cur_h = next.h;
    }
    // The chain of mips, packed one after the other.
    var total: usize = 0;
    var mips: u32 = 1;
    {
        var mw = cur_w;
        var mh = cur_h;
        total = mw * mh * 4;
        while (mw > 1 or mh > 1) {
            mw = @max(1, mw / 2);
            mh = @max(1, mh / 2);
            total += mw * mh * 4;
            mips += 1;
        }
    }
    const packed_data = alloc.alloc(u8, total) catch return .{};
    defer alloc.free(packed_data);
    @memcpy(packed_data[0 .. cur_w * cur_h * 4], level[0 .. cur_w * cur_h * 4]);
    var off: usize = cur_w * cur_h * 4;
    var mw = cur_w;
    var mh = cur_h;
    var src: []const u8 = packed_data[0 .. cur_w * cur_h * 4];
    var i: u32 = 1;
    while (i < mips) : (i += 1) {
        const next = downsampleInto(src, mw, mh, packed_data[off..]);
        src = packed_data[off .. off + next.w * next.h * 4];
        off += next.w * next.h * 4;
        mw = next.w;
        mh = next.h;
    }
    const img = sg.makeImage(.{
        .width = @intCast(cur_w),
        .height = @intCast(cur_h),
        .num_mipmaps = @intCast(mips),
        .pixel_format = if (srgb) .SRGB8A8 else .RGBA8,
        .data = .{ .ptr = packed_data.ptr, .size = packed_data.len },
    });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }) };
}

const Level = struct { data: []u8, w: usize, h: usize };

fn downsample(src: []const u8, w: usize, h: usize) ?Level {
    const nw = @max(1, w / 2);
    const nh = @max(1, h / 2);
    const out = alloc.alloc(u8, nw * nh * 4) catch return null;
    _ = downsampleInto(src, w, h, out);
    return .{ .data = out, .w = nw, .h = nh };
}

/// Box filter to half size (rounded down, at least 1) into `dst`.
fn downsampleInto(src: []const u8, w: usize, h: usize, dst: []u8) struct { w: usize, h: usize } {
    const nw = @max(1, w / 2);
    const nh = @max(1, h / 2);
    for (0..nh) |y| {
        const y0 = @min(y * 2, h - 1);
        const y1 = @min(y * 2 + 1, h - 1);
        for (0..nw) |x| {
            const x0 = @min(x * 2, w - 1);
            const x1 = @min(x * 2 + 1, w - 1);
            inline for (0..4) |ch| {
                const sum: u32 = @as(u32, src[(y0 * w + x0) * 4 + ch]) + src[(y0 * w + x1) * 4 + ch] + src[(y1 * w + x0) * 4 + ch] + src[(y1 * w + x1) * 4 + ch];
                dst[(y * nw + x) * 4 + ch] = @intCast((sum + 2) / 4);
            }
        }
    }
    return .{ .w = nw, .h = nh };
}

const testing = std.testing;

test "r3d: the mip box filter averages 2x2 blocks and handles odd sizes" {
    var src: [4 * 4]u8 = .{ 0, 0, 0, 255, 100, 100, 100, 255, 200, 200, 200, 255, 100, 100, 100, 255 };
    var dst: [4]u8 = undefined;
    const r = downsampleInto(&src, 2, 2, &dst);
    try testing.expectEqual(@as(usize, 1), r.w);
    try testing.expectEqual(@as(u8, 100), dst[0]);
    try testing.expectEqual(@as(u8, 255), dst[3]);
    var odd: [3 * 1 * 4]u8 = .{ 10, 10, 10, 255, 20, 20, 20, 255, 30, 30, 30, 255 };
    var d2: [4]u8 = undefined;
    const r2 = downsampleInto(&odd, 3, 1, &d2);
    try testing.expectEqual(@as(usize, 1), r2.w);
    try testing.expectEqual(@as(u8, 15), d2[0]);
}
