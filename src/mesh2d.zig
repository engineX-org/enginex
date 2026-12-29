//! 2D meshes: arbitrary triangle meshes with UVs and vertex colours drawn in the canvas, a
//! `Mesh2D` component for scenes, and a trim that turns a sprite into a mesh that leaves out its
//! transparent areas. Exported as `enginex.mesh2d`.
//!
//! The canvas path is `gfx.Canvas.mesh(tex, wrap, vertices, indices)`: indexed triangles, drawn
//! with the canvas transform, `modulate` and `lit` like a quad, and batched with the meshes next to
//! it that share texture, wrap, blend and z. A mesh that covers the pixels of a quad with the same
//! UVs draws the same bytes.
//!
//! `Mesh2D` is a built-in scene component. No render hook draws it: a game draws the components of a world
//! with one `draw` call per canvas.
//!
//! The trim cuts the fill cost of a sprite with large transparent parts, such as a parallax plate:
//! a quad shades every pixel of its rectangle, a trimmed mesh only the part around the opaque
//! texels.
//!
//!     var mesh = try mesh2d.trim(alloc, rgba, w, h, .{});    // positions in texels, UVs 0 to 1
//!     defer mesh.deinit(alloc);
//!
//! How it trims: the opaque texels (alpha above `alpha_threshold`) are grown by `margin` texels, which
//! also joins touching pieces, then the enclosed holes are filled, so every piece is one outline
//! without holes. Each outline is simplified with Douglas-Peucker (`epsilon` texels at most off the
//! grown outline) and cut into triangles by ear clipping. Bilinear filtering reads up to half a
//! texel past an opaque texel, and the simplified outline may cut up to `epsilon` into the grown one,
//! so a `margin` above `epsilon + 0.5` keeps every texel a quad would draw. Pieces never overlap
//! where the texture is not empty, so a translucent texel is blended once. `coverageGaps` measures
//! the result.
const Assets = @import("Assets.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const lights2d = @import("lights2d.zig");
const m = @import("math.zig");
const reflect = @import("scene/reflect.zig");
const std = @import("std");
const transform = @import("transform.zig");

const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;
const Allocator = std.mem.Allocator;

pub const Vertex = gfx.MeshVertex;

// ------------------------------------------------------------------------------ the component

/// A triangle mesh in a scene. The vertices are local to the entity: scaled,
/// turned and moved by its `Transform2D`. `art` is the texture the UVs address, or none for flat
/// colour. Needs `Transform2D`; a `PrevTransform2D` next to it makes it move smoothly between ticks.
pub const Mesh2D = struct {
    pub const scene_dims = .@"2d";
    pub const scene_hints = .{
        .art = .{ .asset = .texture },
        .normal_art = .{ .asset = .texture },
        .specular_art = .{ .asset = .texture },
        .light_layers = .{ .bits = lights2d.light_bits },
    };
    /// The corners of the triangles: a position local to the entity, a UV into `art` from 0 to 1, and a
    /// colour that tints the texel.
    vertices: []const Vertex = &.{},
    /// Three indices into `vertices` per triangle.
    indices: []const u32 = &.{},
    /// The path of the texture the UVs address. Empty draws the vertex colours flat.
    art: []const u8 = "",
    /// The normal map for soft lights (`lights2d`), drawn with the same UVs.
    normal_art: []const u8 = "",
    /// The specular map for soft lights, drawn with the same UVs: its rgb times `specular_color` is the colour
    /// of the highlight, `specular_shininess` (1 to 255) the exponent. Empty is no highlight.
    specular_art: []const u8 = "",
    /// Multiplies the rgb of `specular_art` to give the colour of the highlight.
    specular_color: Color = .white,
    /// The exponent of the highlight, 1 to 255. Higher is a smaller, sharper highlight.
    specular_shininess: f32 = 32,
    /// Multiplies the colour of every vertex.
    modulate: Color = .white,
    /// Draw order in the canvas: a higher z draws on top, and equal z keeps the order of the draws.
    z: i32 = 0,
    /// How UVs outside 0 to 1 read `art`: `clamp`, `repeat_xy`, `repeat_x`, `repeat_y`, or `clamp_nearest`
    /// that clamps and reads the nearest texel.
    wrap: gfx.Wrap = .clamp,
    visible: bool = true,
    /// Lights touch it while the canvas is lit. Off, it is drawn flat in a lit canvas.
    lit: bool = true,
    /// Bits 0 to 7 that a light's `light_mask` is tested against; 0 is every light.
    light_layers: u8 = 0,

    /// The world rectangle around the mesh for an entity at `g`, for the editor's outline and picking.
    pub fn bounds(self: Mesh2D, g: transform.GlobalTransform2D) Rect {
        if (self.vertices.len == 0) return .{ .pos = g.pos };
        const xf = gfx.Xform.make(g.pos, g.rot, g.scale);
        var lo = xf.apply(self.vertices[0].pos);
        var hi = lo;
        for (self.vertices[1..]) |vx| {
            const p = xf.apply(vx.pos);
            lo = v2(@min(lo.x, p.x), @min(lo.y, p.y));
            hi = v2(@max(hi.x, p.x), @max(hi.y, p.y));
        }
        return .{ .pos = lo, .size = hi.sub(lo) };
    }
};

comptime {
    reflect.validate(Mesh2D, "Mesh2D");
}

/// Draws the `Mesh2D` components of `world` into `cv`, at their z, with their textures from `assets`.
/// With `normals` and `speculars`, the entities that are lit also draw their maps there for the
/// soft lights, as `lights2d.drawMesh` does. `alpha` is the render alpha.
pub fn draw(o: struct { world: *ecs.World, assets: *Assets, cv: *gfx.Canvas, normals: ?*gfx.Canvas = null, speculars: ?*gfx.Canvas = null, alpha: f32 }) void {
    const w = o.world;
    const loaded = o.assets;
    const cv = o.cv;
    const normals = o.normals;
    const speculars = o.speculars;
    const alpha = o.alpha;
    const G = transform.GlobalTransform2D;
    const P = transform.PrevTransform2D;
    var it = w.query(.{ G, ?P, Mesh2D }).chunks();
    while (it.next()) |ch| {
        const prevs = ch.slice(P);
        for (ch.slice(G), ch.slice(Mesh2D), 0..) |g, mesh, i| {
            if (!mesh.visible or mesh.indices.len < 3) continue;
            const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
            const was_xf = cv.xf;
            const was_z = cv.z;
            const was_mod = cv.modulate;
            const was_lit = cv.lit;
            const was_mask = cv.light_layers;
            cv.xf = was_xf.mul(gfx.Xform.make(t.pos, t.rot, t.scale));
            cv.z = mesh.z;
            cv.modulate = was_mod.mul(mesh.modulate);
            const tex: ?*const gfx.Texture = if (mesh.art.len > 0) loaded.texture(mesh.art) else null;
            const maps = mesh.normal_art.len > 0 or mesh.specular_art.len > 0;
            if (normals != null and tex != null and (maps or (was_lit and mesh.lit))) {
                const tx: lights2d.CanvasTexture = .{
                    .diffuse = tex.?,
                    .normal = if (mesh.normal_art.len > 0) loaded.texture(mesh.normal_art) else null,
                    .specular = if (mesh.specular_art.len > 0) loaded.texture(mesh.specular_art) else null,
                    .specular_color = mesh.specular_color,
                    .specular_shininess = mesh.specular_shininess,
                };
                lights2d.drawMesh(.{ .world = cv, .normals = normals, .speculars = speculars, .tex = tx, .wrap = mesh.wrap, .verts = mesh.vertices, .indices = mesh.indices, .light_layers = mesh.light_layers });
            } else {
                cv.lit = was_lit and mesh.lit;
                cv.light_layers = mesh.light_layers;
                cv.mesh(tex, mesh.wrap, mesh.vertices, mesh.indices);
            }
            cv.xf = was_xf;
            cv.z = was_z;
            cv.modulate = was_mod;
            cv.lit = was_lit;
            cv.light_layers = was_mask;
        }
    }
}

// ------------------------------------------------------------------------------ meshes

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{Mesh2D};

/// A mesh built by this module. Free it with `deinit` and the allocator that made it.
pub const Mesh = struct {
    vertices: []Vertex = &.{},
    indices: []u32 = &.{},

    pub fn deinit(mh: *Mesh, a: Allocator) void {
        a.free(mh.vertices);
        a.free(mh.indices);
        mh.* = .{};
    }

    pub fn triangleCount(mh: Mesh) usize {
        return mh.indices.len / 3;
    }

    /// The summed area of the triangles, in the mesh's own units.
    pub fn area(mh: Mesh) f64 {
        var sum: f64 = 0;
        var i: usize = 0;
        while (i + 2 < mh.indices.len) : (i += 3) {
            const a = mh.vertices[mh.indices[i]].pos;
            const b = mh.vertices[mh.indices[i + 1]].pos;
            const c = mh.vertices[mh.indices[i + 2]].pos;
            sum += @abs(cross(a, b, c)) * 0.5;
        }
        return sum;
    }
};

fn cross(a: Vec2, b: Vec2, c: Vec2) f64 {
    return (@as(f64, b.x) - a.x) * (@as(f64, c.y) - a.y) - (@as(f64, b.y) - a.y) * (@as(f64, c.x) - a.x);
}

/// The rectangle of `w` x `h` as two triangles: what a quad draws. Positions are in texels, UVs 0 to 1.
pub fn rectMesh(a: Allocator, w: u32, h: u32) Allocator.Error!Mesh {
    const verts = try a.alloc(Vertex, 4);
    errdefer a.free(verts);
    const idx = try a.alloc(u32, 6);
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    verts[0] = .{ .pos = v2(0, 0), .uv = v2(0, 0) };
    verts[1] = .{ .pos = v2(fw, 0), .uv = v2(1, 0) };
    verts[2] = .{ .pos = v2(fw, fh), .uv = v2(1, 1) };
    verts[3] = .{ .pos = v2(0, fh), .uv = v2(0, 1) };
    idx[0..6].* = .{ 0, 1, 2, 0, 2, 3 };
    return .{ .vertices = verts, .indices = idx };
}

// ------------------------------------------------------------------------------ the trim

pub const TrimOptions = struct {
    /// A texel with an alpha above this counts as opaque. 0 keeps every texel that draws anything.
    alpha_threshold: u8 = 0,
    /// The most the simplified outline may differ from the grown one, in texels. 0 keeps every step.
    epsilon: f32 = 1.0,
    /// Texels the opaque area is grown by. It must be above `epsilon + 0.5` for a linear sampler to
    /// find every texel a quad draws.
    margin: u32 = 2,
};

pub const TrimError = Allocator.Error;

const Pt = struct { x: f64, y: f64 };

/// Turns the opaque part of an RGBA8 image (`w` x `h` texels, row by row) into a mesh. Positions are
/// in texels from the top left, UVs are position over size. An image with no opaque texel gives an
/// empty mesh. See the module comment for what is kept.
pub fn trim(a: Allocator, rgba: []const u8, w: u32, h: u32, opt: TrimOptions) TrimError!Mesh {
    std.debug.assert(rgba.len >= @as(usize, w) * h * 4);
    // The mask has `margin` empty texels all round, so the grown outline is whole at the image edge;
    // the triangles are cut to the image at the end.
    const pad: usize = opt.margin;
    const mask_w: usize = w + 2 * pad;
    const mask_h: usize = h + 2 * pad;
    const mask = try a.alloc(u8, mask_w * mask_h);
    defer a.free(mask);
    @memset(mask, 0);
    var any = false;
    for (0..h) |y| {
        for (0..w) |x| {
            const on = rgba[(y * w + x) * 4 + 3] > opt.alpha_threshold;
            mask[(y + pad) * mask_w + x + pad] = @intFromBool(on);
            any = any or on;
        }
    }
    if (!any) return .{};

    try grow(a, mask, mask_w, mask_h, opt.margin);
    closePinches(mask, mask_w, mask_h);
    try fillHoles(a, mask, mask_w, mask_h);

    var rings = try traceRings(a, mask, mask_w, mask_h);
    defer {
        for (rings.items) |r| a.free(r);
        rings.deinit(a);
    }

    var verts: std.ArrayList(Vertex) = .empty;
    defer verts.deinit(a);
    var idx: std.ArrayList(u32) = .empty;
    defer idx.deinit(a);
    const off: f64 = @floatFromInt(pad);
    for (rings.items) |ring| {
        var eps: f64 = opt.epsilon;
        while (true) {
            const pts = try simplifyRing(a, ring, eps);
            defer a.free(pts);
            const mark = idx.items.len;
            const base: u32 = @intCast(verts.items.len);
            if (pts.len >= 3 and !selfCrossing(pts) and try earClip(a, pts, &idx, base)) {
                flipToDelaunay(pts, idx.items[mark..], base);
                for (pts) |p| try verts.append(a, meshVertex(p.x - off, p.y - off, w, h));
                break;
            }
            idx.shrinkRetainingCapacity(mark);
            if (eps <= 0) {
                // The exact outline would not cut: cover its box, which only adds transparent area.
                const base2: u32 = @intCast(verts.items.len);
                var lo = ring[0];
                var hi = ring[0];
                for (ring) |p| {
                    lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y) };
                    hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y) };
                }
                const box = [4]Pt{ lo, .{ .x = hi.x, .y = lo.y }, hi, .{ .x = lo.x, .y = hi.y } };
                for (box) |p| try verts.append(a, meshVertex(p.x - off, p.y - off, w, h));
                try idx.appendSlice(a, &.{ base2, base2 + 1, base2 + 2, base2, base2 + 2, base2 + 3 });
                break;
            }
            eps = if (eps > 0.25) eps * 0.5 else 0;
        }
    }
    return clipToImage(a, verts.items, idx.items, w, h);
}

fn meshVertex(x: f64, y: f64, w: u32, h: u32) Vertex {
    const px: f32 = @floatCast(x);
    const py: f32 = @floatCast(y);
    return .{ .pos = v2(px, py), .uv = v2(px / @as(f32, @floatFromInt(w)), py / @as(f32, @floatFromInt(h))) };
}

const PosKey = struct { x: u32, y: u32 };

/// The triangles cut to the rectangle of the image, with equal points shared. Triangles outside it
/// drop out; a vertex that no triangle uses is not copied.
fn clipToImage(a: Allocator, verts: []const Vertex, idx: []const u32, w: u32, h: u32) TrimError!Mesh {
    var out_v: std.ArrayList(Vertex) = .empty;
    errdefer out_v.deinit(a);
    var out_i: std.ArrayList(u32) = .empty;
    errdefer out_i.deinit(a);
    var seen: std.AutoHashMapUnmanaged(PosKey, u32) = .empty;
    defer seen.deinit(a);
    const fw: f64 = @floatFromInt(w);
    const fh: f64 = @floatFromInt(h);
    var t: usize = 0;
    while (t + 2 < idx.len) : (t += 3) {
        var poly: [12]Pt = undefined;
        var n: usize = 3;
        for (0..3) |k| poly[k] = ptOf(verts[idx[t + k]].pos);
        // Four half planes: x >= 0, x <= w, y >= 0, y <= h.
        for (0..4) |side| {
            var next: [12]Pt = undefined;
            var m_n: usize = 0;
            for (0..n) |k| {
                const p = poly[k];
                const q = poly[(k + 1) % n];
                const dp = planeDist(p, side, fw, fh);
                const dq = planeDist(q, side, fw, fh);
                if (dp >= 0) {
                    next[m_n] = p;
                    m_n += 1;
                }
                if ((dp > 0 and dq < 0) or (dp < 0 and dq > 0)) {
                    const s = dp / (dp - dq);
                    var cut: Pt = .{ .x = p.x + (q.x - p.x) * s, .y = p.y + (q.y - p.y) * s };
                    // Exactly on the plane it cuts.
                    switch (side) {
                        0 => cut.x = 0,
                        1 => cut.x = fw,
                        2 => cut.y = 0,
                        else => cut.y = fh,
                    }
                    next[m_n] = cut;
                    m_n += 1;
                }
            }
            n = m_n;
            poly = next;
            if (n < 3) break;
        }
        if (n < 3) continue;
        var first: u32 = 0;
        var prev: u32 = 0;
        for (0..n) |k| {
            const vtx = meshVertex(poly[k].x, poly[k].y, w, h);
            const key = PosKey{ .x = @bitCast(vtx.pos.x), .y = @bitCast(vtx.pos.y) };
            const gop = try seen.getOrPut(a, key);
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(out_v.items.len);
                try out_v.append(a, vtx);
            }
            const id = gop.value_ptr.*;
            if (k == 0) first = id;
            if (k >= 2 and id != first and id != prev) try out_i.appendSlice(a, &.{ first, prev, id });
            prev = id;
        }
    }
    const vs = try out_v.toOwnedSlice(a);
    errdefer a.free(vs);
    return .{ .vertices = vs, .indices = try out_i.toOwnedSlice(a) };
}

fn planeDist(p: Pt, side: usize, w: f64, h: f64) f64 {
    return switch (side) {
        0 => p.x,
        1 => w - p.x,
        2 => p.y,
        else => h - p.y,
    };
}

/// Grows the set bits of `mask` by `g` texels in every direction (a square window).
fn grow(a: Allocator, mask: []u8, grid_w: usize, grid_h: usize, g: u32) Allocator.Error!void {
    if (g == 0) return;
    const tmp = try a.alloc(u8, grid_w * grid_h);
    defer a.free(tmp);
    const pre = try a.alloc(u32, @max(grid_w, grid_h) + 1);
    defer a.free(pre);
    const gi: i64 = g;
    // Along x.
    for (0..grid_h) |y| {
        pre[0] = 0;
        for (0..grid_w) |x| pre[x + 1] = pre[x] + mask[y * grid_w + x];
        for (0..grid_w) |x| {
            const lo: usize = @intCast(@max(@as(i64, @intCast(x)) - gi, 0));
            const hi: usize = @intCast(@min(@as(i64, @intCast(x)) + gi + 1, @as(i64, @intCast(grid_w))));
            tmp[y * grid_w + x] = @intFromBool(pre[hi] != pre[lo]);
        }
    }
    // Along y.
    for (0..grid_w) |x| {
        pre[0] = 0;
        for (0..grid_h) |y| pre[y + 1] = pre[y] + tmp[y * grid_w + x];
        for (0..grid_h) |y| {
            const lo: usize = @intCast(@max(@as(i64, @intCast(y)) - gi, 0));
            const hi: usize = @intCast(@min(@as(i64, @intCast(y)) + gi + 1, @as(i64, @intCast(grid_h))));
            mask[y * grid_w + x] = @intFromBool(pre[hi] != pre[lo]);
        }
    }
}

/// Sets both empty cells of every 2 x 2 block with set cells on one diagonal only, until none is left.
/// The outlines then never touch themselves at a corner.
fn closePinches(mask: []u8, grid_w: usize, grid_h: usize) void {
    if (grid_w < 2 or grid_h < 2) return;
    var changed = true;
    while (changed) {
        changed = false;
        for (0..grid_h - 1) |y| {
            for (0..grid_w - 1) |x| {
                const p = &mask[y * grid_w + x];
                const q = &mask[y * grid_w + x + 1];
                const r = &mask[(y + 1) * grid_w + x];
                const s = &mask[(y + 1) * grid_w + x + 1];
                if ((p.* != 0 and s.* != 0 and q.* == 0 and r.* == 0) or (q.* != 0 and r.* != 0 and p.* == 0 and s.* == 0)) {
                    p.* = 1;
                    q.* = 1;
                    r.* = 1;
                    s.* = 1;
                    changed = true;
                }
            }
        }
    }
}

/// Sets every empty cell that the outside cannot reach through empty cells.
fn fillHoles(a: Allocator, mask: []u8, grid_w: usize, grid_h: usize) Allocator.Error!void {
    const seen = try a.alloc(u8, grid_w * grid_h);
    defer a.free(seen);
    @memset(seen, 0);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(a);
    const push = struct {
        fn f(s: *std.ArrayList(u32), al: Allocator, sn: []u8, mk: []const u8, i: usize) Allocator.Error!void {
            if (sn[i] != 0 or mk[i] != 0) return;
            sn[i] = 1;
            try s.append(al, @intCast(i));
        }
    }.f;
    for (0..grid_w) |x| {
        try push(&stack, a, seen, mask, x);
        try push(&stack, a, seen, mask, (grid_h - 1) * grid_w + x);
    }
    for (0..grid_h) |y| {
        try push(&stack, a, seen, mask, y * grid_w);
        try push(&stack, a, seen, mask, y * grid_w + grid_w - 1);
    }
    while (stack.pop()) |i| {
        const x = i % grid_w;
        const y = i / grid_w;
        if (x > 0) try push(&stack, a, seen, mask, i - 1);
        if (x + 1 < grid_w) try push(&stack, a, seen, mask, i + 1);
        if (y > 0) try push(&stack, a, seen, mask, i - grid_w);
        if (y + 1 < grid_h) try push(&stack, a, seen, mask, i + grid_w);
    }
    for (0..grid_w * grid_h) |i| if (mask[i] == 0 and seen[i] == 0) {
        mask[i] = 1;
    };
}

/// The outlines of the set cells as lists of corner points, one list per piece.
fn traceRings(a: Allocator, mask: []const u8, grid_w: usize, grid_h: usize) Allocator.Error!std.ArrayList([]Pt) {
    var rings: std.ArrayList([]Pt) = .empty;
    errdefer {
        for (rings.items) |r| a.free(r);
        rings.deinit(a);
    }
    const verts_w = grid_w + 1;
    const nxt = try a.alloc(i32, verts_w * (grid_h + 1));
    defer a.free(nxt);
    @memset(nxt, -1);
    const at = struct {
        fn f(mk: []const u8, w: usize, h: usize, x: i64, y: i64) bool {
            if (x < 0 or y < 0 or x >= w or y >= h) return false;
            return mk[@as(usize, @intCast(y)) * w + @as(usize, @intCast(x))] != 0;
        }
    }.f;
    // Each set cell's edges next to an empty cell, clockwise on the screen.
    for (0..grid_h) |y| {
        for (0..grid_w) |x| {
            if (mask[y * grid_w + x] == 0) continue;
            const xi: i64 = @intCast(x);
            const yi: i64 = @intCast(y);
            const v00: i32 = @intCast(y * verts_w + x);
            const v10 = v00 + 1;
            const v01: i32 = @intCast((y + 1) * verts_w + x);
            const v11 = v01 + 1;
            if (!at(mask, grid_w, grid_h, xi, yi - 1)) nxt[@intCast(v00)] = v10;
            if (!at(mask, grid_w, grid_h, xi + 1, yi)) nxt[@intCast(v10)] = v11;
            if (!at(mask, grid_w, grid_h, xi, yi + 1)) nxt[@intCast(v11)] = v01;
            if (!at(mask, grid_w, grid_h, xi - 1, yi)) nxt[@intCast(v01)] = v00;
        }
    }
    var all: std.ArrayList(u32) = .empty;
    defer all.deinit(a);
    for (0..nxt.len) |start| {
        if (nxt[start] < 0) continue;
        all.clearRetainingCapacity();
        var cur: usize = start;
        while (nxt[cur] >= 0) {
            try all.append(a, @intCast(cur));
            const nx: usize = @intCast(nxt[cur]);
            nxt[cur] = -1;
            cur = nx;
        }
        // Keep the corners: the points where the direction changes.
        var keep: std.ArrayList(Pt) = .empty;
        errdefer keep.deinit(a);
        const n = all.items.len;
        for (0..n) |i| {
            const p0 = all.items[(i + n - 1) % n];
            const p1 = all.items[i];
            const p2 = all.items[(i + 1) % n];
            const d1x = @as(i64, @intCast(p1 % verts_w)) - @as(i64, @intCast(p0 % verts_w));
            const d1y = @as(i64, @intCast(p1 / verts_w)) - @as(i64, @intCast(p0 / verts_w));
            const d2x = @as(i64, @intCast(p2 % verts_w)) - @as(i64, @intCast(p1 % verts_w));
            const d2y = @as(i64, @intCast(p2 / verts_w)) - @as(i64, @intCast(p1 / verts_w));
            if (d1x != d2x or d1y != d2y) try keep.append(a, .{ .x = @floatFromInt(p1 % verts_w), .y = @floatFromInt(p1 / verts_w) });
        }
        try rings.append(a, try keep.toOwnedSlice(a));
    }
    return rings;
}

fn segDist(p: Pt, a: Pt, b: Pt) f64 {
    const abx = b.x - a.x;
    const aby = b.y - a.y;
    const l2 = abx * abx + aby * aby;
    var t: f64 = 0;
    if (l2 > 0) t = std.math.clamp(((p.x - a.x) * abx + (p.y - a.y) * aby) / l2, 0, 1);
    const dx = p.x - (a.x + abx * t);
    const dy = p.y - (a.y + aby * t);
    return @sqrt(dx * dx + dy * dy);
}

/// Douglas-Peucker on a closed ring: the points that stay, no point of the ring further than `eps`
/// from the result.
fn simplifyRing(a: Allocator, ring: []const Pt, eps: f64) Allocator.Error![]Pt {
    if (eps <= 0 or ring.len <= 4) return a.dupe(Pt, ring);
    const n = ring.len;
    var far: usize = 0;
    var far_d: f64 = -1;
    for (ring, 0..) |p, i| {
        const d = (p.x - ring[0].x) * (p.x - ring[0].x) + (p.y - ring[0].y) * (p.y - ring[0].y);
        if (d > far_d) {
            far_d = d;
            far = i;
        }
    }
    const keep = try a.alloc(bool, n);
    defer a.free(keep);
    @memset(keep, false);
    keep[0] = true;
    keep[far] = true;
    var stack: std.ArrayList([2]usize) = .empty;
    defer stack.deinit(a);
    // The two chains between the kept points; the second one wraps (its end index is `n`, the first point).
    try stack.append(a, .{ 0, far });
    try stack.append(a, .{ far, n });
    while (stack.pop()) |seg| {
        const lo = seg[0];
        const hi = seg[1];
        if (hi <= lo + 1) continue;
        const pa = ring[lo];
        const pb = ring[hi % n];
        var worst: usize = lo;
        var worst_d: f64 = -1;
        for (lo + 1..hi) |i| {
            const d = segDist(ring[i], pa, pb);
            if (d > worst_d) {
                worst_d = d;
                worst = i;
            }
        }
        if (worst_d > eps) {
            keep[worst] = true;
            try stack.append(a, .{ lo, worst });
            try stack.append(a, .{ worst, hi });
        }
    }
    var out: std.ArrayList(Pt) = .empty;
    errdefer out.deinit(a);
    for (ring, keep) |p, k| if (k) try out.append(a, p);
    return out.toOwnedSlice(a);
}

fn orient(a: Pt, b: Pt, c: Pt) f64 {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

/// Whether two edges of the ring that are not neighbours cross each other.
fn selfCrossing(pts: []const Pt) bool {
    const n = pts.len;
    for (0..n) |i| {
        const a = pts[i];
        const b = pts[(i + 1) % n];
        for (@min(i + 2, n)..n) |j| {
            if (i == 0 and j == n - 1) continue;
            const c = pts[j];
            const d = pts[(j + 1) % n];
            const o1 = orient(a, b, c);
            const o2 = orient(a, b, d);
            const o3 = orient(c, d, a);
            const o4 = orient(c, d, b);
            if (((o1 > 0 and o2 < 0) or (o1 < 0 and o2 > 0)) and ((o3 > 0 and o4 < 0) or (o3 < 0 and o4 > 0))) return true;
        }
    }
    return false;
}

fn samePt(a: Pt, b: Pt) bool {
    return a.x == b.x and a.y == b.y;
}

/// Ear clipping of a simple polygon. Appends the triangles' indices (`base` + the point's place) to
/// `out`. Returns false when no ear is left to clip before the polygon is done.
fn earClip(a: Allocator, pts: []const Pt, out: *std.ArrayList(u32), base: u32) Allocator.Error!bool {
    const n = pts.len;
    var area2: f64 = 0;
    for (0..n) |i| {
        const p = pts[i];
        const q = pts[(i + 1) % n];
        area2 += p.x * q.y - q.x * p.y;
    }
    if (area2 == 0) return false;
    const sgn: f64 = if (area2 > 0) 1 else -1;
    const prev = try a.alloc(u32, n);
    defer a.free(prev);
    const next = try a.alloc(u32, n);
    defer a.free(next);
    for (0..n) |i| {
        prev[i] = @intCast((i + n - 1) % n);
        next[i] = @intCast((i + 1) % n);
    }
    var left = n;
    var cur: u32 = 0;
    var misses: usize = 0;
    while (left > 3) {
        const p = prev[cur];
        const q = next[cur];
        const o = orient(pts[p], pts[cur], pts[q]) * sgn;
        var clip = false;
        if (o == 0) {
            // A point on a straight run: no triangle, it only leaves the polygon.
            next[p] = q;
            prev[q] = p;
            left -= 1;
            cur = q;
            misses = 0;
            continue;
        }
        if (o > 0) {
            clip = true;
            var j = next[q];
            while (j != p) : (j = next[j]) {
                const pj = pts[j];
                if (samePt(pj, pts[p]) or samePt(pj, pts[cur]) or samePt(pj, pts[q])) continue;
                const d1 = orient(pts[p], pts[cur], pj) * sgn;
                const d2 = orient(pts[cur], pts[q], pj) * sgn;
                const d3 = orient(pts[q], pts[p], pj) * sgn;
                if (d1 >= 0 and d2 >= 0 and d3 >= 0) {
                    clip = false;
                    break;
                }
            }
        }
        if (clip) {
            try out.appendSlice(a, &.{ base + p, base + cur, base + q });
            next[p] = q;
            prev[q] = p;
            left -= 1;
            cur = q;
            misses = 0;
        } else {
            cur = q;
            misses += 1;
            if (misses > left) return false;
        }
    }
    const p = prev[cur];
    const q = next[cur];
    if (orient(pts[p], pts[cur], pts[q]) != 0) try out.appendSlice(a, &.{ base + p, base + cur, base + q });
    return true;
}

// Ear clipping leaves long thin triangles, which some GPUs (RADV) interpolate a UV across with
// a visible error; flipping to a constrained Delaunay triangulation keeps the same area.
fn flipToDelaunay(pts: []const Pt, tris: []u32, base: u32) void {
    const nt = tris.len / 3;
    var budget: usize = 8 * nt * nt + 64;
    var again = true;
    while (again and budget > 0) {
        again = false;
        for (0..nt) |t| {
            for (0..3) |k| {
                const a = tris[t * 3 + k] - base;
                const b = tris[t * 3 + (k + 1) % 3] - base;
                const c = tris[t * 3 + (k + 2) % 3] - base;
                const u = neighbour(tris, base, @intCast(t), b, a) orelse continue;
                const d = tris[u.tri * 3 + (u.k + 2) % 3] - base;
                const pa = pts[a];
                const pb = pts[b];
                const pc = pts[c];
                const pd = pts[d];
                const s: f64 = if (orient(pa, pb, pc) > 0) 1 else -1;
                if (orient(pc, pa, pd) * s <= 0 or orient(pc, pd, pb) * s <= 0) continue;
                if (inCircle(pa, pb, pc, pd) * s <= 1e-9) continue;
                tris[t * 3 ..][0..3].* = .{ base + c, base + a, base + d };
                tris[u.tri * 3 ..][0..3].* = .{ base + c, base + d, base + b };
                budget -|= 1;
                again = true;
                break;
            }
        }
    }
}

const Neighbour = struct { tri: usize, k: usize };

fn neighbour(tris: []const u32, base: u32, skip: usize, from: u32, to: u32) ?Neighbour {
    for (0..tris.len / 3) |t| {
        if (t == skip) continue;
        for (0..3) |k| {
            if (tris[t * 3 + k] - base == from and tris[t * 3 + (k + 1) % 3] - base == to) return .{ .tri = t, .k = k };
        }
    }
    return null;
}

fn inCircle(a: Pt, b: Pt, c: Pt, d: Pt) f64 {
    const ax = a.x - d.x;
    const ay = a.y - d.y;
    const bx = b.x - d.x;
    const by = b.y - d.y;
    const cx = c.x - d.x;
    const cy = c.y - d.y;
    return (ax * ax + ay * ay) * (bx * cy - cx * by) - (bx * bx + by * by) * (ax * cy - cx * ay) + (cx * cx + cy * cy) * (ax * by - bx * ay);
}

// ------------------------------------------------------------------------------ measuring

pub const Coverage = struct {
    /// Sample points that a texel of the image with alpha above the threshold can reach through a
    /// bilinear sampler (up to half a texel past it) and that no triangle covers.
    missed: u64 = 0,
    /// One of the missed points, in texels (0, 0 when none is missed).
    first_missed: Vec2 = .{},
    /// Sample points inside the area of two triangles.
    doubled: u64 = 0,
};

/// Checks `mesh` (positions in texels) against an RGBA8 image on a grid of half-texel steps: counts
/// the points a linear sampler would read an opaque texel at that the mesh does not cover, and the
/// points more than one triangle covers.
pub fn coverageGaps(o: struct { a: Allocator, mesh: Mesh, rgba: []const u8, w: u32, h: u32, alpha_threshold: u8 }) Allocator.Error!Coverage {
    const gw: usize = 2 * @as(usize, o.w) + 1;
    const gh: usize = 2 * @as(usize, o.h) + 1;
    const need = try o.a.alloc(u8, gw * gh);
    defer o.a.free(need);
    @memset(need, 0);
    for (0..o.h) |y| {
        for (0..o.w) |x| {
            if (o.rgba[(y * o.w + x) * 4 + 3] <= o.alpha_threshold) continue;
            // The points x - 0.5 to x + 1.5 in half steps: grid columns 2x - 1 to 2x + 3.
            const gx0: usize = if (x == 0) 0 else 2 * x - 1;
            const gx1: usize = @min(2 * x + 3, gw - 1);
            const gy0: usize = if (y == 0) 0 else 2 * y - 1;
            const gy1: usize = @min(2 * y + 3, gh - 1);
            for (gy0..gy1 + 1) |gy| @memset(need[gy * gw + gx0 .. gy * gw + gx1 + 1], 1);
        }
    }
    const hit = try o.a.alloc(u8, gw * gh);
    defer o.a.free(hit);
    @memset(hit, 0);
    const tol: f64 = 1e-3;
    var out: Coverage = .{};
    var t: usize = 0;
    while (t + 2 < o.mesh.indices.len) : (t += 3) {
        const p = [3]Pt{ ptOf(o.mesh.vertices[o.mesh.indices[t]].pos), ptOf(o.mesh.vertices[o.mesh.indices[t + 1]].pos), ptOf(o.mesh.vertices[o.mesh.indices[t + 2]].pos) };
        const ymin = @min(p[0].y, @min(p[1].y, p[2].y));
        const ymax = @max(p[0].y, @max(p[1].y, p[2].y));
        const j0: usize = @intFromFloat(@max(@ceil((ymin - tol) * 2), 0));
        const j1f = @floor((ymax + tol) * 2);
        if (j1f < 0) continue;
        const j1: usize = @min(@as(usize, @intFromFloat(j1f)), gh - 1);
        var j = j0;
        while (j <= j1) : (j += 1) {
            const y = std.math.clamp(@as(f64, @floatFromInt(j)) * 0.5, ymin, ymax);
            var xlo: f64 = std.math.inf(f64);
            var xhi: f64 = -std.math.inf(f64);
            for (0..3) |e| {
                const s = p[e];
                const d = p[(e + 1) % 3];
                const lo = @min(s.y, d.y);
                const hi = @max(s.y, d.y);
                if (y < lo or y > hi) continue;
                if (hi == lo) {
                    xlo = @min(xlo, @min(s.x, d.x));
                    xhi = @max(xhi, @max(s.x, d.x));
                } else {
                    const x = s.x + (d.x - s.x) * (y - s.y) / (d.y - s.y);
                    xlo = @min(xlo, x);
                    xhi = @max(xhi, x);
                }
            }
            if (xlo > xhi) continue;
            const ia: usize = @intFromFloat(@max(@ceil((xlo - tol) * 2), 0));
            const ibf = @floor((xhi + tol) * 2);
            if (ibf < 0) continue;
            const ib: usize = @min(@as(usize, @intFromFloat(ibf)), gw - 1);
            const inner_y = @as(f64, @floatFromInt(j)) * 0.5 > ymin + tol and @as(f64, @floatFromInt(j)) * 0.5 < ymax - tol;
            var i = ia;
            while (i <= ib) : (i += 1) {
                const g = j * gw + i;
                const fx = @as(f64, @floatFromInt(i)) * 0.5;
                if (inner_y and fx > xlo + tol and fx < xhi - tol) {
                    if (hit[g] & 2 != 0) out.doubled += 1;
                    hit[g] |= 2;
                }
                hit[g] |= 1;
            }
        }
    }
    for (need, hit, 0..) |nd, ht, g| if (nd != 0 and ht & 1 == 0) {
        out.missed += 1;
        out.first_missed = v2(@as(f32, @floatFromInt(g % gw)) * 0.5, @as(f32, @floatFromInt(g / gw)) * 0.5);
    };
    return out;
}

fn ptOf(p: Vec2) Pt {
    return .{ .x = p.x, .y = p.y };
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn randomImage(a: Allocator, w: u32, h: u32, seed: u32, kind: u32) ![]u8 {
    const px = try a.alloc(u8, @as(usize, w) * h * 4);
    @memset(px, 0);
    var rng = std.Random.DefaultPrng.init(seed);
    const r = rng.random();
    const blobs = 1 + r.uintLessThan(u32, 5);
    for (0..blobs) |_| {
        const cx = r.float(f32) * @as(f32, @floatFromInt(w));
        const cy = r.float(f32) * @as(f32, @floatFromInt(h));
        const rad = 2 + r.float(f32) * @as(f32, @floatFromInt(@min(w, h))) * 0.35;
        for (0..h) |y| for (0..w) |x| {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            var inside = dx * dx + dy * dy < rad * rad;
            // A ring with a hole, or a thin line, for the odd kinds.
            if (kind % 3 == 1 and dx * dx + dy * dy < rad * rad * 0.25) inside = false;
            if (kind % 3 == 2) inside = @abs(dy) < 1.5 and @abs(dx) < rad;
            if (inside) px[(y * w + x) * 4 + 3] = if (r.boolean()) 255 else 128;
        };
    }
    return px;
}

test "mesh2d: a trim covers every texel a linear sampler reads and no triangles overlap" {
    // Why not through the public interface: any image can come in, so the safety invariant is
    // checked over many random images; the rendered check covers real art.
    const a = testing.allocator;
    for (0..300) |seed| {
        const img = try randomImage(a, 48, 36, @intCast(seed), @intCast(seed));
        defer a.free(img);
        var mesh = try trim(a, img, 48, 36, .{});
        defer mesh.deinit(a);
        const cov = try coverageGaps(.{ .a = a, .mesh = mesh, .rgba = img, .w = 48, .h = 36, .alpha_threshold = 0 });
        try testing.expectEqual(@as(u64, 0), cov.missed);
        try testing.expectEqual(@as(u64, 0), cov.doubled);
        var quad = try rectMesh(a, 48, 36);
        defer quad.deinit(a);
        try testing.expect(mesh.area() <= quad.area() + 1e-3);
    }
}

test "mesh2d: a smaller margin than the bilinear reach loses texels and the measure sees it" {
    const a = testing.allocator;
    const img = try randomImage(a, 48, 36, 7, 0);
    defer a.free(img);
    var mesh = try trim(a, img, 48, 36, .{ .margin = 0, .epsilon = 0 });
    defer mesh.deinit(a);
    const cov = try coverageGaps(.{ .a = a, .mesh = mesh, .rgba = img, .w = 48, .h = 36, .alpha_threshold = 0 });
    try testing.expect(cov.missed > 0);
}

test "mesh2d: an opaque image is a rectangle and an empty one has no mesh" {
    const a = testing.allocator;
    const full = try a.alloc(u8, 10 * 6 * 4);
    defer a.free(full);
    @memset(full, 255);
    var mesh = try trim(a, full, 10, 6, .{});
    defer mesh.deinit(a);
    try testing.expect(mesh.triangleCount() <= 4);
    try testing.expectApproxEqAbs(@as(f64, 60), mesh.area(), 1e-6);
    const empty = try a.alloc(u8, 10 * 6 * 4);
    defer a.free(empty);
    @memset(empty, 0);
    var none = try trim(a, empty, 10, 6, .{});
    defer none.deinit(a);
    try testing.expectEqual(@as(usize, 0), none.indices.len);
}

test "mesh2d: a Mesh2D loads from a scene file, saves back the same text and draws its triangles" {
    const scene = @import("scene/scene.zig");
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{
        \\            .id = 1,
        \\            .components = .{
        \\                .Transform2D = .{ .pos = .{ 10, 20 } },
        \\                .Mesh2D = .{ .vertices = .{ .{ .pos = .{ 0, 0 }, .uv = .{ 0, 0 }, .color = "ffffff" }, .{ .pos = .{ 8, 0 }, .uv = .{ 1, 0 }, .color = "ffffff" }, .{ .pos = .{ 0, 8 }, .uv = .{ 0, 1 }, .color = "ff0000" } }, .indices = .{ 0, 1, 2 }, .art = "a.png", .z = 3, .wrap = .repeat_x },
        \\            },
        \\        },
        \\    },
        \\}
        \\
    ;
    var w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 0, .link = null });
    defer w.deinit();
    const reg = scene.Registry.init(.{ transform.Transform2D, Mesh2D });
    var prefabs = scene.Prefabs.init(testing.allocator, &reg, scene.Source.none);
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&w, &prefabs, "t.zon", text, .{});
    defer loaded.deinit();
    const ent = loaded.find(1).?;
    const mesh = w.get(Mesh2D, ent).?;
    try testing.expectEqual(@as(usize, 3), mesh.vertices.len);
    try testing.expectEqual(@as(f32, 8), mesh.vertices[1].pos.x);
    try testing.expectEqual(@as(f32, 1), mesh.vertices[2].uv.y);
    try testing.expectEqual(@as(f32, 0), mesh.vertices[2].color.g);
    try testing.expectEqual(@as(f32, 1), mesh.vertices[0].color.a);
    try testing.expectEqual(gfx.Wrap.repeat_x, mesh.wrap);
    try testing.expect(mesh.visible and mesh.lit);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try testing.expectEqualStrings(text, out.written());

    // Drawing into a canvas puts its three vertices and indices at the entity's place, at its z.
    _ = w.add(ent, transform.GlobalTransform2D{ .pos = v2(10, 20) });
    var cv: gfx.Canvas = .{};
    defer {
        cv.verts.deinit(fileio.alloc);
        cv.indices.deinit(fileio.alloc);
        cv.cmds.deinit(fileio.alloc);
    }
    const run_assets = try Assets.create(.{ .gpa = testing.allocator });
    defer run_assets.destroy();
    run_assets.registerTexture("a.png", .{ .w = 1, .h = 1 });
    draw(.{ .world = &w, .assets = run_assets, .cv = &cv, .alpha = 1 });
    try testing.expectEqual(@as(usize, 3), cv.verts.items.len);
    try testing.expectEqual(@as(usize, 3), cv.indices.items.len);
    try testing.expectEqual(@as(f32, 18), cv.verts.items[1].x);
    try testing.expectEqual(@as(f32, 28), cv.verts.items[2].y);
    try testing.expectEqual(@as(i32, 3), cv.cmds.items[0].z);
}
