//! The renderer's side of `Terrain3D` (`terrain.zig`): the model of each terrain, its normal and splat map textures,
//! and the level of detail of each chunk.
//!
//! A chunk is a square of `terrain.chunk_cells` cells (fewer on a small grid). Every chunk has the same layout of
//! vertices, so one list of indices serves them all: each page of the terrain (`Models.fromVertices` with `levels`)
//! holds the vertices of its chunks one chunk after the other and that one list, level L drawing every 2^L-th sample,
//! and a chunk's draw starts the vertex buffer of its page at its first vertex. A page holds as many chunks as one
//! frame uploads (`assets.upload_per_frame`), so a large terrain takes several GPU buffers and appears over several
//! frames, a page a frame. The levels follow the camera by distance, chunked
//! level of detail with geomorphing: level L reaches to `end_0` x 2^L metres, and a chunk draws the finest level whose
//! end the nearest point of its box has not passed. Over the last quarter of a level's reach a vertex that the next
//! level drops slides along the terrain's up axis onto the next level's triangles (`terrain.glsl`), so a chunk changes
//! level when it already looks like the coarser one: no popping. `end_0` is at least twice the diagonal of the world
//! box of the largest chunk, so two neighbouring chunks are never more than one level apart, and the vertex of a
//! chunk's edge that its coarser neighbour lacks has slid onto that neighbour's edge before the two meet: no cracks.
//! All distances are between world points, on the CPU and in the shader alike. The vertex data stays static and needs
//! no stitching. The shading normal comes from a normal map with a texel per sample, so the light does not change
//! with the level either.
const Assets = @import("../Assets.zig");
const assets = @import("assets.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const lod = @import("lod.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const sokol = @import("sokol");
const std = @import("std");
const terrain = @import("terrain.zig");
const tr = @import("../transform.zig");
const sg = sokol.gfx;

const Vec3 = m3.Vec3;
const Aabb = m3.Aabb;
const alloc = fileio.alloc;

pub const no_terrain: u16 = std.math.maxInt(u16);

pub const Looks = struct {
    splat: sg.View,
    normal_map: sg.View,
    albedo: [terrain.max_layers]sg.View,
    normal: [terrain.max_layers]sg.View,
    tile: [4]f32,
    roughness: [4]f32,
    normal_on: [4]f32,
    layer_on: [4]f32,
    tint: [4][4]f32,
    grid: [4]f32,
    /// The rows of the matrix that takes a normal of the terrain's space to the world.
    normal_rows: [3][4]f32,
    /// The world direction of the terrain's +x.
    tangent: [4]f32,
};

pub const Chunk = struct {
    /// The `Data.chunk_versions` entry the vertices were made from.
    version: u32 = 0,
    /// In the terrain's space (its origin at the centre of the grid).
    bounds: Aabb = .{},
    /// The chunk's first vertex in `Entry.positions` and the lists beside it.
    first_vertex: u32 = 0,
    /// The page whose model holds the chunk, and the chunk's first vertex in that model.
    page: u16 = 0,
    page_vertex: u32 = 0,
    built_frame: u64 = 0,
};

/// A run of chunks that one model holds.
pub const Page = struct {
    model: assets.Handle = assets.invalid,
    first_chunk: u32,
    chunks: u32,
};

pub const Entry = struct {
    world: *ecs.World,
    entity: ecs.Entity,
    pages: std.ArrayList(Page) = .empty,
    /// The GPU pools cannot hold the terrain's pages: it draws nothing until its size changes. Reported once.
    failed: bool = false,
    samples: u32 = 0,
    chunks: []Chunk = &.{},
    /// The vertices of every chunk, one chunk after the other, and the indices of one chunk, every level.
    positions: std.ArrayList(Vec3) = .empty,
    normals: std.ArrayList(Vec3) = .empty,
    uvs: std.ArrayList(m.Vec2) = .empty,
    uvs1: std.ArrayList(m.Vec2) = .empty,
    /// The linear colour of the ground at each vertex, 255 for 1: what SDFGI bounces.
    albedo: std.ArrayList([4]u8) = .empty,
    albedo_layer_colors: ?[terrain.max_layers][3]f32 = null,
    indices: std.ArrayList(u32) = .empty,
    levels: [lod.max_levels]assets.LodLevel = undefined,
    level_count: usize = 0,
    drop_error: [lod.max_levels]f32 = @splat(0),
    /// Half the largest size along each axis of a chunk's box, in the terrain's space.
    extents: Vec3 = .{},
    /// Metres where level 0 ends.
    end0: f32 = 0,
    /// `Data.version` the textures were made from.
    version: u32 = 0,
    textured: bool = false,
    normal_img: sg.Image = .{},
    normal_view: sg.View = .{},
    splat_img: sg.Image = .{},
    splat_view: sg.View = .{},
    seen: u64 = 0,
    looks: Looks = undefined,
    at: tr.GlobalTransform3D = .{},
    terrain: terrain.Terrain3D = .{},

    fn dropGpu(en: *Entry) void {
        for ([_]sg.View{ en.normal_view, en.splat_view }) |v| if (v.id != 0) sg.destroyView(v);
        for ([_]sg.Image{ en.normal_img, en.splat_img }) |i| if (i.id != 0) sg.destroyImage(i);
        en.normal_img = .{};
        en.normal_view = .{};
        en.splat_img = .{};
        en.splat_view = .{};
        en.textured = false;
    }

    fn dropModel(en: *Entry, models: ?*assets.Models) void {
        if (models) |ms| for (en.pages.items) |pg| ms.unload(pg.model);
        en.pages.clearAndFree(alloc);
        alloc.free(en.chunks);
        en.chunks = &.{};
        en.samples = 0;
        for ([_]*std.ArrayList(Vec3){ &en.positions, &en.normals }) |l| l.deinit(alloc);
        for ([_]*std.ArrayList(m.Vec2){ &en.uvs, &en.uvs1 }) |l| l.deinit(alloc);
        en.indices.deinit(alloc);
        en.albedo.deinit(alloc);
        en.positions = .empty;
        en.normals = .empty;
        en.uvs = .empty;
        en.uvs1 = .empty;
        en.indices = .empty;
        en.albedo = .empty;
        en.albedo_layer_colors = null;
    }

    /// The level of detail of a chunk whose world box is `b`, seen from `eye`.
    pub fn levelOf(en: *const Entry, eye: Vec3, b: Aabb) u8 {
        var level: u8 = 0;
        var end = en.end0;
        const nearest = distanceTo(eye, b);
        while (level + 1 < en.level_count and nearest >= end) {
            level += 1;
            end *= 2;
        }
        return level;
    }
};

/// The terrains the renderer draws, of every world it draws.
pub const Set = struct {
    entries: std.ArrayList(Entry) = .empty,

    pub fn deinit(s: *Set) void {
        for (s.entries.items) |*en| en.dropModel(null);
        s.entries.deinit(alloc);
    }

    /// Drops the terrains of `w`, which is going away; `models` frees their models when it is still the set they
    /// are in.
    pub fn forget(s: *Set, w: *ecs.World, models: ?*assets.Models) void {
        var i: usize = 0;
        while (i < s.entries.items.len) {
            const en = &s.entries.items[i];
            if (en.world != w) {
                i += 1;
                continue;
            }
            en.dropModel(models);
            en.dropGpu();
            _ = s.entries.swapRemove(i);
        }
    }

    fn find(s: *Set, w: *ecs.World, e: ecs.Entity) ?usize {
        for (s.entries.items, 0..) |en, i| if (en.world == w and en.entity.eql(e)) return i;
        return null;
    }

    /// Brings the model and textures of the terrains of `w` up to date with their grids and transforms, for frame
    /// `frame` (a count that grows), and drops the terrains of `w` that are gone. `device` is false without a GPU.
    pub fn sync(s: *Set, o: struct { w: *ecs.World, loaded: *Assets, frame: u64, device: bool }) void {
        const w = o.w;
        const grids = terrain.Grids.of(w);
        grids.sweep(w);
        var ents: std.ArrayList(ecs.Entity) = .empty;
        defer ents.deinit(alloc);
        var it = w.query(.{terrain.Terrain3D}).chunks();
        while (it.next()) |ch| ents.appendSlice(alloc, ch.entities()) catch @panic("oom");
        for (ents.items) |e| {
            const tt = terrain.Terrain.of(w, e) orelse continue;
            const idx = s.find(w, e) orelse blk: {
                s.entries.append(alloc, .{ .world = w, .entity = e }) catch @panic("oom");
                break :blk s.entries.items.len - 1;
            };
            const en = &s.entries.items[idx];
            en.seen = o.frame;
            en.at = tt.at;
            const size_changed = en.terrain.size.x != tt.terrain.size.x or en.terrain.size.y != tt.terrain.size.y;
            en.terrain = tt.terrain.*;
            var colors: [terrain.max_layers][3]f32 = @splat(.{ 0, 0, 0 });
            const n_layers = @min(tt.terrain.layers.len, terrain.max_layers);
            for (tt.terrain.layers[0..n_layers], colors[0..n_layers]) |ly, *c| {
                const lin = ly.color.toLinear();
                const mean: [3]f32 = if (o.device and ly.albedo.len > 0) o.loaded.materialTexture(.{ .path = ly.albedo, .srgb = true, .mips = true }).average else .{ 1, 1, 1 };
                c.* = .{ lin.r * mean[0], lin.g * mean[1], lin.b * mean[2] };
            }
            build(.{ .en = en, .t = tt, .models = &o.loaded.models, .rebuild = size_changed, .colors = colors, .frame = o.frame, .device = o.device });
            if (en.pages.items.len == 0) continue;
            const box = (Aabb{ .min = en.extents.neg(), .max = en.extents }).transformed(tt.at.matrix());
            en.end0 = @max(tt.terrain.lod_distance, 2 * box.extents().length() * 2);
            if (o.device) en.looks = looksOf(.{ .en = en, .t = tt, .loaded = o.loaded });
        }
        var i: usize = 0;
        while (i < s.entries.items.len) {
            const en = &s.entries.items[i];
            if (en.world != w or en.seen == o.frame) {
                i += 1;
                continue;
            }
            en.dropModel(&o.loaded.models);
            en.dropGpu();
            _ = s.entries.swapRemove(i);
        }
    }

    /// The terrains of `w` that `sync` brought up to date.
    pub fn of(s: *Set, w: *ecs.World) Iterator {
        return .{ .s = s, .w = w };
    }

    pub const Iterator = struct {
        s: *Set,
        w: *ecs.World,
        i: usize = 0,

        pub fn next(it: *Iterator) ?struct { index: u16, entry: *Entry } {
            while (it.i < it.s.entries.items.len) {
                const i = it.i;
                it.i += 1;
                const en = &it.s.entries.items[i];
                if (en.world == it.w and en.pages.items.len > 0) return .{ .index = @intCast(i), .entry = en };
            }
            return null;
        }
    };
};

/// The distance from `p` to the nearest point of `b`.
pub fn distanceTo(p: Vec3, b: Aabb) f32 {
    const q = Vec3.v(std.math.clamp(p.x, b.min.x, b.max.x), std.math.clamp(p.y, b.min.y, b.max.y), std.math.clamp(p.z, b.min.z, b.max.z));
    return q.sub(p).length();
}

fn topLevel(cells: u32) u8 {
    return @intCast(std.math.log2_int(u32, cells));
}

fn build(o: struct { en: *Entry, t: terrain.Terrain, models: *assets.Models, rebuild: bool, colors: [terrain.max_layers][3]f32, frame: u64, device: bool }) void {
    const en = o.en;
    const d = o.t.data;
    const per = d.chunksPerSide();
    const count = @as(usize, per) * per;
    const cc = d.chunkCells();
    const side = cc + 1;
    const nv = @as(usize, side) * side;
    const top = topLevel(cc);
    const page_chunks = @max(1, assets.upload_per_frame / 3 / (nv * @sizeOf(assets.Vertex)));
    const page_count = (count + page_chunks - 1) / page_chunks;
    var alive = en.pages.items.len > 0;
    for (en.pages.items) |pg| alive = alive and o.models.alive(pg.model);
    if (o.rebuild or en.samples != d.samples or en.chunks.len != count or !alive) {
        if (en.failed and !o.rebuild and en.samples == d.samples) return;
        en.dropModel(o.models);
        en.failed = false;
        en.samples = d.samples;
        if (o.device) {
            var diag: assets.ModelDiag = .{};
            var what: [64]u8 = undefined;
            const need: assets.PoolNeed = .{ .buffers = @intCast(3 * page_count) };
            if (!need.fits(.{ .path = std.mem.print(&what, "a terrain of {d} x {d} samples in {d} models", .{ d.samples, d.samples, page_count }) catch @panic("terrain: a name longer than its buffer"), .diag = &diag })) {
                log.err("render3d: {s}", .{diag.message()});
                en.failed = true;
                return;
            }
        }
        en.chunks = alloc.alloc(Chunk, count) catch @panic("oom");
        for (en.chunks, 0..) |*ch, ci| ch.* = .{ .first_vertex = @intCast(ci * nv), .page = @intCast(ci / page_chunks), .page_vertex = @intCast(ci % page_chunks * nv) };
        en.pages.ensureTotalCapacity(alloc, page_count) catch @panic("oom");
        for (0..page_count) |p| en.pages.appendAssumeCapacity(.{ .first_chunk = @intCast(p * page_chunks), .chunks = @intCast(@min(page_chunks, count - p * page_chunks)) });
        for ([_]*std.ArrayList(Vec3){ &en.positions, &en.normals }) |l| l.resize(alloc, count * nv) catch @panic("oom");
        for ([_]*std.ArrayList(m.Vec2){ &en.uvs, &en.uvs1 }) |l| l.resize(alloc, count * nv) catch @panic("oom");
        en.albedo.resize(alloc, count * nv) catch @panic("oom");
        en.drop_error = @splat(0);
        en.level_count = @as(usize, top) + 1;
        for (0..en.level_count) |l| {
            const st: u32 = @as(u32, 1) << @intCast(l);
            const before = en.indices.items.len;
            var qz: u32 = 0;
            while (qz < cc) : (qz += st) {
                var qx: u32 = 0;
                while (qx < cc) : (qx += st) {
                    const a = qz * side + qx;
                    const b = a + st;
                    const c = a + st * side;
                    const dd = c + st;
                    en.indices.appendSlice(alloc, &.{ a, c, dd, a, dd, b }) catch @panic("oom");
                }
            }
            en.levels[l] = .{ .indices = @intCast(en.indices.items.len - before) };
        }
    }
    const sp = o.t.spacing();
    const last: f32 = @floatFromInt(d.samples - 1);
    const n_layers = @min(o.t.terrain.layers.len, terrain.max_layers);
    const recolor = if (en.albedo_layer_colors) |c| !std.meta.eql(c, o.colors) else true;
    const dirty = alloc.alloc(bool, en.pages.items.len) catch @panic("oom");
    defer alloc.free(dirty);
    for (dirty, en.pages.items) |*dp, pg| dp.* = pg.model == assets.invalid;
    var any = false;
    for (dirty) |dp| any = any or dp;
    for (en.chunks, 0..) |*ch, ci| {
        if (!dirty[ch.page] and ch.version == d.chunk_versions[ci] and !recolor) continue;
        any = true;
        dirty[ch.page] = true;
        const cx: u32 = @intCast(ci % per);
        const cz: u32 = @intCast(ci / per);
        var bounds: Aabb = .{};
        for (0..side) |lz| for (0..side) |lx| {
            const gi: u32 = cx * cc + @as(u32, @intCast(lx));
            const gj: u32 = cz * cc + @as(u32, @intCast(lz));
            const k = ch.first_vertex + lz * side + lx;
            const p = o.t.localPos(gi, gj);
            en.positions.items[k] = p;
            bounds.grow(p);
            en.normals.items[k] = sampleNormal(d, gi, gj, sp);
            en.uvs.items[k] = .{ .x = @as(f32, @floatFromInt(gi)) / last, .y = @as(f32, @floatFromInt(gj)) / last };
            en.albedo.items[k] = albedoAt(.{ .splat = d.splatAt(en.uvs.items[k]), .colors = &o.colors, .layers = n_layers });
            const local: u32 = @as(u32, @intCast(lx)) | @as(u32, @intCast(lz)) | cc;
            const level: u8 = @intCast(@min(@ctz(local), top));
            var dy: f32 = 0;
            if (level < top) {
                const st: u32 = @as(u32, 1) << @intCast(level);
                const odd_x = (gi / st) % 2 == 1;
                const odd_z = (gj / st) % 2 == 1;
                const h = d.height(gi, gj);
                const target = if (odd_x and odd_z)
                    0.5 * (d.height(gi - st, gj - st) + d.height(gi + st, gj + st))
                else if (odd_x)
                    0.5 * (d.height(gi - st, gj) + d.height(gi + st, gj))
                else
                    0.5 * (d.height(gi, gj - st) + d.height(gi, gj + st));
                dy = target - h;
                en.drop_error[level] = @max(en.drop_error[level], @abs(dy));
            }
            en.uvs1.items[k] = .{ .x = dy, .y = @floatFromInt(level) };
        };
        ch.version = d.chunk_versions[ci];
        ch.bounds = bounds;
        ch.built_frame = o.frame;
    }
    en.albedo_layer_colors = o.colors;
    if (!any) return;
    var ext: Vec3 = .{};
    for (en.chunks) |ch| ext = ext.max(ch.bounds.extents());
    en.extents = ext;
    var err: f32 = 0;
    for (1..en.level_count) |l| {
        err = @max(err, en.drop_error[l - 1]);
        en.levels[l].max_error = err;
    }
    const t = o.t.terrain;
    var rough: f32 = 0;
    for (t.layers[0..@min(t.layers.len, terrain.max_layers)]) |ly| rough = @max(rough, ly.roughness);
    for (en.pages.items, dirty, 0..) |*pg, dp, p| {
        if (!dp) continue;
        const v0 = pg.first_chunk * nv;
        const v1 = v0 + pg.chunks * nv;
        var name_buf: [112]u8 = undefined;
        pg.model = o.models.fromVertices(.{
            .name = std.mem.print(&name_buf, "runtime:terrain/{x}/{x}/{d}", .{ @intFromPtr(en.world), en.entity.toBits(), p }) catch @panic("terrain: a model name longer than its buffer"),
            .positions = en.positions.items[v0..v1],
            .normals = en.normals.items[v0..v1],
            .uvs = en.uvs.items[v0..v1],
            .uvs1 = en.uvs1.items[v0..v1],
            .indices = en.indices.items,
            .levels = en.levels[0..en.level_count],
            .material = .{ .base_color = .{ 0.5, 0.5, 0.5, 1 }, .roughness = if (t.layers.len > 0) rough else 0.9 },
        }) catch @panic("terrain: the vertices the renderer made do not make a model");
    }
}

fn albedoAt(o: struct { splat: [4]f32, colors: *const [terrain.max_layers][3]f32, layers: usize }) [4]u8 {
    if (o.layers == 0) return .{ unorm01(0.6), unorm01(0.6), unorm01(0.6), 255 };
    var w = o.splat;
    for (w[o.layers..]) |*c| c.* = 0;
    var sum: f32 = 0;
    for (w) |c| sum += c;
    if (sum <= 1e-4) w = .{ 1, 0, 0, 0 } else for (&w) |*c| {
        c.* /= sum;
    }
    var out: [4]u8 = .{ 0, 0, 0, 255 };
    for (out[0..3], 0..) |*c, ch| {
        var v: f32 = 0;
        for (w, o.colors) |wl, col| v += wl * col[ch];
        c.* = unorm01(v);
    }
    return out;
}

fn unorm01(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}

fn sampleNormal(d: *const terrain.Data, i: u32, j: u32, sp: m.Vec2) Vec3 {
    const last = d.samples - 1;
    const x0 = if (i > 0) i - 1 else i;
    const x1 = if (i < last) i + 1 else i;
    const z0 = if (j > 0) j - 1 else j;
    const z1 = if (j < last) j + 1 else j;
    const dx = (d.height(x1, j) - d.height(x0, j)) / (@as(f32, @floatFromInt(x1 - x0)) * sp.x);
    const dz = (d.height(i, z1) - d.height(i, z0)) / (@as(f32, @floatFromInt(z1 - z0)) * sp.y);
    return Vec3.v(-dx, 1, -dz).normalized();
}

fn looksOf(o: struct { en: *Entry, t: terrain.Terrain, loaded: *Assets }) Looks {
    const en = o.en;
    const d = o.t.data;
    if (!en.textured or en.version != d.version) {
        en.dropGpu();
        const n = @as(usize, d.samples) * d.samples;
        const px = alloc.alloc(u8, n * 4) catch @panic("oom");
        defer alloc.free(px);
        const sp = o.t.spacing();
        for (0..d.samples) |j| for (0..d.samples) |i| {
            const nv = sampleNormal(d, @intCast(i), @intCast(j), sp);
            const k = (j * d.samples + i) * 4;
            px[k..][0..4].* = .{ unorm(nv.x), unorm(nv.y), unorm(nv.z), 255 };
        };
        en.normal_img = sg.makeImage(.{ .width = @intCast(d.samples), .height = @intCast(d.samples), .pixel_format = .RGBA8, .data = .{ .ptr = px.ptr, .size = px.len } });
        en.normal_view = sg.makeView(.{ .texture = .{ .image = en.normal_img } });
        const only_first = [4]u8{ 255, 0, 0, 0 };
        const splat: []const u8 = if (d.splat.len > 0) d.splat else &only_first;
        en.splat_img = sg.makeImage(.{ .width = @intCast(if (d.splat.len > 0) d.splat_w else 1), .height = @intCast(if (d.splat.len > 0) d.splat_h else 1), .pixel_format = .RGBA8, .data = .{ .ptr = splat.ptr, .size = splat.len } });
        en.splat_view = sg.makeView(.{ .texture = .{ .image = en.splat_img } });
        en.version = d.version;
        en.textured = true;
    }
    const t = o.t.terrain;
    const at = o.t.at;
    const models = &o.loaded.models;
    var cols: [3]Vec3 = undefined;
    for (&cols, [_]Vec3{ Vec3.right, Vec3.up, Vec3.v(0, 0, 1) }, [_]f32{ at.scale.x, at.scale.y, at.scale.z }) |*col, axis, s| col.* = at.rot.rotate(axis).scale(1 / s);
    const x_dir = at.rot.rotate(Vec3.right).normalized();
    var l: Looks = .{
        .splat = en.splat_view,
        .normal_map = en.normal_view,
        .albedo = @splat(models.defaultView(0)),
        .normal = @splat(models.defaultView(1)),
        .tile = @splat(1),
        .roughness = @splat(0.9),
        .normal_on = @splat(0),
        .layer_on = @splat(0),
        .tint = @splat(.{ 1, 1, 1, 1 }),
        .grid = .{ t.size.x, t.size.y, @floatFromInt(d.samples), 0 },
        .normal_rows = .{
            .{ cols[0].x, cols[1].x, cols[2].x, 0 },
            .{ cols[0].y, cols[1].y, cols[2].y, 0 },
            .{ cols[0].z, cols[1].z, cols[2].z, 0 },
        },
        .tangent = .{ x_dir.x, x_dir.y, x_dir.z, 0 },
    };
    for (t.layers[0..@min(t.layers.len, terrain.max_layers)], 0..) |ly, i| {
        if (ly.albedo.len > 0) l.albedo[i] = o.loaded.materialTexture(.{ .path = ly.albedo, .srgb = true, .mips = true }).view;
        if (ly.normal.len > 0) {
            l.normal[i] = o.loaded.materialTexture(.{ .path = ly.normal, .mips = true }).view;
            l.normal_on[i] = 1;
        }
        l.tile[i] = @max(ly.tile, 0.01);
        l.roughness[i] = ly.roughness;
        l.layer_on[i] = 1;
        const lin = ly.color.toLinear();
        l.tint[i] = .{ lin.r, lin.g, lin.b, 1 };
    }
    return l;
}

fn unorm(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v * 0.5 + 0.5, 0, 1) * 255));
}
