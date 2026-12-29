//! Decals: a box that projects colour, normals, roughness and emission onto the surfaces inside it.
//!
//!     world.spawn(.{ Transform3D{ .pos = .{ .x = 2, .y = 0.5 } }, render3d.Decal{ .texture_albedo = "decals/oil.png", .size = Vec3.v(2, 1, 2) } });
//!
//! The box is the entity's `Transform3D` times `size`. The decal is a picture on the box's local x and z axes (u along
//! x, v along z, so a decal on a floor seen from above and from -z is upright) and projects along local y, from its
//! upper face (+y) to its lower face (-y); it fades towards both faces (`upper_fade`, `lower_fade`) and, when
//! `normal_fade` is on, towards surfaces that turn away from +y.
//!
//! How they are drawn. The lit passes (`pbr.glsl`) are clustered forward, so a decal is binned into the view's clusters
//! next to the lights (`cluster.binDecalsCpu`, or the same test in `cluster.glsl`) and applied in the material's fragment
//! shader, before the lighting: it changes the albedo, the normal, the occlusion, roughness and metalness, and adds
//! emission. Nothing is drawn again, no depth is read, and a mesh that is drawn with the lit pass gets decals whatever
//! its material, but only what that pass shades: the screen space passes that run on their own buffers (ambient
//! occlusion, indirect light and the reflection stage's own surface data) do not see them.
//!
//! The textures. A scene uses 256 decal textures at most. A picture that is not `Layers.size` square is scaled to it.
//! Albedo and emission are sRGB; normals and the ORM texture are linear.
//!
//! Colours (`modulate`) are sRGB as written, like everywhere else.
const Assets = @import("../Assets.zig");
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const c = @import("cdeps");
const fileio = @import("../fileio.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

/// Decals a frame takes. More are dropped (the ones the camera is furthest from are not picked first: the entity order is).
pub const max_decals = 512;
/// Textures (layers of the array) the scene may use.
pub const max_layers = 256;
/// Texels one decal takes in the light texture, and the decals in one row of it.
pub const texels_per_decal = 12;
pub const decals_per_row = 340;
/// Rows of the light texture the decals take at most.
pub const max_rows = (max_decals + decals_per_row - 1) / decals_per_row;

/// A box that projects textures onto the surfaces inside it.
pub const Decal = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"3d";
    enabled: bool = true,
    /// Size of the box along its local axes, in metres, before the entity's scale.
    size: Vec3 = .{ .x = 2, .y = 2, .z = 2 },
    /// Colour and opacity, an sRGB picture (PNG or JPEG) relative to the asset root. Without one the decal paints no
    /// colour, and its normal and ORM textures blend with `modulate`'s opacity.
    texture_albedo: []const u8 = "",
    /// Normal map. The green channel points towards v (down the picture) as in DirectX normal maps.
    texture_normal: []const u8 = "",
    /// Occlusion in red, roughness in green, metalness in blue; blends in by the decal's opacity.
    texture_orm: []const u8 = "",
    /// Light the decal gives off whatever lights it: an sRGB picture, added times `emission_energy`.
    texture_emission: []const u8 = "",
    /// Multiplies `texture_emission`. 0 turns the emission off.
    emission_energy: f32 = 1,
    /// Multiplies the albedo (its alpha, the decal's opacity).
    modulate: m.Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    /// 0 keeps the surface's own colour under the decal, 1 replaces it by the decal's.
    albedo_mix: f32 = 1,
    /// 0 projects onto every surface; towards 1 only surfaces that face +y of the box (0.5: not walls that are at a right
    /// angle to it).
    normal_fade: f32 = 0,
    /// The exponent of the fade towards the upper face (+y). 0 is a hard edge.
    upper_fade: f32 = 0.3,
    /// The exponent of the fade towards the lower face (-y). 0 is a hard edge.
    lower_fade: f32 = 0.3,
    /// Fades the decal out with its distance from the camera, from `distance_fade_begin`. False keeps it at full
    /// opacity.
    distance_fade: bool = false,
    /// From this distance of the camera to the decal's centre it fades out over `distance_fade_length` metres.
    distance_fade_begin: f32 = 40,
    /// Metres past `distance_fade_begin` over which the decal fades to nothing.
    distance_fade_length: f32 = 10,
    /// A decal marks a mesh when the two share a bit of this and the mesh's `layers`. Twenty bits.
    mask: u32 = 0xfffff,

    pub const scene_hints = .{
        .mask = .{ .bits = @import("components.zig").mesh_bits },
        .size = .{ .min = 0.01, .max = 500, .step = 0.05 },
        .texture_albedo = .{ .asset = .texture },
        .texture_normal = .{ .asset = .texture },
        .texture_orm = .{ .asset = .texture },
        .texture_emission = .{ .asset = .texture },
        .emission_energy = .{ .min = 0, .max = 16, .step = 0.05 },
        .albedo_mix = .{ .min = 0, .max = 1, .step = 0.01 },
        .normal_fade = .{ .min = 0, .max = 1, .step = 0.01 },
        .upper_fade = .{ .min = 0, .max = 16, .step = 0.05 },
        .lower_fade = .{ .min = 0, .max = 16, .step = 0.05 },
        .distance_fade_begin = .{ .min = 0, .max = 1000, .step = 0.5 },
        .distance_fade_length = .{ .min = 0.01, .max = 1000, .step = 0.5 },
    };
};

/// One decal as the shaders read it: `texels_per_decal` RGBA32F texels.
pub const Packed = extern struct {
    /// World position to the decal's box: x and z in 0..1 (the picture), y in -1..1 (the projection axis).
    row0: [4]f32,
    row1: [4]f32,
    row2: [4]f32,
    /// Layer of the albedo, normal, ORM and emission texture; -1 for none.
    layers: [4]f32,
    /// Linear modulate colour, and its opacity times the distance fade.
    modulate: [4]f32,
    /// Emission energy times the distance fade, albedo mix, normal fade, cull mask.
    params: [4]f32,
    /// Exponent of the fade towards the upper and the lower face.
    fades: [4]f32,
    /// World centre, and the radius of the sphere around the box.
    center: [4]f32,
    /// The half axes of the box in the world.
    half_x: [4]f32,
    half_y: [4]f32,
    half_z: [4]f32,
    pad: [4]f32 = .{ 0, 0, 0, 0 },
};

comptime {
    std.debug.assert(@sizeOf(Packed) == texels_per_decal * 16);
}

/// The distance fade of a decal at `distance` from the camera: 1 up to `distance_fade_begin`, 0 from begin + length.
pub fn distanceFade(d: Decal, distance: f32) f32 {
    if (!d.distance_fade) return 1;
    const len = @max(d.distance_fade_length, 1e-4);
    return std.math.clamp(1 - (distance - d.distance_fade_begin) / len, 0, 1);
}

/// The decal for the shaders, or null when it is faded out. `world` is the entity's world matrix, `eye` the camera.
pub fn pack(d: Decal, world: Mat4, eye: Vec3, tex_layers: [4]i32) ?Packed {
    const size = Vec3.v(@max(d.size.x, 1e-4), @max(d.size.y, 1e-4), @max(d.size.z, 1e-4));
    const centre = world.position();
    const fade = distanceFade(d, centre.sub(eye).length());
    if (fade <= 0) return null;
    const inv = world.inverseAffine().m;
    const sx = 1.0 / size.x;
    const sy = 2.0 / size.y;
    const sz = 1.0 / size.z;
    const mod = d.modulate.toLinear();
    const hx = world.axis(0).scale(size.x * 0.5);
    const hy = world.axis(1).scale(size.y * 0.5);
    const hz = world.axis(2).scale(size.z * 0.5);
    return .{
        .row0 = .{ inv[0] * sx, inv[4] * sx, inv[8] * sx, inv[12] * sx + 0.5 },
        .row1 = .{ inv[1] * sy, inv[5] * sy, inv[9] * sy, inv[13] * sy },
        .row2 = .{ inv[2] * sz, inv[6] * sz, inv[10] * sz, inv[14] * sz + 0.5 },
        .layers = .{ @floatFromInt(tex_layers[0]), @floatFromInt(tex_layers[1]), @floatFromInt(tex_layers[2]), @floatFromInt(tex_layers[3]) },
        .modulate = .{ mod.r, mod.g, mod.b, mod.a * fade },
        .params = .{ d.emission_energy * fade, std.math.clamp(d.albedo_mix, 0, 1), std.math.clamp(d.normal_fade, 0, 1), @floatFromInt(d.mask & 0xfffff) },
        .fades = .{ @max(d.upper_fade, 0), @max(d.lower_fade, 0), 0, 0 },
        .center = .{ centre.x, centre.y, centre.z, hx.add(hy).add(hz).length() },
        .half_x = .{ hx.x, hx.y, hx.z, 0 },
        .half_y = .{ hy.x, hy.y, hy.z, 0 },
        .half_z = .{ hz.x, hz.y, hz.z, 0 },
    };
}

// ------------------------------------------------------------------------------ the texture array

const gpa = fileio.alloc;

const Layer = struct {
    path: []u8,
    forgotten: bool = false,
    mips: []const u8,
};

pub const Layers = struct {
    owner: *Assets,
    /// Side of a layer, a power of two.
    size: u32,
    list: std.ArrayList(Layer) = .empty,
    dirty: bool = false,
    warned_full: bool = false,

    pub fn init(o: struct { owner: *Assets, size: u32 }) Layers {
        std.debug.assert(std.math.isPowerOfTwo(o.size));
        return .{ .owner = o.owner, .size = o.size };
    }

    pub fn deinit(ls: *Layers) void {
        for (ls.list.items) |l| {
            gpa.free(l.path);
            gpa.free(l.mips);
        }
        ls.list.clearAndFree(gpa);
        ls.dirty = true;
    }

    /// Makes the next `of` for the file `rel`, or a file below the folder `rel`, read the disk again
    /// into a new layer. The old layer keeps its pixels for the decals that use it.
    pub fn forget(ls: *Layers, rel: []const u8) void {
        for (ls.list.items) |*l| {
            if (fileio.isOrBelow(l.path, rel)) l.forgotten = true;
        }
    }

    /// The layer of the texture file `path`, loading it on the first call; -1 for no path, a file that cannot be read, or a
    /// full array.
    pub fn of(ls: *Layers, path: []const u8) i32 {
        if (path.len == 0) return -1;
        for (ls.list.items, 0..) |l, i| if (!l.forgotten and std.mem.eql(u8, l.path, path)) return if (l.mips.len > 0) @intCast(i) else -1;
        if (ls.list.items.len >= max_layers) {
            if (!ls.warned_full) log.warn("render3d: more than {d} decal textures, the rest are not used\n", .{max_layers});
            ls.warned_full = true;
            return -1;
        }
        const mips = ls.decodeFile(path) orelse blk: {
            log.err("render3d: missing or unreadable decal texture {s}\n", .{path});
            break :blk &.{};
        };
        ls.list.append(gpa, .{ .path = gpa.dupe(u8, path) catch @panic("oom"), .mips = mips }) catch @panic("oom");
        ls.dirty = true;
        return if (mips.len > 0) @intCast(ls.list.items.len - 1) else -1;
    }

    /// Makes the texture array of `atlas` when the set of textures has changed. Call before the passes use `Atlas.view`.
    pub fn sync(ls: *Layers, atlas: *Atlas) void {
        if (!atlas.available(ls.owner.device)) return;
        if (atlas.dummy_img.id == 0) {
            const white = [4]u8{ 255, 255, 255, 255 };
            atlas.dummy_img = sg.makeImage(.{ .type = .ARRAY, .width = 1, .height = 1, .num_slices = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &white, .size = 4 } });
            atlas.dummy_view = sg.makeView(.{ .texture = .{ .image = atlas.dummy_img } });
            atlas.smp = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE, .max_anisotropy = 8 });
        }
        if (!ls.dirty) return;
        ls.dirty = false;
        if (atlas.img.id != 0) {
            sg.destroyView(atlas.tex);
            sg.destroyImage(atlas.img);
            atlas.img = .{};
            atlas.tex = .{};
        }
        var n = ls.list.items.len;
        const lim = sg.queryLimits();
        n = @min(n, @as(usize, @intCast(@max(lim.max_image_array_layers, 0))));
        if (n == 0) return;
        const s: usize = ls.size;
        const levels = mipCount(s);
        var total: usize = 0;
        for (0..levels) |k| total += n * mipBytes(s, k);
        const data = gpa.alloc(u8, total) catch return;
        defer gpa.free(data);
        @memset(data, 0);
        var off: usize = 0;
        var mip_off: usize = 0;
        for (0..levels) |k| {
            const bytes = mipBytes(s, k);
            for (ls.list.items[0..n]) |l| {
                if (l.mips.len >= mip_off + bytes) @memcpy(data[off..][0..bytes], l.mips[mip_off..][0..bytes]);
                off += bytes;
            }
            mip_off += bytes;
        }
        atlas.img = sg.makeImage(.{
            .type = .ARRAY,
            .width = @intCast(s),
            .height = @intCast(s),
            .num_slices = @intCast(n),
            .num_mipmaps = @intCast(levels),
            .pixel_format = .RGBA8,
            .data = .{ .ptr = data.ptr, .size = data.len },
        });
        atlas.tex = sg.makeView(.{ .texture = .{ .image = atlas.img } });
    }

    fn decodeFile(ls: *const Layers, path: []const u8) ?[]u8 {
        const bytes = ls.owner.files.read(path) orelse return null;
        defer gpa.free(bytes);
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const px = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4);
        if (px == null) return null;
        defer c.stbi_image_free(px);
        return buildLayer(px[0..@intCast(w * h * 4)], @intCast(w), @intCast(h), ls.size);
    }
};

fn mipCount(s: usize) usize {
    return std.math.log2_int(usize, s) + 1;
}

fn mipBytes(s: usize, k: usize) usize {
    const w = @max(1, s >> @intCast(k));
    return w * w * 4;
}

/// A picture scaled to `s` x `s` (halved by averaging while it is at least twice that, then resampled bilinearly), with
/// its mip chain, all in one buffer.
pub fn buildLayer(rgba: []const u8, w: usize, h: usize, s: usize) ?[]u8 {
    if (w == 0 or h == 0) return null;
    var cur = gpa.dupe(u8, rgba[0 .. w * h * 4]) catch return null;
    var cw = w;
    var ch = h;
    while (cw >= 2 * s or ch >= 2 * s) {
        const nw = if (cw >= 2 * s) cw / 2 else cw;
        const nh = if (ch >= 2 * s) ch / 2 else ch;
        const next = gpa.alloc(u8, nw * nh * 4) catch {
            gpa.free(cur);
            return null;
        };
        halve(.{ .src = cur, .sw = cw, .sh = ch, .dst = next, .dw = nw, .dh = nh });
        gpa.free(cur);
        cur = next;
        cw = nw;
        ch = nh;
    }
    defer gpa.free(cur);
    var total: usize = 0;
    for (0..mipCount(s)) |k| total += mipBytes(s, k);
    const out = gpa.alloc(u8, total) catch return null;
    if (cw == s and ch == s) {
        @memcpy(out[0 .. s * s * 4], cur);
    } else resample(cur, cw, ch, out[0 .. s * s * 4], s);
    var off: usize = 0;
    var size = s;
    for (1..mipCount(s)) |_| {
        const next = @max(1, size / 2);
        halve(.{ .src = out[off..][0 .. size * size * 4], .sw = size, .sh = size, .dst = out[off + size * size * 4 ..][0 .. next * next * 4], .dw = next, .dh = next });
        off += size * size * 4;
        size = next;
    }
    return out;
}

/// Averages `sw` x `sh` pixels into `dw` x `dh` where each destination pixel covers a whole number of source pixels along
/// each axis (1 or 2).
fn halve(o: struct { src: []const u8, sw: usize, sh: usize, dst: []u8, dw: usize, dh: usize }) void {
    const kx: usize = if (o.sw >= 2 * o.dw) 2 else 1;
    const ky: usize = if (o.sh >= 2 * o.dh) 2 else 1;
    for (0..o.dh) |y| for (0..o.dw) |x| {
        var acc = [4]u32{ 0, 0, 0, 0 };
        for (0..ky) |j| for (0..kx) |i| {
            const p = ((y * ky + j) * o.sw + x * kx + i) * 4;
            for (0..4) |ch| acc[ch] += o.src[p + ch];
        };
        const n: u32 = @intCast(kx * ky);
        for (0..4) |ch| o.dst[(y * o.dw + x) * 4 + ch] = @intCast((acc[ch] + n / 2) / n);
    };
}

fn resample(src: []const u8, sw: usize, sh: usize, dst: []u8, s: usize) void {
    for (0..s) |y| for (0..s) |x| {
        const fx = (@as(f32, @floatFromInt(x)) + 0.5) * @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(s)) - 0.5;
        const fy = (@as(f32, @floatFromInt(y)) + 0.5) * @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(s)) - 0.5;
        const x0f = @floor(fx);
        const y0f = @floor(fy);
        const tx = fx - x0f;
        const ty = fy - y0f;
        const x0: usize = @intFromFloat(std.math.clamp(x0f, 0, @as(f32, @floatFromInt(sw - 1))));
        const y0: usize = @intFromFloat(std.math.clamp(y0f, 0, @as(f32, @floatFromInt(sh - 1))));
        const x1 = @min(x0 + 1, sw - 1);
        const y1 = @min(y0 + 1, sh - 1);
        for (0..4) |ch| {
            const a = @as(f32, @floatFromInt(src[(y0 * sw + x0) * 4 + ch]));
            const b = @as(f32, @floatFromInt(src[(y0 * sw + x1) * 4 + ch]));
            const cc = @as(f32, @floatFromInt(src[(y1 * sw + x0) * 4 + ch]));
            const d = @as(f32, @floatFromInt(src[(y1 * sw + x1) * 4 + ch]));
            const v = (a * (1 - tx) + b * tx) * (1 - ty) + (cc * (1 - tx) + d * tx) * ty;
            dst[(y * s + x) * 4 + ch] = @intFromFloat(std.math.clamp(@round(v), 0, 255));
        }
    };
}

pub const Atlas = struct {
    img: sg.Image = .{},
    tex: sg.View = .{},
    smp: sg.Sampler = .{},
    dummy_img: sg.Image = .{},
    dummy_view: sg.View = .{},
    supported: ?bool = null,

    pub fn available(self: *Atlas, device: bool) bool {
        if (self.supported) |s| return s;
        if (!device) return false;
        const lim = sg.queryLimits();
        self.supported = lim.max_image_array_layers >= 1 and lim.max_image_size_array >= 16;
        if (!self.supported.?) log.warn("gfx: warning: this device has no texture arrays, decals are not drawn\n", .{});
        return self.supported.?;
    }

    /// The array (one white layer when no decal has a texture).
    pub fn view(self: *Atlas) sg.View {
        return if (self.tex.id != 0) self.tex else self.dummy_view;
    }

    pub fn sampler(self: *Atlas) sg.Sampler {
        return self.smp;
    }
};

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

test "decal: the box maps a point inside it to the picture and the projection axis" {
    const d = Decal{ .size = Vec3.v(4, 2, 6) };
    const world = Mat4.compose(Vec3.v(10, 1, -3), m3.Quat.axisAngle(Vec3.up, std.math.pi / 2.0), Vec3.one);
    const p = pack(d, world, Vec3.v(0, 0, 0), .{ -1, -1, -1, -1 }).?;
    // The centre of the box is the middle of the picture and y = 0; a quarter turn about y puts local +x on world -z.
    const at = struct {
        fn f(pk: Packed, q: Vec3) Vec3 {
            return Vec3.v(
                pk.row0[0] * q.x + pk.row0[1] * q.y + pk.row0[2] * q.z + pk.row0[3],
                pk.row1[0] * q.x + pk.row1[1] * q.y + pk.row1[2] * q.z + pk.row1[3],
                pk.row2[0] * q.x + pk.row2[1] * q.y + pk.row2[2] * q.z + pk.row2[3],
            );
        }
    }.f;
    const mid = at(p, Vec3.v(10, 1, -3));
    try testing.expectApproxEqAbs(@as(f32, 0.5), mid.x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0), mid.y, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), mid.z, 1e-5);
    // Local +x is 2 m (half the size) from the centre: the picture's right edge. World -z.
    const right = at(p, Vec3.v(10, 1, -5));
    try testing.expectApproxEqAbs(@as(f32, 1), right.x, 1e-5);
    // Local +y is 1 m up: the upper face.
    const up = at(p, Vec3.v(10, 2, -3));
    try testing.expectApproxEqAbs(@as(f32, 1), up.y, 1e-5);
    // Local +z is 3 m away: the bottom edge of the picture.
    const down = at(p, Vec3.v(13, 1, -3));
    try testing.expectApproxEqAbs(@as(f32, 1), down.z, 1e-5);
}

test "decal: the distance fade is 1 before the begin, 0 after the end, linear between, and drops a faded decal" {
    var d = Decal{ .distance_fade = true, .distance_fade_begin = 40, .distance_fade_length = 10 };
    try testing.expectEqual(@as(f32, 1), distanceFade(d, 10));
    try testing.expectApproxEqAbs(@as(f32, 0.5), distanceFade(d, 45), 1e-6);
    try testing.expectEqual(@as(f32, 0), distanceFade(d, 60));
    try testing.expect(pack(d, Mat4.translation(Vec3.v(60, 0, 0)), Vec3.v(0, 0, 0), .{ -1, -1, -1, -1 }) == null);
    const half = pack(d, Mat4.translation(Vec3.v(45, 0, 0)), Vec3.v(0, 0, 0), .{ -1, -1, -1, -1 }).?;
    try testing.expectApproxEqAbs(@as(f32, 0.5), half.modulate[3], 1e-5);
    d.distance_fade = false;
    try testing.expectEqual(@as(f32, 1), distanceFade(d, 1e6));
}

test "decal: a layer is scaled to the layer size and has a full mip chain" {
    const s = 16;
    var px: [8 * 4 * 4]u8 = undefined;
    for (0..8 * 4) |i| {
        px[i * 4] = if (i % 8 < 4) 255 else 0;
        px[i * 4 + 1] = 0;
        px[i * 4 + 2] = 0;
        px[i * 4 + 3] = 255;
    }
    const out = buildLayer(&px, 8, 4, s).?;
    defer gpa.free(out);
    var total: usize = 0;
    for (0..mipCount(s)) |k| total += mipBytes(s, k);
    try testing.expectEqual(total, out.len);
    // The left half of the picture is red, the right half black, and the last mip is their average.
    try testing.expectEqual(@as(u8, 255), out[(3 * s + 1) * 4]);
    try testing.expectEqual(@as(u8, 0), out[(3 * s + s - 2) * 4]);
    try testing.expect(out[out.len - 4] > 100 and out[out.len - 4] < 155);
}
