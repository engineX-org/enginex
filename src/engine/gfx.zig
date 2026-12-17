//! 2D renderer on sokol_gfx.
//!
//! A frame is recorded first and drawn second. Each layer is a `Canvas` that collects
//! triangles with a z index; at the end of the frame every canvas is sorted by z (stable,
//! so equal z keeps submission order like Godot's tree order), packed into one transient
//! vertex buffer and drawn through this pass chain:
//!
//!   bg canvas ─┐
//!   world canvas → albedo + lit-mask (MRT) ─┐
//!   lights → light buffer (additive) ───────┴→ composite (canvas modulate + lights)
//!   fg canvas ─┴→ scene target → post shader → bloom chain → swapchain ← hud canvas
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;
const sapp = sokol.app;
const sglue = sokol.glue;
const m = @import("math.zig");
const fileio = @import("fileio.zig");
const prof = @import("profiler.zig");
const build_options = @import("build_options");
const c = @import("cdeps");
const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;

const shd_sprite = @import("shaders/sprite.glsl.zig");
const shd_composite = @import("shaders/composite.glsl.zig");
const shd_light = @import("shaders/light.glsl.zig");
const shd_fog = @import("shaders/fog.glsl.zig");
const shd_post = @import("shaders/post.glsl.zig");
const shd_bloom = @import("shaders/bloom.glsl.zig");

const alloc = fileio.alloc;

pub const Vertex = extern struct {
    x: f32,
    y: f32,
    u: f32,
    v: f32,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
    mode: f32 = 0,
    edge: f32 = 0,
    soft: f32 = 0,
    lit: f32 = 0,
};

pub const Texture = struct {
    img: sg.Image = .{},
    view: sg.View = .{},
    w: f32 = 1,
    h: f32 = 1,

    pub fn size(t: *const Texture) Vec2 {
        return v2(t.w, t.h);
    }
};

pub const Blend = enum(u1) { alpha, add };

/// 2x3 affine transform (column vectors a,b and origin), like Godot's Transform2D.
pub const Xform = struct {
    ax: f32 = 1,
    ay: f32 = 0,
    bx: f32 = 0,
    by: f32 = 1,
    ox: f32 = 0,
    oy: f32 = 0,

    pub fn apply(t: Xform, p: Vec2) Vec2 {
        return v2(t.ax * p.x + t.bx * p.y + t.ox, t.ay * p.x + t.by * p.y + t.oy);
    }
    pub fn make(origin: Vec2, rot: f32, scl: Vec2) Xform {
        const cs = @cos(rot);
        const sn = @sin(rot);
        return .{ .ax = cs * scl.x, .ay = sn * scl.x, .bx = -sn * scl.y, .by = cs * scl.y, .ox = origin.x, .oy = origin.y };
    }
    /// self * other (apply other first).
    pub fn mul(s: Xform, o: Xform) Xform {
        const a = s.apply(v2(0, 0));
        _ = a;
        return .{
            .ax = s.ax * o.ax + s.bx * o.ay,
            .ay = s.ay * o.ax + s.by * o.ay,
            .bx = s.ax * o.bx + s.bx * o.by,
            .by = s.ay * o.bx + s.by * o.by,
            .ox = s.ax * o.ox + s.bx * o.oy + s.ox,
            .oy = s.ay * o.ox + s.by * o.oy + s.oy,
        };
    }
};

const Cmd = struct {
    z: i32,
    seq: u32,
    view: sg.View,
    repeat: bool,
    blend: Blend,
    first: u32,
    count: u32,
};

pub const Canvas = struct {
    verts: std.ArrayList(Vertex) = .empty,
    cmds: std.ArrayList(Cmd) = .empty,
    xf: Xform = .{},
    z: i32 = 0,
    lit: bool = false,
    blend: Blend = .alpha,
    seq: u32 = 0,
    /// Multiplied into every colour (Godot's CanvasItem modulate for whole groups).
    modulate: Color = .white,

    pub fn reset(cv: *Canvas) void {
        cv.verts.clearRetainingCapacity();
        cv.cmds.clearRetainingCapacity();
        cv.xf = .{};
        cv.z = 0;
        cv.seq = 0;
        cv.blend = .alpha;
        cv.modulate = .white;
    }

    fn begin(cv: *Canvas, tex: ?*const Texture, repeat: bool) void {
        const view = if (tex) |t| t.view else white_tex.view;
        const first: u32 = @intCast(cv.verts.items.len);
        if (cv.cmds.items.len > 0) {
            const last = &cv.cmds.items[cv.cmds.items.len - 1];
            if (last.z == cv.z and last.view.id == view.id and last.repeat == repeat and last.blend == cv.blend and last.first + last.count == first) return;
        }
        cv.cmds.append(alloc, .{ .z = cv.z, .seq = cv.seq, .view = view, .repeat = repeat, .blend = cv.blend, .first = first, .count = 0 }) catch @panic("oom");
        cv.seq += 1;
    }

    fn push(cv: *Canvas, p: Vec2, uv: Vec2, col: Color, mode: f32, edge: f32, soft: f32) void {
        const w = cv.xf.apply(p);
        const cc = col.mul(cv.modulate);
        cv.verts.append(alloc, .{
            .x = w.x,
            .y = w.y,
            .u = uv.x,
            .v = uv.y,
            .r = cc.r,
            .g = cc.g,
            .b = cc.b,
            .a = cc.a,
            .mode = mode,
            .edge = edge,
            .soft = soft,
            .lit = if (cv.lit and cv.blend == .alpha) 1 else 0,
        }) catch @panic("oom");
        cv.cmds.items[cv.cmds.items.len - 1].count += 1;
    }

    pub fn tri(cv: *Canvas, tex: ?*const Texture, repeat: bool, p: [3]Vec2, uv: [3]Vec2, col: [3]Color) void {
        cv.begin(tex, repeat);
        for (0..3) |i| cv.push(p[i], uv[i], col[i], 0, 0, 0);
    }

    pub fn quad(cv: *Canvas, tex: ?*const Texture, repeat: bool, p: [4]Vec2, uv: [4]Vec2, col: [4]Color) void {
        cv.begin(tex, repeat);
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(p[i], uv[i], col[i], 0, 0, 0);
    }

    /// SDF glyph quad; the text module computes edge/softness per pass.
    pub fn glyph(cv: *Canvas, tex: *const Texture, p0: Vec2, p1: Vec2, uv0: Vec2, uv1: Vec2, col: Color, edge: f32, soft: f32) void {
        cv.begin(tex, false);
        const p = [4]Vec2{ p0, v2(p1.x, p0.y), p1, v2(p0.x, p1.y) };
        const uv = [4]Vec2{ uv0, v2(uv1.x, uv0.y), uv1, v2(uv0.x, uv1.y) };
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(p[i], uv[i], col, 1, edge, soft);
    }

    pub fn rect(cv: *Canvas, r: Rect, col: Color) void {
        const e = r.end();
        cv.quad(null, false, .{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y) }, .{ .{}, .{}, .{}, .{} }, .{ col, col, col, col });
    }

    pub fn rectOutline(cv: *Canvas, r: Rect, col: Color, width: f32) void {
        const e = r.end();
        const pts = [_]Vec2{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y), r.pos };
        cv.polyline(&pts, col, width);
    }

    /// Vertical gradient rect (top colour, bottom colour).
    pub fn gradientRect(cv: *Canvas, r: Rect, top: Color, bottom: Color) void {
        const e = r.end();
        cv.quad(null, false, .{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y) }, .{ .{}, .{}, .{}, .{} }, .{ top, top, bottom, bottom });
    }

    /// Godot draw_texture_rect / Sprite2D: tile repeats the texture at its native size.
    pub fn texRect(cv: *Canvas, tex: *const Texture, r: Rect, tile: bool, col: Color, flip_h: bool) void {
        const e = r.end();
        var ua: f32 = 0;
        var ub: f32 = if (tile) r.size.x / tex.w else 1;
        const v1: f32 = if (tile) r.size.y / tex.h else 1;
        if (flip_h) std.mem.swap(f32, &ua, &ub);
        cv.quad(tex, tile, .{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y) }, .{ v2(ua, 0), v2(ub, 0), v2(ub, v1), v2(ua, v1) }, .{ col, col, col, col });
    }

    pub fn texRegion(cv: *Canvas, tex: *const Texture, dst: Rect, src: Rect, col: Color) void {
        const e = dst.end();
        const a = v2(src.pos.x / tex.w, src.pos.y / tex.h);
        const b = v2((src.pos.x + src.size.x) / tex.w, (src.pos.y + src.size.y) / tex.h);
        cv.quad(tex, false, .{ dst.pos, v2(e.x, dst.pos.y), e, v2(dst.pos.x, e.y) }, .{ a, v2(b.x, a.y), b, v2(a.x, b.y) }, .{ col, col, col, col });
    }

    /// Filled polygon as a fan around its centroid; fine for the convex or star-shaped polygons used here.
    /// With a texture, uv = point * uv_scale (Godot's draw_colored_polygon with uvs = p / 512).
    pub fn polygon(cv: *Canvas, pts: []const Vec2, col: Color, tex: ?*const Texture, uv_scale: f32) void {
        if (pts.len < 3) return;
        var cen = Vec2{};
        for (pts) |p| cen = cen.add(p);
        cen = cen.scale(1.0 / @as(f32, @floatFromInt(pts.len)));
        cv.begin(tex, tex != null);
        for (0..pts.len) |i| {
            const a = pts[i];
            const b = pts[(i + 1) % pts.len];
            cv.push(cen, cen.scale(uv_scale), col, 0, 0, 0);
            cv.push(a, a.scale(uv_scale), col, 0, 0, 0);
            cv.push(b, b.scale(uv_scale), col, 0, 0, 0);
        }
    }

    pub fn line(cv: *Canvas, a: Vec2, b: Vec2, col: Color, width: f32) void {
        const d = b.sub(a).normalized().orthogonal().scale(width * 0.5);
        cv.quad(null, false, .{ a.add(d), b.add(d), b.sub(d), a.sub(d) }, .{ .{}, .{}, .{}, .{} }, .{ col, col, col, col });
    }

    /// Thick polyline with mitred joins (Godot draw_polyline).
    pub fn polyline(cv: *Canvas, pts: []const Vec2, col: Color, width: f32) void {
        if (pts.len < 2) return;
        const n = pts.len;
        const closed = pts[0].eql(pts[n - 1]);
        var prev_l: Vec2 = undefined;
        var prev_r: Vec2 = undefined;
        for (0..n) |i| {
            const p = pts[i];
            var d_in: Vec2 = undefined;
            var d_out: Vec2 = undefined;
            if (i == 0) {
                d_out = pts[1].sub(p).normalized();
                d_in = if (closed) p.sub(pts[n - 2]).normalized() else d_out;
            } else if (i == n - 1) {
                d_in = p.sub(pts[i - 1]).normalized();
                d_out = if (closed) pts[1].sub(p).normalized() else d_in;
            } else {
                d_in = p.sub(pts[i - 1]).normalized();
                d_out = pts[i + 1].sub(p).normalized();
            }
            var nrm = d_in.add(d_out).normalized().orthogonal();
            if (nrm.lengthSq() < 0.5) nrm = d_in.orthogonal();
            const k = nrm.dot(d_in.orthogonal());
            const miter = (width * 0.5) / @max(k, 0.35);
            const l = p.add(nrm.scale(miter));
            const r = p.sub(nrm.scale(miter));
            if (i > 0) cv.quad(null, false, .{ prev_l, l, r, prev_r }, .{ .{}, .{}, .{}, .{} }, .{ col, col, col, col });
            prev_l = l;
            prev_r = r;
        }
    }

    pub fn circle(cv: *Canvas, center: Vec2, radius: f32, col: Color) void {
        const segs: usize = if (radius < 6) 12 else 28;
        cv.begin(null, false);
        for (0..segs) |i| {
            const a0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs)) * m.TAU;
            const a1 = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(segs)) * m.TAU;
            cv.push(center, .{}, col, 0, 0, 0);
            cv.push(center.add(Vec2.fromAngle(a0).scale(radius)), .{}, col, 0, 0, 0);
            cv.push(center.add(Vec2.fromAngle(a1).scale(radius)), .{}, col, 0, 0, 0);
        }
    }

    /// Godot StyleBoxFlat with rounded corners and a soft shadow.
    pub fn styleBox(cv: *Canvas, r: Rect, fill: Color, radius: f32, shadow: Color, shadow_size: f32) void {
        if (shadow.a > 0 and shadow_size > 0) {
            const steps: f32 = 6;
            for (0..6) |i| {
                const k = @as(f32, @floatFromInt(i + 1)) / steps;
                cv.roundRect(r.grow(shadow_size * k), shadow.fade(1.0 / steps * 0.9), radius + shadow_size * k);
            }
        }
        cv.roundRect(r, fill, radius);
    }

    pub fn roundRect(cv: *Canvas, r: Rect, col: Color, radius: f32) void {
        if (radius <= 0.5) return cv.rect(r, col);
        const rad = @min(radius, @min(r.size.x, r.size.y) * 0.5);
        var pts: [4 * 7]Vec2 = undefined;
        const centers = [4]Vec2{
            v2(r.end().x - rad, r.pos.y + rad), v2(r.end().x - rad, r.end().y - rad),
            v2(r.pos.x + rad, r.end().y - rad), v2(r.pos.x + rad, r.pos.y + rad),
        };
        var n: usize = 0;
        for (centers, 0..) |cc, q| {
            for (0..7) |s| {
                const a = (@as(f32, @floatFromInt(q)) - 1.0 + @as(f32, @floatFromInt(s)) / 6.0) * m.PI * 0.5;
                pts[n] = cc.add(Vec2.fromAngle(a).scale(rad));
                n += 1;
            }
        }
        cv.polygon(pts[0..n], col, null, 0);
    }

    fn lessThan(_: void, a: Cmd, b: Cmd) bool {
        if (a.z != b.z) return a.z < b.z;
        return a.seq < b.seq;
    }
};

// ----------------------------------------------------------------------------- resources

pub var white_tex: Texture = .{};
var smp_clamp: sg.Sampler = .{};
var smp_repeat: sg.Sampler = .{};
var vbuf: sg.Buffer = .{};
const max_verts = 1 << 20;

var tex_cache: std.StringHashMapUnmanaged(*Texture) = .empty;

pub fn textureFromPixels(w: i32, h: i32, pixels: []const u8, fmt: sg.PixelFormat) Texture {
    const img = sg.makeImage(.{ .width = w, .height = h, .pixel_format = fmt, .data = .{ .ptr = pixels.ptr, .size = pixels.len } });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }), .w = @floatFromInt(w), .h = @floatFromInt(h) };
}

/// Loads a PNG relative to the asset root, cached by path. Missing files return a 1x1 magenta.
pub fn texture(rel: []const u8) *Texture {
    if (tex_cache.get(rel)) |t| return t;
    const t = alloc.create(Texture) catch @panic("oom");
    if (headless) {
        // Headless runs never draw, but game logic still reads texture sizes.
        var w: c_int = 1;
        var h: c_int = 1;
        var comp: c_int = 0;
        if (fileio.readAsset(rel)) |data| {
            defer alloc.free(data);
            _ = c.stbi_info_from_memory(data.ptr, @intCast(data.len), &w, &h, &comp);
        }
        t.* = .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
    } else if (fileio.readAsset(rel)) |data| {
        defer alloc.free(data);
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const px = c.stbi_load_from_memory(data.ptr, @intCast(data.len), &w, &h, &comp, 4);
        if (px == null) {
            std.debug.print("gfx: cannot decode {s}\n", .{rel});
            t.* = white_tex;
        } else {
            defer c.stbi_image_free(px);
            const n: usize = @intCast(w * h * 4);
            t.* = textureFromPixels(w, h, px[0..n], .RGBA8);
        }
    } else {
        std.debug.print("gfx: missing {s}\n", .{rel});
        t.* = white_tex;
    }
    const key = alloc.dupe(u8, rel) catch @panic("oom");
    tex_cache.put(alloc, key, t) catch @panic("oom");
    return t;
}

// ----------------------------------------------------------------------------- render targets

const Target = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,

    fn make(t: *Target, w: i32, h: i32, fmt: sg.PixelFormat) void {
        if (t.w == w and t.h == h and t.img.id != 0) return;
        if (t.img.id != 0) {
            sg.destroyView(t.att);
            sg.destroyView(t.tex);
            sg.destroyImage(t.img);
        }
        t.img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = fmt, .sample_count = 1 });
        t.att = sg.makeView(.{ .color_attachment = .{ .image = t.img } });
        t.tex = sg.makeView(.{ .texture = .{ .image = t.img } });
        t.w = w;
        t.h = h;
    }
};

var rt_albedo: Target = .{};
var rt_lit: Target = .{};
var rt_light: Target = .{};
var rt_scene: Target = .{};
var rt_post: Target = .{};
var rt_glow: [4]Target = .{ .{}, .{}, .{}, .{} };
var rt_glow_tmp: [4]Target = .{ .{}, .{}, .{}, .{} };
var rt_shot: Target = .{};

const Pipes = struct {
    sprite_off: [2]sg.Pipeline = .{ .{}, .{} },
    sprite_mrt: [2]sg.Pipeline = .{ .{}, .{} },
    sprite_swap: [2]sg.Pipeline = .{ .{}, .{} },
    composite: sg.Pipeline = .{},
    light: sg.Pipeline = .{},
    fog: sg.Pipeline = .{},
    post: sg.Pipeline = .{},
    bloom_down: sg.Pipeline = .{},
    bloom_blur: sg.Pipeline = .{},
    bloom_final: sg.Pipeline = .{},
    /// Same final image into an RGBA8 target (screenshots).
    bloom_final_off: sg.Pipeline = .{},
};
var pipes: Pipes = .{};

const alpha_blend = sg.BlendState{
    .enabled = true,
    .src_factor_rgb = .SRC_ALPHA,
    .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
    .src_factor_alpha = .ONE,
    .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
};
const add_blend = sg.BlendState{
    .enabled = true,
    .src_factor_rgb = .SRC_ALPHA,
    .dst_factor_rgb = .ONE,
    .src_factor_alpha = .ZERO,
    .dst_factor_alpha = .ONE,
};
const premul_blend = sg.BlendState{
    .enabled = true,
    .src_factor_rgb = .ONE,
    .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
    .src_factor_alpha = .ONE,
    .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
};
const one_one = sg.BlendState{
    .enabled = true,
    .src_factor_rgb = .ONE,
    .dst_factor_rgb = .ONE,
    .src_factor_alpha = .ONE,
    .dst_factor_alpha = .ONE,
};

fn spriteLayout(with_all: bool) sg.VertexLayoutState {
    var l = sg.VertexLayoutState{};
    l.buffers[0].stride = @sizeOf(Vertex);
    l.attrs[0] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "x") };
    l.attrs[1] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "u") };
    if (with_all) {
        l.attrs[2] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "r") };
        l.attrs[3] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "mode") };
    }
    return l;
}

const RGBA8: sg.PixelFormat = .RGBA8;
const LIGHT_FMT: sg.PixelFormat = .RGBA16F;

fn makePipes() void {
    const be = sg.queryBackend();
    const sh_sprite = sg.makeShader(shd_sprite.spriteShaderDesc(be));
    const sh_sprite_mrt = sg.makeShader(shd_sprite.spriteMrtShaderDesc(be));
    for ([_]sg.BlendState{ alpha_blend, add_blend }, 0..) |bl, i| {
        var d = sg.PipelineDesc{ .shader = sh_sprite, .layout = spriteLayout(true), .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = RGBA8, .blend = bl };
        pipes.sprite_off[i] = sg.makePipeline(d);

        var dm = sg.PipelineDesc{ .shader = sh_sprite_mrt, .layout = spriteLayout(true), .color_count = 2, .sample_count = 1 };
        dm.depth.pixel_format = .NONE;
        dm.colors[0] = .{ .pixel_format = LIGHT_FMT, .blend = bl };
        dm.colors[1] = .{ .pixel_format = RGBA8, .blend = if (i == 0) alpha_blend else add_blend };
        pipes.sprite_mrt[i] = sg.makePipeline(dm);

        var ds = sg.PipelineDesc{ .shader = sh_sprite, .layout = spriteLayout(true), .color_count = 1 };
        ds.colors[0] = .{ .blend = bl };
        pipes.sprite_swap[i] = sg.makePipeline(ds);
    }
    {
        var d = sg.PipelineDesc{ .shader = sg.makeShader(shd_composite.compositeShaderDesc(be)), .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = RGBA8, .blend = premul_blend };
        pipes.composite = sg.makePipeline(d);
    }
    {
        var l = sg.VertexLayoutState{};
        l.buffers[0].stride = @sizeOf(Vertex);
        l.attrs[0] = .{ .format = .FLOAT2, .offset = 0 };
        var d = sg.PipelineDesc{ .shader = sg.makeShader(shd_light.lightShaderDesc(be)), .layout = l, .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = LIGHT_FMT, .blend = one_one };
        pipes.light = sg.makePipeline(d);
    }
    {
        var d = sg.PipelineDesc{ .shader = sg.makeShader(shd_fog.fogShaderDesc(be)), .layout = spriteLayout(false), .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = RGBA8, .blend = alpha_blend };
        pipes.fog = sg.makePipeline(d);
    }
    {
        var d = sg.PipelineDesc{ .shader = sg.makeShader(shd_post.postShaderDesc(be)), .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = RGBA8 };
        pipes.post = sg.makePipeline(d);
    }
    {
        var d = sg.PipelineDesc{ .shader = sg.makeShader(shd_bloom.bloomDownShaderDesc(be)), .color_count = 1, .sample_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0] = .{ .pixel_format = LIGHT_FMT };
        pipes.bloom_down = sg.makePipeline(d);
        d.shader = sg.makeShader(shd_bloom.bloomBlurShaderDesc(be));
        pipes.bloom_blur = sg.makePipeline(d);
        var f = sg.PipelineDesc{ .shader = sg.makeShader(shd_bloom.bloomFinalShaderDesc(be)), .color_count = 1 };
        f.colors[0] = .{};
        pipes.bloom_final = sg.makePipeline(f);
        var fo = sg.PipelineDesc{ .shader = sg.makeShader(shd_bloom.bloomFinalShaderDesc(be)), .color_count = 1, .sample_count = 1 };
        fo.depth.pixel_format = .NONE;
        fo.colors[0] = .{ .pixel_format = RGBA8 };
        pipes.bloom_final_off = sg.makePipeline(fo);
    }
}

// ----------------------------------------------------------------------------- frame state

pub var headless = false;

/// Logical canvas size (Godot "canvas_items" stretch with "expand" aspect on a 1280x720 base).
pub var view_w: f32 = 1280;
pub var view_h: f32 = 720;
var fb_w: i32 = 1280;
var fb_h: i32 = 720;

pub var bg: Canvas = .{};
pub var world: Canvas = .{};
pub var fg: Canvas = .{};
pub var hud: Canvas = .{};

pub const Light = struct {
    pos: Vec2,
    color: Color,
    energy: f32,
    radius: f32,
    shadow: f32 = 0,
};
pub var lights: std.ArrayList(Light) = .empty;
pub var occluders: std.ArrayList(Rect) = .empty;

pub const Fog = struct {
    color: Color,
    depth: f32,
    speed: f32,
    alpha: f32,
};
/// Fog bands are interleaved with bg plates: `after_bg_seq` is the bg command count when queued.
const FogDraw = struct { fog: Fog, at_cmd: u32 };
var fogs: std.ArrayList(FogDraw) = .empty;

pub var canvas_modulate: Color = .white;
/// The world view, set with `setView` (normally by `camera.viewForRender`).
pub var camera_center: Vec2 = .{};
pub var camera_zoom: f32 = 1;
pub var post_params: struct {
    vignette: f32 = 0.5,
    grain: f32 = 0.03,
    danger: f32 = 0,
    darkness: f32 = 0.2,
    hero_uv: Vec2 = v2(0.5, 0.6),
    fringe: f32 = 0.0018,
} = .{};
pub var glow_intensity: f32 = 0.75;
pub var time: f32 = 0;

pub fn init() void {
    if (headless) return;
    sg.setup(.{ .environment = sglue.environment(), .logger = .{ .func = sokol.log.func }, .uniform_buffer_size = 4 * 1024 * 1024, .view_pool_size = 2048, .image_pool_size = 1024 });
    const white = [4]u8{ 255, 255, 255, 255 };
    white_tex = textureFromPixels(1, 1, &white, .RGBA8);
    smp_clamp = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    smp_repeat = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT });
    vbuf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_verts * @sizeOf(Vertex) });
    makePipes();
    is_metal = switch (sg.queryBackend()) {
        .METAL_MACOS, .METAL_IOS, .METAL_SIMULATOR => true,
        else => false,
    };
    if (prof.enabled) {
        sg.enableStats();
        prof.overlayInit();
    }
}

var is_metal = false;
var last_gpu_seq: u64 = 0;

extern fn gpu_timer_begin(queue: ?*const anyopaque) void;
extern fn gpu_timer_end() void;
extern fn gpu_timer_after(queue: ?*const anyopaque) void;
extern fn gpu_timer_poll() u64;
extern fn gpu_read_texture_rgba8(queue: ?*const anyopaque, tex: ?*const anyopaque, w: c_int, h: c_int, out: [*]u8) c_int;

fn gpuTiming() bool {
    return prof.enabled and is_metal;
}

/// Start of a rendered frame, before any sokol call. Pairs with the commit in `endFrame`.
pub fn gpuTimerBegin() void {
    if (!headless and gpuTiming()) gpu_timer_begin(sg.mtlCommandQueue());
}

pub fn fbSize() [2]i32 {
    return .{ fb_w, fb_h };
}

pub fn backendName() []const u8 {
    if (headless) return "headless";
    return @tagName(sg.queryBackend());
}

// ----------------------------------------------------------------------------- screenshots

const shot_slots = 4;
var shot_paths: [shot_slots][512]u8 = undefined;
var shot_lens: [shot_slots]u16 = @splat(0);
var shot_head: usize = 0;
var shot_count: usize = 0;

/// Saves the final image of the next rendered frame, HUD included and profiler overlay excluded,
/// at framebuffer resolution, as a PNG at `path`. Up to four requests queue; one is served per frame.
/// Works on Metal (offscreen copy and blit readback) and on the GL build (glReadPixels).
pub fn requestScreenshot(path: []const u8) void {
    if (headless) return;
    if (path.len == 0 or path.len >= shot_paths[0].len) {
        std.debug.print("gfx: screenshot path is empty or too long\n", .{});
        return;
    }
    if (shot_count == shot_slots) {
        std.debug.print("gfx: screenshot queue full, dropping {s}\n", .{path});
        return;
    }
    const slot = (shot_head + shot_count) % shot_slots;
    @memcpy(shot_paths[slot][0..path.len], path);
    shot_lens[slot] = @intCast(path.len);
    shot_count += 1;
}

fn shotPeek() ?[]const u8 {
    if (shot_count == 0) return null;
    return shot_paths[shot_head][0..shot_lens[shot_head]];
}

fn shotPop() void {
    shot_head = (shot_head + 1) % shot_slots;
    shot_count -= 1;
}

fn writePng(path: []const u8, px: []u8, w: i32, h: i32, flip: bool) void {
    var i: usize = 3;
    while (i < px.len) : (i += 4) px[i] = 255;
    var pb: [600]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&pb, "{s}", .{path}, 0) catch return;
    fileio.makeParentDirs(path);
    c.stbi_flip_vertically_on_write(@intFromBool(flip));
    if (c.stbi_write_png(z.ptr, w, h, 4, px.ptr, w * 4) == 0) std.debug.print("gfx: cannot write {s}\n", .{path});
}

/// GL is the default backend on Linux and opt-in elsewhere (-Dgl=true); glReadPixels is only
/// linked in those builds.
const gl_capture = build_options.gl or @import("builtin").os.tag == .linux;

extern "c" fn glReadPixels(x: c_int, y: c_int, w: c_int, h: c_int, format: c_uint, typ: c_uint, data: ?*anyopaque) void;

/// GL: read the default framebuffer inside the final pass.
fn captureGl(path: []const u8) void {
    if (!gl_capture) return;
    const n: usize = @intCast(fb_w * fb_h * 4);
    const px = alloc.alloc(u8, n) catch return;
    defer alloc.free(px);
    glReadPixels(0, 0, fb_w, fb_h, 0x1908, 0x1401, px.ptr); // GL_RGBA, GL_UNSIGNED_BYTE
    writePng(path, px, fb_w, fb_h, true);
}

/// Metal: read the offscreen copy back after the frame was submitted.
fn readbackMetal(path: []const u8) void {
    const info = sg.mtlQueryImageInfo(rt_shot.img);
    const tex = info.tex[@intCast(info.active_slot)];
    const n: usize = @intCast(rt_shot.w * rt_shot.h * 4);
    const px = alloc.alloc(u8, n) catch return;
    defer alloc.free(px);
    if (gpu_read_texture_rgba8(sg.mtlCommandQueue(), tex, rt_shot.w, rt_shot.h, px.ptr) != 1) {
        std.debug.print("gfx: screenshot readback failed\n", .{});
        return;
    }
    writePng(path, px, rt_shot.w, rt_shot.h, false);
}

/// Call at the start of a rendered frame: resizes targets and clears all canvases.
pub fn beginFrame() void {
    if (!headless) {
        fb_w = sapp.width();
        fb_h = sapp.height();
    }
    const scale = @min(@as(f32, @floatFromInt(fb_w)) / 1280.0, @as(f32, @floatFromInt(fb_h)) / 720.0);
    view_w = @as(f32, @floatFromInt(fb_w)) / scale;
    view_h = @as(f32, @floatFromInt(fb_h)) / scale;
    bg.reset();
    world.reset();
    fg.reset();
    hud.reset();
    lights.clearRetainingCapacity();
    occluders.clearRetainingCapacity();
    fogs.clearRetainingCapacity();
}

/// Sets the world view: `center` is the world point at the middle of the screen, `zoom` scales the
/// world canvas (2 shows half as much, twice as large). The background, foreground and HUD canvases
/// are in screen space and ignore it; a game that wants them to follow the camera reads `camera_center`.
pub fn setView(center: Vec2, zoom: f32) void {
    camera_center = center;
    camera_zoom = zoom;
}

pub fn addFog(f: Fog) void {
    fogs.append(alloc, .{ .fog = f, .at_cmd = @intCast(bg.cmds.items.len) }) catch @panic("oom");
}

// ----------------------------------------------------------------------------- frame execution

const Batch = struct { pipe_idx: u1, view: sg.View, repeat: bool, first: u32, count: u32, src_cmd: u32 };

var frame_verts: std.ArrayList(Vertex) = .empty;

fn flatten(cv: *Canvas, out: *std.ArrayList(Batch)) void {
    std.sort.insertion(Cmd, cv.cmds.items, {}, Canvas.lessThan);
    for (cv.cmds.items, 0..) |cmd, ci| {
        if (cmd.count == 0) continue;
        const first: u32 = @intCast(frame_verts.items.len);
        frame_verts.appendSlice(alloc, cv.verts.items[cmd.first .. cmd.first + cmd.count]) catch @panic("oom");
        const bidx = @intFromEnum(cmd.blend);
        if (out.items.len > 0) {
            const last = &out.items[out.items.len - 1];
            if (last.pipe_idx == bidx and last.view.id == cmd.view.id and last.repeat == cmd.repeat and last.first + last.count == first and cmd.seq != std.math.maxInt(u32)) {
                last.count += cmd.count;
                continue;
            }
        }
        out.append(alloc, .{ .pipe_idx = bidx, .view = cmd.view, .repeat = cmd.repeat, .first = first, .count = cmd.count, .src_cmd = @intCast(ci) }) catch @panic("oom");
    }
}

fn canvasXform() [4]f32 {
    return .{ 2.0 / view_w, -2.0 / view_h, -1.0, 1.0 };
}

fn drawBatches(batches: []const Batch, pipes_for: [2]sg.Pipeline, xf: [4]f32) void {
    var cur: i32 = -1;
    for (batches) |b| {
        if (cur != b.pipe_idx) {
            sg.applyPipeline(pipes_for[b.pipe_idx]);
            sg.applyUniforms(shd_sprite.UB_vs_params, sg.asRange(&shd_sprite.VsParams{ .xform = xf }));
            cur = b.pipe_idx;
        }
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = vbuf;
        bind.views[shd_sprite.VIEW_tex] = b.view;
        bind.samplers[shd_sprite.SMP_smp] = if (b.repeat) smp_repeat else smp_clamp;
        sg.applyBindings(bind);
        sg.draw(b.first, b.count, 1);
    }
}

fn offscreenPass(t: *Target, clear: ?Color) void {
    var pa = sg.PassAction{};
    if (clear) |cc| {
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = cc.r, .g = cc.g, .b = cc.b, .a = cc.a } };
    } else {
        pa.colors[0] = .{ .load_action = .LOAD };
    }
    var att = sg.Attachments{};
    att.colors[0] = t.att;
    sg.beginPass(.{ .action = pa, .attachments = att });
}

fn flipUniform() [4]f32 {
    return .{ if (sg.queryFeatures().origin_top_left) 0 else 1, 0, 0, 0 };
}

pub fn endFrame() void {
    if (headless) return;
    const pw = fb_w;
    const ph = fb_h;
    // Half float: the hero's brightness lift exceeds 1.0 before the canvas tint brings it back.
    rt_albedo.make(pw, ph, LIGHT_FMT);
    rt_lit.make(pw, ph, RGBA8);
    rt_light.make(pw, ph, LIGHT_FMT);
    rt_scene.make(pw, ph, RGBA8);
    rt_post.make(pw, ph, RGBA8);
    {
        var w = pw;
        var h = ph;
        for (0..4) |i| {
            w = @max(1, @divTrunc(w, 2));
            h = @max(1, @divTrunc(h, 2));
            rt_glow[i].make(w, h, LIGHT_FMT);
            rt_glow_tmp[i].make(w, h, LIGHT_FMT);
        }
    }

    // Pack every canvas into one vertex stream.
    const zpack = prof.zone("gfx.pack");
    frame_verts.clearRetainingCapacity();
    var b_bg: std.ArrayList(Batch) = .empty;
    var b_world: std.ArrayList(Batch) = .empty;
    var b_fg: std.ArrayList(Batch) = .empty;
    var b_hud: std.ArrayList(Batch) = .empty;
    defer {
        b_bg.deinit(alloc);
        b_world.deinit(alloc);
        b_fg.deinit(alloc);
        b_hud.deinit(alloc);
    }
    // bg commands are never re-sorted (all z 0) so fog insertion points stay valid.
    flatten(&bg, &b_bg);
    flatten(&world, &b_world);
    flatten(&fg, &b_fg);
    flatten(&hud, &b_hud);
    const light_first: u32 = @intCast(frame_verts.items.len);
    for (lights.items) |l| {
        const r = l.radius;
        const p = [6]Vec2{ l.pos.add(v2(-r, -r)), l.pos.add(v2(r, -r)), l.pos.add(v2(r, r)), l.pos.add(v2(-r, -r)), l.pos.add(v2(r, r)), l.pos.add(v2(-r, r)) };
        for (p) |q| frame_verts.append(alloc, .{ .x = q.x, .y = q.y, .u = 0, .v = 0, .r = 0, .g = 0, .b = 0, .a = 0 }) catch @panic("oom");
    }
    const fog_first: u32 = @intCast(frame_verts.items.len);
    {
        const e = v2(view_w, view_h);
        const p = [6]Vec2{ .{}, v2(e.x, 0), e, .{}, e, v2(0, e.y) };
        const uv = [6]Vec2{ .{}, v2(1, 0), v2(1, 1), .{}, v2(1, 1), v2(0, 1) };
        for (p, uv) |q, t| frame_verts.append(alloc, .{ .x = q.x, .y = q.y, .u = t.x, .v = t.y, .r = 1, .g = 1, .b = 1, .a = 1 }) catch @panic("oom");
    }
    if (frame_verts.items.len > max_verts) {
        std.debug.print("gfx: vertex overflow ({d})\n", .{frame_verts.items.len});
        frame_verts.shrinkRetainingCapacity(max_verts);
    }
    sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = frame_verts.items.ptr, .size = frame_verts.items.len * @sizeOf(Vertex) } }, .dst = .{ .buffer = vbuf }, .size = frame_verts.items.len * @sizeOf(Vertex) });
    zpack.end();

    const xf_screen = canvasXform();
    // World coordinates -> NDC with the camera centred.
    const z = camera_zoom;
    const xf_world = [4]f32{ 2.0 * z / view_w, -2.0 * z / view_h, (-camera_center.x * z + view_w * 0.5) * 2.0 / view_w - 1.0, 1.0 - (-camera_center.y * z + view_h * 0.5) * 2.0 / view_h };

    // 1. background layer (sky, plates, fog) into the scene target.
    const zbg = prof.zone("gfx.bg");
    offscreenPass(&rt_scene, Color.black);
    {
        var fi: usize = 0;
        var start: usize = 0;
        for (b_bg.items, 0..) |b, i| {
            while (fi < fogs.items.len and fogs.items[fi].at_cmd <= b.src_cmd) : (fi += 1) {
                drawBatches(b_bg.items[start..i], pipes.sprite_off, xf_screen);
                start = i;
                drawFog(fogs.items[fi].fog, fog_first, xf_screen);
            }
        }
        drawBatches(b_bg.items[start..], pipes.sprite_off, xf_screen);
        while (fi < fogs.items.len) : (fi += 1) drawFog(fogs.items[fi].fog, fog_first, xf_screen);
    }
    sg.endPass();
    zbg.end();

    // 2. world albedo + lit mask.
    const zworld = prof.zone("gfx.world");
    {
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
        pa.colors[1] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
        var att = sg.Attachments{};
        att.colors[0] = rt_albedo.att;
        att.colors[1] = rt_lit.att;
        sg.beginPass(.{ .action = pa, .attachments = att });
        drawBatches(b_world.items, pipes.sprite_mrt, xf_world);
        sg.endPass();
    }
    zworld.end();

    // 3. lights.
    const zlights = prof.zone("gfx.lights");
    offscreenPass(&rt_light, Color.transparent);
    if (lights.items.len > 0) {
        sg.applyPipeline(pipes.light);
        sg.applyUniforms(shd_light.UB_vs_params, sg.asRange(&shd_light.VsParams{ .xform = xf_world }));
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = vbuf;
        sg.applyBindings(bind);
        var fsp: shd_light.FsParams = std.mem.zeroes(shd_light.FsParams);
        const n = @min(occluders.items.len, 48);
        for (occluders.items[0..n], 0..) |o, i| fsp.occ[i] = .{ o.pos.x, o.pos.y, o.end().x, o.end().y };
        fsp.count = .{ @floatFromInt(n), 0, 0, 0 };
        for (lights.items, 0..) |l, i| {
            const sx = l.pos.x - camera_center.x;
            const sy = l.pos.y - camera_center.y;
            if (@abs(sx) - l.radius > view_w * 0.5 / z or @abs(sy) - l.radius > view_h * 0.5 / z) continue;
            fsp.light = .{ l.pos.x, l.pos.y, l.radius, l.shadow };
            fsp.color = .{ l.color.r * l.energy, l.color.g * l.energy, l.color.b * l.energy, 1 };
            sg.applyUniforms(shd_light.UB_fs_params, sg.asRange(&fsp));
            sg.draw(light_first + @as(u32, @intCast(i)) * 6, 6, 1);
        }
    }
    sg.endPass();

    zlights.end();

    // 4. composite world onto the scene, then the foreground layer.
    const zcomp = prof.zone("gfx.composite");
    offscreenPass(&rt_scene, null);
    sg.applyPipeline(pipes.composite);
    sg.applyUniforms(shd_composite.UB_vs_params, sg.asRange(&shd_composite.VsParams{ .flip = flipUniform() }));
    sg.applyUniforms(shd_composite.UB_fs_params, sg.asRange(&shd_composite.FsParams{ .modulate = .{ canvas_modulate.r, canvas_modulate.g, canvas_modulate.b, 1 } }));
    {
        var bind = sg.Bindings{};
        bind.views[shd_composite.VIEW_albedo_tex] = rt_albedo.tex;
        bind.views[shd_composite.VIEW_lit_tex] = rt_lit.tex;
        bind.views[shd_composite.VIEW_light_tex] = rt_light.tex;
        bind.samplers[shd_composite.SMP_smp] = smp_clamp;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
    }
    drawBatches(b_fg.items, pipes.sprite_off, xf_screen);
    sg.endPass();
    zcomp.end();

    // 5. post grade.
    const zpost = prof.zone("gfx.post");
    offscreenPass(&rt_post, null);
    sg.applyPipeline(pipes.post);
    sg.applyUniforms(shd_post.UB_vs_params, sg.asRange(&shd_post.VsParams{ .flip = flipUniform() }));
    {
        const pp = post_params;
        sg.applyUniforms(shd_post.UB_fs_params, sg.asRange(&shd_post.FsParams{
            .a = .{ pp.vignette, pp.grain, pp.danger, pp.darkness },
            .b = .{ pp.hero_uv.x, pp.hero_uv.y, pp.fringe, time },
            .flipv = flipUniform(),
        }));
        var bind = sg.Bindings{};
        bind.views[shd_post.VIEW_screen] = rt_scene.tex;
        bind.samplers[shd_post.SMP_smp] = smp_clamp;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
    }
    sg.endPass();

    zpost.end();

    // 6. glow chain.
    const zglow = prof.zone("gfx.glow");
    var src = rt_post.tex;
    var sw: f32 = @floatFromInt(pw);
    var sh: f32 = @floatFromInt(ph);
    for (0..4) |i| {
        offscreenPass(&rt_glow[i], null);
        sg.applyPipeline(pipes.bloom_down);
        sg.applyUniforms(shd_bloom.UB_vs_params, sg.asRange(&shd_bloom.VsParams{ .flip = flipUniform() }));
        sg.applyUniforms(shd_bloom.UB_down_params, sg.asRange(&shd_bloom.DownParams{ .texel_mode = .{ 0.5 / sw, 0.5 / sh, if (i == 0) 1 else 0, 0 } }));
        bindOne(shd_bloom.VIEW_src, src);
        sg.draw(0, 3, 1);
        sg.endPass();
        const gw: f32 = @floatFromInt(rt_glow[i].w);
        const gh: f32 = @floatFromInt(rt_glow[i].h);
        blurPass(&rt_glow_tmp[i], rt_glow[i].tex, .{ 1.0 / gw, 0, 0, 0 });
        blurPass(&rt_glow[i], rt_glow_tmp[i].tex, .{ 0, 1.0 / gh, 0, 0 });
        src = rt_glow[i].tex;
        sw = gw;
        sh = gh;
    }

    zglow.end();

    // 7. final image + HUD on the swapchain; with a screenshot pending, once more into an RGBA8 target.
    const zfinal = prof.zone("gfx.final");
    const shot = shotPeek();
    const metal_shot = shot != null and is_metal;
    if (metal_shot) {
        rt_shot.make(pw, ph, RGBA8);
        offscreenPass(&rt_shot, Color.black);
        drawFinalImage(pipes.bloom_final_off);
        drawBatches(b_hud.items, pipes.sprite_off, xf_screen);
        sg.endPass();
    }
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
    sg.beginPass(.{ .action = pa, .swapchain = sglue.swapchain() });
    drawFinalImage(pipes.bloom_final);
    drawBatches(b_hud.items, pipes.sprite_swap, xf_screen);
    if (shot != null and !is_metal) {
        if (gl_capture and sg.queryBackend() == .GLCORE) captureGl(shot.?) else std.debug.print("gfx: screenshots are not supported on {s}\n", .{@tagName(sg.queryBackend())});
    }
    prof.drawOverlay(fb_w, fb_h);
    sg.endPass();
    if (prof.enabled) {
        const st = sg.queryStats().cur_frame;
        prof.counter("gpu.passes", st.num_passes);
        prof.counter("gpu.draws", st.num_draw);
        prof.counter("gpu.apply_pipeline", st.num_apply_pipeline);
        prof.counter("gpu.apply_bindings", st.num_apply_bindings);
        prof.counter("gpu.uniform_kb", st.size_apply_uniforms / 1024);
        prof.counter("gpu.buffer_writes", st.num_write_buffer_transient);
        prof.counter("gfx.vertices", frame_verts.items.len);
    }
    const queue = if (gpuTiming()) sg.mtlCommandQueue() else null;
    if (gpuTiming()) gpu_timer_end();
    sg.commit();
    if (gpuTiming()) {
        gpu_timer_after(queue);
        const v = gpu_timer_poll();
        if (v != 0 and (v >> 40) != last_gpu_seq) {
            last_gpu_seq = v >> 40;
            prof.gpuSample(v & ((1 << 40) - 1));
        }
    }
    zfinal.end();
    if (shot) |path| {
        // Its own zone: the blocking readback and PNG encode would otherwise skew gfx.final.
        const zshot = prof.zone("gfx.screenshot");
        if (metal_shot) readbackMetal(path);
        shotPop();
        zshot.end();
    }
}

fn drawFinalImage(pipe: sg.Pipeline) void {
    sg.applyPipeline(pipe);
    sg.applyUniforms(shd_bloom.UB_vs_params, sg.asRange(&shd_bloom.VsParams{ .flip = flipUniform() }));
    sg.applyUniforms(shd_bloom.UB_final_params, sg.asRange(&shd_bloom.FinalParams{ .glow = .{ glow_intensity * 0.5, 0, 0, 0 } }));
    var bind = sg.Bindings{};
    bind.views[shd_bloom.VIEW_base_tex] = rt_post.tex;
    bind.views[shd_bloom.VIEW_g1] = rt_glow[0].tex;
    bind.views[shd_bloom.VIEW_g2] = rt_glow[1].tex;
    bind.views[shd_bloom.VIEW_g3] = rt_glow[2].tex;
    bind.views[shd_bloom.VIEW_g4] = rt_glow[3].tex;
    bind.samplers[shd_bloom.SMP_smp] = smp_clamp;
    sg.applyBindings(bind);
    sg.draw(0, 3, 1);
}

fn bindOne(slot: usize, view: sg.View) void {
    var bind = sg.Bindings{};
    bind.views[slot] = view;
    bind.samplers[0] = smp_clamp;
    sg.applyBindings(bind);
}

fn blurPass(dst: *Target, src: sg.View, dir: [4]f32) void {
    offscreenPass(dst, null);
    sg.applyPipeline(pipes.bloom_blur);
    sg.applyUniforms(shd_bloom.UB_vs_params, sg.asRange(&shd_bloom.VsParams{ .flip = flipUniform() }));
    sg.applyUniforms(shd_bloom.UB_blur_params, sg.asRange(&shd_bloom.BlurParams{ .dir = dir }));
    bindOne(shd_bloom.VIEW_src, src);
    sg.draw(0, 3, 1);
    sg.endPass();
}

fn drawFog(f: Fog, first: u32, xf: [4]f32) void {
    if (f.alpha <= 0.01) return;
    sg.applyPipeline(pipes.fog);
    sg.applyUniforms(shd_fog.UB_vs_params, sg.asRange(&shd_fog.VsParams{ .xform = xf }));
    sg.applyUniforms(shd_fog.UB_fs_params, sg.asRange(&shd_fog.FsParams{
        .color = .{ f.color.r, f.color.g, f.color.b, f.color.a },
        .cam_depth = .{ camera_center.x, camera_center.y, f.depth, f.speed },
        .misc = .{ time, 1.0, f.alpha, 0 },
    }));
    var bind = sg.Bindings{};
    bind.vertex_buffers[0] = vbuf;
    sg.applyBindings(bind);
    sg.draw(first, 6, 1);
}

/// Logical -> framebuffer pixel scale, for code that needs device pixels (screenshots).
pub fn pixelScale() f32 {
    return @as(f32, @floatFromInt(fb_h)) / view_h;
}

pub fn setHeadlessSize(w: i32, h: i32) void {
    fb_w = w;
    fb_h = h;
}
