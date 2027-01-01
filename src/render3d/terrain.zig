//! Heightmap terrain: a grid of heights that the renderer draws with layers blended by a splat map, at a level of
//! detail that follows the camera, and that physics turns into a height field collider. Exported as
//! `enginex.render3d.terrain`.
//!
//!     .{ .Transform3D = .{ .pos = .{ 0, -2, 0 } }, .Terrain3D = .{
//!         .heights = "terrain/island.png", .size = .{ 256, 256 }, .height_min = 0, .height_max = 40,
//!         .splat = "terrain/island_splat.png",
//!         .layers = .{ .{ .albedo = "terrain/grass.png", .tile = 4 }, .{ .albedo = "terrain/rock.png", .normal = "terrain/rock_n.png", .tile = 6 } },
//!         .collision_layer = "world",
//!     } },
//!
//! The grid is centred on the entity and moves, turns and scales with its transform. In the terrain's own space,
//! sample (column `i`, row `j`) is at x = (i / (n - 1) - 0.5) * size.x and z = (j / (n - 1) - 0.5) * size.z, `n`
//! samples a side, at its height along +y; row 0 is the top row of the height image, at the -z edge. Each
//! cell is two triangles split from its (i, j) corner to its (i + 1, j + 1) corner, which is how Jolt splits a height
//! field, so the drawn surface at full detail, `Terrain.heightAt` and the collider are the same triangles.
//!
//! A game, and later an editor tool, reads and changes the grid through `Terrain`: `Data.heights` in metres and the
//! RGBA bytes of `Data.splat` are plain arrays, and `Data.changed` tells the renderer and physics which samples to
//! read again. Changes stay in memory; nothing writes them back to the files.
const Assets = @import("../Assets.zig");
const c = @import("cdeps");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const reflect = @import("../scene/reflect.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const gpa = fileio.alloc;

/// The layers a terrain blends: one per channel of the splat map.
pub const max_layers = 4;

/// Cells along a side of the square chunk the renderer draws and picks a level of detail for, at most.
pub const chunk_cells = 32;

/// Samples a side of the grid: one more than a power of two, from 17 to 4097.
pub const min_samples = 17;
pub const max_samples = 4097;

/// One surface of a terrain: a tiling colour and normal texture, which the splat map's channel of the layer
/// blends in.
pub const Layer = struct {
    pub const scene_hints = .{
        .albedo = .{ .asset = .texture },
        .normal = .{ .asset = .texture },
        .tile = .{ .min = 0.01 },
        .roughness = .{ .min = 0, .max = 1 },
    };

    /// The colour texture (sRGB), relative to the asset root. Empty is white.
    albedo: []const u8 = "",
    /// The normal texture, in OpenGL convention (green up). Empty is flat.
    normal: []const u8 = "",
    /// Multiplies the colour texture.
    color: m.Color = .white,
    /// Metres one repeat of the textures covers.
    tile: f32 = 4,
    roughness: f32 = 0.9,
};

/// A heightmap terrain on an entity with a `Transform3D`, which moves, turns and scales it (each scale above 0).
/// `render3d.install` draws it with shadows, the lights, reflection probes, SSR and fog, and `physics3d.install` gives
/// it a static height field collider when `collision_layer` names a layer of the game.
pub const Terrain3D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"3d";
    pub const scene_hints = .{
        .heights = .{ .asset = .other, .ext = .{ ".png", ".r16" } },
        .splat = .{ .asset = .texture },
        .resolution = .{ .min = min_samples, .max = max_samples },
        .size = .{ .min = 0.01 },
        .lod_distance = .{ .min = 0 },
        .render_layers = .{ .bits = "mesh3d" },
        .collision_layer = .{ .pick = .{ .collision_layer = .{ .collider = "Collider3D", .none = true } } },
    };

    /// The height image, relative to the asset root: a PNG of 16 or 8 bits (a colour one is read as its luminance),
    /// or a `.r16` file of little-endian 16-bit samples. Square, with one more than a power of two pixels a side
    /// (17 to 4097). Black is `height_min`, white `height_max`. Empty is a flat grid of `resolution` samples a side.
    heights: []const u8 = "",
    /// Samples a side of the flat grid when `heights` names no file.
    resolution: u32 = 65,
    /// Metres the grid covers along x and along z, before the entity's scale.
    size: Vec2 = .{ .x = 64, .y = 64 },
    /// The height of black, in metres above the entity before its scale.
    height_min: f32 = 0,
    /// The height of white, in metres above the entity before its scale.
    height_max: f32 = 10,
    /// The splat map (linear RGBA), relative to the asset root, any size, stretched over the grid: red is the
    /// weight of layer 0, green of layer 1, blue of 2, alpha of 3. The weights are divided by their sum. Empty is
    /// layer 0 everywhere.
    splat: []const u8 = "",
    /// The surfaces, at most 4 (`max_layers`); the splat map's channel of a layer that is not here weighs nothing. None
    /// draws a light grey.
    layers: []const Layer = &.{},
    /// World metres from the camera within which the finest level of detail draws. Each coarser level reaches twice as
    /// far. Distances below twice the diagonal of a chunk are raised to it, so that neighbouring chunks never
    /// differ by more than one level. 0 is that least distance.
    lod_distance: f32 = 0,
    /// False hides the terrain from the camera. It still casts a shadow while `cast_shadows` is true.
    visible: bool = true,
    cast_shadows: bool = true,
    /// The layers the terrain is on, a bit each, as `Mesh3D.layers`: a `Decal` marks it only when the two share a
    /// bit with its `mask`, a reflection probe captures it when they share one with the probe's `cull_mask`.
    render_layers: u32 = 1,
    /// The collision layer of the height field collider: a tag of the enum the game gives `physics3d.install`.
    /// Empty is no collider; a name the enum lacks logs a warning and makes none. The Inspector lists the
    /// layers of the game's `Collider3D` with None first, and notes a name that is not among them.
    collision_layer: []const u8 = "",
    /// The friction of the collider, as `Collider3D.friction`.
    friction: f32 = 0.6,

    pub fn sceneNotes(t: *const Terrain3D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        const grids = w.resource(Grids) orelse return out.info("{d:.0} x {d:.0} m", .{ t.size.x, t.size.y });
        const en = grids.entries.get(e.toBits()) orelse return out.info("{d:.0} x {d:.0} m", .{ t.size.x, t.size.y });
        if (en.failed) return out.problem("the height grid does not load: see the log", .{});
        out.info("{d} x {d} samples, {d:.2} m apart", .{ en.data.samples, en.data.samples, t.size.x / @as(f32, @floatFromInt(en.data.samples - 1)) });
    }
};

comptime {
    reflect.validate(Terrain3D, "Terrain3D");
}

/// The heights and the splat map of one terrain, which the game may change. After a change, `changed` names the
/// samples, and the next frame and tick read them again.
pub const Data = struct {
    /// Samples a side.
    samples: u32 = 0,
    /// Heights in the terrain's space (metres above the entity before its scale), `samples` x `samples`, row by row
    /// from the -z edge, each row from the -x edge.
    heights: []f32 = &.{},
    /// RGBA bytes of the splat map, `splat_w` x `splat_h`, row by row from the -z edge. Empty is layer 0 everywhere.
    splat: []u8 = &.{},
    splat_w: u32 = 0,
    splat_h: u32 = 0,
    /// Counts the changes: anything that draws or collides with the grid compares it with the count it last read.
    version: u32 = 0,
    /// Counts the changes of each chunk (row by row): the renderer builds only the chunks whose count moved.
    chunk_versions: []u32 = &.{},

    fn deinit(d: *Data) void {
        gpa.free(d.heights);
        gpa.free(d.splat);
        gpa.free(d.chunk_versions);
        d.* = .{};
    }

    pub fn chunkCells(d: *const Data) u32 {
        return @min(chunk_cells, d.samples - 1);
    }

    pub fn chunksPerSide(d: *const Data) u32 {
        return (d.samples - 1) / d.chunkCells();
    }

    pub fn height(d: *const Data, i: u32, j: u32) f32 {
        return d.heights[@as(usize, j) * d.samples + i];
    }

    /// The weights of the layers at `uv` (0 to 1 across the grid, x then z), the splat map filtered between its four
    /// nearest pixels, as the renderer samples it. Layer 0 alone without a splat map.
    pub fn splatAt(d: *const Data, uv: Vec2) [4]f32 {
        if (d.splat.len == 0) return .{ 1, 0, 0, 0 };
        const fx = std.math.clamp(uv.x * @as(f32, @floatFromInt(d.splat_w)) - 0.5, 0, @as(f32, @floatFromInt(d.splat_w - 1)));
        const fy = std.math.clamp(uv.y * @as(f32, @floatFromInt(d.splat_h)) - 0.5, 0, @as(f32, @floatFromInt(d.splat_h - 1)));
        const x0: usize = @intFromFloat(fx);
        const y0: usize = @intFromFloat(fy);
        const xs = [2]usize{ x0, @min(x0 + 1, d.splat_w - 1) };
        const ys = [2]usize{ y0, @min(y0 + 1, d.splat_h - 1) };
        const tx = fx - @as(f32, @floatFromInt(x0));
        const ty = fy - @as(f32, @floatFromInt(y0));
        var w: [4]f32 = undefined;
        for (&w, 0..) |*wk, k| {
            var row: [2]f32 = undefined;
            for (ys, &row) |y, *r| {
                const a: f32 = @floatFromInt(d.splat[(y * d.splat_w + xs[0]) * 4 + k]);
                const b: f32 = @floatFromInt(d.splat[(y * d.splat_w + xs[1]) * 4 + k]);
                r.* = std.math.lerp(a, b, tx) / 255;
            }
            wk.* = std.math.lerp(row[0], row[1], ty);
        }
        return w;
    }

    /// Marks the samples from column `x0`, row `z0` to column `x1`, row `z1` (inclusive, clamped to the grid) as
    /// changed, and the splat map with them. The defaults name the whole grid.
    pub fn changed(d: *Data, o: struct { x0: u32 = 0, z0: u32 = 0, x1: u32 = std.math.maxInt(u32), z1: u32 = std.math.maxInt(u32) }) void {
        d.version +%= 1;
        const cc = d.chunkCells();
        const per = d.chunksPerSide();
        const last = d.samples - 1;
        const lo_x = @min(o.x0, last) -| 1;
        const lo_z = @min(o.z0, last) -| 1;
        const hi_x = @min(@min(o.x1, last) +| 1, last);
        const hi_z = @min(@min(o.z1, last) +| 1, last);
        const cx0 = (lo_x -| 1) / cc;
        const cz0 = (lo_z -| 1) / cc;
        const cx1 = @min(hi_x / cc, per - 1);
        const cz1 = @min(hi_z / cc, per - 1);
        var z = cz0;
        while (z <= cz1) : (z += 1) {
            var x = cx0;
            while (x <= cx1) : (x += 1) d.chunk_versions[@as(usize, z) * per + x] +%= 1;
        }
    }
};

pub fn validSamples(n: u32) bool {
    return n >= min_samples and n <= max_samples and std.math.isPowerOfTwo(n - 1);
}

fn sourceKey(t: *const Terrain3D) u64 {
    var h = std.hash.Wyhash.init(0x7e44);
    h.update(t.heights);
    h.update(&.{0});
    h.update(t.splat);
    h.update(std.mem.asBytes(&[_]f32{ t.height_min, t.height_max }));
    h.update(std.mem.asBytes(&t.resolution));
    return h.final();
}

const LoadError = error{ Invalid, OutOfMemory };

fn decodeHeights(path: []const u8, bytes: []const u8) LoadError!struct { side: u32, values: []f32 } {
    if (std.ascii.endsWithIgnoreCase(path, ".r16")) {
        const n = bytes.len / 2;
        const side: u32 = @intFromFloat(@round(@sqrt(@as(f64, @floatFromInt(n)))));
        if (bytes.len % 2 != 0 or @as(usize, side) * side != n) {
            log.err("terrain: {s}: {d} bytes are not a square of 16-bit samples\n", .{ path, bytes.len });
            return error.Invalid;
        }
        const values = try gpa.alloc(f32, n);
        for (values, 0..) |*v, i| v.* = @as(f32, @floatFromInt(std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little))) / 65535;
        return .{ .side = side, .values = values };
    }
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const len: c_int = @intCast(bytes.len);
    if (c.stbi_is_16_bit_from_memory(bytes.ptr, len) != 0) {
        const px = c.stbi_load_16_from_memory(bytes.ptr, len, &w, &h, &comp, 1) orelse {
            log.err("terrain: cannot decode {s}\n", .{path});
            return error.Invalid;
        };
        defer c.stbi_image_free(px);
        if (w != h) return notSquare(path, w, h);
        const n: usize = @intCast(w * h);
        const values = try gpa.alloc(f32, n);
        for (values, px[0..n]) |*v, p| v.* = @as(f32, @floatFromInt(p)) / 65535;
        return .{ .side = @intCast(w), .values = values };
    }
    const px = c.stbi_load_from_memory(bytes.ptr, len, &w, &h, &comp, 1) orelse {
        log.err("terrain: cannot decode {s}\n", .{path});
        return error.Invalid;
    };
    defer c.stbi_image_free(px);
    if (w != h) return notSquare(path, w, h);
    const n: usize = @intCast(w * h);
    const values = try gpa.alloc(f32, n);
    for (values, px[0..n]) |*v, p| v.* = @as(f32, @floatFromInt(p)) / 255;
    return .{ .side = @intCast(w), .values = values };
}

fn notSquare(path: []const u8, w: c_int, h: c_int) LoadError {
    log.err("terrain: {s} is {d} x {d} pixels; a height image is square\n", .{ path, w, h });
    return error.Invalid;
}

fn load(o: struct { t: *const Terrain3D, assets: ?*Assets, out: *Data }) LoadError!void {
    const t = o.t;
    const d = o.out;
    errdefer d.deinit();
    const range = t.height_max - t.height_min;
    if (t.heights.len == 0) {
        if (!validSamples(t.resolution)) {
            log.err("terrain: a resolution of {d} samples; a flat grid has one more than a power of two, from {d} to {d}\n", .{ t.resolution, min_samples, max_samples });
            return error.Invalid;
        }
        d.samples = t.resolution;
        d.heights = try gpa.alloc(f32, @as(usize, d.samples) * d.samples);
        @memset(d.heights, t.height_min);
    } else {
        const files = &(o.assets orelse return error.Invalid).files;
        const bytes = files.read(t.heights) orelse {
            log.err("terrain: missing {s}\n", .{t.heights});
            return error.Invalid;
        };
        defer gpa.free(bytes);
        const dec = try decodeHeights(t.heights, bytes);
        if (!validSamples(dec.side)) {
            gpa.free(dec.values);
            log.err("terrain: {s} is {d} samples a side; a height grid has one more than a power of two, from {d} to {d}\n", .{ t.heights, dec.side, min_samples, max_samples });
            return error.Invalid;
        }
        d.samples = dec.side;
        d.heights = dec.values;
        for (d.heights) |*h| h.* = t.height_min + h.* * range;
    }
    if (t.splat.len > 0) splat: {
        const files = &(o.assets orelse break :splat).files;
        const bytes = files.read(t.splat) orelse {
            log.err("terrain: missing {s}\n", .{t.splat});
            break :splat;
        };
        defer gpa.free(bytes);
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const px = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse {
            log.err("terrain: cannot decode {s}\n", .{t.splat});
            break :splat;
        };
        defer c.stbi_image_free(px);
        const n: usize = @intCast(w * h * 4);
        d.splat = try gpa.dupe(u8, px[0..n]);
        d.splat_w = @intCast(w);
        d.splat_h = @intCast(h);
    }
    const per = d.chunksPerSide();
    d.chunk_versions = try gpa.alloc(u32, @as(usize, per) * per);
    @memset(d.chunk_versions, 0);
}

/// The grids of the terrains of a world, one per entity, loaded on first use and again when a field they are read
/// from changes. A copy of the component on another entity loads its own from the files.
pub const Grids = struct {
    entries: std.AutoHashMapUnmanaged(u64, *Entry) = .empty,

    pub const Entry = struct {
        entity: ecs.Entity,
        data: Data = .{},
        key: u64,
        failed: bool = false,
    };

    pub fn of(w: *ecs.World) *Grids {
        if (w.resource(Grids)) |s| return s;
        w.insertResource(Grids{});
        return w.resource(Grids).?;
    }

    pub fn deinit(s: *Grids) void {
        var it = s.entries.valueIterator();
        while (it.next()) |en| {
            en.*.data.deinit();
            gpa.destroy(en.*);
        }
        s.entries.deinit(gpa);
    }

    /// The grid of the terrain `t` on `e`, loaded when it is new or its source fields changed. Null while it does
    /// not load (the log says why, once per change of the fields).
    pub fn get(s: *Grids, o: struct { e: ecs.Entity, t: *const Terrain3D, assets: ?*Assets }) ?*Data {
        const key = sourceKey(o.t);
        const en = s.entries.get(o.e.toBits()) orelse blk: {
            const made = gpa.create(Entry) catch @panic("oom");
            made.* = .{ .entity = o.e, .key = key +% 1 };
            s.entries.put(gpa, o.e.toBits(), made) catch @panic("oom");
            break :blk made;
        };
        if (en.key != key) {
            en.key = key;
            const version = en.data.version;
            en.data.deinit();
            var fresh: Data = .{};
            load(.{ .t = o.t, .assets = o.assets, .out = &fresh }) catch |err| {
                if (err == error.OutOfMemory) @panic("oom");
                en.failed = true;
                en.data.version = version +% 1;
                return null;
            };
            en.failed = false;
            en.data = fresh;
            en.data.version = version +% 1;
            for (en.data.chunk_versions) |*v| v.* = en.data.version;
        }
        return if (en.failed) null else &en.data;
    }

    /// Drops the grids of the entities that are gone or have no `Terrain3D` any more.
    pub fn sweep(s: *Grids, w: *ecs.World) void {
        var gone: std.ArrayList(u64) = .empty;
        defer gone.deinit(gpa);
        var it = s.entries.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr.*.entity;
            if (!w.isAlive(e) or !w.has(Terrain3D, e)) gone.append(gpa, kv.key_ptr.*) catch @panic("oom");
        }
        for (gone.items) |k| {
            const en = s.entries.fetchRemove(k).?.value;
            en.data.deinit();
            gpa.destroy(en);
        }
    }
};

/// The world transform of the terrain on `e`: its `GlobalTransform3D`, or its `Transform3D` before the first
/// propagation.
pub fn placeOf(w: *ecs.World, e: ecs.Entity) tr.GlobalTransform3D {
    if (w.get(tr.GlobalTransform3D, e)) |g| return g.*;
    if (w.get(tr.Transform3D, e)) |t| return .of(t.*);
    return .{};
}

/// Where a ray first meets a terrain: the distance along the ray in units of its direction's length, the world
/// point and the unit world normal of the triangle there.
pub const Hit = struct { t: f32, point: Vec3, normal: Vec3 };

/// A terrain with its grid and place: what a game reads and changes. Valid until the next structural change of the
/// world (a spawn, a destroy, an add or a remove) or a change of a field the grid is read from.
///
/// The terrain's own space has the centre of the grid at its origin, the heights along +y and the rows along +z,
/// before the entity's transform; `at` takes it to the world.
pub const Terrain = struct {
    terrain: *Terrain3D,
    data: *Data,
    at: tr.GlobalTransform3D,

    /// The terrain on `e`, or null when `e` has no `Terrain3D` or its grid does not load.
    pub fn of(w: *ecs.World, e: ecs.Entity) ?Terrain {
        const t = w.get(Terrain3D, e) orelse return null;
        const d = Grids.of(w).get(.{ .e = e, .t = t, .assets = Assets.of(w) }) orelse return null;
        return .{ .terrain = t, .data = d, .at = placeOf(w, e) };
    }

    /// Metres between two samples along x and along z, in the terrain's space.
    pub fn spacing(t: Terrain) Vec2 {
        const cells: f32 = @floatFromInt(t.data.samples - 1);
        return .{ .x = t.terrain.size.x / cells, .y = t.terrain.size.y / cells };
    }

    /// The position of sample (column `i`, row `j`) in the terrain's space.
    pub fn localPos(t: Terrain, i: u32, j: u32) Vec3 {
        const s = t.spacing();
        return .{
            .x = -t.terrain.size.x * 0.5 + @as(f32, @floatFromInt(i)) * s.x,
            .y = t.data.height(i, j),
            .z = -t.terrain.size.y * 0.5 + @as(f32, @floatFromInt(j)) * s.y,
        };
    }

    /// The world position of sample (column `i`, row `j`).
    pub fn samplePos(t: Terrain, i: u32, j: u32) Vec3 {
        return t.toWorld(t.localPos(i, j));
    }

    /// The unit world direction of the terrain's +y: the axis `heightAt` measures along.
    pub fn up(t: Terrain) Vec3 {
        return t.at.rot.rotate(Vec3.up).normalized();
    }

    fn toWorld(t: Terrain, p: Vec3) Vec3 {
        return t.at.pos.add(t.at.rot.rotate(p.mul(t.at.scale)));
    }

    fn toLocal(t: Terrain, p: Vec3) Vec3 {
        const q = t.at.rot.conjugate().rotate(p.sub(t.at.pos));
        return .{ .x = q.x / t.at.scale.x, .y = q.y / t.at.scale.y, .z = q.z / t.at.scale.z };
    }

    fn normalToWorld(t: Terrain, n: Vec3) Vec3 {
        return t.at.rot.rotate(.{ .x = n.x / t.at.scale.x, .y = n.y / t.at.scale.y, .z = n.z / t.at.scale.z }).normalized();
    }

    const Spot = struct { i: u32, j: u32, fx: f32, fz: f32 };

    fn spotAt(t: Terrain, x: f32, z: f32) ?Spot {
        const s = t.spacing();
        const last: f32 = @floatFromInt(t.data.samples - 1);
        const slack = 1e-4;
        const rx = (x + t.terrain.size.x * 0.5) / s.x;
        const rz = (z + t.terrain.size.y * 0.5) / s.y;
        if (!(rx >= -slack and rx <= last + slack and rz >= -slack and rz <= last + slack)) return null;
        const gx = std.math.clamp(rx, 0, last);
        const gz = std.math.clamp(rz, 0, last);
        const i: u32 = @min(@as(u32, @intFromFloat(gx)), t.data.samples - 2);
        const j: u32 = @min(@as(u32, @intFromFloat(gz)), t.data.samples - 2);
        return .{ .i = i, .j = j, .fx = gx - @as(f32, @floatFromInt(i)), .fz = gz - @as(f32, @floatFromInt(j)) };
    }

    fn localHeight(t: Terrain, p: Spot) f32 {
        const d = t.data;
        const a = d.height(p.i, p.j);
        const b = d.height(p.i + 1, p.j);
        const cc = d.height(p.i, p.j + 1);
        const dd = d.height(p.i + 1, p.j + 1);
        return if (p.fz >= p.fx) a + p.fz * (cc - a) + p.fx * (dd - cc) else a + p.fz * (dd - b) + p.fx * (b - a);
    }

    /// The surface where the line through world point `p` along the terrain's up axis (`up`) meets it, as the
    /// coordinate of that point along the up axis: `dot(q, up())` for the surface point `q`. For a terrain that is
    /// not turned it is the world y of the ground under `p`, and `dot(p, up()) - heightAt(p)` is how far `p` is above
    /// the ground. The triangles are those the renderer draws at full detail and the collider has. Null where the line
    /// misses the grid.
    pub fn heightAt(t: Terrain, p: Vec3) ?f32 {
        const l = t.toLocal(p);
        const spot = t.spotAt(l.x, l.z) orelse return null;
        return t.toWorld(.{ .x = l.x, .y = t.localHeight(spot), .z = l.z }).dot(t.up());
    }

    /// The unit world normal of the triangle where the line through world point `p` along the terrain's up axis meets
    /// the surface. Null where the line misses the grid.
    pub fn normalAt(t: Terrain, p: Vec3) ?Vec3 {
        const l = t.toLocal(p);
        const s = t.spotAt(l.x, l.z) orelse return null;
        return t.normalToWorld(t.localNormal(s));
    }

    fn localNormal(t: Terrain, s: Spot) Vec3 {
        const a = t.localPos(s.i, s.j);
        const b = t.localPos(s.i + 1, s.j);
        const cc = t.localPos(s.i, s.j + 1);
        const dd = t.localPos(s.i + 1, s.j + 1);
        const n = if (s.fz >= s.fx) cc.sub(a).cross(dd.sub(a)) else dd.sub(a).cross(b.sub(a));
        return n.normalized();
    }

    /// Where the ray from world point `from` along `dir` first meets the front of the surface, within `max` lengths
    /// of `dir`. Null when it does not.
    pub fn raycast(t: Terrain, o: struct { from: Vec3, dir: Vec3, max: f32 = std.math.inf(f32) }) ?Hit {
        const ro = t.toLocal(o.from);
        const rd = t.toLocal(o.from.add(o.dir)).sub(ro);
        const sp = t.spacing();
        const n = t.data.samples;
        var lo: f32 = std.math.inf(f32);
        var hi: f32 = -std.math.inf(f32);
        for (t.data.heights) |h| {
            lo = @min(lo, h);
            hi = @max(hi, h);
        }
        const box_min = [3]f32{ -t.terrain.size.x * 0.5, lo, -t.terrain.size.y * 0.5 };
        const box_max = [3]f32{ t.terrain.size.x * 0.5, hi, t.terrain.size.y * 0.5 };
        const origin = [3]f32{ ro.x, ro.y, ro.z };
        const dir = [3]f32{ rd.x, rd.y, rd.z };
        var t0: f32 = 0;
        var t1: f32 = o.max;
        for (0..3) |k| {
            if (@abs(dir[k]) < 1e-12) {
                if (origin[k] < box_min[k] or origin[k] > box_max[k]) return null;
                continue;
            }
            const a = (box_min[k] - origin[k]) / dir[k];
            const b = (box_max[k] - origin[k]) / dir[k];
            t0 = @max(t0, @min(a, b));
            t1 = @min(t1, @max(a, b));
        }
        if (t0 > t1) return null;
        const enter = ro.add(rd.scale(t0));
        const last: i64 = @as(i64, n) - 2;
        var ci: i64 = std.math.clamp(@as(i64, @intFromFloat(@floor((enter.x + t.terrain.size.x * 0.5) / sp.x))), 0, last);
        var cj: i64 = std.math.clamp(@as(i64, @intFromFloat(@floor((enter.z + t.terrain.size.y * 0.5) / sp.y))), 0, last);
        const step_i: i64 = if (rd.x > 0) 1 else -1;
        const step_j: i64 = if (rd.z > 0) 1 else -1;
        const inf = std.math.inf(f32);
        const di = if (@abs(rd.x) > 1e-12) sp.x / @abs(rd.x) else inf;
        const dj = if (@abs(rd.z) > 1e-12) sp.y / @abs(rd.z) else inf;
        const edge_x = -t.terrain.size.x * 0.5 + @as(f32, @floatFromInt(ci + @as(i64, if (step_i > 0) 1 else 0))) * sp.x;
        const edge_z = -t.terrain.size.y * 0.5 + @as(f32, @floatFromInt(cj + @as(i64, if (step_j > 0) 1 else 0))) * sp.y;
        var next_i = if (@abs(rd.x) > 1e-12) (edge_x - ro.x) / rd.x else inf;
        var next_j = if (@abs(rd.z) > 1e-12) (edge_z - ro.z) / rd.z else inf;
        while (true) {
            const i: u32 = @intCast(ci);
            const j: u32 = @intCast(cj);
            const a = t.localPos(i, j);
            const b = t.localPos(i + 1, j);
            const cc = t.localPos(i, j + 1);
            const dd = t.localPos(i + 1, j + 1);
            var best: ?f32 = null;
            var best_n = Vec3.up;
            for ([_][3]Vec3{ .{ a, cc, dd }, .{ a, dd, b } }) |tri| {
                const hit = rayTriangle(ro, rd, tri) orelse continue;
                if (hit < t0 - 1e-4 or hit > t1) continue;
                if (best == null or hit < best.?) {
                    best = hit;
                    best_n = tri[1].sub(tri[0]).cross(tri[2].sub(tri[0])).normalized();
                }
            }
            if (best) |hit| return .{ .t = hit, .point = o.from.add(o.dir.scale(hit)), .normal = t.normalToWorld(best_n) };
            if (next_i < next_j) {
                if (next_i > t1) return null;
                ci += step_i;
                next_i += di;
            } else {
                if (next_j > t1) return null;
                cj += step_j;
                next_j += dj;
            }
            if (ci < 0 or cj < 0 or ci > last or cj > last) return null;
        }
    }
};

fn rayTriangle(o: Vec3, d: Vec3, tri: [3]Vec3) ?f32 {
    const e1 = tri[1].sub(tri[0]);
    const e2 = tri[2].sub(tri[0]);
    const p = d.cross(e2);
    const det = e1.dot(p);
    if (det <= 1e-12) return null;
    const inv = 1 / det;
    const s = o.sub(tri[0]);
    const u = s.dot(p) * inv;
    if (u < 0 or u > 1) return null;
    const q = s.cross(e1);
    const v = d.dot(q) * inv;
    if (v < 0 or u + v > 1) return null;
    return e2.dot(q) * inv;
}

pub const components = .{Terrain3D};
