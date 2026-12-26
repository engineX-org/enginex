//! Models loaded once and shared: the CPU data (`model.Model`) and, when there is a GPU, vertex and
//! index buffers and the textures of their materials (decoded, scaled down to
//! `max_texture_size`, with a full mip chain).
//!
//!     const h = try assets.load(world.pool, "art/hero.glb");   // cached by path
//!     const a = assets.get(h);
//!
//! A `Mesh3D` names its model by path; the renderer's `resolve` loads it on first sight.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const c = @import("cdeps");
const clip_library = @import("clip_library.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const jobs = @import("../ecs/jobs.zig");
const lod = @import("lod.zig");
const math = @import("../math.zig");
const model_mod = @import("model.zig");
const startup = @import("../startup.zig");

pub const Model = model_mod.Model;
pub const ModelDiag = model_mod.Diag;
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
    /// Size of the top mip, and the bytes of the whole chain (0 until streaming asks for them).
    w: u32 = 0,
    h: u32 = 0,
    bytes: usize = 0,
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
    /// What a draw without a material of its own uses instead of the factors and the emissive texture above.
    bare: Bare,
    /// Linear average colour of the base colour texture (white without one, or without a GPU) and of the
    /// emissive texture (black without one), which SDFGI uses for the colour of a mesh.
    base_average: [3]f32 = .{ 1, 1, 1 },
    emissive_average: [3]f32 = .{ 0, 0, 0 },
    /// Coarser index ranges of the same vertices (see `lod.zig`); `range` picks one.
    lods: []const model_mod.LodRange = &.{},

    /// The index range of level of detail `level`; level 0 is the full mesh.
    pub fn range(p: *const Prim, level: u8) model_mod.LodRange {
        if (level == 0 or p.lods.len == 0) return .{ .first_index = p.first_index, .index_count = p.index_count };
        return p.lods[@min(level - 1, p.lods.len - 1)];
    }
};

/// The surface of a `Prim` as a draw without a material of its own shows it.
pub const Bare = struct {
    base_color: [4]f32,
    metallic: f32,
    roughness: f32,
    emissive_view: sg.View,
};

pub const MeshGpu = struct {
    vb: sg.Buffer = .{},
    skin_vb: sg.Buffer = .{},
    skin_vb1: sg.Buffer = .{},
    ib: sg.Buffer = .{},
    ib_bytes: usize = 0,
    prims: []Prim = &.{},
    morph: ?MorphGpu = null,
    skin: ?SkinGpu = null,
};

pub const SkinGpu = struct {
    vb_view: sg.View,
    inf_view: sg.View,
    inf1_view: sg.View,
};

pub const MorphGpu = struct {
    offsets: sg.Buffer,
    entries: sg.Buffer,
    base_view: sg.View,
    offsets_view: sg.View,
    entries_view: sg.View,
};

pub const Asset = struct {
    path: []u8,
    model: Model,
    meshes: []MeshGpu,
    /// Created on demand, per image of the model, once as sRGB and once as linear.
    tex_srgb: []Tex,
    tex_linear: []Tex,
    has_gpu: bool,
    /// Images decoded ahead of `buildPrims`; freed right after.
    pre: []?Mipped = &.{},
    /// Bytes the model holds: its file and CPU data, the vertex and index buffers and the textures.
    bytes: usize = 0,
    /// Made by the streamer, which unloads it again when it is far away. Anything loaded another way
    /// (`load`, a collider) stays until `unloadAll`.
    streamed: bool = false,
    /// The longest side its textures were scaled down to; 0 is `max_texture_size`.
    tex_cap: u32 = 0,
    /// The finest level of detail a draw may use (0 is every level). A streamer that has loaded only the
    /// coarse data of a model raises it, and lowers it again when the rest arrives.
    finest_lod: u8 = 0,

    pub fn skinned(a: *const Asset) bool {
        return a.model.skin != null;
    }

    /// Counts the bytes a model holds, once its textures are made (`Asset.bytes`).
    fn measure(a: *Asset) void {
        var geo: usize = 0;
        for (a.model.meshes) |mesh| geo += mesh.vertices.len * @sizeOf(Vertex) + (mesh.skin_vertices.len + mesh.skin_vertices1.len) * @sizeOf(SkinVertex) + mesh.indices.len * 4;
        a.bytes += a.model.arena.queryCapacity() + a.model.file.len + if (a.has_gpu) geo else 0;
    }
};

/// A handle is a slot; an unloaded asset leaves its slot empty and a later load may take it.
var assets: std.ArrayList(?*Asset) = .empty;
var white: Tex = .{};
var flat_normal: Tex = .{};
var black: Tex = .{};

pub fn get(h: Handle) *Asset {
    return assets.items[h].?;
}

/// The slots in use or free; handles are below it.
pub fn count() usize {
    return assets.items.len;
}

/// True while `h` names a loaded asset.
pub fn alive(h: Handle) bool {
    return h < assets.items.len and assets.items[h] != null;
}

pub fn find(path: []const u8) ?Handle {
    for (assets.items, 0..) |slot, i| if (slot) |a| {
        if (std.mem.eql(u8, a.path, path)) return @intCast(i);
    };
    return null;
}

var lod_applied: ?lod.Build = null;
var lod_dirty = false;

fn insert(a: *Asset) Handle {
    if (!lod.sameBuild(a.model.lod_built, lod_applied)) lod_dirty = true;
    for (assets.items, 0..) |slot, i| if (slot == null) {
        assets.items[i] = a;
        return @intCast(i);
    };
    assets.append(alloc, a) catch @panic("oom");
    return @intCast(assets.items.len - 1);
}

pub const LoadError = model_mod.LoadError;

/// Loads `path` (relative to the asset root) or returns the handle it already has. The images decode on `pool`
/// (a world's `pool`), or on the calling thread when it is null.
pub fn load(pool: ?*jobs.Pool, path: []const u8) LoadError!Handle {
    if (find(path)) |h| return h;
    loadMany(pool, &.{path});
    return find(path) orelse error.NotFound;
}

/// Loads every model in `paths` that is not loaded yet. The files are parsed one after the other, then
/// the images of all of them decode (and get their mips) together on the worker pool, then the GPU
/// objects are made. A model that fails is reported and skipped (`find` returns null for it).
pub fn loadMany(pool: ?*jobs.Pool, paths: []const []const u8) void {
    var fresh: std.ArrayList(*Asset) = .empty;
    defer fresh.deinit(alloc);
    for (paths) |path| {
        if (find(path) != null) continue;
        var dup: bool = false;
        for (fresh.items) |f| {
            if (std.mem.eql(u8, f.path, path)) dup = true;
        }
        if (dup) continue;
        var diag: ModelDiag = .{};
        const a = parse(path, &diag) catch |err| {
            log.err("render3d: cannot load model '{s}': {s}\n", .{ path, if (diag.len > 0) std.mem.trimEnd(u8, diag.message(), "\n") else @errorName(err) });
            continue;
        };
        fresh.append(alloc, a) catch @panic("oom");
    }
    if (!gfx.headless) predecode(pool, fresh.items);
    for (fresh.items) |a| {
        defer freePre(a);
        buildPrims(a) catch {
            log.err("render3d: cannot build '{s}'\n", .{a.path});
            continue;
        };
        (a).measure();
        _ = insert(a);
    }
}

fn parse(path: []const u8, diag: *ModelDiag) LoadError!*Asset {
    const a = try parseCpu(.{ .path = path, .timed = true, .diag = diag });
    errdefer freeAsset(a);
    const m_up = startup.begin("mesh upload");
    if (a.has_gpu) try uploadModel(a);
    m_up.end();
    return a;
}

/// Reads and parses a model, without touching the GPU. With `timed` false it is safe on a worker thread.
fn parseCpu(o: struct { path: []const u8, timed: bool, diag: *ModelDiag }) LoadError!*Asset {
    const m_parse = if (o.timed) startup.begin("glb read+parse") else undefined;
    var md = try Model.load(alloc, o.path, .{ .diag = o.diag });
    if (o.timed) m_parse.end();
    errdefer md.deinit();
    const a = try alloc.create(Asset);
    errdefer alloc.destroy(a);
    a.* = .{
        .path = try alloc.dupe(u8, o.path),
        .model = md,
        .meshes = try alloc.alloc(MeshGpu, md.meshes.len),
        .tex_srgb = try alloc.alloc(Tex, md.images.len),
        .tex_linear = try alloc.alloc(Tex, md.images.len),
        .has_gpu = !gfx.headless,
    };
    @memset(a.tex_srgb, .{});
    @memset(a.tex_linear, .{});
    for (a.meshes) |*m| m.* = .{};
    return a;
}

fn freeAsset(a: *Asset) void {
    clip_library.forgetModel(&a.model);
    if (a.has_gpu) {
        for (a.meshes) |m| {
            if (m.morph) |mg| {
                sg.destroyView(mg.base_view);
                sg.destroyView(mg.offsets_view);
                sg.destroyView(mg.entries_view);
                sg.destroyBuffer(mg.offsets);
                sg.destroyBuffer(mg.entries);
            }
            if (m.skin) |sk| {
                sg.destroyView(sk.vb_view);
                sg.destroyView(sk.inf_view);
                if (sk.inf1_view.id != sk.inf_view.id) sg.destroyView(sk.inf1_view);
            }
            if (m.vb.id != 0) sg.destroyBuffer(m.vb);
            if (m.skin_vb.id != 0) sg.destroyBuffer(m.skin_vb);
            if (m.skin_vb1.id != 0) sg.destroyBuffer(m.skin_vb1);
            if (m.ib.id != 0) sg.destroyBuffer(m.ib);
        }
        for (a.tex_srgb) |t| destroyTex(t);
        for (a.tex_linear) |t| destroyTex(t);
    }
    freePre(a);
    for (a.meshes) |m| alloc.free(m.prims);
    alloc.free(a.meshes);
    alloc.free(a.tex_srgb);
    alloc.free(a.tex_linear);
    alloc.free(a.path);
    a.model.deinit();
    alloc.destroy(a);
}

/// Makes the generated levels of detail of every loaded model match `lod.settings` (see `lod.zig`). The
/// renderer calls it at the start of each frame; it costs one comparison of the settings while none that
/// shape the levels has changed and no model has loaded with other ones.
pub fn syncLod() void {
    const want = lod.wanted();
    if (!lod_dirty and lod.sameBuild(lod_applied, want)) return;
    lod_applied = want;
    lod_dirty = false;
    for (assets.items) |slot| if (slot) |a| {
        const changed = a.model.syncLods() catch |e| {
            log.err("lod: {s}: {s}\n", .{ a.path, @errorName(e) });
            a.model.lod_built = lod.wanted();
            continue;
        };
        if (!changed) continue;
        for (a.model.meshes, a.meshes) |mesh, *g| {
            for (mesh.primitives, g.prims) |p, *out| out.lods = p.lods;
            if (!a.has_gpu) continue;
            a.bytes -= g.ib_bytes;
            sg.destroyBuffer(g.ib);
            g.ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = .{ .ptr = mesh.indices.ptr, .size = mesh.indices.len * 4 } });
            g.ib_bytes = mesh.indices.len * 4;
            a.bytes += g.ib_bytes;
        }
    };
}

/// Frees every model and texture (shutdown, tests).
pub fn unloadAll() void {
    defer clip_library.deinit();
    for (file_textures.items) |f| {
        destroyTex(f.tex);
        alloc.free(f.path);
    }
    file_textures.clearAndFree(alloc);
    for (assets.items) |slot| if (slot) |a| freeAsset(a);
    assets.clearAndFree(alloc);
}

/// Frees one model and its textures and empties its slot. The caller clears every handle that names it
/// and makes sure no draw of it is still being built.
pub fn unload(h: Handle) void {
    const a = assets.items[h] orelse return;
    assets.items[h] = null;
    freeAsset(a);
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
        const morphs = mesh.morph != null;
        g.vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = morphs or mesh.skinned() }, .data = .{ .ptr = mesh.vertices.ptr, .size = mesh.vertices.len * @sizeOf(Vertex) } });
        if (morphs) {
            const m = mesh.morph.?;
            const none = [_]model_mod.MorphEntry{.{ .dpos = .{ 0, 0, 0 }, .target = 0, .dnor = .{ 0, 0, 0 } }};
            const ents: []const model_mod.MorphEntry = if (m.entries.len > 0) m.entries else &none;
            const off = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = m.offsets.ptr, .size = m.offsets.len * 4 } });
            const ent = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = ents.ptr, .size = ents.len * @sizeOf(model_mod.MorphEntry) } });
            g.morph = .{
                .offsets = off,
                .entries = ent,
                .base_view = sg.makeView(.{ .storage_buffer = .{ .buffer = g.vb } }),
                .offsets_view = sg.makeView(.{ .storage_buffer = .{ .buffer = off } }),
                .entries_view = sg.makeView(.{ .storage_buffer = .{ .buffer = ent } }),
            };
        }
        if (mesh.skinned()) {
            g.skin_vb = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = mesh.skin_vertices.ptr, .size = mesh.skin_vertices.len * @sizeOf(SkinVertex) } });
            if (mesh.influences() == 8) g.skin_vb1 = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = mesh.skin_vertices1.ptr, .size = mesh.skin_vertices1.len * @sizeOf(SkinVertex) } });
            const inf = sg.makeView(.{ .storage_buffer = .{ .buffer = g.skin_vb } });
            g.skin = .{
                .vb_view = sg.makeView(.{ .storage_buffer = .{ .buffer = g.vb } }),
                .inf_view = inf,
                .inf1_view = if (g.skin_vb1.id != 0) sg.makeView(.{ .storage_buffer = .{ .buffer = g.skin_vb1 } }) else inf,
            };
        }
        g.ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = .{ .ptr = mesh.indices.ptr, .size = mesh.indices.len * 4 } });
        g.ib_bytes = mesh.indices.len * 4;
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
            const bare = mt.bare orelse model_mod.Bare{ .base_color = mt.base_color, .metallic = mt.metallic, .roughness = mt.roughness };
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
                    imageView(.{ .a = a, .image = mt.base_color_image, .srgb = true, .slot = 0 }),
                    imageView(.{ .a = a, .image = mt.normal_image, .srgb = false, .slot = 1 }),
                    imageView(.{ .a = a, .image = mt.orm_image, .srgb = false, .slot = 2 }),
                    imageView(.{ .a = a, .image = mt.emissive_image, .srgb = true, .slot = if (mt.bare != null) 0 else 3 }),
                } else @splat(.{}),
                .bare = .{
                    .base_color = bare.base_color,
                    .metallic = bare.metallic,
                    .roughness = bare.roughness,
                    .emissive_view = if (a.has_gpu) imageView(.{ .a = a, .image = mt.emissive_image, .srgb = true, .slot = 3 }) else .{},
                },
                .lods = p.lods,
                .base_average = imageAverage(a, mt.base_color_image) orelse .{ 1, 1, 1 },
                .emissive_average = imageAverage(a, mt.emissive_image) orelse .{ 0, 0, 0 },
            };
        }
    }
}

/// The average colour of an sRGB image, in linear light: its last mip, the one texel of the chain. Null
/// without the image or while it is not decoded.
fn imageAverage(a: *const Asset, image: u32) ?[3]f32 {
    if (image == model_mod.none or image >= a.pre.len) return null;
    const mp = a.pre[image] orelse return null;
    const px = mp.data[mp.data.len - 4 ..];
    var out: [3]f32 = undefined;
    for (0..3) |i| out[i] = std.math.pow(f32, @as(f32, @floatFromInt(px[i])) / 255.0, 2.2);
    return out;
}

fn imageView(o: struct { a: *Asset, image: u32, srgb: bool, slot: usize }) sg.View {
    if (o.image == model_mod.none) return defaultView(o.slot);
    const list = if (o.srgb) o.a.tex_srgb else o.a.tex_linear;
    if (list[o.image].img.id == 0) {
        const im = o.a.model.images[o.image];
        const have_pre = o.image < o.a.pre.len and o.a.pre[o.image] != null;
        list[o.image] = if (have_pre) uploadMips(o.a.pre[o.image].?, o.srgb) else makeTexture(o.a, im, o.srgb);
        o.a.bytes += list[o.image].bytes;
    }
    const t = list[o.image];
    return if (t.img.id != 0) t.view else defaultView(o.slot);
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
    } else log.err("render3d: missing texture {s}\n", .{path});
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
        log.err("render3d: {s}: image '{s}' has no data\n", .{ a.path, im.name });
        return .{};
    }
    return makeTextureBytes(im.name, bytes, srgb);
}

fn makeTextureBytes(label: []const u8, bytes: []const u8, srgb: bool) Tex {
    const m = decodeMips(bytes, label, max_texture_size) orelse return .{};
    defer alloc.free(m.data);
    return uploadMips(m, srgb);
}

/// A texture from decoded RGBA8 pixels: scaled down to `max_texture_size`, with a full mip chain.
pub fn makeTexturePixels(rgba: []const u8, width: usize, height: usize, srgb: bool) Tex {
    const m = buildMips(rgba, width, height) orelse return .{};
    defer alloc.free(m.data);
    return uploadMips(m, srgb);
}

/// All mip levels of one image, packed one after the other (what sokol wants as one range).
pub const Mipped = struct { data: []u8, w: usize, h: usize, mips: u32 };

/// Scales to `max_texture_size` and builds the mip chain. CPU only, so it runs on worker threads.
fn buildMips(rgba: []const u8, width: usize, height: usize) ?Mipped {
    return buildMipsCap(rgba, width, height, max_texture_size);
}

/// `buildMips` with the longest side `cap` instead of `max_texture_size`. The levels of a smaller cap are the
/// levels of a larger one, bit for bit, so swapping one for the other changes nothing at a distance.
fn buildMipsCap(rgba: []const u8, width: usize, height: usize, cap: u32) ?Mipped {
    var cur_w: usize = width;
    var cur_h: usize = height;
    var level = alloc.alloc(u8, cur_w * cur_h * 4) catch return null;
    @memcpy(level, rgba[0 .. cur_w * cur_h * 4]);
    defer alloc.free(level);
    while (cur_w > cap or cur_h > cap) {
        const next = downsample(level, cur_w, cur_h) orelse return null;
        alloc.free(level);
        level = next.data;
        cur_w = next.w;
        cur_h = next.h;
    }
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
    const packed_data = alloc.alloc(u8, total) catch return null;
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
    return .{ .data = packed_data, .w = cur_w, .h = cur_h, .mips = mips };
}

fn uploadMips(m: Mipped, srgb: bool) Tex {
    const m_up = startup.begin("texture upload");
    defer m_up.end();
    const img = sg.makeImage(.{
        .width = @intCast(m.w),
        .height = @intCast(m.h),
        .num_mipmaps = @intCast(m.mips),
        .pixel_format = if (srgb) .SRGB8A8 else .RGBA8,
        .data = .{ .ptr = m.data.ptr, .size = m.data.len },
    });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }), .w = @intCast(m.w), .h = @intCast(m.h), .bytes = m.data.len };
}

/// Decodes PNG or JPEG bytes and builds the mips, scaled down to `cap`. Thread safe.
fn decodeMips(bytes: []const u8, label: []const u8, cap: u32) ?Mipped {
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4);
    if (px == null) {
        log.err("render3d: cannot decode image '{s}'\n", .{label});
        return null;
    }
    defer c.stbi_image_free(px);
    const n: usize = @intCast(w * h * 4);
    return buildMipsCap(px[0..n], @intCast(w), @intCast(h), cap);
}

const PreJob = struct { a: *Asset, image: u32 };
const PreCtx = struct { jobs: []const PreJob, cap: u32 };

/// The pixels of one image of a model as a mip chain scaled to `cap`: raw pixels, embedded bytes or a file.
/// Thread safe.
fn decodeImage(im: model_mod.Image, cap: u32) ?Mipped {
    if (im.raw.len > 0) return buildMipsCap(im.raw, im.raw_w, im.raw_h, cap);
    var file: ?[]u8 = null;
    defer if (file) |f| alloc.free(f);
    var bytes: []const u8 = im.bytes;
    if (bytes.len == 0 and im.path.len > 0) {
        file = fileio.readAsset(im.path);
        if (file) |f| bytes = f;
    }
    if (bytes.len == 0) return null;
    return decodeMips(bytes, im.name, cap);
}

fn preJob(ctx: *anyopaque, index: u32, _: u32) void {
    const pc: *PreCtx = @ptrCast(@alignCast(ctx));
    const job = pc.jobs[index];
    job.a.pre[job.image] = decodeImage(job.a.model.images[job.image], pc.cap);
}

/// The images the materials of `a` use, once each.
fn usedImages(a: *const Asset, out: *std.ArrayList(u32)) bool {
    for (a.model.materials) |mt| {
        for ([_]u32{ mt.base_color_image, mt.normal_image, mt.orm_image, mt.emissive_image }) |im| {
            if (im == model_mod.none or std.mem.findScalar(u32, out.items, im) != null) continue;
            out.append(alloc, im) catch return false;
        }
    }
    return true;
}

/// Decodes every image the materials of `list` use, all on the worker pool at once, so the textures
/// made next only upload.
fn predecode(pool: ?*jobs.Pool, list: []const *Asset) void {
    const m_pre = startup.begin("image decode+mips (parallel)");
    defer m_pre.end();
    var work: std.ArrayList(PreJob) = .empty;
    defer work.deinit(alloc);
    for (list) |a| {
        a.pre = alloc.alloc(?Mipped, a.model.images.len) catch return;
        @memset(a.pre, null);
        var seen: std.ArrayList(u32) = .empty;
        defer seen.deinit(alloc);
        if (!usedImages(a, &seen)) return;
        for (seen.items) |im| work.append(alloc, .{ .a = a, .image = im }) catch return;
    }
    var pc: PreCtx = .{ .jobs = work.items, .cap = max_texture_size };
    if (pool) |p| p.run(@intCast(work.items.len), &pc, preJob) else for (0..work.items.len) |i| preJob(&pc, @intCast(i), 0);
}

// ------------------------------------------------------------------------------ streaming

/// Reads a model and decodes its images on the calling thread, scaled down to `cap`, without touching
/// the GPU or the asset list: safe on a worker thread. `finish` makes it usable. Null when the file is
/// missing or broken.
pub fn stage(path: []const u8, cap: u32, diag: *ModelDiag) ?*Asset {
    const a = parseCpu(.{ .path = path, .timed = false, .diag = diag }) catch return null;
    a.streamed = true;
    a.tex_cap = cap;
    a.pre = alloc.alloc(?Mipped, a.model.images.len) catch {
        freeAsset(a);
        return null;
    };
    @memset(a.pre, null);
    if (!gfx.headless) {
        var seen: std.ArrayList(u32) = .empty;
        defer seen.deinit(alloc);
        if (!usedImages(a, &seen)) {
            freeAsset(a);
            return null;
        }
        for (seen.items) |im| a.pre[im] = decodeImage(a.model.images[im], cap);
    }
    return a;
}

/// What a staged model will hold once it is on the GPU: `Asset.bytes` without the textures made later, plus
/// the decoded images.
pub fn stagedBytes(a: *const Asset) usize {
    var geo: usize = 0;
    for (a.model.meshes) |mesh| geo += mesh.vertices.len * @sizeOf(Vertex) + (mesh.skin_vertices.len + mesh.skin_vertices1.len) * @sizeOf(SkinVertex) + mesh.indices.len * 4;
    var n: usize = a.model.arena.queryCapacity() + a.model.file.len + if (a.has_gpu) geo else 0;
    for (a.pre) |m| if (m) |mm| {
        n += mm.data.len;
    };
    return n;
}

/// Puts a staged model on the GPU and in the asset list. Main thread. Null, with everything freed, when
/// it cannot be built.
pub fn finish(a: *Asset) ?Handle {
    if (a.has_gpu) uploadModel(a) catch {
        freeAsset(a);
        return null;
    };
    buildPrims(a) catch {
        log.err("render3d: cannot build '{s}'\n", .{a.path});
        freeAsset(a);
        return null;
    };
    freePre(a);
    (a).measure();
    return insert(a);
}

/// Throws a staged model away.
pub fn discard(a: *Asset) void {
    freeAsset(a);
}

/// Where `cap` leaves an image of `w` x `h`: halved until the longest side fits.
fn fit(w: u32, h: u32, cap: u32) math.SizeOf(u32) {
    var fw = w;
    var fh = h;
    while (fw > cap or fh > cap) {
        fw = @max(1, fw / 2);
        fh = @max(1, fh / 2);
    }
    return .{ .w = fw, .h = fh };
}

/// Decodes again, for the textures of `a` that are smaller than `cap` would make them, the images at `cap`
/// into `out` (one entry per image, null for those that stay). Thread safe while the main thread leaves the
/// asset's textures alone.
pub fn decodeUpgrade(a: *const Asset, cap: u32, out: []?Mipped) void {
    @memset(out, null);
    for (a.model.images, 0..) |im, i| {
        const cur = if (a.tex_srgb[i].img.id != 0) a.tex_srgb[i] else if (a.tex_linear[i].img.id != 0) a.tex_linear[i] else continue;
        if (im.raw.len == 0 and im.bytes.len > 0) {
            var w: c_int = 0;
            var h: c_int = 0;
            var comp: c_int = 0;
            if (c.stbi_info_from_memory(im.bytes.ptr, @intCast(im.bytes.len), &w, &h, &comp) != 0) {
                const want = fit(@intCast(w), @intCast(h), @min(cap, max_texture_size));
                if (want.w == cur.w and want.h == cur.h) continue;
            }
        }
        out[i] = decodeImage(im, @min(cap, max_texture_size));
        if (out[i]) |mm| if (mm.w == cur.w and mm.h == cur.h) {
            alloc.free(mm.data);
            out[i] = null;
        };
    }
}

/// Frees what `decodeUpgrade` made and `swapTexture` did not take.
pub fn dropUpgrade(out: []?Mipped) void {
    for (out) |m| if (m) |mm| alloc.free(mm.data);
}

/// Replaces the textures of image `image` (sRGB and linear, whichever exist) by ones made from `mp` and
/// points every draw range at them. Takes `mp`. Main thread.
pub fn swapTexture(a: *Asset, image: u32, mp: Mipped) void {
    defer alloc.free(mp.data);
    inline for (.{ true, false }) |srgb| {
        const list = if (srgb) a.tex_srgb else a.tex_linear;
        const old = list[image];
        if (old.img.id != 0) {
            const new = uploadMips(mp, srgb);
            list[image] = new;
            a.bytes = a.bytes - old.bytes + new.bytes;
            retarget(a, old.view, new.view);
            destroyTex(old);
        }
    }
}

fn retarget(a: *Asset, from: sg.View, to: sg.View) void {
    for (a.meshes) |g| for (g.prims) |*p| {
        for (&p.views) |*v| if (v.id == from.id) {
            v.* = to;
        };
        if (p.bare.emissive_view.id == from.id) p.bare.emissive_view = to;
    };
}

fn freePre(a: *Asset) void {
    for (a.pre) |m| if (m) |mm| alloc.free(mm.data);
    if (a.pre.len > 0) alloc.free(a.pre);
    a.pre = &.{};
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

test "render3d: the mip box filter averages 2x2 blocks and handles odd sizes" {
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
