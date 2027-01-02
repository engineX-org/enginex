//! Models loaded once and shared: the CPU data (`model.Model`) and, when there is a GPU, vertex and
//! index buffers and the textures of their materials (decoded, scaled down to
//! `max_texture_size`, with a full mip chain).
//!
//! A `Mesh3D` names its model by path; the renderer's `resolve` loads it on first sight. A game makes a model
//! of its own with `Models.fromVertices` and names it the same way.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const anim_graph = @import("anim_graph.zig");
const Assets = @import("../Assets.zig");
const c = @import("cdeps");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const jobs = @import("../ecs/jobs.zig");
const lod = @import("lod.zig");
const m3 = @import("../math3d.zig");
const math = @import("../math.zig");
const model_import = @import("model_import.zig");
const model_mod = @import("model.zig");
const startup = @import("../startup.zig");

pub const Model = model_mod.Model;
pub const ModelDiag = model_mod.Diag;
pub const Vertex = model_mod.Vertex;
pub const SkinVertex = model_mod.SkinVertex;

const alloc = fileio.alloc;

/// A model: its slot and the generation the slot had when the model took it. Unloading a model bumps the
/// generation, so a handle to it never names the model that takes the slot next. 20 bits of index and 12 of
/// generation in a u32; a slot reused 4096 times wraps its generation.
pub const Handle = packed struct(u32) {
    index: u20,
    generation: u12,
};
pub const invalid: Handle = .{ .index = std.math.maxInt(u20), .generation = 0 };

const Slot = struct { asset: ?*Asset = null, generation: u12 = 0 };

/// The models of `Models` as of `Models.table`: what a frame's draws and jobs look their handles up in. A load
/// that adds a slot makes a new table.
pub const Table = struct {
    slots: []const Slot = &.{},

    /// False for `invalid` and for a handle whose model was unloaded, even once another model takes its slot.
    pub fn alive(t: Table, h: Handle) bool {
        if (h.index >= t.slots.len) return false;
        const s = t.slots[h.index];
        return s.asset != null and s.generation == h.generation;
    }

    /// The model `h` names. Panics on a handle that `alive` refuses.
    pub fn get(t: Table, h: Handle) *Asset {
        if (!t.alive(h)) std.debug.panic("render3d: the model handle {d}.{d} names no loaded model", .{ h.index, h.generation });
        return t.slots[h.index].asset.?;
    }
};

pub const Tex = struct {
    img: sg.Image = .{},
    view: sg.View = .{},
    /// Size of the top mip, and the bytes of the whole chain (0 until streaming asks for them).
    w: u32 = 0,
    h: u32 = 0,
    bytes: usize = 0,
};

/// A draw range of a mesh with everything the pixel shader needs from its material.
const identity_uv_map: [8][4]f32 = (model_mod.TexMap{}).shaderRows() ++ (model_mod.TexMap{}).shaderRows() ++ (model_mod.TexMap{}).shaderRows() ++ (model_mod.TexMap{}).shaderRows();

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
    /// The part of the mesh (`MeshGpu.parts`) whose buffers the range draws from: `first_index`, `index_count` and
    /// `lods` count in that part's index buffer.
    part: u16 = 0,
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
    /// How each texture of `views` reads the vertex's texture coordinates, two rows each (`model.TexMap.shaderRows`).
    uv_map: [8][4]f32 = identity_uv_map,
    /// The sampler of each texture of `views`, from the file's samplers; no ids without a GPU.
    samplers: [4]sg.Sampler = @splat(.{}),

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

/// The vertex and index buffers of some primitives of a mesh, `prim_count` of them from `first_prim` on. A mesh takes
/// one part, or several when its vertices or indices do not fit one buffer (`Models.max_buffer_bytes`).
pub const Part = struct {
    vb: sg.Buffer = .{},
    ib: sg.Buffer = .{},
    ib_bytes: usize = 0,
    /// The mesh vertex that is vertex 0 of `vb`.
    first_vertex: u32 = 0,
    vertex_count: u32 = 0,
    first_prim: u32 = 0,
    prim_count: u32 = 0,
};

pub const MeshGpu = struct {
    parts: []Part = &.{},
    /// Last frame's vertices of a model made by `Models.fromVertices`, whose mesh has one part.
    prev_vb: sg.Buffer = .{},
    skin_vb: sg.Buffer = .{},
    skin_vb1: sg.Buffer = .{},
    prims: []Prim = &.{},
    /// The ranges of `prims` in the index buffers of their parts when those buffers do not hold the mesh's indices as
    /// they are: per primitive its first level, then one per level of `Primitive.lods`.
    ranges: []model_mod.LodRange = &.{},
    morph: ?MorphGpu = null,
    skin: ?SkinGpu = null,

    fn plan(g: *MeshGpu, o: struct { mesh: *const model_mod.Mesh, index: usize, path: []const u8, limits: gfx.BufferLimits, diag: *ModelDiag }) LoadError!void {
        const mesh = o.mesh;
        var label_buf: [64]u8 = undefined;
        const label = if (mesh.name.len > 0) std.mem.print(&label_buf, "'{s}'", .{mesh.name}) catch mesh.name else std.mem.print(&label_buf, "{d}", .{o.index}) catch "?";
        const vb_bytes = mesh.vertices.len * @sizeOf(Vertex);
        const storage = mesh.skinned() or mesh.morph != null;
        const buffer = o.limits.buffer;
        if (storage or (vb_bytes <= buffer and mesh.indices.len * 4 <= buffer)) {
            const sizes = [_]struct { what: []const u8, bytes: usize, storage: bool }{
                .{ .what = "vertices", .bytes = vb_bytes, .storage = storage },
                .{ .what = "indices", .bytes = mesh.indices.len * 4, .storage = false },
                .{ .what = "joint weights", .bytes = mesh.skin_vertices.len * @sizeOf(SkinVertex), .storage = true },
                .{ .what = "morph targets", .bytes = if (mesh.morph) |mt| mt.entries.len * @sizeOf(model_mod.MorphEntry) else 0, .storage = true },
            };
            for (sizes) |sz| {
                const limit = if (sz.storage) o.limits.storage else o.limits.buffer;
                if (sz.bytes <= limit) continue;
                o.diag.print("model: {s}: the {s} of mesh {s} need more than the {d} bytes of one GPU {s}buffer: {d}, and a skinned mesh or one with morph targets does not split into several; the model does not load\n", .{ o.path, sz.what, label, limit, if (sz.storage) "storage " else "", sz.bytes });
                return error.TooLarge;
            }
            g.parts = try alloc.alloc(Part, 1);
            g.parts[0] = .{ .vertex_count = @intCast(mesh.vertices.len), .prim_count = @intCast(mesh.primitives.len) };
            return;
        }
        var parts: std.ArrayList(Part) = .empty;
        errdefer parts.deinit(alloc);
        for (mesh.primitives, 0..) |p, pi| {
            var lo: u32 = std.math.maxInt(u32);
            var hi: u32 = 0;
            var count: usize = 0;
            var prev: model_mod.LodRange = .{ .first_index = 0, .index_count = 0 };
            for (0..1 + p.lods.len) |l| {
                const r = p.range(@intCast(l));
                if (l > 0 and std.meta.eql(r, prev)) continue;
                prev = r;
                count += r.index_count;
                for (mesh.indices[r.first_index..][0..r.index_count]) |x| {
                    lo = @min(lo, x);
                    hi = @max(hi, x + 1);
                }
            }
            if (count == 0) lo = hi;
            const bytes = @as(usize, hi - lo) * @sizeOf(Vertex);
            if (bytes > buffer or count * 4 > buffer) {
                o.diag.print("model: {s}: primitive {d} of mesh {s} needs more than the {d} bytes of one GPU buffer: {d} of vertices and {d} of indices; the model does not load\n", .{ o.path, pi, label, buffer, bytes, count * 4 });
                return error.TooLarge;
            }
            if (parts.items.len > 0) {
                const last = &parts.items[parts.items.len - 1];
                const end = last.first_vertex + last.vertex_count;
                const first = if (count == 0) last.first_vertex else if (last.vertex_count == 0) lo else @min(last.first_vertex, lo);
                const past = if (count == 0) end else if (last.vertex_count == 0) hi else @max(end, hi);
                if (@as(usize, past - first) * @sizeOf(Vertex) <= buffer and last.ib_bytes + count * 4 <= buffer) {
                    last.first_vertex = first;
                    last.vertex_count = past - first;
                    last.prim_count += 1;
                    last.ib_bytes += count * 4;
                    continue;
                }
            }
            try parts.append(alloc, .{ .first_vertex = lo, .vertex_count = hi - lo, .first_prim = @intCast(pi), .prim_count = 1, .ib_bytes = count * 4 });
        }
        g.parts = try parts.toOwnedSlice(alloc);
    }

    fn makeVertexBuffers(g: *MeshGpu, mesh: *const model_mod.Mesh) void {
        for (g.parts) |*part| {
            const vs = mesh.vertices[part.first_vertex..][0..part.vertex_count];
            part.vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = mesh.morph != null or mesh.skinned() }, .data = .{ .ptr = vs.ptr, .size = vs.len * @sizeOf(Vertex) } });
        }
    }

    fn replan(g: *MeshGpu, o: struct { mesh: *const model_mod.Mesh, index: usize, path: []const u8, limits: gfx.BufferLimits }) void {
        const old = g.parts;
        var diag: ModelDiag = .{};
        g.plan(.{ .mesh = o.mesh, .index = o.index, .path = o.path, .limits = o.limits, .diag = &diag }) catch |err| {
            if (err == error.OutOfMemory) @panic("oom");
            log.warn("render3d: {s}: the new levels of detail do not fit: {s}\n", .{ o.path, std.mem.trimEnd(u8, diag.message(), "\n") });
        };
        if (g.parts.ptr != old.ptr) {
            const same = old.len == g.parts.len and for (old, g.parts) |x, y| {
                if (x.first_vertex != y.first_vertex or x.vertex_count != y.vertex_count or x.first_prim != y.first_prim or x.prim_count != y.prim_count) break false;
            } else true;
            if (same) {
                for (old, g.parts) |x, *y| {
                    y.vb = x.vb;
                    y.ib = x.ib;
                }
                alloc.free(old);
            } else if (g.parts.len > old.len and !(PoolNeed{ .buffers = @intCast(2 * (g.parts.len - old.len)) }).fits(.{ .path = o.path, .diag = &diag })) {
                log.warn("render3d: {s}: the new levels of detail do not split: {s}\n", .{ o.path, std.mem.trimEnd(u8, diag.message(), "\n") });
                alloc.free(g.parts);
                g.parts = old;
            } else {
                for (old) |x| {
                    sg.destroyBuffer(x.vb);
                    if (x.ib.id != 0) sg.destroyBuffer(x.ib);
                }
                alloc.free(old);
                g.makeVertexBuffers(o.mesh);
            }
        }
        g.layIndices(.{ .mesh = o.mesh, .path = o.path, .limit = o.limits.buffer }) catch @panic("oom");
    }

    fn layIndices(g: *MeshGpu, o: struct { mesh: *const model_mod.Mesh, path: []const u8, limit: usize }) error{OutOfMemory}!void {
        const mesh = o.mesh;
        alloc.free(g.ranges);
        g.ranges = &.{};
        for (g.parts) |*part| {
            if (part.ib.id != 0) sg.destroyBuffer(part.ib);
            part.ib = .{};
        }
        if (g.parts.len == 1 and mesh.indices.len * 4 <= o.limit) {
            g.parts[0].ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = .{ .ptr = mesh.indices.ptr, .size = mesh.indices.len * 4 } });
            g.parts[0].ib_bytes = mesh.indices.len * 4;
            return;
        }
        var levels: usize = 0;
        for (mesh.primitives) |p| levels += 1 + p.lods.len;
        g.ranges = try alloc.alloc(model_mod.LodRange, levels);
        var data: std.ArrayList(u32) = .empty;
        defer data.deinit(alloc);
        var at: usize = 0;
        for (g.parts, 0..) |*part, part_index| {
            const start = at;
            for ([_]bool{ false, true }) |first_only| {
                data.clearRetainingCapacity();
                at = start;
                for (mesh.primitives[part.first_prim..][0..part.prim_count]) |p| {
                    var prev: model_mod.LodRange = .{ .first_index = 0, .index_count = 0 };
                    for (0..1 + p.lods.len) |l| {
                        const r = p.range(@intCast(l));
                        defer at += 1;
                        if (l > 0 and (first_only or std.meta.eql(r, prev))) {
                            g.ranges[at] = g.ranges[at - 1];
                            continue;
                        }
                        prev = r;
                        g.ranges[at] = .{ .first_index = @intCast(data.items.len), .index_count = r.index_count };
                        try data.ensureUnusedCapacity(alloc, r.index_count);
                        for (mesh.indices[r.first_index..][0..r.index_count]) |x| data.appendAssumeCapacity(x - part.first_vertex);
                    }
                }
                if (data.items.len * 4 <= o.limit) break;
                log.warn("render3d: {s}: the levels of detail of part {d} of mesh '{s}' take {d} bytes of indices, and one GPU buffer holds {d}; it draws its first level alone\n", .{ o.path, part_index, mesh.name, data.items.len * 4, o.limit });
            }
            part.ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true }, .data = .{ .ptr = data.items.ptr, .size = data.items.len * 4 } });
            part.ib_bytes = data.items.len * 4;
        }
    }

    fn pointPrims(g: *MeshGpu, mesh: *const model_mod.Mesh) void {
        if (g.ranges.len == 0) {
            for (mesh.primitives, g.prims) |p, *out| {
                out.part = 0;
                out.first_index = p.first_index;
                out.index_count = p.index_count;
                out.lods = p.lods;
            }
            return;
        }
        var at: usize = 0;
        for (g.parts, 0..) |part, part_index| for (mesh.primitives[part.first_prim..][0..part.prim_count], g.prims[part.first_prim..][0..part.prim_count]) |p, *out| {
            out.part = @intCast(part_index);
            out.first_index = g.ranges[at].first_index;
            out.index_count = g.ranges[at].index_count;
            out.lods = g.ranges[at + 1 ..][0..p.lods.len];
            at += 1 + p.lods.len;
        };
    }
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
    /// `Models.forget` took the model out of `find`: its file was moved, replaced or deleted.
    forgotten: bool = false,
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

    /// Made by `Models.fromVertices`: the vertices and indices the model's one mesh holds.
    runtime: ?*Runtime = null,

    pub fn skinned(a: *const Asset) bool {
        return a.model.skin != null;
    }

    /// The buffer of last frame's vertices of primitive `prim` of mesh `mesh`: its part's `vb` for a model whose
    /// vertices do not change.
    pub fn prevVb(a: *const Asset, mesh: usize, prim: usize) sg.Buffer {
        const g = &a.meshes[mesh];
        return if (g.prev_vb.id != 0) g.prev_vb else g.parts[g.prims[prim].part].vb;
    }

    /// Counts the bytes a model holds, once its textures are made (`Asset.bytes`).
    fn measure(a: *Asset) void {
        var geo: usize = 0;
        for (a.model.meshes) |mesh| geo += mesh.vertices.len * @sizeOf(Vertex) + (mesh.skin_vertices.len + mesh.skin_vertices1.len) * @sizeOf(SkinVertex) + mesh.indices.len * 4;
        a.bytes += a.model.arena.queryCapacity() + a.model.file.len + if (a.has_gpu) geo else 0;
    }
};

/// `PoolFull`: a GPU pool has no room for the model's buffers, views or textures past what the renderer keeps free.
/// `TooLarge`: a primitive, or a skinned mesh or one with morph targets, needs a buffer larger than the device makes
/// (`gfx.bufferLimits`) or than `Models.max_buffer_bytes`.
pub const LoadError = model_mod.LoadError || error{ PoolFull, TooLarge };

pub const PoolNeed = struct {
    buffers: u32 = 0,
    views: u32 = 0,
    images: u32 = 0,

    /// What a model load leaves free in each pool for the buffers, views and targets the renderer makes while the game
    /// runs.
    pub const reserve: PoolNeed = .{ .buffers = 64, .views = 128, .images = 32 };

    /// Whether the pools hold `need` past `reserve`; when they do not, `diag` says which pool, for the model `path`.
    pub fn fits(need: PoolNeed, o: struct { path: []const u8, diag: *ModelDiag }) bool {
        const st = sg.queryStats().total;
        const desc = sg.queryDesc();
        const pools = [_]struct { name: []const u8, need: u32, free: u32, size: i32, keep: u32, setting: []const u8 }{
            .{ .name = "buffer", .need = need.buffers, .free = st.buffers.free, .size = desc.buffer_pool_size, .keep = reserve.buffers, .setting = " (app.Options.buffer_pool_size)" },
            .{ .name = "view", .need = need.views, .free = st.views.free, .size = desc.view_pool_size, .keep = reserve.views, .setting = " (app.Options.view_pool_size)" },
            .{ .name = "image", .need = need.images, .free = st.images.free, .size = desc.image_pool_size, .keep = reserve.images, .setting = " (app.Options.image_pool_size)" },
        };
        for (pools) |pl| {
            if (pl.need + pl.keep <= pl.free) continue;
            o.diag.print("model: {s}: needs {d} GPU {s}s, and the {s} pool of {d}{s} has {d} free past the {d} the renderer keeps; the model draws nothing\n", .{ o.path, pl.need, pl.name, pl.name, pl.size, pl.setting, pl.free -| pl.keep, pl.keep });
            return false;
        }
        return true;
    }
};
pub const VertexError = error{ Invalid, OutOfMemory };

/// The bytes `Models.flushRuntime` writes to the GPU in one frame from models made by `fromVertices`, their
/// vertices twice and their indices once: the models past it wait for the next frames. A model larger than this
/// uploads alone in its frame, up to `uploadLimit`.
pub const upload_per_frame: usize = 64 << 20;

/// The most one frame can upload: the per-frame staging buffer on Vulkan, else the largest buffer sokol makes.
pub fn uploadLimit() usize {
    if (sg.queryBackend() == .VULKAN) return @intCast(sg.queryDesc().vulkan.transient_staging_buffer_size);
    return std.math.maxInt(i32);
}

/// The look of a model made by `Models.fromVertices`, in linear colour.
pub const Surface = struct {
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    metallic: f32 = 0,
    roughness: f32 = 0.8,
    emissive: [3]f32 = .{ 0, 0, 0 },
    /// Lit and drawn from both sides; false draws only the side the triangles wind counter-clockwise on.
    double_sided: bool = false,
};

/// The CPU side of a model made by `Models.fromVertices`.
pub const Runtime = struct {
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
    shown: std.ArrayList(Vertex) = .empty,
    /// The index ranges of the levels after the first.
    lods: std.ArrayList(model_mod.LodRange) = .empty,
    vb_bytes: usize = 0,
    ib_bytes: usize = 0,
    pending: bool = true,
    moving: bool = false,
    /// The GPU pools had no room for its buffers, or its upload is larger than `uploadLimit`: the model draws
    /// nothing. Reported once.
    no_room: bool = false,
    queued: bool = false,
    /// Its upload waited last frame: the next frame uploads it before the others.
    deferred: bool = false,
    /// Its upload waits for a later frame and its GPU buffers are too small for what it holds: it draws nothing
    /// until then.
    waiting: bool = false,

    fn deinit(rt: *Runtime) void {
        rt.vertices.deinit(alloc);
        rt.indices.deinit(alloc);
        rt.shown.deinit(alloc);
        rt.lods.deinit(alloc);
    }
};

/// A level of detail of a model made by `Models.fromVertices`: its count of indices, and how far, in model units,
/// its surface strays from the first level's.
pub const LodLevel = struct {
    indices: u32,
    max_error: f32 = 0,
};

const StagedCopy = struct { src: []const u8, dst: sg.Buffer };

pub const Models = struct {
    owner: *Assets,
    /// Textures larger than this are halved until they fit.
    max_texture_size: u32,
    /// The largest buffer a model from a file makes, in bytes, below the device's (`gfx.bufferLimits`); null keeps the
    /// device's. A mesh whose vertices or indices are larger takes several buffers, split between its primitives.
    max_buffer_bytes: ?usize = null,
    lod: lod.Settings = .{},
    slots: std.ArrayList(Slot) = .empty,
    white: Tex = .{},
    flat_normal: Tex = .{},
    black: Tex = .{},
    lod_applied: ?lod.Build = null,
    lod_dirty: bool = false,
    graph_bindings: std.ArrayList(anim_graph.Bound) = .empty,
    scratch: std.ArrayList(Vertex) = .empty,
    staging: sg.Buffer = .{},
    staging_bytes: usize = 0,
    copies: std.ArrayList(StagedCopy) = .empty,
    flushed_frame: u64 = std.math.maxInt(u64),
    samplers: std.ArrayList(struct { settings: model_mod.TexSampler, sampler: sg.Sampler }) = .empty,
    failed: std.ArrayList(Failed) = .empty,
    /// Counts the calls of `forget`, so that what failed to load can tell that a file may have changed since.
    forgets: u32 = 0,

    const Failed = struct { path: []u8, err: LoadError };

    pub fn deinit(m: *Models) void {
        m.unloadAll();
        for (m.failed.items) |f| alloc.free(f.path);
        m.failed.clearAndFree(alloc);
        m.slots.clearAndFree(alloc);
        for (m.graph_bindings.items) |b| b.binding.deinit(alloc);
        m.graph_bindings.clearAndFree(alloc);
        m.scratch.clearAndFree(alloc);
        m.copies.clearAndFree(alloc);
        if (m.staging.id != 0) sg.destroyBuffer(m.staging);
        m.staging = .{};
        m.staging_bytes = 0;
        for ([_]*Tex{ &m.white, &m.flat_normal, &m.black }) |t| {
            destroyTex(t.*);
            t.* = .{};
        }
        for (m.samplers.items) |ms| sg.destroySampler(ms.sampler);
        m.samplers.clearAndFree(alloc);
    }

    /// The sampler of the glTF sampler `s`, made the first time a texture uses it, so textures with the same
    /// settings share one. The mips of a linear one blend with anisotropy, as the engine's default does.
    pub fn sampler(m: *Models, s: model_mod.TexSampler) sg.Sampler {
        for (m.samplers.items) |ms| if (std.meta.eql(ms.settings, s)) return ms.sampler;
        const filter = [_]sg.Filter{ .NEAREST, .LINEAR };
        const wrap = [_]sg.Wrap{ .REPEAT, .CLAMP_TO_EDGE, .MIRRORED_REPEAT };
        const all_linear = s.mag == .linear and s.min == .linear and s.mip != null and s.mip.? == .linear;
        const made = sg.makeSampler(.{
            .min_filter = filter[@backingInt(s.min)],
            .mag_filter = filter[@backingInt(s.mag)],
            .mipmap_filter = if (s.mip) |f| filter[@backingInt(f)] else .NEAREST,
            .max_lod = if (s.mip == null) 0 else std.math.floatMax(f32),
            .wrap_u = wrap[@backingInt(s.wrap_u)],
            .wrap_v = wrap[@backingInt(s.wrap_v)],
            .max_anisotropy = if (all_linear) 8 else 1,
        });
        m.samplers.append(alloc, .{ .settings = s, .sampler = made }) catch @panic("oom");
        return made;
    }

    pub fn table(m: *const Models) Table {
        return .{ .slots = m.slots.items };
    }

    /// The model `h` names. Panics on a handle that `alive` refuses.
    pub fn get(m: *const Models, h: Handle) *Asset {
        return m.table().get(h);
    }

    /// False for `invalid` and for a handle whose model was unloaded, even once another model takes its slot.
    pub fn alive(m: *const Models, h: Handle) bool {
        return m.table().alive(h);
    }

    pub fn madeByGame(m: *const Models, h: Handle) bool {
        return m.alive(h) and m.get(h).runtime != null;
    }

    pub fn find(m: *const Models, path: []const u8) ?Handle {
        for (m.slots.items, 0..) |slot, i| if (slot.asset) |a| {
            if (!a.forgotten and std.mem.eql(u8, a.path, path)) return .{ .index = @intCast(i), .generation = slot.generation };
        };
        return null;
    }

    fn insert(m: *Models, a: *Asset) Handle {
        if (!lod.Build.same(a.model.lod_built, m.lod_applied)) m.lod_dirty = true;
        for (m.slots.items, 0..) |*slot, i| if (slot.asset == null) {
            slot.asset = a;
            return .{ .index = @intCast(i), .generation = slot.generation };
        };
        if (m.slots.items.len == invalid.index) @panic("render3d: more models than a handle can name");
        m.slots.append(alloc, .{ .asset = a }) catch @panic("oom");
        return .{ .index = @intCast(m.slots.items.len - 1), .generation = 0 };
    }

    /// Makes `load` and `find` read the file `rel`, the files below the folder `rel`, and the model whose
    /// sidecar is `rel` from the disk again. A loaded model stays as it is for the handles that name it until it
    /// is unloaded.
    pub fn forget(m: *Models, rel: []const u8) void {
        const settings_of = model_import.modelOf(rel);
        m.forgets +%= 1;
        var i: usize = 0;
        while (i < m.failed.items.len) {
            const f = m.failed.items[i];
            const named = fileio.isOrBelow(f.path, rel) or (if (settings_of) |model| std.mem.eql(u8, f.path, model) else false);
            if (!named) {
                i += 1;
                continue;
            }
            alloc.free(f.path);
            _ = m.failed.swapRemove(i);
        }
        for (m.slots.items) |slot| if (slot.asset) |a| {
            if (fileio.isOrBelow(a.path, rel)) a.forgotten = true;
            if (settings_of) |model| if (std.mem.eql(u8, a.path, model)) {
                a.forgotten = true;
            };
        };
    }

    /// Loads `path` (relative to the asset root) or returns the handle it already has. The images decode on `pool`
    /// (a world's `pool`), or on the calling thread when it is null. A path that failed gives its error again, without
    /// reading the file or logging, until `forget` names it.
    pub fn load(m: *Models, pool: ?*jobs.Pool, path: []const u8) LoadError!Handle {
        if (m.find(path)) |h| return h;
        if (m.failure(path)) |err| return err;
        m.loadMany(pool, &.{path});
        if (m.find(path)) |h| return h;
        return m.failure(path) orelse error.NotFound;
    }

    /// Why `path` failed to load, or null when it did not fail (or `forget` named it since).
    pub fn failure(m: *const Models, path: []const u8) ?LoadError {
        for (m.failed.items) |f| if (std.mem.eql(u8, f.path, path)) return f.err;
        return null;
    }

    fn fail(m: *Models, path: []const u8, err: LoadError) void {
        if (m.failure(path) != null) return;
        m.failed.append(alloc, .{ .path = alloc.dupe(u8, path) catch @panic("oom"), .err = err }) catch @panic("oom");
    }

    /// Loads every model in `paths` that is not loaded yet. The files are parsed one after the other, then
    /// the images of all of them decode (and get their mips) together on the worker pool, then the GPU
    /// objects are made. A model that fails is reported once and skipped: `find` returns null for it, and `load` and
    /// `loadMany` do not read it again until `forget` names it.
    pub fn loadMany(m: *Models, pool: ?*jobs.Pool, paths: []const []const u8) void {
        var fresh: std.ArrayList(*Asset) = .empty;
        defer fresh.deinit(alloc);
        for (paths) |path| {
            if (m.find(path) != null or m.failure(path) != null) continue;
            var dup: bool = false;
            for (fresh.items) |f| {
                if (std.mem.eql(u8, f.path, path)) dup = true;
            }
            if (dup) continue;
            var diag: ModelDiag = .{};
            const a = m.parse(path, &diag) catch |err| {
                log.err("render3d: cannot load model '{s}': {s}\n", .{ path, if (diag.len > 0) std.mem.trimEnd(u8, diag.message(), "\n") else @errorName(err) });
                m.fail(path, err);
                continue;
            };
            fresh.append(alloc, a) catch @panic("oom");
        }
        if (m.owner.device) m.predecode(pool, fresh.items);
        for (fresh.items) |a| {
            defer freePre(a);
            m.buildPrims(a) catch |err| {
                log.err("render3d: cannot build '{s}'\n", .{a.path});
                m.fail(a.path, err);
                continue;
            };
            (a).measure();
            _ = m.insert(a);
        }
    }

    fn parse(m: *Models, path: []const u8, diag: *ModelDiag) LoadError!*Asset {
        const a = try m.parseCpu(.{ .path = path, .timed = true, .diag = diag });
        errdefer m.freeAsset(a);
        const m_up = startup.Mark.begin(m.owner.load_times, "mesh upload");
        if (a.has_gpu) try m.uploadModel(a, diag);
        m_up.end();
        return a;
    }

    fn parseCpu(m: *const Models, o: struct { path: []const u8, timed: bool, diag: *ModelDiag }) LoadError!*Asset {
        const m_parse = startup.Mark.begin(if (o.timed) m.owner.load_times else null, "glb read+parse");
        var md = try Model.load(.{ .gpa = alloc, .files = &m.owner.files, .path = o.path, .lod = m.lod, .diag = o.diag });
        m_parse.end();
        errdefer md.deinit();
        const a = try alloc.create(Asset);
        errdefer alloc.destroy(a);
        a.* = .{
            .path = try alloc.dupe(u8, o.path),
            .model = md,
            .meshes = try alloc.alloc(MeshGpu, md.meshes.len),
            .tex_srgb = try alloc.alloc(Tex, md.images.len),
            .tex_linear = try alloc.alloc(Tex, md.images.len),
            .has_gpu = m.owner.device,
        };
        @memset(a.tex_srgb, .{});
        @memset(a.tex_linear, .{});
        for (a.meshes) |*mesh| mesh.* = .{};
        return a;
    }

    fn freeAsset(m: *const Models, a: *Asset) void {
        m.owner.clips.forgetModel(&a.model);
        if (a.has_gpu) {
            for (a.meshes) |mesh| {
                if (mesh.morph) |mg| {
                    sg.destroyView(mg.base_view);
                    sg.destroyView(mg.offsets_view);
                    sg.destroyView(mg.entries_view);
                    sg.destroyBuffer(mg.offsets);
                    sg.destroyBuffer(mg.entries);
                }
                if (mesh.skin) |sk| {
                    sg.destroyView(sk.vb_view);
                    sg.destroyView(sk.inf_view);
                    if (sk.inf1_view.id != sk.inf_view.id) sg.destroyView(sk.inf1_view);
                }
                for (mesh.parts) |part| {
                    if (part.vb.id != 0) sg.destroyBuffer(part.vb);
                    if (part.ib.id != 0) sg.destroyBuffer(part.ib);
                }
                if (mesh.prev_vb.id != 0) sg.destroyBuffer(mesh.prev_vb);
                if (mesh.skin_vb.id != 0) sg.destroyBuffer(mesh.skin_vb);
                if (mesh.skin_vb1.id != 0) sg.destroyBuffer(mesh.skin_vb1);
            }
            for (a.tex_srgb) |t| destroyTex(t);
            for (a.tex_linear) |t| destroyTex(t);
        }
        freePre(a);
        for (a.meshes) |mesh| {
            alloc.free(mesh.prims);
            alloc.free(mesh.parts);
            alloc.free(mesh.ranges);
        }
        alloc.free(a.meshes);
        alloc.free(a.tex_srgb);
        alloc.free(a.tex_linear);
        alloc.free(a.path);
        a.model.deinit();
        if (a.runtime) |rt| {
            rt.deinit();
            alloc.destroy(rt);
        }
        alloc.destroy(a);
    }

    pub fn syncLod(m: *Models) void {
        const want = m.lod.wanted();
        if (!m.lod_dirty and lod.Build.same(m.lod_applied, want)) return;
        m.lod_applied = want;
        m.lod_dirty = false;
        for (m.slots.items) |slot| if (slot.asset) |a| {
            if (a.runtime != null) {
                a.model.lod_built = want;
                continue;
            }
            const changed = a.model.syncLods(m.lod) catch |e| {
                log.err("lod: {s}: {s}\n", .{ a.path, @errorName(e) });
                a.model.lod_built = want;
                continue;
            };
            if (!changed) continue;
            for (a.model.meshes, a.meshes, 0..) |*mesh, *g, index| {
                if (a.has_gpu) {
                    for (g.parts) |part| a.bytes -= part.ib_bytes;
                    g.replan(.{ .mesh = mesh, .index = index, .path = a.path, .limits = m.limits() });
                    for (g.parts) |part| a.bytes += part.ib_bytes;
                }
                g.pointPrims(mesh);
            }
        };
    }

    /// Frees every model. The slots keep their generations, so no handle made before names a model loaded after.
    pub fn unloadAll(m: *Models) void {
        defer m.owner.clips.deinit();
        for (m.slots.items) |*slot| if (slot.asset) |a| {
            m.freeAsset(a);
            slot.asset = null;
            slot.generation +%= 1;
        };
    }

    /// Frees one model and its textures and empties its slot; `alive` refuses `h` from then on, and does nothing
    /// for a handle it already refuses. The caller makes sure no draw of it is still being built.
    pub fn unload(m: *Models, h: Handle) void {
        if (!m.alive(h)) return;
        const slot = &m.slots.items[h.index];
        const a = slot.asset.?;
        slot.asset = null;
        slot.generation +%= 1;
        m.freeAsset(a);
    }

    /// Makes the model `o.name` from triangles, or gives the model of that name these triangles, and returns its
    /// handle. The name starts with `runtime:`, and a `Mesh3D` draws the model when its `mesh` is that name, as it
    /// would a file. `positions` are in the model's space; `normals`, `uvs`, `uvs1` and `colors` have one entry
    /// per position, or none: without normals a vertex takes the normals of its triangles, weighted by their
    /// areas, without uvs every vertex has 0, 0, without uvs1 a vertex takes its uv, and without colors it is
    /// white. `colors` are linear RGBA from 0 to 1 and multiply the base colour. `indices` hold three positions
    /// per triangle, counter-clockwise on its front. The model has one surface, `material`.
    ///
    /// `levels` are the model's levels of detail, finest first, at most `lod.max_levels`: each takes the next
    /// `indices` entries of `indices`, and its `max_error` is how far, in model units, its surface strays from the
    /// first level's. A `Mesh3D` picks among them as among a file's levels (`lod.zig`). Empty is one level of all
    /// of `indices`. The normals a vertex takes without `normals` come from the first level's triangles.
    ///
    /// Call it again at any time, as often as every frame, with as many vertices as needed: the next frame draws
    /// the new triangles, culled by their new bounds, with the motion of each vertex since the last frame drawn
    /// (when the vertex count stays the same). The GPU buffers stay while the triangles fit and grow when they do
    /// not. A call that changes nothing costs no upload. The model is never baked into SDFGI, whatever the
    /// `gi_mode` of the `Mesh3D` (it receives the light as `.dynamic` does). `error.Invalid`, with the reason in the
    /// log, for a name without the prefix, lengths that do not match, no triangle, an index past the positions or
    /// levels that do not split the indices into whole triangles.
    ///
    /// A frame uploads `upload_per_frame` bytes of such models, the vertices twice (they and their last frame's copy)
    /// and the indices once, or one larger model alone. The models past it upload in the next frames and, until then,
    /// draw their last triangles, or nothing while their buffers are too small for the new ones. A model that takes
    /// more than `uploadLimit` logs an error and draws nothing.
    pub fn fromVertices(m: *Models, o: struct { name: []const u8, positions: []const m3.Vec3, normals: []const m3.Vec3 = &.{}, uvs: []const math.Vec2 = &.{}, uvs1: []const math.Vec2 = &.{}, colors: []const [4]f32 = &.{}, indices: []const u32, levels: []const LodLevel = &.{}, material: Surface = .{} }) VertexError!Handle {
        const n = o.positions.len;
        if (!std.mem.startsWith(u8, o.name, model_mod.runtime_prefix)) {
            log.err("render3d: fromVertices: the name '{s}' does not start with " ++ model_mod.runtime_prefix ++ "\n", .{o.name});
            return error.Invalid;
        }
        if (o.normals.len != 0 and o.normals.len != n) {
            log.err("render3d: fromVertices: {s}: {d} normals for {d} positions\n", .{ o.name, o.normals.len, n });
            return error.Invalid;
        }
        if (o.uvs.len != 0 and o.uvs.len != n) {
            log.err("render3d: fromVertices: {s}: {d} uvs for {d} positions\n", .{ o.name, o.uvs.len, n });
            return error.Invalid;
        }
        if (o.uvs1.len != 0 and o.uvs1.len != n) {
            log.err("render3d: fromVertices: {s}: {d} uvs1 for {d} positions\n", .{ o.name, o.uvs1.len, n });
            return error.Invalid;
        }
        if (o.colors.len != 0 and o.colors.len != n) {
            log.err("render3d: fromVertices: {s}: {d} colors for {d} positions\n", .{ o.name, o.colors.len, n });
            return error.Invalid;
        }
        if (o.indices.len == 0 or o.indices.len % 3 != 0) {
            log.err("render3d: fromVertices: {s}: {d} indices, which is not a whole number of triangles (at least one)\n", .{ o.name, o.indices.len });
            return error.Invalid;
        }
        for (o.indices) |i| if (i >= n) {
            log.err("render3d: fromVertices: {s}: index {d} past the {d} positions\n", .{ o.name, i, n });
            return error.Invalid;
        };
        var level_sum: usize = 0;
        for (o.levels) |l| {
            if (l.indices == 0 or l.indices % 3 != 0) {
                log.err("render3d: fromVertices: {s}: a level of {d} indices, which is not a whole number of triangles (at least one)\n", .{ o.name, l.indices });
                return error.Invalid;
            }
            level_sum += l.indices;
        }
        if (o.levels.len > lod.max_levels or (o.levels.len > 0 and level_sum != o.indices.len)) {
            log.err("render3d: fromVertices: {s}: {d} levels of {d} indices for {d} indices (at most {d} levels)\n", .{ o.name, o.levels.len, level_sum, o.indices.len, lod.max_levels });
            return error.Invalid;
        }
        const first_count: u32 = if (o.levels.len > 0) o.levels[0].indices else @intCast(o.indices.len);
        const h = m.find(o.name) orelse try m.makeRuntime(o.name);
        const a = m.get(h);
        const rt = a.runtime.?;
        const verts = &m.scratch;
        verts.clearRetainingCapacity();
        try verts.ensureTotalCapacity(alloc, n);
        var bounds: m3.Aabb = .{};
        for (o.positions, 0..) |p, i| {
            const uv: [2]f32 = if (o.uvs.len > 0) .{ o.uvs[i].x, o.uvs[i].y } else .{ 0, 0 };
            var color: [4]u16 = @splat(65535);
            if (o.colors.len > 0) for (&color, o.colors[i]) |*ch, f| {
                ch.* = @intFromFloat(@round(std.math.clamp(f, 0, 1) * 65535));
            };
            verts.appendAssumeCapacity(.{ .pos = .{ p.x, p.y, p.z }, .normal = if (o.normals.len > 0) .{ o.normals[i].x, o.normals[i].y, o.normals[i].z } else .{ 0, 0, 0 }, .tangent = .{ 1, 0, 0, 1 }, .uv = uv, .uv1 = if (o.uvs1.len > 0) .{ o.uvs1[i].x, o.uvs1[i].y } else uv, .color = color });
            bounds.grow(p);
        }
        if (o.normals.len == 0) {
            var t: usize = 0;
            while (t < first_count) : (t += 3) {
                const ia = o.indices[t];
                const ib = o.indices[t + 1];
                const ic = o.indices[t + 2];
                const face = o.positions[ib].sub(o.positions[ia]).cross(o.positions[ic].sub(o.positions[ia]));
                for ([_]u32{ ia, ib, ic }) |vi| {
                    const nv = &verts.items[vi].normal;
                    nv.* = .{ nv[0] + face.x, nv[1] + face.y, nv[2] + face.z };
                }
            }
        }
        for (verts.items) |*v| {
            var nrm = m3.Vec3.v(v.normal[0], v.normal[1], v.normal[2]).normalized();
            if (nrm.lengthSq() == 0) nrm = m3.Vec3.up;
            const axis = if (@abs(nrm.x) < 0.9) m3.Vec3.right else m3.Vec3.up;
            const tan = axis.sub(nrm.scale(axis.dot(nrm))).normalized();
            v.normal = .{ nrm.x, nrm.y, nrm.z };
            v.tangent = .{ tan.x, tan.y, tan.z, 1 };
        }
        const same_verts = std.mem.eql(u8, std.mem.sliceAsBytes(verts.items), std.mem.sliceAsBytes(rt.vertices.items));
        const same_idx = std.mem.eql(u32, o.indices, rt.indices.items);
        if (!same_verts) {
            if (!rt.pending) std.mem.swap(std.ArrayList(Vertex), &rt.shown, &rt.vertices);
            std.mem.swap(std.ArrayList(Vertex), verts, &rt.vertices);
        }
        if (!same_idx) {
            rt.indices.clearRetainingCapacity();
            try rt.indices.appendSlice(alloc, o.indices);
        }
        if (!same_verts or !same_idx) rt.pending = true;
        rt.lods.clearRetainingCapacity();
        var at: u32 = first_count;
        if (o.levels.len > 1) for (o.levels[1..]) |l| {
            try rt.lods.append(alloc, .{ .first_index = at, .index_count = l.indices });
            at += l.indices;
        };
        const mesh = &a.model.meshes[0];
        mesh.vertices = rt.vertices.items;
        mesh.indices = rt.indices.items;
        mesh.primitives[0].index_count = first_count;
        mesh.primitives[0].lods = rt.lods.items;
        mesh.lod_levels = @intCast(@max(o.levels.len, 1));
        mesh.lod_error = @splat(0);
        for (o.levels, 0..) |l, i| mesh.lod_error[i] = if (i == 0) 0 else @max(l.max_error, mesh.lod_error[i - 1]);
        a.model.lod_levels = mesh.lod_levels;
        a.model.lod_error = mesh.lod_error;
        mesh.bounds = bounds;
        a.model.bounds = bounds;
        a.model.anim_bounds = bounds;
        a.model.instances[0].bounds = bounds;
        const mt = &a.model.materials[0];
        const s = o.material;
        mt.base_color = s.base_color;
        mt.metallic = s.metallic;
        mt.roughness = s.roughness;
        mt.emissive = s.emissive;
        mt.double_sided = s.double_sided;
        mt.bare = .{ .base_color = s.base_color, .metallic = s.metallic, .roughness = s.roughness };
        const p = &a.meshes[0].prims[0];
        p.index_count = mesh.primitives[0].index_count;
        p.lods = rt.lods.items;
        p.base_color = s.base_color;
        p.metallic = s.metallic;
        p.roughness = s.roughness;
        p.emissive = s.emissive;
        p.double_sided = s.double_sided;
        p.bare.base_color = s.base_color;
        p.bare.metallic = s.metallic;
        p.bare.roughness = s.roughness;
        return h;
    }

    fn makeRuntime(m: *Models, name: []const u8) VertexError!Handle {
        var arena = std.heap.ArenaAllocator.init(alloc);
        var md = model_mod.Model.ofMesh(.{ .arena = &arena, .name = name, .vertices = &.{}, .indices = &.{}, .bounds = .{}, .material = .{ .name = "runtime" } }) catch {
            arena.deinit();
            return error.OutOfMemory;
        };
        md.lod_built = m.lod.wanted();
        const a = alloc.create(Asset) catch {
            md.deinit();
            return error.OutOfMemory;
        };
        a.* = .{
            .path = &.{},
            .model = md,
            .meshes = &.{},
            .tex_srgb = &.{},
            .tex_linear = &.{},
            .has_gpu = m.owner.device,
        };
        errdefer m.freeAsset(a);
        a.path = try alloc.dupe(u8, name);
        a.meshes = try alloc.alloc(MeshGpu, 1);
        a.meshes[0] = .{};
        a.meshes[0].parts = try alloc.alloc(Part, 1);
        a.meshes[0].parts[0] = .{};
        const rt = try alloc.create(Runtime);
        rt.* = .{};
        a.runtime = rt;
        if (a.has_gpu) m.defaults();
        m.buildPrims(a) catch return error.OutOfMemory;
        a.bytes = a.model.arena.queryCapacity();
        return m.insert(a);
    }

    /// Writes what `fromVertices` changed into the GPU buffers of the models, once per frame `frame` (any count
    /// that grows by one a frame), outside a pass and before the frame draws them.
    pub fn flushRuntime(m: *Models, frame: u64) void {
        if (m.flushed_frame == frame) return;
        m.flushed_frame = frame;
        m.copies.clearRetainingCapacity();
        var total: usize = 0;
        const limit = uploadLimit();
        for (0..2) |pass| for (m.slots.items) |slot| if (slot.asset) |a| {
            const rt = a.runtime orelse continue;
            if (!a.has_gpu) continue;
            const g = &a.meshes[0];
            const part = &g.parts[0];
            if (rt.no_room or rt.queued or (pass == 0) != rt.deferred) continue;
            if (rt.pending and part.vb.id == 0) {
                var diag: ModelDiag = .{};
                if (!(PoolNeed{ .buffers = 3 }).fits(.{ .path = a.path, .diag = &diag })) {
                    log.err("render3d: cannot make model '{s}': {s}\n", .{ a.path, std.mem.trimEnd(u8, diag.message(), "\n") });
                    rt.no_room = true;
                    continue;
                }
            }
            if (rt.pending) {
                const vb = rt.vertices.items.len * @sizeOf(Vertex);
                const ib = rt.indices.items.len * 4;
                const bytes = 2 * vb + ib;
                if (bytes > limit) {
                    log.err("render3d: cannot make model '{s}': its vertices and indices take {d} bytes to upload, more than the {d} a frame can write; the model draws nothing\n", .{ a.path, bytes, limit });
                    rt.no_room = true;
                    continue;
                }
                const fits = total + bytes <= upload_per_frame or total == 0;
                rt.deferred = !fits;
                rt.waiting = !fits and (vb > rt.vb_bytes or ib > rt.ib_bytes);
                if (!fits) continue;
                if (vb > rt.vb_bytes) {
                    if (part.vb.id != 0) sg.destroyBuffer(part.vb);
                    if (g.prev_vb.id != 0) sg.destroyBuffer(g.prev_vb);
                    const cap = @max(vb, rt.vb_bytes + rt.vb_bytes / 2);
                    part.vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .copy_dst = true }, .size = cap });
                    g.prev_vb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .copy_dst = true }, .size = cap });
                    a.bytes = a.bytes + 2 * cap - 2 * rt.vb_bytes;
                    rt.vb_bytes = cap;
                }
                if (ib > rt.ib_bytes) {
                    if (part.ib.id != 0) sg.destroyBuffer(part.ib);
                    const cap = @max(ib, rt.ib_bytes + rt.ib_bytes / 2);
                    part.ib = sg.makeBuffer(.{ .usage = .{ .index_buffer = true, .copy_dst = true }, .size = cap });
                    a.bytes = a.bytes + cap - rt.ib_bytes;
                    rt.ib_bytes = cap;
                    part.ib_bytes = cap;
                }
                const prev = if (rt.shown.items.len == rt.vertices.items.len) rt.shown.items else rt.vertices.items;
                m.queueCopy(&total, std.mem.sliceAsBytes(rt.vertices.items), part.vb);
                m.queueCopy(&total, std.mem.sliceAsBytes(rt.indices.items), part.ib);
                m.queueCopy(&total, std.mem.sliceAsBytes(prev), g.prev_vb);
                rt.moving = prev.ptr != rt.vertices.items.ptr;
                rt.queued = true;
            } else if (rt.moving) {
                if (total > 0 and total + rt.vertices.items.len * @sizeOf(Vertex) > upload_per_frame) continue;
                m.queueCopy(&total, std.mem.sliceAsBytes(rt.vertices.items), g.prev_vb);
                rt.moving = false;
            }
        };
        if (m.copies.items.len == 0) return;
        if (total > m.staging_bytes) {
            if (m.staging.id != 0) sg.destroyBuffer(m.staging);
            m.staging_bytes = @min(@max(total, m.staging_bytes * 2), limit);
            m.staging = sg.makeBuffer(.{ .usage = .{ .staging_buffer = true, .write_transient = true, .copy_src = true }, .size = m.staging_bytes });
        }
        var at: usize = 0;
        for (m.copies.items) |cp| {
            sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = cp.src.ptr, .size = cp.src.len } }, .dst = .{ .buffer = m.staging, .offset = at }, .size = cp.src.len });
            at += cp.src.len;
        }
        at = 0;
        for (m.copies.items) |cp| {
            sg.copyBufferToBuffer(.{ .src = .{ .buffer = m.staging, .offset = at }, .dst = .{ .buffer = cp.dst }, .size = cp.src.len });
            at += cp.src.len;
        }
        for (m.slots.items) |slot| if (slot.asset) |a| {
            const rt = a.runtime orelse continue;
            if (!a.has_gpu or !rt.queued) continue;
            rt.queued = false;
            rt.pending = false;
        };
    }

    fn queueCopy(m: *Models, total: *usize, src: []const u8, dst: sg.Buffer) void {
        m.copies.append(alloc, .{ .src = src, .dst = dst }) catch @panic("oom");
        total.* += src.len;
    }

    fn defaults(m: *Models) void {
        if (m.white.img.id != 0) return;
        m.white = pixelTex(&.{ 255, 255, 255, 255 }, .RGBA8);
        m.flat_normal = pixelTex(&.{ 128, 128, 255, 255 }, .RGBA8);
        m.black = pixelTex(&.{ 0, 0, 0, 255 }, .RGBA8);
    }

    pub fn defaultView(m: *Models, slot: usize) sg.View {
        m.defaults();
        return switch (slot) {
            0, 2 => m.white.view,
            1 => m.flat_normal.view,
            else => m.black.view,
        };
    }

    fn limits(m: *const Models) gfx.BufferLimits {
        const device = gfx.bufferLimits();
        const cap = m.max_buffer_bytes orelse std.math.maxInt(usize);
        return .{ .buffer = @min(device.buffer, cap), .storage = @min(device.storage, cap) };
    }

    fn uploadModel(m: *Models, a: *Asset, diag: *ModelDiag) LoadError!void {
        m.defaults();
        const caps = m.limits();
        var need: PoolNeed = .{};
        const made = try alloc.alloc(bool, 2 * a.model.images.len);
        defer alloc.free(made);
        @memset(made, false);
        for (a.model.meshes, a.meshes, 0..) |*mesh, *g, index| {
            try g.plan(.{ .mesh = mesh, .index = index, .path = a.path, .limits = caps, .diag = diag });
            need.buffers += @intCast(2 * g.parts.len);
            if (mesh.morph != null) {
                need.buffers += 2;
                need.views += 3;
            }
            if (mesh.skinned()) {
                need.buffers += 1;
                need.views += 2;
                if (mesh.influences() == 8) {
                    need.buffers += 1;
                    need.views += 1;
                }
            }
            for (mesh.primitives) |p| {
                const mt = a.model.materials[p.material];
                for ([_]u32{ mt.base_color_image, mt.normal_image, mt.orm_image, mt.emissive_image }, [_]bool{ true, false, false, true }) |im, srgb| {
                    if (im == model_mod.none or made[2 * im + @intFromBool(srgb)]) continue;
                    made[2 * im + @intFromBool(srgb)] = true;
                    need.images += 1;
                    need.views += 1;
                }
            }
        }
        if (!need.fits(.{ .path = a.path, .diag = diag })) return error.PoolFull;
        for (a.model.meshes, a.meshes) |*mesh, *g| {
            const morphs = mesh.morph != null;
            g.makeVertexBuffers(mesh);
            const vb = g.parts[0].vb;
            if (morphs) {
                const mt = mesh.morph.?;
                const none = [_]model_mod.MorphEntry{.{ .dpos = .{ 0, 0, 0 }, .target = 0, .dnor = .{ 0, 0, 0 } }};
                const ents: []const model_mod.MorphEntry = if (mt.entries.len > 0) mt.entries else &none;
                const off = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = mt.offsets.ptr, .size = mt.offsets.len * 4 } });
                const ent = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = ents.ptr, .size = ents.len * @sizeOf(model_mod.MorphEntry) } });
                g.morph = .{
                    .offsets = off,
                    .entries = ent,
                    .base_view = sg.makeView(.{ .storage_buffer = .{ .buffer = vb } }),
                    .offsets_view = sg.makeView(.{ .storage_buffer = .{ .buffer = off } }),
                    .entries_view = sg.makeView(.{ .storage_buffer = .{ .buffer = ent } }),
                };
            }
            if (mesh.skinned()) {
                g.skin_vb = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = mesh.skin_vertices.ptr, .size = mesh.skin_vertices.len * @sizeOf(SkinVertex) } });
                if (mesh.influences() == 8) g.skin_vb1 = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .data = .{ .ptr = mesh.skin_vertices1.ptr, .size = mesh.skin_vertices1.len * @sizeOf(SkinVertex) } });
                const inf = sg.makeView(.{ .storage_buffer = .{ .buffer = g.skin_vb } });
                g.skin = .{
                    .vb_view = sg.makeView(.{ .storage_buffer = .{ .buffer = vb } }),
                    .inf_view = inf,
                    .inf1_view = if (g.skin_vb1.id != 0) sg.makeView(.{ .storage_buffer = .{ .buffer = g.skin_vb1 } }) else inf,
                };
            }
            try g.layIndices(.{ .mesh = mesh, .path = a.path, .limit = caps.buffer });
        }
    }

    fn buildPrims(m: *Models, a: *Asset) LoadError!void {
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
                        m.imageView(.{ .a = a, .image = mt.base_color_image, .srgb = true, .slot = 0 }),
                        m.imageView(.{ .a = a, .image = mt.normal_image, .srgb = false, .slot = 1 }),
                        m.imageView(.{ .a = a, .image = mt.orm_image, .srgb = false, .slot = 2 }),
                        m.imageView(.{ .a = a, .image = mt.emissive_image, .srgb = true, .slot = if (mt.bare != null) 0 else 3 }),
                    } else @splat(.{}),
                    .bare = .{
                        .base_color = bare.base_color,
                        .metallic = bare.metallic,
                        .roughness = bare.roughness,
                        .emissive_view = if (a.has_gpu) m.imageView(.{ .a = a, .image = mt.emissive_image, .srgb = true, .slot = 3 }) else .{},
                    },
                    .lods = p.lods,
                    .uv_map = (mt.base_color_map.shaderRows() ++ mt.normal_map.shaderRows() ++ mt.orm_map.shaderRows() ++ mt.emissive_map.shaderRows()),
                    .samplers = if (a.has_gpu) .{ m.sampler(mt.base_color_map.sampler), m.sampler(mt.normal_map.sampler), m.sampler(mt.orm_map.sampler), m.sampler(mt.emissive_map.sampler) } else @splat(.{}),
                    .base_average = imageAverage(a, mt.base_color_image) orelse .{ 1, 1, 1 },
                    .emissive_average = imageAverage(a, mt.emissive_image) orelse .{ 0, 0, 0 },
                };
            }
            g.pointPrims(&mesh);
        }
    }

    fn imageView(m: *Models, o: struct { a: *Asset, image: u32, srgb: bool, slot: usize }) sg.View {
        if (o.image == model_mod.none) return m.defaultView(o.slot);
        const list = if (o.srgb) o.a.tex_srgb else o.a.tex_linear;
        if (list[o.image].img.id == 0) {
            const im = o.a.model.images[o.image];
            const have_pre = o.image < o.a.pre.len and o.a.pre[o.image] != null;
            list[o.image] = if (have_pre) m.uploadMips(o.a.pre[o.image].?, o.srgb) else m.makeTexture(o.a, im, o.srgb);
            o.a.bytes += list[o.image].bytes;
        }
        const t = list[o.image];
        return if (t.img.id != 0) t.view else m.defaultView(o.slot);
    }

    fn makeTexture(m: *const Models, a: *Asset, im: model_mod.Image, srgb: bool) Tex {
        var file: ?[]u8 = null;
        defer if (file) |f| alloc.free(f);
        if (im.raw.len > 0) return m.makeTexturePixels(im.raw, im.raw_w, im.raw_h, srgb);
        var bytes: []const u8 = im.bytes;
        if (bytes.len == 0 and im.path.len > 0) {
            file = m.owner.files.read(im.path);
            if (file) |f| bytes = f;
        }
        if (bytes.len == 0) {
            log.err("render3d: {s}: image '{s}' has no data\n", .{ a.path, im.name });
            return .{};
        }
        return m.makeTextureBytes(im.name, bytes, srgb);
    }

    fn makeTextureBytes(m: *const Models, label: []const u8, bytes: []const u8, srgb: bool) Tex {
        const mp = decodeMips(bytes, label, m.max_texture_size) orelse return .{};
        defer alloc.free(mp.data);
        return m.uploadMips(mp, srgb);
    }

    pub fn makeTexturePixels(m: *const Models, rgba: []const u8, width: usize, height: usize, srgb: bool) Tex {
        const mp = buildMipsCap(rgba, width, height, m.max_texture_size) orelse return .{};
        defer alloc.free(mp.data);
        return m.uploadMips(mp, srgb);
    }

    fn uploadMips(m: *const Models, mp: Mipped, srgb: bool) Tex {
        const m_up = startup.Mark.begin(m.owner.load_times, "texture upload");
        defer m_up.end();
        const img = sg.makeImage(.{
            .width = @intCast(mp.w),
            .height = @intCast(mp.h),
            .num_mipmaps = @intCast(mp.mips),
            .pixel_format = if (srgb) .SRGB8A8 else .RGBA8,
            .data = .{ .ptr = mp.data.ptr, .size = mp.data.len },
        });
        return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }), .w = @intCast(mp.w), .h = @intCast(mp.h), .bytes = mp.data.len };
    }

    fn decodeImage(m: *const Models, im: model_mod.Image, cap: u32) ?Mipped {
        if (im.raw.len > 0) return buildMipsCap(im.raw, im.raw_w, im.raw_h, cap);
        var file: ?[]u8 = null;
        defer if (file) |f| alloc.free(f);
        var bytes: []const u8 = im.bytes;
        if (bytes.len == 0 and im.path.len > 0) {
            file = m.owner.files.read(im.path);
            if (file) |f| bytes = f;
        }
        if (bytes.len == 0) return null;
        return decodeMips(bytes, im.name, cap);
    }

    fn predecode(m: *const Models, pool: ?*jobs.Pool, list: []const *Asset) void {
        const m_pre = startup.Mark.begin(m.owner.load_times, "image decode+mips (parallel)");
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
        var pc: PreCtx = .{ .models = m, .jobs = work.items, .cap = m.max_texture_size };
        if (pool) |p| p.run(@intCast(work.items.len), &pc, preJob) else for (0..work.items.len) |i| preJob(&pc, @intCast(i), 0);
    }

    /// Reads a model and decodes its images on the calling thread, scaled down to `cap`, without touching
    /// the GPU or the asset list: safe on a worker thread. `finish` makes it usable. Null when the file is
    /// missing or broken.
    pub fn stage(m: *const Models, path: []const u8, cap: u32, diag: *ModelDiag) ?*Asset {
        const a = m.parseCpu(.{ .path = path, .timed = false, .diag = diag }) catch return null;
        a.streamed = true;
        a.tex_cap = cap;
        a.pre = alloc.alloc(?Mipped, a.model.images.len) catch {
            m.freeAsset(a);
            return null;
        };
        @memset(a.pre, null);
        if (m.owner.device) {
            var seen: std.ArrayList(u32) = .empty;
            defer seen.deinit(alloc);
            if (!usedImages(a, &seen)) {
                m.freeAsset(a);
                return null;
            }
            for (seen.items) |im| a.pre[im] = m.decodeImage(a.model.images[im], cap);
        }
        return a;
    }

    /// Puts a staged model on the GPU and in the asset list. Main thread. Null, with everything freed, when
    /// it cannot be built.
    pub fn finish(m: *Models, a: *Asset) ?Handle {
        var diag: ModelDiag = .{};
        if (a.has_gpu) m.uploadModel(a, &diag) catch |err| {
            log.err("render3d: cannot load model '{s}': {s}\n", .{ a.path, if (diag.len > 0) std.mem.trimEnd(u8, diag.message(), "\n") else @errorName(err) });
            m.freeAsset(a);
            return null;
        };
        m.buildPrims(a) catch {
            log.err("render3d: cannot build '{s}'\n", .{a.path});
            m.freeAsset(a);
            return null;
        };
        freePre(a);
        (a).measure();
        return m.insert(a);
    }

    pub fn discard(m: *const Models, a: *Asset) void {
        m.freeAsset(a);
    }

    /// Decodes again, for the textures of `a` that are smaller than `cap` would make them, the images at `cap`
    /// into `out` (one entry per image, null for those that stay). Thread safe while the main thread leaves the
    /// asset's textures alone.
    pub fn decodeUpgrade(m: *const Models, a: *const Asset, cap: u32, out: []?Mipped) void {
        @memset(out, null);
        for (a.model.images, 0..) |im, i| {
            const cur = if (a.tex_srgb[i].img.id != 0) a.tex_srgb[i] else if (a.tex_linear[i].img.id != 0) a.tex_linear[i] else continue;
            if (im.raw.len == 0 and im.bytes.len > 0) {
                var w: c_int = 0;
                var h: c_int = 0;
                var comp: c_int = 0;
                if (c.stbi_info_from_memory(im.bytes.ptr, @intCast(im.bytes.len), &w, &h, &comp) != 0) {
                    const want = fit(@intCast(w), @intCast(h), @min(cap, m.max_texture_size));
                    if (want.w == cur.w and want.h == cur.h) continue;
                }
            }
            out[i] = m.decodeImage(im, @min(cap, m.max_texture_size));
            if (out[i]) |mm| if (mm.w == cur.w and mm.h == cur.h) {
                alloc.free(mm.data);
                out[i] = null;
            };
        }
    }

    /// Replaces the textures of image `image` (sRGB and linear, whichever exist) by ones made from `mp` and
    /// points every draw range at them. Takes `mp`. Main thread.
    pub fn swapTexture(m: *const Models, a: *Asset, image: u32, mp: Mipped) void {
        defer alloc.free(mp.data);
        inline for (.{ true, false }) |srgb| {
            const list = if (srgb) a.tex_srgb else a.tex_linear;
            const old = list[image];
            if (old.img.id != 0) {
                const new = m.uploadMips(mp, srgb);
                list[image] = new;
                a.bytes = a.bytes - old.bytes + new.bytes;
                retarget(a, old.view, new.view);
                destroyTex(old);
            }
        }
    }
};

fn destroyTex(t: Tex) void {
    if (t.img.id == 0) return;
    sg.destroyView(t.view);
    sg.destroyImage(t.img);
}

fn pixelTex(px: *const [4]u8, fmt: sg.PixelFormat) Tex {
    const img = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = fmt, .data = .{ .ptr = px, .size = 4 } });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }) };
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

/// All mip levels of one image, packed one after the other (what sokol wants as one range).
pub const Mipped = struct { data: []u8, w: usize, h: usize, mips: u32 };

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
const PreCtx = struct { models: *const Models, jobs: []const PreJob, cap: u32 };

fn preJob(ctx: *anyopaque, index: u32, _: u32) void {
    const pc: *PreCtx = @ptrCast(@alignCast(ctx));
    const job = pc.jobs[index];
    job.a.pre[job.image] = pc.models.decodeImage(job.a.model.images[job.image], pc.cap);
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

// ------------------------------------------------------------------------------ streaming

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

/// Frees what `decodeUpgrade` made and `swapTexture` did not take.
pub fn dropUpgrade(out: []?Mipped) void {
    for (out) |m| if (m) |mm| alloc.free(mm.data);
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
