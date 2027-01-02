//! 2D renderer on sokol_gfx.
//!
//! A frame is recorded first and drawn second. Each layer is a `Canvas` that collects
//! triangles with a z index; at the end of the frame every canvas is sorted by z (stable,
//! so equal z keeps submission order), packed into one transient
//! vertex buffer and drawn by the passes of the render graph (`rendergraph/`, a `.zon` file the
//! game gives to `app.Config.render_graph`). The graph names the layers, the render targets and
//! the passes; this file records, compiles it to GPU objects and runs it.
//!
//!     const world = ctx.gfx.layer("world");          // a Canvas, from the graph's layer list
//!     world.rect(.{ ... }, Color.white);
//!     const vignette = try ctx.gfx.uniform("post.vignette"); // "<pass name>.<field>", looked up once
//!     try ctx.gfx.setUniform(vignette, 0.5);
const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const sapp = sokol.app;
const sglue = sokol.glue;
const Assets = @import("Assets.zig");
const build_options = @import("build_options");
const c = @import("cdeps");
const fileio = @import("fileio.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const prof = @import("profiler.zig");
const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;

const debug = @import("debug.zig");
const debug_pass = @import("debug_pass.zig");
const ecs = @import("ecs/ecs.zig");
const lights2d = @import("lights2d.zig");
const particle_sim = @import("particles/sim.zig");
const particles2d = @import("particles2d.zig");
const profile = @import("profile.zig");
const rg = @import("rendergraph/rendergraph.zig");
const shd_debugview = @import("shd_debugview");
const shd_light = @import("shd_light");
const shd_light2d = @import("shd_light2d");
const shd_sprite = @import("shd_sprite");
const Render3d = if (profile.has3d) @import("render3d/render.zig").Render3d else @import("no3d.zig").Render3d;
const fsr2 = if (profile.has3d) @import("render3d/fsr2.zig") else @import("no3d.zig").fsr2;
const shd_resample = if (profile.has3d) @import("shd_resample") else struct {};
const shd_smaa = if (profile.has_smaa) @import("shd_smaa") else struct {};
const smaa = if (profile.has_smaa) @import("smaa.zig") else @import("no3d.zig").smaa;
pub const View3D = if (profile.has3d) @import("camera3d.zig").View3D else struct {};
const fxm = rg.effects;
const pl = rg.plan;
/// Shader hot reload exists only in editor builds; elsewhere these are empty.
const editor_build = build_options.editor;
const shdc = if (editor_build) @import("material/shdc.zig") else struct {
    pub const Dyn = struct { name: []const u8 = "", shader: sg.Shader = .{} };
};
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
    /// The mean colour of the pixels of an image file's texture (`Assets.materialTexture`), linear for an sRGB one;
    /// white for a texture made another way.
    average: [3]f32 = .{ 1, 1, 1 },

    pub fn size(t: *const Texture) Vec2 {
        return v2(t.w, t.h);
    }
};

/// How a draw meets what the target holds. `replace` overwrites it, alpha included: the canvases that
/// store data (the specular target of the soft lights) use it.
pub const Blend = enum(u2) { alpha, add, replace };

pub const Fog = struct {
    color: Color,
    depth: f32,
    speed: f32,
    alpha: f32,
};

/// 2x3 affine transform (column vectors a,b and origin).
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

/// Texture wrap mode of a draw: which axes repeat. A strip that tiles along one axis must clamp
/// the other, or bilinear sampling at its edge wraps to the opposite row/column of the texture.
/// `clamp_nearest` clamps and reads the nearest texel, so a sub-rectangle of a sheet never mixes in a neighbour.
pub const Wrap = enum(u3) { clamp, repeat_xy, repeat_x, repeat_y, clamp_nearest };

const Cmd = struct {
    z: i32,
    seq: u32,
    view: sg.View,
    repeat: Wrap,
    blend: Blend,
    /// First vertex; for an inline effect, the index of its parameters in `Canvas.fx_params`.
    first: u32,
    count: u32,
    /// 0 for triangles, else 1 + index of the inline effect in the registry.
    effect: u8 = 0,
    /// Drawn for the editor's Scene view only (`Canvas.context`).
    context: bool = false,
    /// An indexed mesh draw: `first` and `count` are a range of `Canvas.indices`, whose vertices are
    /// `Canvas.verts[vfirst .. vfirst + vcount]`.
    indexed: bool = false,
    vfirst: u32 = 0,
    vcount: u32 = 0,
    /// The draws of this command: `Canvas.items[item_first .. item_first + item_count]`. Together
    /// they cover its vertices (and indices), in order.
    item_first: u32 = 0,
    item_count: u32 = 0,
    /// A draw made by code outside the canvas (`Canvas.custom`): `first` is its index in `Canvas.customs`.
    custom: bool = false,
};

/// One draw call of a canvas (a quad, a mesh, a polygon, a glyph): its bounds in canvas space and
/// where its vertices sit in the canvas. The renderer tests the bounds against the view of each
/// output that draws the canvas and leaves out what misses it (see `culling`).
const Item = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    /// Vertices of the draw: `Canvas.verts[vfirst .. vfirst + vcount]`.
    vfirst: u32,
    vcount: u32,
    /// Indexed draws: `Canvas.indices[ifirst .. ifirst + icount]`.
    ifirst: u32 = 0,
    icount: u32 = 0,
    /// Where `pack` put its vertices and indices in the frame's streams, or `unpacked`.
    fv: u32 = unpacked,
    fi: u32 = 0,
};
const unpacked = std.math.maxInt(u32);

/// A rectangle in canvas space: the part of a canvas one output shows.
const ViewRect = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,

    const all = ViewRect{ .x0 = -std.math.inf(f32), .y0 = -std.math.inf(f32), .x1 = std.math.inf(f32), .y1 = std.math.inf(f32) };

    fn sees(r: ViewRect, it: Item) bool {
        return !(it.x1 < r.x0 or it.x0 > r.x1 or it.y1 < r.y0 or it.y0 > r.y1);
    }
    fn eql(a: ViewRect, b: ViewRect) bool {
        return a.x0 == b.x0 and a.y0 == b.y0 and a.x1 == b.x1 and a.y1 == b.y1;
    }
};

/// What a custom draw has to match: the colour attachments of the pass it is drawn in.
pub const CustomTarget = struct {
    /// 1, or 2 when the pass also writes the light mask of lit sprites (`fmt[1]`).
    n: u8 = 1,
    fmt: [2]sg.PixelFormat = .{ .DEFAULT, .DEFAULT },
    /// The window's own pass: formats and samples are the swapchain's.
    swapchain: bool = false,
    samples: u8 = 1,
};

/// What a custom draw gets when the pass reaches it.
pub const CustomEnv = struct {
    gfx: *Gfx,
    assets: *Assets,
    target: CustomTarget,
    /// Canvas coordinates to clip space, as the sprites use it: `x * xform[0] + xform[2]`, `y * xform[1] + xform[3]`.
    xform: [4]f32,
};

/// A draw of code that is not the canvas (`Canvas.custom`), put in the draw order of the canvas like a sprite: the
/// particles of `particles2d` are one. `data` points at its own state, which must stay where it is until the frame is drawn.
/// The canvas keeps the pointer and hands it back to `prepare` and `draw`.
pub const Custom = struct {
    data: *anyopaque,
    /// The rectangle it covers in the canvas, before the canvas transform. Like the bounds of any draw, it is kept
    /// for the views that see it and left out of the others (`culling`), and `prepare` runs either way.
    bounds: Rect,
    /// Called once per frame before any pass begins, for work that cannot run inside a pass (compute).
    prepare: ?*const fn (data: *anyopaque, gfx: *Gfx) void = null,
    /// Called inside the pass of the canvas, at its place in the draw order. It applies its uniforms with
    /// `env.gfx.uniforms.apply` and skips its draw when `env.gfx.uniforms.drawable()` is false.
    draw: *const fn (data: *anyopaque, env: *const CustomEnv) void,
};

/// One vertex of a mesh drawn with `Canvas.mesh`.
pub const MeshVertex = struct {
    pos: Vec2,
    uv: Vec2 = .{},
    color: Color = .white,
};

/// The matrix, row by row, that carries a normal map's x and y along with a canvas transform: the inverse
/// transpose of it, scaled to keep the length, so a sprite drawn big shows the slopes of its map and a turned or
/// mirrored one is lit from the right side.
fn normalTurn(xf: Xform) [4]f32 {
    const det = xf.ax * xf.by - xf.bx * xf.ay;
    const k = if (det != 0) @sqrt(@abs(det)) / det else 1;
    return .{ xf.by * k, -xf.ay * k, -xf.bx * k, xf.ax * k };
}

pub const Canvas = struct {
    verts: std.ArrayList(Vertex) = .empty,
    /// Triangle indices of the indexed (mesh) commands, into `verts`.
    indices: std.ArrayList(u32) = .empty,
    cmds: std.ArrayList(Cmd) = .empty,
    /// One entry for each draw call, in the order of the calls (see `Item`).
    items: std.ArrayList(Item) = .empty,
    /// Draws of this canvas that miss the view of an output are not drawn by it. Off: every draw is
    /// drawn by every output that shows the canvas. See also `Gfx.culling`.
    cull: bool = true,
    /// Extra canvas units around the view that still count as seen, for a game whose own effects
    /// spread what a draw shows beyond its bounds (a custom shader that smears or offsets).
    cull_margin: f32 = 0,
    /// Set by `pack`: some command of the canvas is for the editor's context preview.
    has_ctx: bool = false,
    /// The custom draws of the frame, in the order they were recorded.
    customs: std.ArrayList(Custom) = .empty,
    fx_params: std.ArrayList([8]f32) = .empty,
    xf: Xform = .{},
    z: i32 = 0,
    lit: bool = false,
    /// Which lights touch what is drawn while `lit` is set: bits 0 to 7 of `Light.light_mask`. 0 is
    /// every light. Soft lights (`lights2d`) read it; the classic lights pass lights everything.
    light_layers: u8 = 0,
    blend: Blend = .alpha,
    seq: u32 = 0,
    /// Multiplied into every colour (for whole groups).
    modulate: Color = .white,
    /// What is drawn while this is set belongs to the editor's context preview: only the Scene view
    /// of an editor shows it. The game's own view, and any frame without an editor, never see it.
    context: bool = false,
    /// Added to `z` of every command (the context preview sits behind the scene it surrounds).
    z_bias: i32 = 0,
    /// The view a draw without a texture samples. `Gfx.beginFrame` puts the white texture of the renderer here.
    white: sg.View = .{},
    /// Framebuffer pixels for each canvas unit, which `Gfx.beginFrame` puts here. Text softens its edges by it.
    pixel_scale: f32 = 1,
    specular_drawn: bool = false,
    specular_unmet: bool = false,

    pub fn deinit(cv: *Canvas) void {
        cv.verts.deinit(alloc);
        cv.indices.deinit(alloc);
        cv.cmds.deinit(alloc);
        cv.items.deinit(alloc);
        cv.customs.deinit(alloc);
        cv.fx_params.deinit(alloc);
    }

    pub fn reset(cv: *Canvas) void {
        cv.verts.clearRetainingCapacity();
        cv.indices.clearRetainingCapacity();
        cv.cmds.clearRetainingCapacity();
        cv.items.clearRetainingCapacity();
        cv.customs.clearRetainingCapacity();
        cv.fx_params.clearRetainingCapacity();
        cv.xf = .{};
        cv.z = 0;
        cv.seq = 0;
        cv.blend = .alpha;
        cv.modulate = .white;
        cv.context = false;
        cv.z_bias = 0;
        cv.specular_drawn = false;
        cv.specular_unmet = false;
    }

    fn begin(cv: *Canvas, tex: ?*const Texture, repeat: Wrap) void {
        const view = if (tex) |t| t.view else cv.white;
        const first: u32 = @intCast(cv.verts.items.len);
        if (cv.cmds.items.len > 0) {
            const last = &cv.cmds.items[cv.cmds.items.len - 1];
            if (last.effect == 0 and !last.custom and !last.indexed and last.z == cv.z + cv.z_bias and last.view.id == view.id and last.repeat == repeat and last.blend == cv.blend and last.first + last.count == first and last.context == cv.context) return;
        }
        cv.cmds.append(alloc, .{ .z = cv.z + cv.z_bias, .seq = cv.seq, .view = view, .repeat = repeat, .blend = cv.blend, .first = first, .count = 0, .context = cv.context, .item_first = @intCast(cv.items.items.len) }) catch @panic("oom");
        cv.seq += 1;
    }

    /// Closes the draw call whose vertices start at `v0` (and, for a mesh, whose indices start at
    /// `ix0`): records its bounds, from the vertices as they were emitted.
    fn endItem(cv: *Canvas, v0: usize, ix0: usize) void {
        const vs = cv.verts.items[v0..];
        if (vs.len == 0) return;
        var it = Item{ .x0 = vs[0].x, .y0 = vs[0].y, .x1 = vs[0].x, .y1 = vs[0].y, .vfirst = @intCast(v0), .vcount = @intCast(vs.len), .ifirst = @intCast(ix0), .icount = @intCast(cv.indices.items.len - ix0) };
        for (vs[1..]) |v| {
            it.x0 = @min(it.x0, v.x);
            it.y0 = @min(it.y0, v.y);
            it.x1 = @max(it.x1, v.x);
            it.y1 = @max(it.y1, v.y);
        }
        cv.items.append(alloc, it) catch @panic("oom");
        cv.cmds.items[cv.cmds.items.len - 1].item_count += 1;
    }

    /// Runs an inline effect (an `inline_quad` effect of the registry) over the whole canvas at this
    /// point of the draw order. `params` are the floats the effect reads with `draw` fields.
    pub fn effect(cv: *Canvas, id: u16, params: []const f32) void {
        var p: [8]f32 = @splat(0);
        @memcpy(p[0..@min(params.len, 8)], params[0..@min(params.len, 8)]);
        cv.fx_params.append(alloc, p) catch @panic("oom");
        cv.cmds.append(alloc, .{ .z = cv.z + cv.z_bias, .seq = cv.seq, .view = cv.white, .repeat = .clamp, .blend = .alpha, .first = @intCast(cv.fx_params.items.len - 1), .count = 0, .effect = @intCast(id + 1), .context = cv.context }) catch @panic("oom");
        cv.seq += 1;
    }

    /// A draw made by code outside the canvas, at this point of the draw order (`z` and the order of the calls, like a
    /// sprite). `c.bounds` is in the canvas's coordinates before `cv.xf`: it is kept as its box after it. The draw runs
    /// once for every output of the pass that shows this canvas, and skips itself when `CustomEnv.view` does not touch
    /// its bounds.
    pub fn custom(cv: *Canvas, draw: Custom) void {
        var d = draw;
        const corners = [4]Vec2{ cv.xf.apply(draw.bounds.pos), cv.xf.apply(v2(draw.bounds.pos.x + draw.bounds.size.x, draw.bounds.pos.y)), cv.xf.apply(v2(draw.bounds.pos.x, draw.bounds.pos.y + draw.bounds.size.y)), cv.xf.apply(draw.bounds.pos.add(draw.bounds.size)) };
        var lo = corners[0];
        var hi = corners[0];
        for (corners[1..]) |p| {
            lo = v2(@min(lo.x, p.x), @min(lo.y, p.y));
            hi = v2(@max(hi.x, p.x), @max(hi.y, p.y));
        }
        d.bounds = .{ .pos = lo, .size = hi.sub(lo) };
        cv.customs.append(alloc, d) catch @panic("oom");
        cv.cmds.append(alloc, .{ .z = cv.z + cv.z_bias, .seq = cv.seq, .view = cv.white, .repeat = .clamp, .blend = .alpha, .first = @intCast(cv.customs.items.len - 1), .count = 0, .context = cv.context, .custom = true }) catch @panic("oom");
        cv.seq += 1;
    }

    /// A drifting fog band between the plates drawn before and after this call.
    pub fn fog(cv: *Canvas, f: Fog) void {
        if (f.alpha <= 0.01) return;
        cv.effect(@backingInt(fxm.Builtin.fog), &.{ f.color.r, f.color.g, f.color.b, f.color.a, f.depth, f.speed, f.alpha });
    }

    fn beginMesh(cv: *Canvas, tex: ?*const Texture, repeat: Wrap) void {
        const view = if (tex) |t| t.view else cv.white;
        const vfirst: u32 = @intCast(cv.verts.items.len);
        if (cv.cmds.items.len > 0) {
            const last = &cv.cmds.items[cv.cmds.items.len - 1];
            if (last.effect == 0 and last.indexed and last.z == cv.z + cv.z_bias and last.view.id == view.id and last.repeat == repeat and last.blend == cv.blend and last.vfirst + last.vcount == vfirst and last.context == cv.context) return;
        }
        cv.cmds.append(alloc, .{ .z = cv.z + cv.z_bias, .seq = cv.seq, .view = view, .repeat = repeat, .blend = cv.blend, .first = @intCast(cv.indices.items.len), .count = 0, .context = cv.context, .indexed = true, .vfirst = vfirst, .item_first = @intCast(cv.items.items.len) }) catch @panic("oom");
        cv.seq += 1;
    }

    /// An indexed triangle mesh: `indices` lists triangles (three per triangle) into `verts`. It is
    /// drawn with the canvas transform, `modulate` and `lit` like a quad, and batches with the meshes
    /// before and after it that share its texture, wrap, blend and z. A triangle list with an index
    /// outside `verts` draws nothing.
    pub fn mesh(cv: *Canvas, tex: ?*const Texture, wrap: Wrap, verts: []const MeshVertex, indices: []const u32) void {
        const n = indices.len / 3 * 3;
        if (n == 0 or verts.len == 0) return;
        for (indices[0..n]) |i| if (i >= verts.len) {
            log.err("gfx: mesh index {d} is outside its {d} vertices\n", .{ i, verts.len });
            return;
        };
        cv.beginMesh(tex, wrap);
        const base: u32 = @intCast(cv.verts.items.len);
        const ix0 = cv.indices.items.len;
        for (verts) |v| cv.emit(.{ .p = v.pos, .uv = v.uv, .col = v.color, .mode = 0, .edge = 0, .soft = 0 });
        cv.indices.ensureUnusedCapacity(alloc, n) catch @panic("oom");
        for (indices[0..n]) |i| cv.indices.appendAssumeCapacity(base + i);
        const cmd = &cv.cmds.items[cv.cmds.items.len - 1];
        cmd.vcount += @intCast(verts.len);
        cmd.count += @intCast(n);
        cv.endItem(base, ix0);
    }

    /// A triangle mesh of a normal map, for the normal pass of the soft lights (`lights2d`). `turns` is one 2 x 2
    /// matrix per vertex, row by row, that turns the normal of the map in the space of the mesh's vertices (null
    /// leaves it as the map has it); the canvas transform is applied to the normals as well, as its inverse
    /// transpose, so a turned or mirrored mesh is lit from the right side. The map's x is +x, its y is up the
    /// screen, and the result is normalised per pixel. The colours of `verts` are not read. Batches with `mesh`
    /// calls of the same texture.
    pub fn normalMesh(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, verts: []const MeshVertex, turns: ?[]const [4]f32 = null, indices: []const u32 }) void {
        const n = o.indices.len / 3 * 3;
        if (n == 0 or o.verts.len == 0) return;
        for (o.indices[0..n]) |i| if (i >= o.verts.len) {
            log.err("gfx: mesh index {d} is outside its {d} vertices\n", .{ i, o.verts.len });
            return;
        };
        if (o.turns) |t| if (t.len != o.verts.len) {
            log.err("gfx: a normal mesh has {d} turns for its {d} vertices\n", .{ t.len, o.verts.len });
            return;
        };
        const k = normalTurn(cv.xf);
        cv.beginMesh(o.tex, o.wrap);
        const base: u32 = @intCast(cv.verts.items.len);
        const ix0 = cv.indices.items.len;
        const was = cv.modulate;
        cv.modulate = .white;
        for (o.verts, 0..) |v, vi| {
            const t: [4]f32 = if (o.turns) |all| all[vi] else .{ 1, 0, 0, 1 };
            const mt = Color{ .r = k[0] * t[0] + k[1] * t[2], .g = k[0] * t[1] + k[1] * t[3], .b = k[2] * t[0] + k[3] * t[2], .a = k[2] * t[1] + k[3] * t[3] };
            cv.emit(.{ .p = v.pos, .uv = v.uv, .col = mt, .mode = 2, .edge = 0, .soft = 0 });
        }
        cv.modulate = was;
        cv.indices.ensureUnusedCapacity(alloc, n) catch @panic("oom");
        for (o.indices[0..n]) |i| cv.indices.appendAssumeCapacity(base + i);
        const cmd = &cv.cmds.items[cv.cmds.items.len - 1];
        cmd.vcount += @intCast(o.verts.len);
        cmd.count += @intCast(n);
        cv.endItem(base, ix0);
    }

    fn push(cv: *Canvas, o: struct { p: Vec2, uv: Vec2, col: Color, mode: f32, edge: f32, soft: f32 }) void {
        cv.emit(.{ .p = o.p, .uv = o.uv, .col = o.col, .mode = o.mode, .edge = o.edge, .soft = o.soft });
        cv.cmds.items[cv.cmds.items.len - 1].count += 1;
    }

    fn emit(cv: *Canvas, o: struct { p: Vec2, uv: Vec2, col: Color, mode: f32, edge: f32, soft: f32 }) void {
        const w = cv.xf.apply(o.p);
        const cc = o.col.mul(cv.modulate);
        cv.verts.append(alloc, .{
            .x = w.x,
            .y = w.y,
            .u = o.uv.x,
            .v = o.uv.y,
            .r = cc.r,
            .g = cc.g,
            .b = cc.b,
            .a = cc.a,
            .mode = o.mode,
            .edge = o.edge,
            .soft = o.soft,
            .lit = if (cv.lit and cv.blend == .alpha) (if (cv.light_layers == 0) 1 else 1 + @as(f32, @floatFromInt(cv.light_layers))) else 0,
        }) catch @panic("oom");
    }

    pub fn tri(cv: *Canvas, o: struct { tex: ?*const Texture, repeat: bool, p: [3]Vec2, uv: [3]Vec2, col: [3]Color }) void {
        cv.begin(o.tex, if (o.repeat) .repeat_xy else .clamp);
        const v0 = cv.verts.items.len;
        for (0..3) |i| cv.push(.{ .p = o.p[i], .uv = o.uv[i], .col = o.col[i], .mode = 0, .edge = 0, .soft = 0 });
        cv.endItem(v0, 0);
    }

    /// Bulk triangles. Appends `n` triangles (3 * n vertices) to the draw command for `tex` and
    /// `wrap` (extending the previous command when it matches) and returns the vertices for the
    /// caller to fill, in order, with every field set (`u`, `v`, `mode`, `edge`, `soft` and `lit`
    /// default to 0). The slice may be filled from worker threads, but nobody may touch this canvas
    /// (draw to it, reserve again, reset it) until the fill is finished. It stays valid until the
    /// next draw to the canvas, which may move the storage. `cv.xf`, `cv.modulate` and `cv.lit` do
    /// not apply: positions and colours are written as they are.
    pub fn reserveTris(cv: *Canvas, tex: ?*const Texture, wrap: Wrap, n: usize) []Vertex {
        return cv.reserveTrisIn(tex, wrap, n, null);
    }

    /// `reserveTris` for triangles that all lie inside `bounds` (canvas space, after any transform
    /// the caller applies itself). An output whose view misses `bounds` leaves the whole draw out.
    /// Null bounds: the draw is always drawn. Bounds that are too small cut the draw at the edge of
    /// the view, so they must hold every vertex written, and the extra spread of the effect
    /// they stand for.
    pub fn reserveTrisIn(cv: *Canvas, tex: ?*const Texture, wrap: Wrap, n: usize, bounds: ?Rect) []Vertex {
        cv.begin(tex, wrap);
        const v0 = cv.verts.items.len;
        const out = cv.verts.addManyAsSlice(alloc, n * 3) catch @panic("oom");
        cv.cmds.items[cv.cmds.items.len - 1].count += @intCast(n * 3);
        const b = bounds orelse Rect{ .pos = v2(-std.math.inf(f32), -std.math.inf(f32)), .size = v2(std.math.inf(f32), std.math.inf(f32)) };
        const e = if (bounds != null) b.end() else v2(std.math.inf(f32), std.math.inf(f32));
        cv.items.append(alloc, .{ .x0 = b.pos.x, .y0 = b.pos.y, .x1 = e.x, .y1 = e.y, .vfirst = @intCast(v0), .vcount = @intCast(n * 3) }) catch @panic("oom");
        cv.cmds.items[cv.cmds.items.len - 1].item_count += 1;
        return out;
    }

    pub fn quad(cv: *Canvas, o: struct { tex: ?*const Texture, repeat: bool, p: [4]Vec2, uv: [4]Vec2, col: [4]Color }) void {
        cv.quadWrap(.{ .tex = o.tex, .repeat = if (o.repeat) .repeat_xy else .clamp, .p = o.p, .uv = o.uv, .col = o.col });
    }

    pub fn quadWrap(cv: *Canvas, o: struct { tex: ?*const Texture, repeat: Wrap, p: [4]Vec2, uv: [4]Vec2, col: [4]Color }) void {
        cv.begin(o.tex, o.repeat);
        const v0 = cv.verts.items.len;
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(.{ .p = o.p[i], .uv = o.uv[i], .col = o.col[i], .mode = 0, .edge = 0, .soft = 0 });
        cv.endItem(v0, 0);
    }

    /// A quad of a normal map for the normal pass of the soft lights (`lights2d`). The map is read as the
    /// diffuse texture is, so its x is mirrored where `flip_x` is set and its y where `flip_y` is set (the
    /// sprite is drawn mirrored), and the canvas transform turns the normals as it turns the sprite: the
    /// normal goes through the inverse transpose of the transform, so a turned or mirrored sprite is
    /// lit from the right side. The map's x is +x and its y is up the screen.
    pub fn normalQuad(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, p: [4]Vec2, uv: [4]Vec2, flip_x: bool, flip_y: bool }) void {
        const k = normalTurn(cv.xf);
        const fx: f32 = if (o.flip_x) -1 else 1;
        const fy: f32 = if (o.flip_y) -1 else 1;
        const turn = Color{ .r = k[0] * fx, .g = k[1] * fy, .b = k[2] * fx, .a = k[3] * fy };
        cv.begin(o.tex, o.wrap);
        const v0 = cv.verts.items.len;
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(.{ .p = o.p[i], .uv = o.uv[i], .col = turn, .mode = 2, .edge = 0, .soft = 0 });
        cv.endItem(v0, 0);
    }

    /// A quad of a specular map for the specular pass of the soft lights: the texel's rgb times `colour`
    /// is the highlight colour, `shininess` (1 to 255) the exponent, kept in the alpha of the target.
    /// A texel with alpha below one half is left out. It overwrites what the target holds.
    pub fn specularQuad(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, p: [4]Vec2, uv: [4]Vec2, colour: Color, shininess: f32 }) void {
        const tint = Color{ .r = o.colour.r, .g = o.colour.g, .b = o.colour.b, .a = std.math.clamp(o.shininess, 1, 255) / 255 };
        cv.dataQuad(.{ .tex = o.tex, .wrap = o.wrap, .p = o.p, .uv = o.uv, .colour = tint, .mode = 3, .coverage = 0 });
    }

    /// A quad that overwrites the target with the constant `colour` where the texture's alpha times `coverage`
    /// is at least one half: a sprite without a normal or specular map clears what the sprites below it left.
    pub fn fillQuad(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, p: [4]Vec2, uv: [4]Vec2, colour: Color, coverage: f32 }) void {
        cv.dataQuad(.{ .tex = o.tex, .wrap = o.wrap, .p = o.p, .uv = o.uv, .colour = o.colour, .mode = 4, .coverage = o.coverage });
    }

    fn dataQuad(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, p: [4]Vec2, uv: [4]Vec2, colour: Color, mode: f32, coverage: f32 }) void {
        const was = cv.blend;
        cv.blend = .replace;
        cv.begin(o.tex, o.wrap);
        const v0 = cv.verts.items.len;
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(.{ .p = o.p[i], .uv = o.uv[i], .col = o.colour, .mode = o.mode, .edge = o.coverage, .soft = 0 });
        cv.endItem(v0, 0);
        cv.blend = was;
    }

    /// `specularQuad` for a triangle mesh: the UVs of `verts` address the specular map; vertex colours are ignored.
    pub fn specularMesh(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, verts: []const MeshVertex, indices: []const u32, colour: Color, shininess: f32 }) void {
        const tint = Color{ .r = o.colour.r, .g = o.colour.g, .b = o.colour.b, .a = std.math.clamp(o.shininess, 1, 255) / 255 };
        cv.dataMesh(.{ .tex = o.tex, .wrap = o.wrap, .verts = o.verts, .indices = o.indices, .colour = tint, .mode = 3, .coverage = 0 });
    }

    /// `fillQuad` for a triangle mesh.
    pub fn fillMesh(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, verts: []const MeshVertex, indices: []const u32, colour: Color, coverage: f32 }) void {
        cv.dataMesh(.{ .tex = o.tex, .wrap = o.wrap, .verts = o.verts, .indices = o.indices, .colour = o.colour, .mode = 4, .coverage = o.coverage });
    }

    fn dataMesh(cv: *Canvas, o: struct { tex: *const Texture, wrap: Wrap, verts: []const MeshVertex, indices: []const u32, colour: Color, mode: f32, coverage: f32 }) void {
        const n = o.indices.len / 3 * 3;
        if (n == 0 or o.verts.len == 0) return;
        for (o.indices[0..n]) |i| if (i >= o.verts.len) return;
        const was = cv.blend;
        cv.blend = .replace;
        cv.beginMesh(o.tex, o.wrap);
        const base: u32 = @intCast(cv.verts.items.len);
        const ix0 = cv.indices.items.len;
        for (o.verts) |v| cv.emit(.{ .p = v.pos, .uv = v.uv, .col = o.colour, .mode = o.mode, .edge = o.coverage, .soft = 0 });
        cv.indices.ensureUnusedCapacity(alloc, n) catch @panic("oom");
        for (o.indices[0..n]) |i| cv.indices.appendAssumeCapacity(base + i);
        const cmd = &cv.cmds.items[cv.cmds.items.len - 1];
        cmd.vcount += @intCast(o.verts.len);
        cmd.count += @intCast(n);
        cv.endItem(base, ix0);
        cv.blend = was;
    }

    /// SDF glyph quad; the text module computes edge/softness per pass.
    pub fn glyph(cv: *Canvas, o: struct { tex: *const Texture, p0: Vec2, p1: Vec2, uv0: Vec2, uv1: Vec2, col: Color, edge: f32, soft: f32 }) void {
        cv.begin(o.tex, .clamp);
        const v0 = cv.verts.items.len;
        const p = [4]Vec2{ o.p0, v2(o.p1.x, o.p0.y), o.p1, v2(o.p0.x, o.p1.y) };
        const uv = [4]Vec2{ o.uv0, v2(o.uv1.x, o.uv0.y), o.uv1, v2(o.uv0.x, o.uv1.y) };
        const idx = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (idx) |i| cv.push(.{ .p = p[i], .uv = uv[i], .col = o.col, .mode = 1, .edge = o.edge, .soft = o.soft });
        cv.endItem(v0, 0);
    }

    pub fn rect(cv: *Canvas, r: Rect, col: Color) void {
        const e = r.end();
        cv.quad(.{ .tex = null, .repeat = false, .p = .{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y) }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ col, col, col, col } });
    }

    pub fn rectOutline(cv: *Canvas, r: Rect, col: Color, width: f32) void {
        const e = r.end();
        const pts = [_]Vec2{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y), r.pos };
        cv.polyline(&pts, col, width);
    }

    /// Vertical gradient rect (top colour, bottom colour).
    pub fn gradientRect(cv: *Canvas, r: Rect, top: Color, bottom: Color) void {
        const e = r.end();
        cv.quad(.{ .tex = null, .repeat = false, .p = .{ r.pos, v2(e.x, r.pos.y), e, v2(r.pos.x, e.y) }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ top, top, bottom, bottom } });
    }

    /// Draws a texture in `r`: tile repeats the texture at its native size.
    pub fn texRect(cv: *Canvas, o: struct { tex: *const Texture, r: Rect, tile: bool, col: Color, flip_h: bool }) void {
        const e = o.r.end();
        var ua: f32 = 0;
        var ub: f32 = if (o.tile) o.r.size.x / o.tex.w else 1;
        const v1: f32 = if (o.tile) o.r.size.y / o.tex.h else 1;
        if (o.flip_h) std.mem.swap(f32, &ua, &ub);
        // Repeat only along an axis whose UV range exceeds 1; clamp the other so edge texels do not wrap.
        const rx = o.tile and o.r.size.x > o.tex.w;
        const ry = o.tile and o.r.size.y > o.tex.h;
        const wrap: Wrap = if (rx and ry) .repeat_xy else if (rx) .repeat_x else if (ry) .repeat_y else .clamp;
        cv.quadWrap(.{ .tex = o.tex, .repeat = wrap, .p = .{ o.r.pos, v2(e.x, o.r.pos.y), e, v2(o.r.pos.x, e.y) }, .uv = .{ v2(ua, 0), v2(ub, 0), v2(ub, v1), v2(ua, v1) }, .col = .{ o.col, o.col, o.col, o.col } });
    }

    pub fn texRegion(cv: *Canvas, tex: *const Texture, dst: Rect, src: Rect, col: Color) void {
        const e = dst.end();
        const a = v2(src.pos.x / tex.w, src.pos.y / tex.h);
        const b = v2((src.pos.x + src.size.x) / tex.w, (src.pos.y + src.size.y) / tex.h);
        cv.quad(.{ .tex = tex, .repeat = false, .p = .{ dst.pos, v2(e.x, dst.pos.y), e, v2(dst.pos.x, e.y) }, .uv = .{ a, v2(b.x, a.y), b, v2(a.x, b.y) }, .col = .{ col, col, col, col } });
    }

    /// Filled polygon as a fan around its centroid; fine for the convex or star-shaped polygons used here.
    /// With a texture, uv = point * uv_scale.
    pub fn polygon(cv: *Canvas, pts: []const Vec2, col: Color, tex: ?*const Texture, uv_scale: f32) void {
        if (pts.len < 3) return;
        var cen = Vec2{};
        for (pts) |p| cen = cen.add(p);
        cen = cen.scale(1.0 / @as(f32, @floatFromInt(pts.len)));
        cv.begin(tex, if (tex != null) .repeat_xy else .clamp);
        const v0 = cv.verts.items.len;
        for (0..pts.len) |i| {
            const a = pts[i];
            const b = pts[(i + 1) % pts.len];
            cv.push(.{ .p = cen, .uv = cen.scale(uv_scale), .col = col, .mode = 0, .edge = 0, .soft = 0 });
            cv.push(.{ .p = a, .uv = a.scale(uv_scale), .col = col, .mode = 0, .edge = 0, .soft = 0 });
            cv.push(.{ .p = b, .uv = b.scale(uv_scale), .col = col, .mode = 0, .edge = 0, .soft = 0 });
        }
        cv.endItem(v0, 0);
    }

    pub fn line(cv: *Canvas, a: Vec2, b: Vec2, col: Color, width: f32) void {
        const d = b.sub(a).normalized().orthogonal().scale(width * 0.5);
        cv.quad(.{ .tex = null, .repeat = false, .p = .{ a.add(d), b.add(d), b.sub(d), a.sub(d) }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ col, col, col, col } });
    }

    /// Thick polyline with mitred joins.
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
            if (i > 0) cv.quad(.{ .tex = null, .repeat = false, .p = .{ prev_l, l, r, prev_r }, .uv = .{ .{}, .{}, .{}, .{} }, .col = .{ col, col, col, col } });
            prev_l = l;
            prev_r = r;
        }
    }

    pub fn circle(cv: *Canvas, center: Vec2, radius: f32, col: Color) void {
        const segs: usize = if (radius < 6) 12 else 28;
        cv.begin(null, .clamp);
        const v0 = cv.verts.items.len;
        defer cv.endItem(v0, 0);
        for (0..segs) |i| {
            const a0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs)) * m.tau;
            const a1 = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(segs)) * m.tau;
            cv.push(.{ .p = center, .uv = .{}, .col = col, .mode = 0, .edge = 0, .soft = 0 });
            cv.push(.{ .p = center.add(Vec2.fromAngle(a0).scale(radius)), .uv = .{}, .col = col, .mode = 0, .edge = 0, .soft = 0 });
            cv.push(.{ .p = center.add(Vec2.fromAngle(a1).scale(radius)), .uv = .{}, .col = col, .mode = 0, .edge = 0, .soft = 0 });
        }
    }

    /// A filled box with rounded corners and a soft shadow.
    pub fn styleBox(cv: *Canvas, o: struct { r: Rect, fill: Color, radius: f32, shadow: Color, shadow_size: f32 }) void {
        if (o.shadow.a > 0 and o.shadow_size > 0) {
            const steps: f32 = 6;
            for (0..6) |i| {
                const k = @as(f32, @floatFromInt(i + 1)) / steps;
                cv.roundRect(o.r.grow(o.shadow_size * k), o.shadow.fade(1.0 / steps * 0.9), o.radius + o.shadow_size * k);
            }
        }
        cv.roundRect(o.r, o.fill, o.radius);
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
                const a = (@as(f32, @floatFromInt(q)) - 1.0 + @as(f32, @floatFromInt(s)) / 6.0) * m.pi * 0.5;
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

    /// The batches of `cv` for one view: `out` without the context preview's commands, `all` with them
    /// (only when the canvas has some). A draw that `view` does not see is left out; null `view` keeps
    /// every draw `pack` put in the streams.
    fn build(cv: *Canvas, o: struct { view: ?ViewRect, slot: usize, out: *std.ArrayList(Batch), all: *std.ArrayList(Batch), stats: *CullStats }) void {
        const view = o.view;
        const slot = o.slot;
        const out = o.out;
        const all = o.all;
        var stats: CullStats = .{};
        out.clearRetainingCapacity();
        all.clearRetainingCapacity();
        for (cv.cmds.items) |cmd| {
            if (cmd.custom) {
                const cu = cv.customs.items[cmd.first];
                const box = Item{ .x0 = cu.bounds.pos.x, .y0 = cu.bounds.pos.y, .x1 = cu.bounds.pos.x + cu.bounds.size.x, .y1 = cu.bounds.pos.y + cu.bounds.size.y, .vfirst = 0, .vcount = 0 };
                if (view) |v| {
                    if (!cmd.context) stats.items += 1;
                    if (!v.sees(box)) {
                        if (!cmd.context) {
                            stats.culled += 1;
                            if (slot < pl.max_outputs) stats.culled_by_output[slot] += 1;
                        }
                        continue;
                    }
                }
                const b: Batch = .{ .custom = cmd.first + 1 };
                if (!cmd.context) out.append(alloc, b) catch @panic("oom");
                if (cv.has_ctx) all.append(alloc, b) catch @panic("oom");
                continue;
            }
            if (cmd.effect != 0) {
                const b: Batch = .{ .fx = cmd.effect, .fx_params = cmd.first };
                if (!cmd.context) out.append(alloc, b) catch @panic("oom");
                if (cv.has_ctx) all.append(alloc, b) catch @panic("oom");
                continue;
            }
            if (cmd.count == 0) continue;
            const bidx = @backingInt(cmd.blend);
            for (cv.items.items[cmd.item_first..][0..cmd.item_count]) |it| {
                if (view) |v| {
                    if (!cmd.context) stats.items += 1;
                    if (!v.sees(it)) {
                        if (!cmd.context) {
                            stats.culled += 1;
                            stats.culled_vertices += it.vcount;
                            if (slot < pl.max_outputs) stats.culled_by_output[slot] += 1;
                        }
                        continue;
                    }
                }
                if (it.fv == unpacked) continue;
                const first = if (cmd.indexed) it.fi else it.fv;
                const count = if (cmd.indexed) it.icount else it.vcount;
                if (!cmd.context) addBatch(out, bidx, cmd, first, count);
                if (cv.has_ctx) addBatch(all, bidx, cmd, first, count);
            }
        }
        o.stats.items += stats.items;
        o.stats.culled += stats.culled;
        o.stats.culled_vertices += stats.culled_vertices;
        for (&o.stats.culled_by_output, stats.culled_by_output) |*to, n| to.* += n;
    }
};

// ----------------------------------------------------------------------------- resources

/// The renderer of a run: the graphics device, the render graph and its targets, and the frame being recorded. The
/// runner makes one and a game reaches it as `ctx.gfx`. Code that only has a world gets it with `Gfx.of`.
pub const Gfx = struct {
    gpa: std.mem.Allocator,
    white_tex: Texture = .{},
    smp_clamp: sg.Sampler = .{},
    smp_nearest: sg.Sampler = .{},
    material_samplers: std.ArrayList(MaterialSampler) = .empty,
    smp_repeat: sg.Sampler = .{},
    smp_repeat_x: sg.Sampler = .{},
    smp_repeat_y: sg.Sampler = .{},
    vbuf: sg.Buffer = .{},
    ibuf: sg.Buffer = .{},
    ibuf_cap: usize = 0,
    vbuf_cap: usize = first_verts,
    /// The most samples the backend gives a render target, found once after `sg.setup`. Sokol has no
    /// query for it. Vulkan and D3D11 guarantee 4 samples for the formats the graph uses (D3D11 also 8).
    max_samples: u8 = 1,
    rt_shot: Target = .{},
    hist_sets: [max_views][]HistSet = @splat(&.{}),
    smaa_sets: [max_views][]SmaaSet = @splat(&.{}),
    /// The image `drawEffectFullscreen` binds to the `owned` texture slot of the effect it draws.
    owned_view: sg.View = .{},
    /// One upscaler per plan step and view.
    fsr2_sets: [max_views][]fsr2.Context = @splat(&.{}),
    /// What an FSR2 pass that cannot run draws: its `color` input, bilinear, at the size of the target.
    fsr2_resample_pipe: sg.Pipeline = .{},
    /// The images of the target pool the frame is running on. The editor runs the graph once per view
    /// (game view, scene view), each with its own set, so a resize of one does not rebuild the other.
    slot_imgs: []Target = &.{},
    slot_sets: [max_views][]Target = @splat(&.{}),
    pipe_cache: std.ArrayList(PipeEntry) = .empty,
    shader_cache: std.ArrayList(sg.Shader) = .empty,
    named_shaders: std.ArrayList(struct { name: []const u8, shader: sg.Shader }) = .empty,
    sh_sprite: sg.Shader = .{},
    sh_sprite_mrt: sg.Shader = .{},
    sh_light: sg.Shader = .{},
    sh_light2d: sg.Shader = .{},
    /// Programs the editor recompiled; they replace the precompiled shaders of the same name.
    dyns: if (editor_build) std.ArrayList(*shdc.Dyn) else void = if (editor_build) .empty else no_value,
    /// The effects a graph can name. Built-ins first.
    registry: fxm.Registry,
    host: ?rg.host.Host = null,
    /// Generation of the graph the GPU objects were built for.
    active_gen: u32 = 0,
    inline_added: bool = false,
    uniform_names: std.ArrayList([]const u8) = .empty,
    uniform_slots: std.ArrayList(?u32) = .empty,
    uniform_gen: u32 = 0,
    uniform_scratch: []align(16) u8 = &.{},
    uniforms: Uniforms = .{},
    /// A run with no graphics device. Nothing is drawn, and `setup` does nothing.
    headless: bool = false,
    /// No window: the engine made the device itself (`createOffscreenDevice`) and the final image is the
    /// fixed-size image of `setFixedSize`, which a screenshot reads back.
    offscreen: bool = false,
    /// Pixels per point of the image an offscreen run draws instead of a window (`windowScale`).
    offscreen_scale: f32 = 1,
    /// Check the graph file once a second and reload it when it changes. On by default in Debug
    /// builds with a `path` in the graph source. The app turns it off in lockstep runs.
    hot_reload: bool = @import("builtin").mode == .debug,
    /// How the canvas follows the window. Read at the start of every frame.
    view_policy: ViewPolicy = .{},
    /// Where the canvas is in the framebuffer this frame (`view_policy` fitted to `fb_w` x `fb_h`). `frame.canvas` is the
    /// canvas size in canvas units, which `Ctx.canvasSize` gives a game.
    frame: ViewFit = .{ .x = 0, .y = 0, .w = 1280, .h = 720, .canvas = .{ .x = 1280, .y = 720 }, .scale = 1 },
    /// The framebuffer: the window in pixels, or the image a fixed-size or offscreen run draws into.
    fb_w: i32 = 1280,
    fb_h: i32 = 720,
    canvases: [max_canvases]Canvas = @splat(.{}),
    batches: [max_canvases]SlotBatches = @splat(@splat(.empty)),
    /// The same canvases with the context preview's commands in, for the editor's Scene view. Only filled
    /// in a frame that has some (`ctx_frame`); every other run draws `batches`.
    batches_all: [max_canvases]SlotBatches = @splat(@splat(.empty)),
    ctx_frame: bool = false,
    /// The run being drawn shows the context preview.
    cur_ctx: bool = false,
    /// Where draws to an unknown layer go. Never drawn.
    sink: Canvas = .{},
    warned_layers: std.ArrayList([]u8) = .empty,
    /// Scene lights and shadow casters of this frame, drawn by every `lights` pass.
    lights: std.ArrayList(Light) = .empty,
    occluders: std.ArrayList(Rect) = .empty,
    /// Occluder polygon edges of this frame, for the soft lights only (`addOccluder`).
    occluder_segments: std.ArrayList(OccluderSegment) = .empty,
    /// The passes whose `modulate` this frame replaces, each with its colour (`setFrameModulate`).
    frame_modulates: std.ArrayList(FrameModulate) = .empty,
    /// The pass names a `CanvasModulate` asked for and the graph `modulate_warned_graph` lacks. Each was
    /// warned of once.
    modulate_warned: std.ArrayList([]u8) = .empty,
    /// The generation of the graph `modulate_warned` is about, 0 for no graph.
    modulate_warned_graph: u32 = 0,
    /// Shadow casters of the editor's context preview (see `Canvas.context`).
    occluders_context: std.ArrayList(Rect) = .empty,
    /// Value of the `time` fields of effects (the grain of `post`, fog drift). The game sets it per frame.
    time: f32 = 0,
    /// Seconds since the last frame, set by the app loop (a fixed step in lockstep runs).
    frame_dt: f32 = 1.0 / 60.0,
    /// Frames begun so far (`beginFrame`).
    frame_count: u64 = 0,
    out_views: [pl.max_outputs]OutputView = @splat(.{}),
    /// The device of an offscreen run (`offscreen`): sokol_app makes it for a window, so without one
    /// the engine makes its own and hands it to sokol_gfx through `sg.Environment`.
    off_env: sg.Environment = .{},
    is_metal: bool = false,
    is_gl_timer: bool = false,
    /// Vulkan with the native timer and readback code compiled in.
    is_vk: bool = false,
    /// Render targets have their origin at the top left (Metal, Vulkan, D3D11); false on OpenGL.
    origin_top_left: bool = true,
    last_gpu_seq: u64 = 0,
    /// The name of the OpenGL renderer when it is a software rasterizer (llvmpipe, softpipe, swrast), else null. Its pictures
    /// and speed say nothing about the graphics card.
    software_renderer: ?[]const u8 = null,
    renderer_buf: [128]u8 = undefined,
    rt_steps: []RtStep = &.{},
    view_slots: [max_views]ViewSlot = @splat(.{}),
    /// A frame hosted by an editor: nothing is drawn to the window by the graph. Each view the editor
    /// asks for gets its own image, and `postFrame` draws the editor's interface into the window.
    editor_mode: bool = false,
    shot_depth: struct { img: sg.Image = .{}, view: sg.View = .{}, w: i32 = 0, h: i32 = 0 } = .{},
    postFrame: ?*const fn (ctx: ?*anyopaque, shot: ShotTarget) void = null,
    post_ctx: ?*anyopaque = null,
    /// Pixel format of the window, for the screenshot image of an editor frame.
    shot_format: sg.PixelFormat = .BGRA8,
    /// A test hook: behave as if the panel of a view were not visible, as when another tab is in front of
    /// it. The panel keeps the picture of the last frame that drew the view.
    view_hidden: [max_views]bool = @splat(false),
    /// Framebuffer size the frame is drawn at whatever the window is (`setFixedSize`).
    fixed_size: ?m.Size = null,
    shot_paths: [shot_slots][512]u8 = undefined,
    shot_lens: [shot_slots]u16 = @splat(0),
    shot_head: usize = 0,
    shot_count: usize = 0,
    /// The swapchain of the frame being drawn. sokol_app acquires the next image on every `sglue.swapchain()`
    /// call and asserts when the previous one was not presented, so a frame asks once and every pass on the
    /// window (one per output, the editor, the overlays) takes the same image.
    vk_swapchain: sg.Swapchain = .{},
    vk_swapchain_taken: bool = false,
    frame_verts: std.ArrayList(Vertex) = .empty,
    frame_indices: std.ArrayList(u32) = .empty,
    /// Whether canvases leave out the draws that miss the view of the output that draws them. On by
    /// default; `Canvas.cull` switches it off for one canvas. Every output has its own view, so a
    /// split-screen game or an editor with two views culls each against its own rectangle. The
    /// picture does not change: a draw that is left out has no pixel in the view.
    culling: bool = true,
    /// Extra canvas units around every view that still count as seen, for all canvases (see
    /// `Canvas.cull_margin`).
    cull_margin: f32 = 0,
    cull_stats: CullStats = .{},
    geos: [max_views][pl.max_outputs]OutGeo = undefined,
    /// The views that draw each canvas this frame (a slot of `OutGeo`), with the rectangle each sees.
    canvas_views: [max_canvases][max_slots]?ViewRect = undefined,
    debug_frame: debug.Frame = .{},
    debug_scene_view: bool = false,
    debug_vp: ?[16]f32 = null,
    debug_depth: ?usize = null,
    peek_name: [64]u8 = undefined,
    peek_len: usize = 0,
    peek_ch: PeekChannel = .rgb,
    peek_ev: f32 = 0,
    peek_want: bool = false,
    peek_img: Target = .{},
    peek_old: Target = .{},
    peek_ready: bool = false,
    peek_shader: sg.Shader = .{},
    peek_pipe: sg.Pipeline = .{},
    /// The image and the views of the device an offscreen run on Vulkan draws into.
    vk_info: offscreen_vk.Info = std.mem.zeroes(offscreen_vk.Info),
    lights2d: lights2d.Pass = .{},
    particles2d: particles2d.Pipes = .{},
    particle_pipes: particle_sim.Pipes = .{},
    debug_pass: debug_pass.Pass = .{},
    smaa: smaa.Pass = .{},
    /// The 3D renderer: its settings, the counters of its frames and what it draws from. Empty in a 2D project.
    r3d: Render3d = .{},

    /// `shaders` are the game's own shader programs (`app.Options.shaders`), which its materials can then name. A name
    /// that starts with `builtin:` is `ReservedName`, and two programs of one name are `DuplicateName`. `headless` makes
    /// the renderer of a run with no graphics device.
    /// A headless renderer draws at `view.base` until `setHeadlessSize`.
    pub fn create(o: struct { gpa: std.mem.Allocator, shaders: []const Program = &.{}, headless: bool = false, view: ViewPolicy = .{} }) error{ OutOfMemory, DuplicateName, ReservedName }!*Gfx {
        const self = try o.gpa.create(Gfx);
        errdefer o.gpa.destroy(self);
        self.* = .{ .gpa = o.gpa, .headless = o.headless, .registry = try fxm.Registry.withBuiltins(o.gpa), .view_policy = o.view };
        self.setHeadlessSize(o.view.base);
        errdefer self.registry.deinit();
        for (o.shaders, 0..) |p, i| {
            if (std.mem.startsWith(u8, p.name, fxm.builtin_prefix)) return error.ReservedName;
            for (o.shaders[0..i]) |q| if (std.mem.eql(u8, q.name, p.name)) return error.DuplicateName;
            try self.registry.addProgram(p);
        }
        return self;
    }

    /// Frees what the renderer holds in memory. The device and its objects end with `sg.shutdown`.
    pub fn destroy(self: *Gfx) void {
        if (self.host) |*h| h.deinit();
        self.registry.deinit();
        self.shader_cache.deinit(alloc);
        self.named_shaders.deinit(alloc);
        for (&self.canvases) |*cv| cv.deinit();
        self.sink.deinit();
        for ([_]*[max_canvases]SlotBatches{ &self.batches, &self.batches_all }) |set| {
            for (set) |*slots| for (slots) |*list| list.deinit(alloc);
        }
        for (self.warned_layers.items) |name| alloc.free(name);
        self.warned_layers.deinit(alloc);
        for (self.uniform_names.items) |name| alloc.free(name);
        self.uniform_names.deinit(alloc);
        self.uniform_slots.deinit(alloc);
        self.material_samplers.deinit(alloc);
        alloc.free(self.uniform_scratch);
        self.lights.deinit(alloc);
        self.frame_modulates.deinit(alloc);
        for (self.modulate_warned.items) |name| alloc.free(name);
        self.modulate_warned.deinit(alloc);
        self.lights2d.deinit();
        self.r3d.deinit();
        self.particles2d.deinit();
        self.occluders.deinit(alloc);
        self.occluder_segments.deinit(alloc);
        self.occluders_context.deinit(alloc);
        self.frame_verts.deinit(alloc);
        self.frame_indices.deinit(alloc);
        self.pipe_cache.deinit(alloc);
        inline for (.{ &self.slot_sets, &self.hist_sets, &self.smaa_sets, &self.fsr2_sets }) |sets| {
            for (sets) |set| if (set.len > 0) alloc.free(set);
        }
        if (self.rt_steps.len > 0) alloc.free(self.rt_steps);
        self.gpa.destroy(self);
    }

    /// The renderer of the run that draws `w`, or null when no run does.
    pub fn of(w: *const ecs.World) ?*Gfx {
        return (w.link orelse return null).gfx;
    }

    /// The sample count a slot really gets: the request lowered to the backend's limit, and 1 for a
    /// format that cannot be multisampled. The pipelines of the passes that draw into it use the same.
    pub fn effectiveSamples(self: *Gfx, requested: u8, fmt: rg.schema.Format) u8 {
        if (requested <= 1 or self.headless) return 1;
        if (!sg.queryPixelformat(sgFormat(fmt)).msaa) return 1;
        var n: u8 = 8;
        while (n > 1 and (n > requested or n > self.max_samples)) n /= 2;
        return n;
    }

    pub fn slotSamples(self: *Gfx, plan: *const pl.Plan, slot: u16) u8 {
        return self.effectiveSamples(plan.slots[slot].samples, plan.slots[slot].format);
    }

    pub fn slotAttachment(self: *Gfx, slot: u16) sg.View {
        return self.slot_imgs[slot].att;
    }

    pub fn slotTexture(self: *Gfx, slot: u16) sg.View {
        return self.slot_imgs[slot].tex;
    }

    pub fn slotResolve(self: *Gfx, slot: u16) sg.View {
        return self.slot_imgs[slot].res_att;
    }

    pub fn slotSamplesTexture(self: *Gfx, slot: u16) sg.View {
        return self.slot_imgs[slot].ms_tex;
    }

    pub fn slotSize(self: *Gfx, slot: u16) m.Size {
        return .{ .w = self.slot_imgs[slot].w, .h = self.slot_imgs[slot].h };
    }

    pub fn effectDesc(self: *Gfx, idx: u16) *const fxm.EffectDesc {
        return self.registry.get(idx);
    }

    /// Loads (once) a `.material` file the render graph does not name: a mesh's own material, or a `quad` material that
    /// a canvas draws with `Canvas.effect`. Returns its registry index, or null (the reason is printed).
    pub fn ensureMaterial(self: *Gfx, name: []const u8) ?u16 {
        const h = &(self.host orelse return null);
        if (self.registry.find(name)) |i| return i;
        var d: rg.schema.Diag = .{};
        h.ensureMaterial(name, &d) catch {
            log.err("gfx: material '{s}': {s}", .{ name, d.message() });
            return null;
        };
        const i = self.registry.find(name) orelse return null;
        if (self.registry.get(i).kind == .inline_quad) self.inline_added = true;
        return i;
    }

    fn dynFor(self: *Gfx, name: []const u8) ?*shdc.Dyn {
        if (comptime !editor_build) return null;
        for (self.dyns.items) |d| if (std.mem.eql(u8, d.name, name)) return d;
        return null;
    }

    pub fn effectShader(self: *Gfx, e: u16) sg.Shader {
        const ed = self.registry.get(e);
        if (self.dynFor(ed.programName())) |d| return d.shader;
        if (self.shader_cache.items.len <= e) self.shader_cache.appendNTimes(alloc, .{}, e + 1 - self.shader_cache.items.len) catch @panic("oom");
        if (self.shader_cache.items[e].id == 0) {
            const f = ed.shader orelse (self.registry.findProgram(ed.programName()) orelse std.debug.panic("gfx: effect '{s}' has no shader program '{s}'", .{ ed.name, ed.programName() })).shader orelse std.debug.panic("gfx: program '{s}' has no precompiled shader", .{ed.programName()});
            self.shader_cache.items[e] = sg.makeShader(f(sg.queryBackend()));
        }
        return self.shader_cache.items[e];
    }

    /// The shader of the registry program `name` (as a mesh material's `depth_shader` names it): the one hot
    /// reload compiled, else the precompiled one, made once and owned by `Gfx`. Panics when the registry has no
    /// such program or the program has no precompiled shader.
    pub fn namedProgramShader(self: *Gfx, name: []const u8) sg.Shader {
        if (self.dynFor(name)) |d| return d.shader;
        for (self.named_shaders.items) |e| if (std.mem.eql(u8, e.name, name)) return e.shader;
        const p = self.registry.findProgram(name) orelse std.debug.panic("gfx: no shader program '{s}'", .{name});
        const f = p.shader orelse std.debug.panic("gfx: program '{s}' has no precompiled shader", .{name});
        const sh = sg.makeShader(f(sg.queryBackend()));
        self.named_shaders.append(alloc, .{ .name = p.name, .shader = sh }) catch @panic("oom");
        return sh;
    }

    /// Applies the uniform blocks of material effect `ed` (its parameters and engine fields) for a mesh draw on a
    /// game's program, after its pipeline is applied. A non-null `stage` applies only that stage's blocks; the
    /// depth and velocity programs of a moving mesh take only the vertex stage's. The blocks count in `uniforms`.
    pub fn applyMaterialBlocks(self: *Gfx, ed: *const fxm.EffectDesc, stage: ?fxm.Stage, assets: *Assets) void {
        self.applyBlocks(ed, null, .{ .eye = .{}, .xform = .{ 1, 1, 0, 0 }, .stage = stage, .assets = assets, .counted = true });
    }

    /// The shader of the engine program `name` (its `@program` name, without `builtin:`): the one shader hot reload
    /// compiled, or a new one made with `f`.
    pub fn programShader(self: *Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc) sg.Shader {
        if (comptime editor_build) for (self.dyns.items) |d| {
            if (std.mem.startsWith(u8, d.name, fxm.builtin_prefix) and std.mem.eql(u8, d.name[fxm.builtin_prefix.len..], name)) return d.shader;
        };
        return sg.makeShader(f(sg.queryBackend()));
    }

    fn invalidatePipelines(self: *Gfx) void {
        self.r3d.invalidatePipelines();
        self.r3d.fsr2.invalidate();
        self.smaa.invalidate();
        self.lights2d.invalidate();
        self.particles2d.invalidate();
        self.particle_pipes.invalidate();
        if (debug.compiled) self.debug_pass.invalidate();
        if (self.fsr2_resample_pipe.id != 0) {
            sg.destroyPipeline(self.fsr2_resample_pipe);
            self.fsr2_resample_pipe = .{};
        }
        for (self.pipe_cache.items) |e| sg.destroyPipeline(e.pipe);
        self.pipe_cache.clearRetainingCapacity();
        for (self.shader_cache.items) |sh| if (sh.id != 0) sg.destroyShader(sh);
        self.shader_cache.clearRetainingCapacity();
        for (self.named_shaders.items) |e| sg.destroyShader(e.shader);
        self.named_shaders.clearRetainingCapacity();
        for ([_]*sg.Shader{ &self.sh_sprite, &self.sh_sprite_mrt, &self.sh_light, &self.sh_light2d }) |sh| {
            if (sh.id != 0 and !self.isDynShader(sh.*)) sg.destroyShader(sh.*);
            sh.* = .{};
        }
    }

    fn isDynShader(self: *Gfx, sh: sg.Shader) bool {
        if (comptime !editor_build) return false;
        for (self.dyns.items) |d| if (d.shader.id == sh.id) return true;
        return false;
    }

    /// Editor builds. Replaces shader programs by freshly compiled ones (`material/hot.zig`) and
    /// rebuilds the pipelines that use them. All or nothing: when the GPU, a precompiled effect or a
    /// material refuses one program, the reason is in `diag` and everything keeps running as before.
    /// On true the renderer owns the programs (they are moved out of `new`).
    pub fn replacePrograms(self: *Gfx, new: []const *shdc.Dyn, diag: *rg.schema.Diag) bool {
        if (comptime !editor_build) return false;
        const h = &(self.host orelse return false);
        if (self.headless) return false;

        var made: usize = 0;
        var entries: std.ArrayList(fxm.Program) = .empty;
        defer entries.deinit(alloc);
        var ok = true;
        for (new) |d| {
            d.shader = sg.makeShader(d.desc);
            made += 1;
            if (sg.queryShaderState(d.shader) != .VALID) {
                diag.print("{s}: the GPU did not accept program '{s}' (the driver's message is in the log)\n", .{ d.file, d.name });
                ok = false;
                break;
            }
            if (fixedProgramFits(d, diag)) |fits| {
                if (!fits) ok = false;
            } else {
                var used = self.registry.findProgram(d.name) != null;
                for (self.registry.slice()) |e| if (std.mem.eql(u8, e.programName(), d.name)) {
                    used = true;
                };
                if (used) {
                    const old = self.registry.findProgram(d.name);
                    entries.append(alloc, .{ .name = d.name, .info = &d.info, .shader = if (old) |o| o.shader else null, .file = d.file }) catch @panic("oom");
                }
            }
        }
        if (ok) rg.reload.updatePrograms(h, entries.items) catch |err| {
            if (h.diag.len > 0) diag.print("{s}", .{h.diag.message()}) else diag.print("{s}: {s}\n", .{ new[0].file, @errorName(err) });
            ok = false;
        };
        if (!ok) {
            for (new[0..made]) |d| {
                if (d.shader.id != 0) sg.destroyShader(d.shader);
                d.shader = .{};
            }
            return false;
        }

        self.invalidatePipelines();
        for (new) |nd| {
            const own = alloc.create(shdc.Dyn) catch @panic("oom");
            own.* = nd.*;
            var replaced = false;
            for (self.dyns.items) |*slot| {
                if (!std.mem.eql(u8, slot.*.name, own.name)) continue;
                sg.destroyShader(slot.*.shader);
                slot.*.arena.deinit();
                alloc.destroy(slot.*);
                slot.* = own;
                replaced = true;
            }
            if (!replaced) self.dyns.append(alloc, own) catch @panic("oom");
            if (self.registry.findProgram(own.name) != null) {
                const old = self.registry.findProgram(own.name).?;
                self.registry.addProgram(.{ .name = own.name, .info = &own.info, .shader = old.shader, .file = own.file }) catch |err| log.err("shader reload: cannot register {s}: {s}", .{ own.name, @errorName(err) });
            }
            h.reg.addProgram(.{ .name = own.name, .info = &own.info, .shader = if (h.reg.findProgram(own.name)) |o| o.shader else null, .file = own.file }) catch |err| log.err("shader reload: cannot register {s}: {s}", .{ own.name, @errorName(err) });
        }
        return true;
    }

    /// The loaded render graph, for tools. Null before `setup` and in headless runs that have no graph.
    pub fn graphHost(self: *Gfx) ?*rg.host.Host {
        if (self.host) |*h| return h;
        return null;
    }

    /// Turns the pass called `name` of the running graph on or off, as the Render Graph panel's switch does.
    /// False when there is no such pass or it cannot be switched off (a present pass without a bypass). A depth
    /// prepass or the velocity stage that an enabled pass reads keeps running while it is switched off.
    pub fn setPassEnabled(self: *Gfx, o: struct { name: []const u8, on: bool }) bool {
        const h = self.graphHost() orelse return false;
        for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, o.name)) return h.setEnabled(.{ .pass = i, .on = o.on });
        return false;
    }

    /// Whether the pass called `name` runs: it is switched on, or an enabled pass reads what it writes. Null when
    /// there is no such pass.
    pub fn passEnabled(self: *Gfx, name: []const u8) ?bool {
        const h = self.graphHost() orelse return null;
        for (h.plan.passes) |p| if (std.mem.eql(u8, p.name, name)) return p.on;
        return null;
    }

    /// Sets the antialiasing of the running graph and switches off what does not go with it (the table
    /// in `rendergraph/quality.zig`). `error.Unavailable` carries the reason in `antialiasingAvailability`.
    pub fn setAntialiasing(self: *Gfx, mode: Antialiasing) QualityError!void {
        const h = self.graphHost() orelse return error.NoGraph;
        return rg.quality.setAntialiasing(h, mode);
    }

    pub fn antialiasing(self: *Gfx) Antialiasing {
        const h = self.graphHost() orelse return .none;
        return rg.quality.antialiasing(h);
    }

    /// Null when `setAntialiasing(mode)` works now, else the reason.
    pub fn antialiasingAvailability(self: *Gfx, mode: Antialiasing) ?[]const u8 {
        const h = self.graphHost() orelse return "no render graph is loaded";
        return rg.quality.antialiasingAvailability(h, mode);
    }

    pub fn setUpscaler(self: *Gfx, mode: Upscaler) QualityError!void {
        const h = self.graphHost() orelse return error.NoGraph;
        return rg.quality.setUpscaler(h, mode);
    }

    pub fn upscaler(self: *Gfx) Upscaler {
        const h = self.graphHost() orelse return .off;
        return rg.quality.upscaler(h);
    }

    /// Null when `setUpscaler(mode)` works now, else the reason.
    pub fn upscalerAvailability(self: *Gfx, mode: Upscaler) ?[]const u8 {
        const h = self.graphHost() orelse return "no render graph is loaded";
        return rg.quality.upscalerAvailability(h, mode);
    }

    /// Sharpness (0 to 1) of FSR2 or of the resample pass, whichever upscales. Null when neither is in the graph.
    pub fn upscalerSharpness(self: *Gfx) ?f32 {
        const h = self.graphHost() orelse return null;
        return rg.quality.sharpness(h);
    }

    pub fn setUpscalerSharpness(self: *Gfx, value: f32) bool {
        const h = self.graphHost() orelse return false;
        return rg.quality.setSharpness(h, value);
    }

    /// Switches the stage of a 3D effect in the running graph. The scene's
    /// `Environment` and the cameras hold its parameters. `error.Unavailable` (the reason in `stageAvailability`)
    /// when the graph lacks the stage; `addToGraph` puts it in.
    pub fn setStage(self: *Gfx, o: struct { s: Stage, on: bool }) QualityError!void {
        const h = self.graphHost() orelse return error.NoGraph;
        return rg.quality.setStage(h, .{ .s = o.s, .on = o.on });
    }

    pub fn stageEnabled(self: *Gfx, s: Stage) bool {
        const h = self.graphHost() orelse return false;
        return rg.quality.stageEnabled(h, s);
    }

    /// Null when `setStage(s, true)` works now, else the reason.
    pub fn stageAvailability(self: *Gfx, s: Stage) ?[]const u8 {
        const h = self.graphHost() orelse return "no render graph is loaded";
        return rg.quality.stageAvailability(h, s);
    }

    /// Adds the passes `feature` needs to the running graph (see `rendergraph/quality.zig`). Error.Refused
    /// leaves the graph as it was.
    pub fn addToGraph(self: *Gfx, feature: QualityFeature) (rg.quality.AddError || error{NoGraph})!void {
        const h = self.graphHost() orelse return error.NoGraph;
        h.adding_for_game = true;
        defer h.adding_for_game = false;
        return rg.quality.addToGraph(h, feature);
    }

    fn pipeFor(self: *Gfx, key: PipeKey) sg.Pipeline {
        for (self.pipe_cache.items) |e| {
            if (e.key.kind == key.kind and e.key.effect == key.effect and e.key.blend == key.blend and e.key.indexed == key.indexed and e.key.dest.eql(key.dest)) return e.pipe;
        }
        if (self.sh_sprite.id == 0) {
            self.sh_sprite = self.programShader("sprite", shd_sprite.spriteShaderDesc);
            self.sh_sprite_mrt = self.programShader("sprite_mrt", shd_sprite.spriteMrtShaderDesc);
            self.sh_light = self.programShader("light", shd_light.lightShaderDesc);
        }
        if (key.kind == .light2d and self.sh_light2d.id == 0) self.sh_light2d = self.programShader("light2d", shd_light2d.light2dShaderDesc);
        const dst = key.dest;
        var d: sg.PipelineDesc = .{};
        switch (key.kind) {
            .sprite => {
                d = .{ .shader = self.sh_sprite, .layout = spriteLayout(.{ .with_all = true }), .color_count = 1 };
                d.colors[0] = .{ .blend = blendState(key.blend) };
            },
            .sprite_mrt => {
                d = .{ .shader = self.sh_sprite_mrt, .layout = spriteLayout(.{ .with_all = true }), .color_count = 2 };
                d.colors[0] = .{ .blend = blendState(key.blend) };
                d.colors[1] = .{ .blend = blendState(key.blend) };
            },
            .light => {
                var l = sg.VertexLayoutState{};
                l.buffers[0].stride = @sizeOf(Vertex);
                l.attrs[0] = .{ .format = .FLOAT2, .offset = 0 };
                d = .{ .shader = self.sh_light, .layout = l, .color_count = 1 };
                d.colors[0] = .{ .blend = one_one };
            },
            .light2d => {
                var l = sg.VertexLayoutState{};
                l.buffers[0].stride = @sizeOf(Vertex);
                l.attrs[0] = .{ .format = .FLOAT2, .offset = 0 };
                d = .{ .shader = self.sh_light2d, .layout = l, .color_count = 1 };
                d.colors[0] = .{ .blend = one_one };
            },
            .effect => {
                const ed = self.registry.get(key.effect);
                d = .{ .shader = self.effectShader(key.effect), .color_count = 1 };
                if (ed.kind == .inline_quad) d.layout = spriteLayout(.{ .with_all = false });
                d.colors[0] = .{ .blend = blendState(key.blend) };
            },
        }
        if (key.indexed) d.index_type = .UINT32;
        if (!dst.swapchain) {
            d.sample_count = dst.samples;
            d.depth.pixel_format = .NONE;
            if (key.kind == .effect and dst.n == 2) {
                d.color_count = 2;
                d.colors[1] = .{ .blend = blendState(key.blend) };
            }
            for (0..dst.n) |i| d.colors[i].pixel_format = dst.fmt[i];
        }
        const p = sg.makePipeline(d);
        self.pipe_cache.append(alloc, .{ .key = key, .pipe = p }) catch @panic("oom");
        return p;
    }

    /// The size in pixels of the window, or of the image an offscreen run draws instead of one. A headless
    /// run has no window and answers with the size it draws at: the base size of `view_policy` it was made with, or
    /// the size of `setHeadlessSize`.
    pub fn windowSize(self: *Gfx) m.Size {
        if (self.offscreen) return self.fixed_size orelse .{ .w = self.fb_w, .h = self.fb_h };
        if (self.headless) return .{ .w = self.fb_w, .h = self.fb_h };
        return .{ .w = sapp.width(), .h = sapp.height() };
    }

    /// Pixels per point of the window, or of the image an offscreen run draws instead of one. 1 in a
    /// headless run.
    pub fn windowScale(self: *Gfx) f32 {
        if (self.offscreen) return self.offscreen_scale;
        return if (self.headless) 1 else sapp.dpiScale();
    }

    /// The pixel format of the window's colour image. `.NONE` in a headless run, which has no window.
    pub fn windowFormat(self: *Gfx) sg.PixelFormat {
        if (self.headless) return .NONE;
        return self.environment().defaults.color_format;
    }

    fn loadGraph(self: *Gfx, src: GraphSource) bool {
        var d: rg.schema.Diag = .{};
        self.uniform_gen = 0;
        self.host = rg.host.Host.init(alloc, &self.registry, src, &.{Rect.r(0, 0, 1, 1)}, &d) catch |err| {
            log.err("gfx: cannot load the render graph ({s}):\n{s}", .{ @errorName(err), d.message() });
            return false;
        };
        return true;
    }

    /// Loads and checks the graph without a GPU (headless runs). Returns false after printing why not.
    pub fn setupHeadless(self: *Gfx, src: GraphSource) bool {
        if (!self.loadGraph(src)) return false;
        if (self.host) |*h| for (h.plan.warnings) |wmsg| log.warn("gfx: warning: {s}\n", .{wmsg});
        return true;
    }

    /// The canvas of a layer of the graph. For a layer with `per_output`, the one of output 0.
    /// An unknown name logs once and returns a canvas that is never drawn.
    pub fn layer(self: *Gfx, name: []const u8) *Canvas {
        return self.layerFor(name, 0);
    }

    /// The canvas of `name` for `output`. Layers without `per_output` have one canvas for all outputs.
    pub fn layerFor(self: *Gfx, name: []const u8, output: u8) *Canvas {
        return self.tryLayer(name, output) orelse {
            for (self.warned_layers.items) |w| if (std.mem.eql(u8, w, name)) return &self.sink;
            self.warned_layers.append(alloc, alloc.dupe(u8, name) catch @panic("oom")) catch @panic("oom");
            log.warn("gfx: the render graph has no layer '{s}'; draws to it are dropped\n", .{name});
            return &self.sink;
        };
    }

    /// The number of outputs the graph draws (1 before a graph is loaded).
    pub fn outputCount(self: *Gfx) u8 {
        const h = &(self.host orelse return 1);
        return h.plan.outputs;
    }

    pub fn layerIsPerOutput(self: *Gfx, name: []const u8) bool {
        const h = &(self.host orelse return false);
        const li = h.plan.layerIndex(name) orelse return false;
        return h.plan.layers[li].per_output;
    }

    pub fn tryLayer(self: *Gfx, name: []const u8, output: u8) ?*Canvas {
        const h = &(self.host orelse return null);
        const li = h.plan.layerIndex(name) orelse return null;
        const per = h.plan.layers[li].per_output;
        return &self.canvases[@as(usize, li) * pl.max_outputs + (if (per) @min(output, pl.max_outputs - 1) else 0)];
    }

    /// Adds the polygon `points` as occluder segments of this frame, for the soft lights. The points are copied.
    /// `context` marks a shadow caster of the editor's context preview.
    pub fn addOccluder(self: *Gfx, o: struct { points: []const Vec2, closed: bool = true, shadow_layers: u32, context: bool = false }) void {
        if (o.points.len < 2) return;
        for (o.points[0 .. o.points.len - 1], o.points[1..]) |a, b| self.occluder_segments.append(alloc, .{ .a = a, .b = b, .mask = o.shadow_layers, .context = o.context }) catch return;
        if (o.closed and o.points.len > 2) self.occluder_segments.append(alloc, .{ .a = o.points[o.points.len - 1], .b = o.points[0], .mask = o.shadow_layers, .context = o.context }) catch return;
    }

    /// The colour the `modulate` of a pass takes in this frame.
    pub const FrameModulate = struct {
        color: Color,
        /// The index of "<pass>.modulate" in the uniforms of the graph's plan, and the plan it counts in.
        uniform: u32,
        generation: u32,
    };

    /// Draws pass `pass` with `color` as its `modulate` in this frame only. The uniform "<pass>.modulate" keeps its
    /// value, and the next frame draws with it again unless this is called again. The last call of a frame for a
    /// pass wins. `error.UnknownUniform` when the graph has no pass of that name with a `modulate` of four numbers.
    pub fn setFrameModulate(self: *Gfx, o: struct { pass: []const u8, color: Color }) error{ UnknownUniform, OutOfMemory }!void {
        const h = &(self.host orelse return error.UnknownUniform);
        var nm: [128]u8 = undefined;
        const name = std.mem.print(&nm, "{s}.modulate", .{o.pass}) catch return error.UnknownUniform;
        const at = h.plan.uniformIndex(name) orelse return error.UnknownUniform;
        var held: [16]f32 = undefined;
        const n = (h.plan.getUniform(self.registry.slice(), at, &held) catch return error.UnknownUniform).len;
        if (n != 4) return error.UnknownUniform;
        try self.frame_modulates.append(alloc, .{ .color = o.color, .uniform = at, .generation = h.generation });
    }

    pub const UniformError = error{ UnknownUniform, WrongSize };

    /// A uniform field of a fullscreen or present pass, or a parameter of a `.material` file, from `uniform`. It stays
    /// valid across reloads of the graph and its materials, and names the field of the same name in the new graph.
    pub const Uniform = struct {
        index: u32,

        fn materialSplit(name: []const u8) ?usize {
            const at = std.mem.findLast(u8, name, ".material.") orelse return null;
            return at + ".material".len;
        }
    };

    /// The handle of the uniform field "<pass name>.<field>", or of the parameter "<material path>.<parameter>" of a
    /// `.material` file, such as "materials/water.material.float_pos", for `setUniform` and `getUniform`. Look it up
    /// once and keep it. A material parameter is the value every mesh and pass that draws with the material uses; a
    /// material the graph does not name loads here. A name the graph or the material does not have is
    /// `error.UnknownUniform`.
    pub fn uniform(self: *Gfx, name: []const u8) error{ UnknownUniform, OutOfMemory }!Uniform {
        for (self.uniform_names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) return .{ .index = @intCast(i) };
        const h = &(self.host orelse return error.UnknownUniform);
        var at: ?u32 = null;
        if (Uniform.materialSplit(name)) |split| {
            _ = self.ensureMaterial(name[0..split]) orelse return error.UnknownUniform;
            const mat = h.findMaterial(name[0..split]) orelse return error.UnknownUniform;
            if (mat.getLive(name[split + 1 ..]) == null) return error.UnknownUniform;
        } else {
            at = h.plan.uniformIndex(name) orelse return error.UnknownUniform;
        }
        const own = try alloc.dupe(u8, name);
        errdefer alloc.free(own);
        try self.uniform_names.append(alloc, own);
        errdefer _ = self.uniform_names.pop();
        try self.uniform_slots.append(alloc, if (self.uniform_gen == h.generation) at else null);
        return .{ .index = @intCast(self.uniform_names.items.len - 1) };
    }

    const MaterialParam = struct { host: *rg.host.Host, material: []const u8, field: []const u8, value: []const f32 };

    fn materialParam(self: *Gfx, u: Uniform) UniformError!?MaterialParam {
        const name = self.uniform_names.items[u.index];
        const split = Uniform.materialSplit(name) orelse return null;
        const h = &(self.host orelse return error.UnknownUniform);
        const mat = h.findMaterial(name[0..split]) orelse return error.UnknownUniform;
        const value = mat.getLive(name[split + 1 ..]) orelse return error.UnknownUniform;
        return .{ .host = h, .material = name[0..split], .field = name[split + 1 ..], .value = value };
    }

    fn uniformSlot(self: *Gfx, u: Uniform) UniformError!struct { plan: *rg.plan.Plan, index: u32 } {
        const h = &(self.host orelse return error.UnknownUniform);
        if (self.uniform_gen != h.generation) {
            for (self.uniform_names.items, self.uniform_slots.items) |n, *slot| slot.* = h.plan.uniformIndex(n);
            self.uniform_gen = h.generation;
        }
        return .{ .plan = &h.plan, .index = self.uniform_slots.items[u.index] orelse return error.UnknownUniform };
    }

    /// Sets uniform `u`. `value` is a float, a `Vec2`, `Vec3`, `Vec4`, `Color` or `Mat4`, an array of one of these, or
    /// a slice of floats; it has the field's numbers, element by element (a `mat4` column by column). The value stays
    /// until it is set again; a material parameter stays until the material loads again or the editor stops the game,
    /// and a Save in the editor writes the file's value, not this one.
    pub fn setUniform(self: *Gfx, u: Uniform, value: anytype) UniformError!void {
        const T = @TypeOf(value);
        var buf: [if (T == []const f32 or T == []f32) 0 else floatCount(T)]f32 = undefined;
        const vals: []const f32 = if (comptime (T == []const f32 or T == []f32)) value else blk: {
            flattenValue(value, &buf);
            break :blk &buf;
        };
        if (try self.materialParam(u)) |mp| {
            if (mp.value.len != vals.len) return error.WrongSize;
            _ = mp.host.setMaterialLive(.{ .material = mp.material, .field = mp.field, .vals = vals });
            return;
        }
        const at = try self.uniformSlot(u);
        return at.plan.setUniform(self.registry.slice(), at.index, vals);
    }

    /// The value of uniform `u` in `out`, which holds at least its numbers, for tools and tests. Returns the part of
    /// `out` written.
    pub fn getUniform(self: *Gfx, u: Uniform, out: []f32) UniformError![]f32 {
        if (try self.materialParam(u)) |mp| {
            if (out.len < mp.value.len) return error.WrongSize;
            @memcpy(out[0..mp.value.len], mp.value);
            return out[0..mp.value.len];
        }
        const at = try self.uniformSlot(u);
        return at.plan.getUniform(self.registry.slice(), at.index, out);
    }

    fn environment(self: *Gfx) sg.Environment {
        return if (self.offscreen) self.off_env else sglue.environment();
    }

    /// Creates the device of an offscreen run for frames of `w` x `h` pixels. Call before `setup`.
    /// Prints why and returns false when there is none.
    pub fn createOffscreenDevice(self: *Gfx, w: i32, h: i32) bool {
        const defaults: sg.EnvironmentDefaults = .{ .color_format = .BGRA8, .depth_format = .DEPTH, .sample_count = 1 };
        if (comptime build_options.vk_native) {
            if (offscreen_vk.offscreen_vk_create(w, h, &self.vk_info) != 1) {
                log.err("gfx: no Vulkan 1.3 device with descriptor buffers for an offscreen run\n", .{});
                return false;
            }
            const i = self.vk_info;
            self.off_env = .{ .defaults = defaults, .vulkan = .{ .instance = i.instance, .physical_device = i.physical_device, .device = i.device, .queue = i.queue, .queue_family_index = i.queue_family_index } };
            log.info("gfx: offscreen Vulkan device {s}\n", .{std.mem.sliceTo(&i.device_name, 0)});
            return true;
        }
        if (comptime offscreenSupported()) {
            const dev = MTLCreateSystemDefaultDevice() orelse {
                log.err("gfx: no Metal device for an offscreen run\n", .{});
                return false;
            };
            self.off_env = .{ .defaults = defaults, .metal = .{ .device = dev } };
            return true;
        }
        return false;
    }

    fn shotImage(self: *Gfx) bool {
        return self.fixed_size != null and !(self.offscreen and self.is_vk);
    }

    /// Starts the graphics device with room for `buffer_pool_size` GPU buffers, `image_pool_size` images,
    /// `view_pool_size` views and `uniform_buffer_size` bytes of uniforms a frame, and loads the render graph
    /// `graph`. A headless run has neither: `setupHeadless`.
    pub fn setup(self: *Gfx, o: struct { graph: GraphSource, buffer_pool_size: u32, image_pool_size: u32, view_pool_size: u32, uniform_buffer_size: u32 }) void {
        if (self.headless) return;
        const src = o.graph;
        sg.setup(.{ .environment = self.environment(), .logger = .{ .func = sokol.log.func }, .uniform_buffer_size = @intCast(o.uniform_buffer_size), .buffer_pool_size = @intCast(o.buffer_pool_size), .view_pool_size = @intCast(o.view_pool_size), .image_pool_size = @intCast(o.image_pool_size), .shader_pool_size = 256, .pipeline_pool_size = 256, .vulkan = vulkan_desc });
        self.white_tex = textureFromPixels(1, 1, &white_pixel, .RGBA8);
        self.smp_clamp = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.smp_nearest = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.material_samplers.clearRetainingCapacity();
        self.smp_repeat = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT });
        self.smp_repeat_x = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .CLAMP_TO_EDGE });
        self.smp_repeat_y = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .REPEAT });
        self.vbuf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = first_verts * @sizeOf(Vertex) });
        self.ibuf = sg.makeBuffer(.{ .usage = .{ .index_buffer = true, .write_transient = true }, .size = first_indices * @sizeOf(u32) });
        self.ibuf_cap = first_indices;
        self.is_metal = switch (sg.queryBackend()) {
            .METAL_MACOS, .METAL_IOS, .METAL_SIMULATOR => true,
            else => false,
        };
        self.is_gl_timer = sg.queryBackend() == .GLCORE and @import("builtin").os.tag == .linux;
        if (gl_capture and sg.queryBackend() == .GLCORE) self.detectSoftwareRenderer();
        if (build_options.vk_native and sg.queryBackend() == .VULKAN) {
            const env = self.environment().vulkan;
            gpu_vk_init(env.instance, env.physical_device, env.device, env.queue, env.queue_family_index);
            self.is_vk = true;
        }
        self.origin_top_left = sg.queryFeatures().origin_top_left;
        self.max_samples = queryMaxSamples();
        if (!sg.queryFeatures().compute or sg.queryLimits().max_storage_image_bindings_per_stage < 4) {
            log.err("gfx: this graphics device has no compute shaders with four storage images per stage, which the engine needs\n", .{});
            std.process.exit(1);
        }
        self.registry.uniform_limits = fxm.UniformLimits.of(.{
            .backend = sg.queryBackend(),
            .gl_vertex_components = sg.queryLimits().gl_max_vertex_uniform_components,
            .vk_uniform_range = if (build_options.vk_native and self.is_vk) @intCast(@max(gpu_vk_max_uniform_buffer_range(), 0)) else 0,
            .uniform_buffer_size = o.uniform_buffer_size,
        });
        self.uniforms = Uniforms.of(.{ .backend = sg.queryBackend(), .size = o.uniform_buffer_size });
        if (!self.loadGraph(src)) std.process.exit(1);
        self.host.?.caps = .{ .max_samples = self.max_samples, .sdfgi_unsupported = if (sg.queryBackend() == .GLCORE) sdfgi_needs else null };
        self.activate();
        if (prof.enabled) {
            sg.enableStats();
            prof.Stats.overlayInit();
        }
    }

    fn gpuTiming(self: *Gfx) bool {
        return prof.enabled and (self.is_metal or self.is_gl_timer or self.is_vk);
    }

    fn timerQueue(self: *Gfx) ?*const anyopaque {
        return if (self.is_metal) sg.mtlCommandQueue() else null;
    }

    /// Start of a rendered frame, before any sokol call. Pairs with the commit in `endFrame`.
    pub fn gpuTimerBegin(self: *Gfx) void {
        if (!self.headless and self.gpuTiming()) gpu_timer_begin(self.timerQueue());
    }

    pub fn fbSize(self: *Gfx) m.Size {
        return .{ .w = self.fb_w, .h = self.fb_h };
    }

    pub fn featureUnsupported(self: *Gfx, feature: QualityFeature) ?[]const u8 {
        return if (feature == .sdfgi) self.sdfgiUnsupported() else null;
    }

    pub fn sdfgiUnsupported(self: *Gfx) ?[]const u8 {
        const h = self.graphHost() orelse return null;
        return h.caps.sdfgi_unsupported;
    }

    fn detectSoftwareRenderer(self: *Gfx) void {
        const raw = glGetString(0x1F01) orelse return;
        const name = std.mem.span(raw);
        const n = @min(name.len, self.renderer_buf.len);
        @memcpy(self.renderer_buf[0..n], name[0..n]);
        for ([_][]const u8{ "llvmpipe", "softpipe", "swrast", "software rasterizer" }) |soft| {
            if (std.ascii.findIgnoreCase(self.renderer_buf[0..n], soft) != null) {
                self.software_renderer = self.renderer_buf[0..n];
                log.warn("gfx: warning: OpenGL renders in software ({s}), not on the graphics card\n", .{self.renderer_buf[0..n]});
                return;
            }
        }
    }

    pub fn backendName(self: *Gfx) []const u8 {
        if (self.headless) return "headless";
        return @tagName(sg.queryBackend());
    }

    fn activate(self: *Gfx) void {
        const h = &(self.host.?);
        for (&self.slot_sets) |*set| {
            for (set.*) |*t| t.destroy();
            if (set.len > 0) alloc.free(set.*);
            set.* = alloc.alloc(Target, h.plan.slots.len) catch @panic("oom");
            @memset(set.*, .{});
        }
        self.slot_imgs = self.slot_sets[0];
        for (&self.hist_sets) |*set| {
            for (set.*) |*hs| hs.destroy();
            if (set.len > 0) alloc.free(set.*);
            set.* = alloc.alloc(HistSet, h.plan.steps.len) catch @panic("oom");
            @memset(set.*, .{});
        }
        for (&self.smaa_sets) |*set| {
            for (set.*) |*ss| ss.destroy();
            if (set.len > 0) alloc.free(set.*);
            set.* = alloc.alloc(SmaaSet, h.plan.steps.len) catch @panic("oom");
            @memset(set.*, .{});
        }
        for (&self.fsr2_sets) |*set| {
            for (set.*) |*fc| fc.destroy();
            if (set.len > 0) alloc.free(set.*);
            set.* = alloc.alloc(fsr2.Context, h.plan.steps.len) catch @panic("oom");
            @memset(set.*, .{});
        }
        if (self.rt_steps.len > 0) alloc.free(self.rt_steps);
        const plan = &h.plan;
        for (plan.warnings) |wmsg| log.warn("gfx: warning: {s}\n", .{wmsg});
        self.rt_steps = alloc.alloc(RtStep, plan.steps.len) catch @panic("oom");
        self.r3d.beginPrepare();
        self.lights2d.soft_used = false;
        for (plan.steps, self.rt_steps) |st, *rt| {
            rt.* = .{};
            switch (st.data) {
                .canvas => |cs| {
                    var fmts: [2]sg.PixelFormat = undefined;
                    for (cs.targets[0..cs.n_targets], 0..) |t, i| fmts[i] = dest(plan, t);
                    var d = Dest.of(fmts[0..cs.n_targets]);
                    d.samples = self.slotSamples(plan, cs.targets[0].slot);
                    const kind: PipeKind = if (cs.n_targets == 2) .sprite_mrt else .sprite;
                    rt.sprite = SpritePipes.make(self, kind, d);
                    for (self.registry.slice(), 0..) |e, ei| {
                        if (e.kind != .inline_quad or rt.n_fx == max_inline) continue;
                        rt.fx_id[rt.n_fx] = @intCast(ei);
                        rt.fx_pipe[rt.n_fx] = self.pipeFor(.{ .kind = .effect, .effect = @intCast(ei), .blend = e.blend, .dest = d });
                        rt.n_fx += 1;
                    }
                },
                .scene3d => |ss| self.r3d.prepareStep(self, plan, ss, plan.passes[st.pass].on),
                .lights => |ls| {
                    rt.pipe = self.pipeFor(.{ .kind = if (ls.soft) .light2d else .light, .dest = Dest.of(&.{dest(plan, ls.target)}) });
                    if (ls.soft) self.lights2d.soft_used = true;
                },
                .fullscreen => |fs| {
                    const fmt = dest(plan, fs.target);
                    if (fs.fsr2) {
                        if (self.fsr2_resample_pipe.id == 0) self.fsr2_resample_pipe = self.makeResamplePipe(fmt);
                        continue;
                    }
                    const d = if (fs.history) Dest.of(&.{ fmt, fmt }) else Dest.of(&.{fmt});
                    rt.pipe = self.pipeFor(.{ .kind = .effect, .effect = fs.effect, .blend = fs.blend, .dest = d });
                },
                .present => |ps| {
                    if (ps.smaa) _ = self.smaa.pipelines();
                    rt.pipe = self.pipeFor(.{ .kind = .effect, .effect = ps.effect, .blend = ps.blend, .dest = Dest.swap() });
                    rt.pipe_off = self.pipeFor(.{ .kind = .effect, .effect = ps.effect, .blend = ps.blend, .dest = Dest.of(&.{.RGBA8}) });
                    rt.sprite_swap = SpritePipes.make(self, .sprite, Dest.swap());
                    rt.sprite = SpritePipes.make(self, .sprite, Dest.of(&.{.RGBA8}));
                },
            }
        }
        self.active_gen = h.generation;
        self.inline_added = false;
    }

    fn realizeSlots(self: *Gfx) void {
        const plan = &self.host.?.plan;
        for (plan.slots, self.slot_imgs) |s, *img| {
            const px = s.size.pixels(self.fb_w, self.fb_h);
            img.storage = s.storage and profile.has3d;
            img.depth_resolve = s.depth_resolve;
            img.makeMs(px.w, px.h, sgFormat(s.format), self.effectiveSamples(s.samples, s.format));
        }
    }

    /// Sets the part of the window each output fills (fractions, 1 to 4 outputs). A change of the output
    /// count recompiles the graph.
    pub fn setOutputs(self: *Gfx, viewports: []const Rect) void {
        const h = &(self.host orelse return);
        if (viewports.len == 0 or viewports.len > pl.max_outputs) return;
        var same = h.plan.outputs == viewports.len;
        if (same) for (viewports, 0..) |v, i| {
            const o = h.plan.viewports[i];
            if (v.pos.x != o.pos.x or v.pos.y != o.pos.y or v.size.x != o.size.x or v.size.y != o.size.y) same = false;
        };
        if (same) return;
        if (!h.setOutputs(viewports)) log.err("gfx: cannot compile the render graph for {d} outputs:\n{s}", .{ viewports.len, h.diag.message() });
    }

    pub fn setOutputView(self: *Gfx, output: u8, v: OutputView) void {
        if (output < pl.max_outputs) self.out_views[output] = v;
    }

    pub fn outputView(self: *Gfx, output: u8) OutputView {
        return self.out_views[@min(output, pl.max_outputs - 1)];
    }

    /// Sets the view of output 0: `center` is the world point at the middle of the screen, `zoom`
    /// scales the world (2 shows half as much, twice as large). Screen-space passes ignore it.
    pub fn setView(self: *Gfx, center: Vec2, zoom: f32) void {
        self.out_views[0].center = center;
        self.out_views[0].zoom = zoom;
    }

    fn ensureShotDepth(self: *Gfx, w: i32, h: i32) sg.View {
        if (self.shot_depth.img.id != 0 and self.shot_depth.w == w and self.shot_depth.h == h) return self.shot_depth.view;
        if (self.shot_depth.img.id != 0) {
            sg.destroyView(self.shot_depth.view);
            sg.destroyImage(self.shot_depth.img);
        }
        self.shot_depth.img = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = w, .height = h, .pixel_format = self.environment().defaults.depth_format, .sample_count = 1 });
        self.shot_depth.view = sg.makeView(.{ .depth_stencil_attachment = .{ .image = self.shot_depth.img } });
        self.shot_depth.w = w;
        self.shot_depth.h = h;
        return self.shot_depth.view;
    }

    /// Reads the window's pixels into a PNG at `path` (GL). Call inside the pass that drew the window.
    pub fn captureNow(self: *Gfx, path: []const u8) void {
        if (self.headless) return;
        if (self.is_vk) return; // read back after the frame is submitted instead
        if (gl_capture and sg.queryBackend() == .GLCORE) captureGlSized(path, sapp.width(), sapp.height()) else log.err("gfx: screenshots are not supported on {s}\n", .{@tagName(sg.queryBackend())});
    }

    /// Asks for view `slot` in the next frame. Call it while building the interface; a panel that is
    /// not visible simply does not ask, and the view is not drawn. Slot `game_view_set` is the game view: its
    /// size is the window the game is laid out for, so the editor asks for it every frame, with `draw` off
    /// while its panel is not visible. `scene_view_set` is the Scene view and `preview_view_set` the picture
    /// of one camera of the scene.
    pub fn requestView(self: *Gfx, slot: ViewSet, r: ViewRequest) void {
        const vs = &self.view_slots[slot];
        vs.req = r;
        vs.want = r.draw and !self.view_hidden[slot];
    }

    pub fn viewRequest(self: *Gfx, slot: ViewSet) ViewRequest {
        return self.view_slots[slot].req;
    }

    /// The image of a view as drawn by the last frame, for `sokol.imgui.imtextureid`. Null before the first.
    pub fn viewImage(self: *Gfx, slot: ViewSet) ?sg.View {
        const t = self.view_slots[slot].target;
        return if (t.img.id == 0) null else t.tex;
    }

    /// True when the images of this graph come out upside down in an ImGui image (OpenGL).
    pub fn viewFlipped(self: *Gfx) bool {
        return !self.origin_top_left;
    }

    fn applyViewSizes(self: *Gfx) void {
        for (&self.view_slots) |*vs| {
            vs.active = vs.want and vs.req.w > 0 and vs.req.h > 0;
            vs.want = false;
            if (vs.active) {
                vs.run_w = vs.req.w;
                vs.run_h = vs.req.h;
                vs.target.make(vs.run_w, vs.run_h, .RGBA8);
            }
        }
        const g = self.view_slots[game_view_set].req;
        if (g.w > 0 and g.h > 0) {
            self.fb_w = g.w;
            self.fb_h = g.h;
        }
    }

    /// Draws the whole frame, every frame, into an offscreen image of w x h pixels instead of the
    /// window, so a screenshot has the same size and the same pixels on every display. The window shows
    /// that image scaled to fit. Metal only, and not with the editor, which has its own views: on other backends
    /// the frame is drawn into the window as before and a screenshot is the size of the window.
    /// In an offscreen run, on Metal and Vulkan, it is the size of the image that stands in for the
    /// window (`windowSize`), with the editor too.
    pub fn setFixedSize(self: *Gfx, size: m.Size) void {
        if (self.headless) return;
        if (self.offscreen) {
            self.fixed_size = size;
            return;
        }
        if (self.editor_mode) return;
        if (!self.is_metal) {
            log.warn("gfx: a fixed frame size needs Metal, drawing at the size of the window\n", .{});
            return;
        }
        self.fixed_size = size;
    }

    /// Saves the final image of the next rendered frame, HUD included and profiler overlay excluded,
    /// at framebuffer resolution, as a PNG at `path`. Up to four requests queue; one is served per frame.
    /// Works on Metal (offscreen copy and blit readback) and on the GL build (glReadPixels).
    pub fn requestScreenshot(self: *Gfx, path: []const u8) void {
        if (self.headless) return;
        if (path.len == 0 or path.len >= self.shot_paths[0].len) {
            log.err("gfx: screenshot path is empty or too long\n", .{});
            return;
        }
        if (self.shot_count == shot_slots) {
            log.warn("gfx: screenshot queue full, dropping {s}\n", .{path});
            return;
        }
        const slot = (self.shot_head + self.shot_count) % shot_slots;
        @memcpy(self.shot_paths[slot][0..path.len], path);
        self.shot_lens[slot] = @intCast(path.len);
        self.shot_count += 1;
    }

    pub fn screenshotPending(self: *Gfx) bool {
        return self.shot_count > 0;
    }

    fn shotPeek(self: *Gfx) ?[]const u8 {
        if (self.shot_count == 0) return null;
        return self.shot_paths[self.shot_head][0..self.shot_lens[self.shot_head]];
    }

    fn shotPop(self: *Gfx) void {
        self.shot_head = (self.shot_head + 1) % shot_slots;
        self.shot_count -= 1;
    }

    /// The swapchain of the window for `sg.beginPass`. Every pass on the window takes it from here.
    pub fn frameSwapchain(self: *Gfx) sg.Swapchain {
        if (self.is_vk and self.vk_swapchain_taken) return self.vk_swapchain;
        if (self.offscreen) {
            offscreen_vk.acquire();
            self.vk_swapchain = offscreen_vk.swapchain(&self.vk_info, self.fixed_size.?.w, self.fixed_size.?.h);
            self.vk_swapchain_taken = true;
            return self.vk_swapchain;
        }
        const sc = sglue.swapchain();
        if (self.is_vk) {
            self.vk_swapchain = sc;
            self.vk_swapchain_taken = true;
        }
        return sc;
    }

    fn readbackVulkan(self: *Gfx, path: []const u8) void {
        if (!build_options.vk_native) return;
        const sw = self.vk_swapchain;
        const sc = sw.vulkan;
        const w = sw.width;
        const h = sw.height;
        const n: usize = @intCast(w * h * 4);
        const px = alloc.alloc(u8, n) catch return;
        defer alloc.free(px);
        const bgra: c_int = @intFromBool(sw.color_format == .BGRA8);
        if (gpu_vk_read_swapchain_rgba8(sc.render_image, sc.render_finished_semaphore, w, h, bgra, px.ptr) != 1) {
            log.err("gfx: screenshot readback failed\n", .{});
            return;
        }
        writePng(.{ .path = path, .px = px, .w = w, .h = h, .flip = false });
    }

    /// Frees the Vulkan timer objects. Call before `sg.shutdown`, which destroys the device.
    pub fn shutdownTimer(self: *Gfx) void {
        if (build_options.vk_native and self.is_vk) gpu_vk_shutdown();
    }

    fn readbackMetal(self: *Gfx, path: []const u8, bgra: bool) void {
        const info = sg.mtlQueryImageInfo(self.rt_shot.img);
        const tex = info.tex[@intCast(info.active_slot)];
        const n: usize = @intCast(self.rt_shot.w * self.rt_shot.h * 4);
        const px = alloc.alloc(u8, n) catch return;
        defer alloc.free(px);
        if (gpu_read_texture_rgba8(sg.mtlCommandQueue(), tex, self.rt_shot.w, self.rt_shot.h, px.ptr) != 1) {
            log.err("gfx: screenshot readback failed\n", .{});
            return;
        }
        if (bgra) {
            var i: usize = 0;
            while (i + 3 < px.len) : (i += 4) std.mem.swap(u8, &px[i], &px[i + 2]);
        }
        writePng(.{ .path = path, .px = px, .w = self.rt_shot.w, .h = self.rt_shot.h, .flip = false });
    }

    /// Call at the start of a rendered frame: reloads a changed graph file, resizes and clears all canvases.
    pub fn beginFrame(self: *Gfx) void {
        self.frame_count += 1;
        if (!self.headless) {
            self.fb_w = if (self.fixed_size) |f| f.w else sapp.width();
            self.fb_h = if (self.fixed_size) |f| f.h else sapp.height();
            if (self.editor_mode) self.applyViewSizes();
        }
        self.frame = self.view_policy.fit(.{ .w = self.fb_w, .h = self.fb_h });
        if (self.host) |*h| {
            if (self.hot_reload and !self.headless) {
                const now_ms: u64 = @intFromFloat(sokol.time.ms(sokol.time.now()));
                switch (h.poll(now_ms)) {
                    .unchanged => {},
                    .reloaded => log.info("gfx: reloaded {s}\n", .{h.source.path orelse h.source.name}),
                    .rejected => log.err("gfx: render graph reload failed, keeping the old graph:\n{s}\n", .{h.diag.message()}),
                }
            }
            for (self.canvases[0 .. h.plan.layers.len * pl.max_outputs]) |*cv| {
                cv.reset();
                cv.white = self.white_tex.view;
                cv.pixel_scale = @as(f32, @floatFromInt(self.frame.h)) / self.frame.canvas.y;
            }
        }
        self.sink.reset();
        self.lights.clearRetainingCapacity();
        self.occluders.clearRetainingCapacity();
        self.occluders_context.clearRetainingCapacity();
        self.occluder_segments.clearRetainingCapacity();
        self.frame_modulates.clearRetainingCapacity();
    }

    fn growIbuf(self: *Gfx, need: usize) void {
        const want: usize = @min(max_verts, std.math.ceilPowerOfTwo(usize, need) catch max_verts);
        if (want <= self.ibuf_cap) return;
        const nb = sg.makeBuffer(.{ .usage = .{ .index_buffer = true, .write_transient = true }, .size = want * @sizeOf(u32) });
        if (sg.queryBufferState(nb) != .VALID) {
            sg.destroyBuffer(nb);
            log.err("gfx: cannot grow the index buffer to {d} indices\n", .{want});
            return;
        }
        sg.destroyBuffer(self.ibuf);
        self.ibuf = nb;
        self.ibuf_cap = want;
    }

    fn growVbuf(self: *Gfx, need: usize) void {
        const want: usize = @min(max_verts, std.math.ceilPowerOfTwo(usize, need) catch max_verts);
        if (want <= self.vbuf_cap) return;
        const nb = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = want * @sizeOf(Vertex) });
        if (sg.queryBufferState(nb) != .VALID) {
            sg.destroyBuffer(nb);
            log.err("gfx: cannot grow the vertex buffer to {d} vertices\n", .{want});
            return;
        }
        sg.destroyBuffer(self.vbuf);
        self.vbuf = nb;
        self.vbuf_cap = want;
        log.info("gfx: vertex buffer grown to {d} vertices ({d} MiB)\n", .{ want, want * @sizeOf(Vertex) >> 20 });
    }

    fn pack(self: *Gfx, cv: *Canvas, views: ?[]const ViewRect) void {
        std.sort.pdq(Cmd, cv.cmds.items, {}, Canvas.lessThan);
        cv.has_ctx = false;
        for (cv.cmds.items) |cmd| cv.has_ctx = cv.has_ctx or cmd.context;
        if (cv.has_ctx) self.ctx_frame = true;
        for (cv.cmds.items) |cmd| {
            if (cmd.effect != 0 or cmd.count == 0) continue;
            for (cv.items.items[cmd.item_first..][0..cmd.item_count]) |*it| {
                it.fv = unpacked;
                const seen = if (views) |vs| blk: {
                    for (vs) |v| if (v.sees(it.*)) break :blk true;
                    break :blk false;
                } else true;
                if (!seen) continue;
                const vbase: u32 = @intCast(self.frame_verts.items.len);
                self.frame_verts.appendSlice(alloc, cv.verts.items[it.vfirst..][0..it.vcount]) catch @panic("oom");
                it.fv = vbase;
                if (cmd.indexed) {
                    it.fi = @intCast(self.frame_indices.items.len);
                    self.frame_indices.ensureUnusedCapacity(alloc, it.icount) catch @panic("oom");
                    for (cv.indices.items[it.ifirst..][0..it.icount]) |i| self.frame_indices.appendAssumeCapacity(i - it.vfirst + vbase);
                }
            }
        }
    }

    fn flatten(self: *Gfx, cv: *Canvas, out: *std.ArrayList(Batch), all: *std.ArrayList(Batch)) void {
        self.pack(cv, null);
        cv.build(.{ .view = null, .slot = 0, .out = out, .all = all, .stats = &self.cull_stats });
    }

    fn showsContext(self: *Gfx, r: Run) bool {
        return self.ctx_frame and self.editor_mode and r.set == scene_view_set;
    }

    fn computeGeo(self: *Gfx, plan: *const pl.Plan, dst: *[pl.max_outputs]OutGeo, r: Run) void {
        for (0..plan.outputs) |o| {
            const vp = plan.viewports[o];
            var v = self.out_views[o];
            if (o == 0) {
                if (r.look) |l| {
                    v.center = l.center;
                    v.zoom = l.zoom;
                }
                if (r.mask) |mk| v.mask = mk;
            }
            const vw = r.fit.canvas.x * vp.size.x;
            const vh = r.fit.canvas.y * vp.size.y;
            const z = v.zoom;
            const x0: i32 = r.fit.x + @as(i32, @intFromFloat(@round(vp.pos.x * @as(f32, @floatFromInt(r.fit.w)))));
            const y0: i32 = r.fit.y + @as(i32, @intFromFloat(@round(vp.pos.y * @as(f32, @floatFromInt(r.fit.h)))));
            const w = pl.viewportPx(vp.size.x, r.fit.w);
            const h = pl.viewportPx(vp.size.y, r.fit.h);
            dst[o] = .{
                .vw = vw,
                .vh = vh,
                .xf_screen = .{ 2.0 / vw, -2.0 / vh, -1.0, 1.0 },
                .xf_world = .{ 2.0 * z / vw, -2.0 * z / vh, (-v.center.x * z + vw * 0.5) * 2.0 / vw - 1.0, 1.0 - (-v.center.y * z + vh * 0.5) * 2.0 / vh },
                .eye = v.center,
                .zoom = z,
                .mask = v.mask,
                .px = .{ x0, y0, w, h },
                .full = x0 == 0 and y0 == 0 and w == r.dest.w and h == r.dest.h,
            };
        }
    }

    fn viewRectOf(self: *Gfx, cv: *const Canvas, g: *const OutGeo, world: bool) ViewRect {
        if (!self.culling or !cv.cull) return ViewRect.all;
        const zoom = if (world) g.zoom else 1;
        const pad = cull_pad / zoom + self.cull_margin + cv.cull_margin;
        if (!world) return .{ .x0 = -pad, .y0 = -pad, .x1 = g.vw + pad, .y1 = g.vh + pad };
        const hw = g.vw * 0.5 / zoom;
        const hh = g.vh * 0.5 / zoom;
        return .{ .x0 = g.eye.x - hw - pad, .y0 = g.eye.y - hh - pad, .x1 = g.eye.x + hw + pad, .y1 = g.eye.y + hh + pad };
    }

    fn needView(self: *Gfx, o: struct { cid: u16, g: *const OutGeo, world: bool }) void {
        const r = self.viewRectOf(&self.canvases[o.cid], o.g, o.world);
        const cur = &self.canvas_views[o.cid][o.g.slot];
        cur.* = if (cur.*) |old| (if (old.eql(r)) r else ViewRect.all) else r;
    }

    fn packCanvases(self: *Gfx, plan: *const pl.Plan, runs: []const Run) void {
        self.cull_stats = .{};
        for (&self.canvas_views) |*row| row.* = @splat(null);
        for (runs, 0..) |r, ri| {
            for (plan.steps) |st| {
                if (self.editor_mode and st.output != 0) continue;
                const g = &self.geos[ri][st.output];
                switch (st.data) {
                    .canvas => |cs| if (plan.passes[st.pass].on and pl.visible(cs, g.mask)) self.needView(.{ .cid = cs.canvas, .g = g, .world = cs.space == .world }),
                    .present => |ps| if (r.overlays) for (ps.overlay[0..ps.n_overlay]) |cid| self.needView(.{ .cid = cid, .g = g, .world = false }),
                    else => {},
                }
            }
        }
        for (0..max_canvases) |i| {
            if (!plan.canvas_used[i]) continue;
            const cv = &self.canvases[i];
            var rects: [max_slots]ViewRect = undefined;
            var n: usize = 0;
            for (self.canvas_views[i]) |v| if (v) |r| {
                rects[n] = r;
                n += 1;
            };
            self.pack(cv, rects[0..n]);
            for (self.canvas_views[i], 0..) |v, slot| if (v) |r| cv.build(.{ .view = r, .slot = slot, .out = &self.batches[i][slot], .all = &self.batches_all[i][slot], .stats = &self.cull_stats });
        }
    }

    fn pushQuad(self: *Gfx, p0: Vec2, e: Vec2) u32 {
        const first: u32 = @intCast(self.frame_verts.items.len);
        const p = [6]Vec2{ p0, v2(e.x, p0.y), e, p0, e, v2(p0.x, e.y) };
        const uv = [6]Vec2{ .{}, v2(1, 0), v2(1, 1), .{}, v2(1, 1), v2(0, 1) };
        for (p, uv) |q, t| self.frame_verts.append(alloc, .{ .x = q.x, .y = q.y, .u = t.x, .v = t.y, .r = 1, .g = 1, .b = 1, .a = 1 }) catch @panic("oom");
        return first;
    }

    fn applyBlocks(self: *Gfx, ed: *const fxm.EffectDesc, pass: ?*const pl.PassInfo, f: Fill) void {
        for (ed.blocks, 0..) |b, bi| {
            if (f.stage) |st| if (b.stage != st) continue;
            const shadow: ?[]const u8 = if (pass) |p| p.blocks[bi].data else null;
            if (self.uniform_scratch.len < b.size) {
                alloc.free(self.uniform_scratch);
                self.uniform_scratch = alloc.alignedAlloc(u8, .@"16", b.size) catch @panic("oom");
            }
            const out = self.uniform_scratch[0..b.size];
            if (shadow) |s| {
                @memcpy(out, s[0..b.size]);
            } else {
                @memset(out, 0);
                for (b.fields) |fl| {
                    if (fl.kind != .user and fl.kind != .per_texel) continue;
                    for (fl.default[0..@min(fl.default.len, fl.floats())], 0..) |v, k| putFloats(out, fl.at(k), &.{v * fl.scale});
                }
            }
            if (pass) |p| if (self.host) |*h| for (self.frame_modulates.items) |fm| {
                if (fm.generation != h.generation) continue;
                const u = h.plan.uniforms[fm.uniform];
                if (&h.plan.passes[u.pass] != p or u.block != bi) continue;
                const fl = b.fields[u.field];
                for ([4]f32{ fm.color.r, fm.color.g, fm.color.b, fm.color.a }, 0..) |v, k| putFloats(out, fl.at(k), &.{v * fl.scale});
            };
            for (b.fields) |fl| switch (fl.kind) {
                .user => if (f.full_ambient and std.mem.eql(u8, fl.name, "modulate")) putFloats(out, fl.offset, &.{ 1, 1, 1, 1 }),
                .flip => putFloats(out, fl.offset, &.{if (self.origin_top_left) 0 else 1}),
                .enabled => putFloats(out, fl.offset, &.{if (f.enabled) 1 else 0}),
                .history_valid => putFloats(out, fl.offset, &.{if (f.history_valid) 1 else 0}),
                .time => putFloats(out, fl.offset, &.{self.time}),
                .debug => putFloats(out, fl.offset, &.{self.r3d.debugMode()}),
                .eye => putFloats(out, fl.offset, &.{ f.eye.x, f.eye.y }),
                .xform => putFloats(out, fl.offset, &f.xform),
                .camera => putFloats(out, fl.offset, &self.r3d.cameraParams()),
                .tonemap => putFloats(out, fl.offset, &self.r3d.tonemapParams()),
                .view => putFloats(out, fl.offset, &self.r3d.viewMatrix()),
                .inv_view_proj => putFloats(out, fl.offset, &self.r3d.invViewProj()),
                .camera_pos => putFloats(out, fl.offset, &self.r3d.cameraPos()),
                .sun_dir => putFloats(out, fl.offset, &self.r3d.sunDir()),
                .sky => putFloats(out, fl.offset, &self.r3d.skyParams()),
                .draw => |d| if (f.draw) |dp| putFloats(out, fl.offset, dp[d .. d + fl.count]),
                .texel => |n| {
                    const view = ed.textures[n].view;
                    if (f.assets) |a| if (self.boundTexture(ed.textures[n], a)) |t| {
                        putFloats(out, fl.offset, &.{ 1.0 / t.w, 1.0 / t.h });
                    };
                    for (f.inputs) |inp| {
                        if (inp.view != view) continue;
                        const img = self.slot_imgs[inp.slot];
                        putFloats(out, fl.offset, &.{ 1.0 / @as(f32, @floatFromInt(img.w)), 1.0 / @as(f32, @floatFromInt(img.h)) });
                    }
                },
                .per_texel => |n| {
                    const view = ed.textures[n].view;
                    for (f.inputs) |inp| {
                        if (inp.view != view) continue;
                        const img = self.slot_imgs[inp.slot];
                        const w: f32 = @floatFromInt(img.w);
                        const h: f32 = @floatFromInt(img.h);
                        for (0..fl.count) |k| {
                            const v = getFloat(out, fl.offset + k * 4);
                            putFloats(out, fl.offset + k * 4, &.{if (k == 0) v / w else if (k == 1) v / h else v});
                        }
                    }
                },
            };
            if (f.counted) self.uniforms.apply(.{ .slot = b.slot, .data = sg.asRange(out) }) else sg.applyUniforms(b.slot, sg.asRange(out));
        }
    }

    fn drawBatches(self: *Gfx, o: struct { list: []const Batch, pipes_for: SpritePipes, xf: [4]f32, rt: ?*const RtStep, g: *const OutGeo, canvas: *const Canvas, world: bool, assets: *Assets }) void {
        var cur: i32 = -1;
        for (o.list) |b| {
            if (b.custom != 0) {
                cur = -1;
                const cu = &o.canvas.customs.items[b.custom - 1];
                const d = o.pipes_for.dest;
                const env = CustomEnv{
                    .gfx = self,
                    .assets = o.assets,
                    .target = .{ .n = d.n, .fmt = d.fmt, .swapchain = d.swapchain, .samples = d.samples },
                    .xform = o.xf,
                };
                cu.draw(cu.data, &env);
                continue;
            }
            if (b.fx != 0) {
                cur = -1;
                const r = o.rt orelse continue;
                const eid: u16 = b.fx - 1;
                for (r.fx_id[0..r.n_fx], r.fx_pipe[0..r.n_fx]) |id, pipe| {
                    if (id != eid) continue;
                    const ed = self.registry.get(eid);
                    sg.applyPipeline(pipe);
                    self.applyBlocks(ed, null, .{ .eye = o.g.eye, .xform = o.xf, .draw = &o.canvas.fx_params.items[b.fx_params], .assets = o.assets, .counted = true });
                    if (!self.uniforms.drawable()) continue;
                    var bind = sg.Bindings{};
                    bind.vertex_buffers[0] = self.vbuf;
                    self.bindMaterial(.{ .ed = ed, .bind = &bind, .assets = o.assets, .fallback = self.smp_clamp });
                    sg.applyBindings(bind);
                    sg.draw(if (o.world) o.g.quad_world else o.g.quad_screen, 6, 1);
                }
                continue;
            }
            const want: i32 = @as(i32, b.pipe_idx) * 2 + @intFromBool(b.indexed);
            if (cur != want) {
                sg.applyPipeline(o.pipes_for.get(self, b.pipe_idx, b.indexed));
                self.uniforms.apply(.{ .slot = shd_sprite.UB_vs_params, .data = sg.asRange(&shd_sprite.VsParams{ .xform = o.xf }) });
                cur = want;
            }
            if (!self.uniforms.drawable()) continue;
            var bind = sg.Bindings{};
            bind.vertex_buffers[0] = self.vbuf;
            if (b.indexed) bind.index_buffer = self.ibuf;
            bind.views[shd_sprite.VIEW_tex] = b.view;
            bind.samplers[shd_sprite.SMP_smp] = switch (b.repeat) {
                .clamp => self.smp_clamp,
                .repeat_xy => self.smp_repeat,
                .repeat_x => self.smp_repeat_x,
                .repeat_y => self.smp_repeat_y,
                .clamp_nearest => self.smp_nearest,
            };
            sg.applyBindings(bind);
            sg.draw(b.first, b.count, 1);
        }
    }

    /// The sampler of the settings `s`, made the first time an effect binds it, so effects with the same settings share
    /// one.
    pub fn sampler(self: *Gfx, s: fxm.Sampler) sg.Sampler {
        for (self.material_samplers.items) |ms| if (std.meta.eql(ms.settings, s)) return ms.sampler;
        const filter = [_]sg.Filter{ .NEAREST, .LINEAR };
        const wrap: sg.Wrap = switch (s.wrap) {
            .clamp => .CLAMP_TO_EDGE,
            .repeat => .REPEAT,
            .mirror => .MIRRORED_REPEAT,
        };
        const made = sg.makeSampler(.{
            .min_filter = filter[@backingInt(s.filter)],
            .mag_filter = filter[@backingInt(s.filter)],
            .mipmap_filter = filter[@backingInt(s.mip_filter)],
            .wrap_u = wrap,
            .wrap_v = wrap,
            .wrap_w = wrap,
            .compare = switch (s.compare) {
                .none => .NEVER,
                .less => .LESS,
                .less_equal => .LESS_EQUAL,
                .equal => .EQUAL,
                .greater_equal => .GREATER_EQUAL,
                .greater => .GREATER,
                .not_equal => .NOT_EQUAL,
                .always => .ALWAYS,
            },
        });
        self.material_samplers.append(alloc, .{ .settings = s, .sampler = made }) catch @panic("oom");
        return made;
    }

    /// Binds what an effect brings itself: its image files, the environment's sky and its samplers. A sampler slot
    /// that takes the layout's sampler gets `fallback`.
    pub fn bindMaterial(self: *Gfx, o: struct { ed: *const fxm.EffectDesc, bind: *sg.Bindings, assets: *Assets, fallback: sg.Sampler }) void {
        for (o.ed.textures) |ts| if (self.boundTexture(ts, o.assets)) |t| {
            o.bind.views[ts.view] = t.view;
        };
        for (o.ed.samplers) |ss| o.bind.samplers[ss.slot] = if (ss.sampler) |s| self.sampler(s) else o.fallback;
    }

    fn boundTexture(self: *Gfx, ts: fxm.TexSlot, assets: *Assets) ?Texture {
        if (ts.fixed.len > 0) return assets.materialTexture(.{ .path = ts.fixed, .srgb = ts.srgb, .mips = ts.mips });
        if (ts.sky) return self.r3d.skyTexture();
        return null;
    }

    fn beginOffscreen(self: *Gfx, att: []const pl.AttachUse) void {
        var pa = sg.PassAction{};
        var at = sg.Attachments{};
        for (att, 0..) |u, i| {
            if (u.clear) |cc| {
                pa.colors[i] = .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } };
            } else {
                pa.colors[i] = .{ .load_action = .LOAD };
            }
            const img = &self.slot_imgs[u.slot];
            at.colors[i] = img.att;
            if (img.samples > 1 and u.resolve) {
                at.resolves[i] = img.res_att;
                pa.colors[i].store_action = .DONTCARE;
            }
        }
        sg.beginPass(.{ .action = pa, .attachments = at });
    }

    fn drawEffectFullscreen(self: *Gfx, o: struct { effect: u16, pass: *const pl.PassInfo, inputs: []const pl.InputUse, pipe: sg.Pipeline, g: *const OutGeo, enabled: bool, unlit: bool, assets: *Assets }) void {
        const ed = self.registry.get(o.effect);
        sg.applyPipeline(o.pipe);
        self.applyBlocks(ed, o.pass, .{ .eye = o.g.eye, .xform = o.g.xf_screen, .inputs = o.inputs, .enabled = o.enabled, .full_ambient = o.unlit and o.effect == @backingInt(fxm.Builtin.composite), .assets = o.assets });
        var bind = sg.Bindings{};
        for (o.inputs) |inp| bind.views[inp.view] = self.slot_imgs[inp.slot].tex;
        for (ed.textures) |ts| if (ts.owned) {
            bind.views[ts.view] = self.owned_view;
        };
        self.bindMaterial(.{ .ed = ed, .bind = &bind, .assets = o.assets, .fallback = self.smp_clamp });
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
    }

    fn runSmaaPasses(self: *Gfx, ps: pl.PresentStep, set: *SmaaSet, pass: *const pl.PassInfo, g: *const OutGeo) sg.View {
        if (comptime !profile.has_smaa) return .{};
        const ed = self.registry.get(ps.effect);
        const inputs = ps.inputs[0..ps.n_inputs];
        var src = self.slot_imgs[ps.inputs[0].slot];
        for (inputs) |inp| if (inp.view == shd_smaa.VIEW_src) {
            src = self.slot_imgs[inp.slot];
        };
        set.edges.make(src.w, src.h, smaa.edges_format);
        set.weights.make(src.w, src.h, smaa.weights_format);
        const pipes = self.smaa.pipelines();
        const lookup = self.smaa.textures();
        const fill = Fill{ .eye = g.eye, .xform = g.xf_screen, .inputs = inputs };
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
        var at = sg.Attachments{};
        at.colors[0] = set.edges.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(pipes.edges);
        self.applyBlocks(ed, pass, fill);
        var bind = sg.Bindings{};
        bind.views[shd_smaa.VIEW_color_tex] = src.tex;
        bind.samplers[shd_smaa.SMP_smp_lin] = self.smp_clamp;
        bind.samplers[shd_smaa.SMP_smp_pt] = self.smp_nearest;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        at.colors[0] = set.weights.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(pipes.weights);
        self.applyBlocks(ed, pass, fill);
        bind = .{};
        bind.views[shd_smaa.VIEW_edges_tex] = set.edges.tex;
        bind.views[shd_smaa.VIEW_area_tex] = lookup.area;
        bind.views[shd_smaa.VIEW_search_tex] = lookup.search;
        bind.samplers[shd_smaa.SMP_smp_lin] = self.smp_clamp;
        bind.samplers[shd_smaa.SMP_smp_pt] = self.smp_nearest;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        return set.weights.tex;
    }

    fn runHistory(self: *Gfx, o: struct { plan: *const pl.Plan, fs: pl.FullscreenStep, hs: *HistSet, rt: *const RtStep, g: *const OutGeo, pass: *const pl.PassInfo, on: bool, reset: bool, assets: *Assets }) void {
        const ed = self.registry.get(o.fs.effect);
        const tgt = &self.slot_imgs[o.fs.target.slot];
        const fmt = sgFormat(o.plan.slots[o.fs.target.slot].format);
        for (&o.hs.img) |*img| {
            const before = img.img.id;
            img.make(tgt.w, tgt.h, fmt);
            if (img.img.id != before) o.hs.valid = false;
        }
        if (o.reset) o.hs.valid = false;
        const read = &o.hs.img[o.hs.cur];
        const write = &o.hs.img[~o.hs.cur];
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .DONTCARE };
        pa.colors[1] = .{ .load_action = .DONTCARE };
        var at = sg.Attachments{};
        at.colors[0] = tgt.att;
        at.colors[1] = write.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(o.rt.pipe);
        self.applyBlocks(ed, o.pass, .{ .eye = o.g.eye, .xform = o.g.xf_screen, .inputs = o.fs.inputs[0..o.fs.n_inputs], .enabled = o.on, .history_valid = o.hs.valid, .assets = o.assets });
        var bind = sg.Bindings{};
        for (o.fs.inputs[0..o.fs.n_inputs]) |inp| bind.views[inp.view] = self.slot_imgs[inp.slot].tex;
        for (ed.textures) |ts| if (ts.history) {
            bind.views[ts.view] = read.tex;
        };
        self.bindMaterial(.{ .ed = ed, .bind = &bind, .assets = o.assets, .fallback = self.smp_clamp });
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        o.hs.cur = ~o.hs.cur;
        o.hs.valid = true;
    }

    fn makeResamplePipe(self: *Gfx, fmt: sg.PixelFormat) sg.Pipeline {
        if (comptime !profile.has3d) return .{};
        var d: sg.PipelineDesc = .{ .shader = self.programShader("resample", shd_resample.resampleShaderDesc), .color_count = 1 };
        d.depth.pixel_format = .NONE;
        d.colors[0].pixel_format = fmt;
        return sg.makePipeline(d);
    }

    fn runFsr2Resample(self: *Gfx, fs: pl.FullscreenStep, pipe: sg.Pipeline) void {
        if (comptime !profile.has3d) return;
        const tgt = &self.slot_imgs[fs.target.slot];
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .DONTCARE };
        var at = sg.Attachments{};
        at.colors[0] = tgt.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyViewport(0, 0, tgt.w, tgt.h, self.origin_top_left);
        sg.applyPipeline(pipe);
        sg.applyUniforms(shd_resample.UB_vs_params, sg.asRange(&shd_resample.VsParams{ .sys_flip = if (self.origin_top_left) 0 else 1 }));
        var color = self.slot_imgs[fs.inputs[0].slot];
        for (fs.inputs[0..fs.n_inputs]) |inp| if (inp.view == 0) {
            color = self.slot_imgs[inp.slot];
        };
        var fp = std.mem.zeroes(shd_resample.FsParams);
        fp.sharpen = 0;
        fp.sys_texel_src = .{ 1.0 / @as(f32, @floatFromInt(color.w)), 1.0 / @as(f32, @floatFromInt(color.h)) };
        fp.sys_enabled = 1;
        sg.applyUniforms(shd_resample.UB_fs_params, sg.asRange(&fp));
        var bind = sg.Bindings{};
        bind.views[shd_resample.VIEW_src] = color.tex;
        bind.samplers[shd_resample.SMP_smp] = self.smp_clamp;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    fn runFsr2(self: *Gfx, o: struct { plan: *const pl.Plan, fs: pl.FullscreenStep, ctx: *fsr2.Context, pass: *const pl.PassInfo, on: bool, reset: bool }) void {
        if (comptime !profile.has3d) return;
        const cam = self.r3d.cameraParams();
        const tgt = &self.slot_imgs[o.fs.target.slot];
        var view_color: sg.View = .{};
        var view_vel: sg.View = .{};
        var view_depth: sg.View = .{};
        var render: m.Size = .{ .w = 0, .h = 0 };
        for (o.fs.inputs[0..o.fs.n_inputs]) |inp| {
            const img = &self.slot_imgs[inp.slot];
            switch (inp.view) {
                0 => {
                    view_color = img.tex;
                    render = .{ .w = img.w, .h = img.h };
                },
                1 => view_vel = img.tex,
                else => view_depth = img.tex,
            }
        }
        const display: m.Size = .{ .w = tgt.w, .h = tgt.h };
        const camera_ok = cam[1] > 0 and cam[2] > 0 and cam[3] > cam[2];
        const can = o.on and camera_ok and render.w > 0 and render.w <= display.w and render.h <= display.h;
        if (!can) {
            self.runFsr2Resample(o.fs, self.fsr2_resample_pipe);
            return;
        }
        const fresh = o.ctx.ensure(&self.r3d.fsr2, render, display);
        var sharp: [1]f32 = undefined;
        var nm: [128]u8 = undefined;
        const name = std.mem.print(&nm, "{s}.sharpness", .{o.pass.name}) catch "";
        const set: ?[]f32 = if (o.plan.uniformIndex(name)) |ui| o.plan.getUniform(self.registry.slice(), ui, &sharp) catch null else null;
        const jit = self.r3d.jitterNdc();
        const ys: f32 = if (self.origin_top_left) -1 else 1;
        o.ctx.dispatch(.{
            .shared = &self.r3d.fsr2,
            .color = view_color,
            .velocity = view_vel,
            .depth = view_depth,
            .output = tgt.store,
            .render = render,
            .display = display,
            .jitter = .{ jit[0] * @as(f32, @floatFromInt(render.w)) * 0.5, ys * jit[1] * @as(f32, @floatFromInt(render.h)) * 0.5 },
            .motion_scale = .{ -1, -ys },
            .near = cam[2],
            .far = cam[3],
            .tan_half_y = cam[1],
            .dt = self.frame_dt,
            .sharpness = if (set) |vals| vals[0] else 0,
            .reset = o.reset or fresh,
        });
    }

    /// The temporal antialiasing of the running graph: null when it has no such pass or the pass is off.
    pub fn taaConfig(self: *Gfx) ?TaaConfig {
        const h = &(self.host orelse return null);
        const plan = &h.plan;
        const si = plan.history_step orelse return null;
        const st = plan.steps[si];
        if (!plan.passes[st.pass].on) return null;
        if (st.data.fullscreen.fsr2) {
            var render: m.Size = .{ .w = 1, .h = 1 };
            for (st.data.fullscreen.inputs[0..st.data.fullscreen.n_inputs]) |inp| if (inp.view == 0) {
                render = plan.slots[inp.slot].size.pixels(self.fb_w, self.fb_h);
            };
            const display = plan.slots[st.data.fullscreen.target.slot].size.pixels(self.fb_w, self.fb_h);
            return .{ .phases = @intCast(@max(1, fsr2.jitterPhaseCount(render.w, display.w))), .size = render, .fsr2 = true };
        }
        var v: [4]f32 = undefined;
        var nm: [128]u8 = undefined;
        const name = std.mem.print(&nm, "{s}.phases", .{plan.passes[st.pass].name}) catch return null;
        const set: ?[]f32 = if (plan.uniformIndex(name)) |ui| plan.getUniform(self.registry.slice(), ui, &v) catch null else null;
        const phases: u32 = if (set) |vals| @intFromFloat(@round(std.math.clamp(vals[0], 1, 16))) else 8;
        const px = plan.slots[st.data.fullscreen.target.slot].size.pixels(self.fb_w, self.fb_h);
        return .{ .phases = phases, .size = px };
    }

    fn runLights(self: *Gfx, rt: *const RtStep, g: *const OutGeo, light_first: u32) void {
        if (self.lights.items.len == 0) return;
        sg.applyPipeline(rt.pipe);
        self.uniforms.apply(.{ .slot = shd_light.UB_vs_params, .data = sg.asRange(&shd_light.VsParams{ .xform = g.xf_world }) });
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = self.vbuf;
        sg.applyBindings(bind);
        var fsp: shd_light.FsParams = std.mem.zeroes(shd_light.FsParams);
        var n: usize = 0;
        for (self.occluders.items) |o| {
            if (n == 48) break;
            fsp.occ[n] = .{ o.pos.x, o.pos.y, o.end().x, o.end().y };
            n += 1;
        }
        if (self.cur_ctx) for (self.occluders_context.items) |o| {
            if (n == 48) break;
            fsp.occ[n] = .{ o.pos.x, o.pos.y, o.end().x, o.end().y };
            n += 1;
        };
        fsp.count = .{ @floatFromInt(n), 0, 0, 0 };
        const z = g.zoom;
        for (self.lights.items, 0..) |l, i| {
            if (l.context and !self.cur_ctx) continue;
            const sx = l.pos.x - g.eye.x;
            const sy = l.pos.y - g.eye.y;
            if (@abs(sx) - l.radius > g.vw * 0.5 / z or @abs(sy) - l.radius > g.vh * 0.5 / z) continue;
            fsp.light = .{ l.pos.x, l.pos.y, l.radius, l.shadow };
            fsp.color = .{ l.color.r * l.intensity, l.color.g * l.intensity, l.color.b * l.intensity, 1 };
            self.uniforms.apply(.{ .slot = shd_light.UB_fs_params, .data = sg.asRange(&fsp) });
            if (!self.uniforms.drawable()) continue;
            sg.draw(light_first + @as(u32, @intCast(i)) * 6, 6, 1);
        }
    }

    fn runSoftLights(self: *Gfx, ls: pl.LightsStep, rt: *const RtStep, g: *const OutGeo, light_first: u32) void {
        (lights2d.Run{
            .gfx = self,
            .pipe = rt.pipe,
            .vbuf = self.vbuf,
            .xf = g.xf_world,
            .eye = g.eye,
            .zoom = g.zoom,
            .w = g.vw,
            .h = g.vh,
            .light_first = light_first,
            .view_quad = g.quad_world,
            .lit = if (ls.lit) |s| self.slot_imgs[s].tex else null,
            .normal = if (ls.normal) |s| self.slot_imgs[s].tex else null,
            .specular = if (ls.specular) |s| self.slot_imgs[s].tex else null,
            .flipped = !self.origin_top_left,
            .ctx = self.cur_ctx,
            .view = g.shadow_view,
        }).run();
    }

    fn runPresent(self: *Gfx, o: struct { plan: *const pl.Plan, ps: pl.PresentStep, rt: *const RtStep, g: *const OutGeo, pass: *const pl.PassInfo, shot: ?[]const u8, metal_shot: bool, r: Run, enabled: bool, smaa_set: *SmaaSet, profiler: *const prof.Stats, assets: *Assets }) void {
        const inputs = o.ps.inputs[0..o.ps.n_inputs];
        const batches_cur = if (self.cur_ctx) &self.batches_all else &self.batches;
        self.owned_view = self.white_tex.view;
        if (o.ps.smaa and o.enabled) self.owned_view = self.runSmaaPasses(o.ps, o.smaa_set, o.pass, o.g);
        if (o.r.target) |t| {
            var pa = sg.PassAction{};
            pa.colors[0] = .{ .load_action = if (o.ps.first) .CLEAR else .LOAD, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
            var att = sg.Attachments{};
            att.colors[0] = t.att;
            sg.beginPass(.{ .action = pa, .attachments = att });
            (o.g).setViewport();
            self.drawEffectFullscreen(.{ .effect = o.ps.effect, .pass = o.pass, .inputs = inputs, .pipe = o.rt.pipe_off, .g = o.g, .enabled = o.enabled, .unlit = o.r.unlit, .assets = o.assets });
            self.drawDebug(.{ .g = o.g, .window = false, .w = o.g.px[2], .h = o.g.px[3] });
            if (o.r.overlays) for (o.ps.overlay[0..o.ps.n_overlay]) |cid| self.drawBatches(.{ .list = batches_cur[cid][o.g.slot].items, .pipes_for = o.rt.sprite, .xf = o.g.xf_screen, .rt = null, .g = o.g, .canvas = &self.canvases[cid], .world = false, .assets = o.assets });
            sg.endPass();
            if (self.fixed_size != null and o.ps.last and !self.offscreen) {
                var wa = sg.PassAction{};
                wa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
                sg.beginPass(.{ .action = wa, .swapchain = self.frameSwapchain() });
                const sw = sapp.width();
                const sh = sapp.height();
                const d = o.r.dest;
                // zlinter-disable-next-line no_literal_args - sokol sg.applyViewport takes the origin flag positionally
                sg.applyViewport(@divTrunc(o.r.fit.x * sw, d.w), @divTrunc(o.r.fit.y * sh, d.h), @divTrunc(o.r.fit.w * sw, d.w), @divTrunc(o.r.fit.h * sh, d.h), true);
                self.drawEffectFullscreen(.{ .effect = o.ps.effect, .pass = o.pass, .inputs = inputs, .pipe = o.rt.pipe, .g = o.g, .enabled = o.enabled, .unlit = o.r.unlit, .assets = o.assets });
                self.drawDebug(.{ .g = o.g, .window = true, .w = sapp.width(), .h = sapp.height() });
                for (o.ps.overlay[0..o.ps.n_overlay]) |cid| self.drawBatches(.{ .list = batches_cur[cid][o.g.slot].items, .pipes_for = o.rt.sprite_swap, .xf = o.g.xf_screen, .rt = null, .g = o.g, .canvas = &self.canvases[cid], .world = false, .assets = o.assets });
                sg.endPass();
            }
            return;
        }
        if (o.metal_shot) {
            var pa = sg.PassAction{};
            pa.colors[0] = .{ .load_action = if (o.ps.first) .CLEAR else .LOAD, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
            var att = sg.Attachments{};
            att.colors[0] = self.rt_shot.att;
            sg.beginPass(.{ .action = pa, .attachments = att });
            (o.g).setViewport();
            self.drawEffectFullscreen(.{ .effect = o.ps.effect, .pass = o.pass, .inputs = inputs, .pipe = o.rt.pipe_off, .g = o.g, .enabled = o.enabled, .unlit = o.r.unlit, .assets = o.assets });
            self.drawDebug(.{ .g = o.g, .window = false, .w = o.g.px[2], .h = o.g.px[3] });
            for (o.ps.overlay[0..o.ps.n_overlay]) |cid| self.drawBatches(.{ .list = batches_cur[cid][o.g.slot].items, .pipes_for = o.rt.sprite, .xf = o.g.xf_screen, .rt = null, .g = o.g, .canvas = &self.canvases[cid], .world = false, .assets = o.assets });
            sg.endPass();
        }
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = if (o.ps.first) .CLEAR else .LOAD, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
        sg.beginPass(.{ .action = pa, .swapchain = self.frameSwapchain() });
        (o.g).setViewport();
        self.drawEffectFullscreen(.{ .effect = o.ps.effect, .pass = o.pass, .inputs = inputs, .pipe = o.rt.pipe, .g = o.g, .enabled = o.enabled, .unlit = o.r.unlit, .assets = o.assets });
        self.drawDebug(.{ .g = o.g, .window = true, .w = o.g.px[2], .h = o.g.px[3] });
        for (o.ps.overlay[0..o.ps.n_overlay]) |cid| self.drawBatches(.{ .list = batches_cur[cid][o.g.slot].items, .pipes_for = o.rt.sprite_swap, .xf = o.g.xf_screen, .rt = null, .g = o.g, .canvas = &self.canvases[cid], .world = false, .assets = o.assets });
        _ = o.plan;
        if (o.ps.last) {
            // zlinter-disable-next-line no_literal_args - sokol sg.applyViewport takes the origin flag positionally
            if (!o.g.full) sg.applyViewport(0, 0, o.r.dest.w, o.r.dest.h, true);
            if (o.shot != null and !self.is_metal and !self.is_vk) {
                if (gl_capture and sg.queryBackend() == .GLCORE) captureGlSized(o.shot.?, o.r.dest.w, o.r.dest.h) else log.err("gfx: screenshots are not supported on {s}\n", .{@tagName(sg.queryBackend())});
            }
            o.profiler.drawOverlay(o.r.dest.w, o.r.dest.h);
        }
        sg.endPass();
    }

    fn prepareDebug(self: *Gfx, r: Run, g: *const OutGeo, output: u8) void {
        self.debug_scene_view = self.editor_mode and r.set != game_view_set;
        self.debug_vp = null;
        self.debug_depth = null;
        if (comptime !profile.has3d) return;
        if (output != 0 or self.debug_frame.of(.{ .dim = .d3, .scene_view = self.debug_scene_view }).len == 0) return;
        const depth = self.debug_frame.depth[@intFromBool(self.debug_scene_view)];
        const att: ?sg.View = if (depth) self.debug_pass.depthTarget(r.set, g.px[2], g.px[3]) else null;
        const vp = self.r3d.debugView(self, att, g.px[2], g.px[3]) orelse return;
        self.debug_vp = vp.m;
        if (depth) self.debug_depth = r.set;
    }

    fn drawDebug(self: *Gfx, o: struct { g: *const OutGeo, window: bool, w: i32, h: i32 }) void {
        if (comptime !debug.compiled) return;
        if (self.debug_frame.lines.len == 0) return;
        const fw: f32 = @floatFromInt(o.w);
        const fh: f32 = @floatFromInt(o.h);
        const line_px = @max(1, self.debug_frame.line_width * fh / o.g.vh);
        if (self.debug_vp) |vp| {
            const n: u32 = @intCast(self.debug_frame.of(.{ .dim = .d3, .scene_view = self.debug_scene_view }).len);
            self.debug_pass.draw(self, self.debug_frame.first[0], n, .{ .mvp = vp, .width = fw, .height = fh, .line_px = line_px, .depth_set = self.debug_depth, .window = o.window });
        }
        const n2: u32 = @intCast(self.debug_frame.of(.{ .dim = .d2, .scene_view = self.debug_scene_view }).len);
        const x = o.g.xf_world;
        self.debug_pass.draw(self, self.debug_frame.first[1], n2, .{ .mvp = .{ x[0], 0, 0, 0, 0, x[1], 0, 0, 0, 0, 1, 0, x[2], x[3], 0, 1 }, .width = fw, .height = fh, .line_px = line_px, .window = o.window });
    }

    /// Asks the next frame to also draw the render target `name` of the graph (as the first view's
    /// run left it, after the last pass that writes it) into an image for the viewer: the channels
    /// of `ch`, times 2^`exposure_ev`. Call it every frame the viewer is visible; without a call the
    /// viewer stops. Editor only.
    pub fn peekTarget(self: *Gfx, name: []const u8, ch: PeekChannel, exposure_ev: f32) void {
        const n = @min(name.len, self.peek_name.len);
        @memcpy(self.peek_name[0..n], name[0..n]);
        self.peek_len = n;
        self.peek_ch = ch;
        self.peek_ev = exposure_ev;
        self.peek_want = true;
    }

    /// The viewer image of the last frame that had a request, or null.
    pub fn peekImage(self: *Gfx) ?Peek {
        if (!self.peek_ready or self.peek_img.img.id == 0) return null;
        return .{ .view = self.peek_img.tex, .w = self.peek_img.w, .h = self.peek_img.h };
    }

    fn peekCapture(self: *Gfx, src: Target) void {
        if (src.img.id == 0 or src.tex.id == 0) return;
        if (self.peek_img.img.id != 0 and (self.peek_img.w != src.w or self.peek_img.h != src.h)) {
            self.peek_old.destroy();
            self.peek_old = self.peek_img;
            self.peek_img = .{};
        }
        self.peek_img.make(src.w, src.h, .RGBA8);
        if (self.peek_pipe.id == 0) {
            self.peek_shader = sg.makeShader(shd_debugview.debugviewShaderDesc(sg.queryBackend()));
            var d: sg.PipelineDesc = .{ .shader = self.peek_shader, .color_count = 1 };
            d.colors[0].pixel_format = .RGBA8;
            d.sample_count = 1;
            d.depth.pixel_format = .NONE;
            self.peek_pipe = sg.makePipeline(d);
        }
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
        var at = sg.Attachments{};
        at.colors[0] = self.peek_img.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(self.peek_pipe);
        sg.applyUniforms(shd_debugview.UB_vs_params, sg.asRange(&shd_debugview.VsParams{ .flip = .{ if (self.origin_top_left) 0 else 1, 0, 0, 0 } }));
        sg.applyUniforms(shd_debugview.UB_fs_params, sg.asRange(&shd_debugview.FsParams{ .mode = .{ @floatFromInt(@backingInt(self.peek_ch)), @exp2(self.peek_ev), 0, 0 } }));
        var bind = sg.Bindings{};
        bind.views[shd_debugview.VIEW_src] = src.tex;
        bind.samplers[shd_debugview.SMP_smp] = self.smp_nearest;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        self.peek_ready = true;
    }

    /// Draws the recorded frame and presents it. `profiler` gets the GPU time of a finished frame, and its overlay is drawn
    /// in the last pass.
    pub fn endFrame(self: *Gfx, o: struct { profiler: *prof.Stats, debug: *debug.Shapes, assets: *Assets }) void {
        if (self.headless) return;
        const h = &(self.host orelse return);
        if (h.generation != self.active_gen or self.inline_added) self.activate();
        const plan = &h.plan;

        var runs: [max_views]Run = undefined;
        var n_runs: usize = 0;
        if (self.editor_mode) {
            for (&self.view_slots, 0..) |*vs, i| {
                if (!vs.active) continue;
                const size: m.Size = .{ .w = vs.run_w, .h = vs.run_h };
                const own_camera = vs.req.zoom_px > 0;
                const policy: ViewPolicy = if (own_camera) .{ .base = self.view_policy.base } else self.view_policy;
                const fit = policy.fit(size);
                runs[n_runs] = .{ .dest = size, .fit = fit, .target = &vs.target, .set = i };
                runs[n_runs].view3d = vs.req.view3d;
                runs[n_runs].unlit = vs.req.unlit;
                if (own_camera) {
                    runs[n_runs].look = .{ .center = vs.req.center, .zoom = vs.req.zoom_px / fit.scale };
                    runs[n_runs].mask = worldOnlyMask(plan);
                    runs[n_runs].overlays = false;
                } else if (vs.req.view2d) |v| {
                    runs[n_runs].look = .{ .center = v.center, .zoom = v.zoom };
                    runs[n_runs].mask = v.mask;
                }
                n_runs += 1;
            }
            if (n_runs == 0 and self.peek_want) {
                const vs = &self.view_slots[0];
                vs.run_w = self.fb_w;
                vs.run_h = self.fb_h;
                vs.target.make(vs.run_w, vs.run_h, .RGBA8);
                const size: m.Size = .{ .w = vs.run_w, .h = vs.run_h };
                runs[0] = .{ .dest = size, .fit = self.view_policy.fit(size), .target = &vs.target, .set = game_view_set };
                n_runs = 1;
            }
        } else {
            runs[0] = .{ .dest = .{ .w = self.fb_w, .h = self.fb_h }, .fit = self.frame };
            if (self.shotImage()) {
                self.rt_shot.make(self.fb_w, self.fb_h, .RGBA8);
                runs[0].target = &self.rt_shot;
            }
            n_runs = 1;
        }

        const zpack = prof.zone("gfx.pack");
        self.frame_verts.clearRetainingCapacity();
        self.frame_indices.clearRetainingCapacity();
        self.ctx_frame = false;
        for (runs[0..n_runs], 0..) |r, ri| {
            self.computeGeo(plan, &self.geos[ri], r);
            for (0..plan.outputs) |out| self.geos[ri][out].slot = @intCast(ri * pl.max_outputs + out);
        }
        self.packCanvases(plan, runs[0..n_runs]);
        const light_first: u32 = @intCast(self.frame_verts.items.len);
        for (self.lights.items) |l| {
            const r = l.radius;
            const p = [6]Vec2{ l.pos.add(v2(-r, -r)), l.pos.add(v2(r, -r)), l.pos.add(v2(r, r)), l.pos.add(v2(-r, -r)), l.pos.add(v2(r, r)), l.pos.add(v2(-r, r)) };
            for (p) |q| self.frame_verts.append(alloc, .{ .x = q.x, .y = q.y, .u = 0, .v = 0, .r = 0, .g = 0, .b = 0, .a = 0 }) catch @panic("oom");
        }
        for (0..n_runs) |ri| {
            for (0..plan.outputs) |out| {
                const g = &self.geos[ri][out];
                g.quad_screen = self.pushQuad(.{}, v2(g.vw, g.vh));
                const half = v2(g.vw, g.vh).scale(0.5 / g.zoom);
                g.quad_world = self.pushQuad(g.eye.sub(half), g.eye.add(half));
            }
        }
        if (self.frame_verts.items.len > self.vbuf_cap) self.growVbuf(self.frame_verts.items.len);
        if (self.frame_verts.items.len > self.vbuf_cap) {
            log.err("gfx: vertex overflow ({d} > {d})\n", .{ self.frame_verts.items.len, self.vbuf_cap });
            self.frame_verts.shrinkRetainingCapacity(self.vbuf_cap);
        }
        if (self.frame_indices.items.len > self.ibuf_cap) self.growIbuf(self.frame_indices.items.len);
        if (self.frame_indices.items.len > self.ibuf_cap) {
            log.err("gfx: index overflow ({d} > {d})\n", .{ self.frame_indices.items.len, self.ibuf_cap });
            self.frame_indices.shrinkRetainingCapacity(self.ibuf_cap);
        }
        if (self.frame_indices.items.len > 0) sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.frame_indices.items.ptr, .size = self.frame_indices.items.len * @sizeOf(u32) } }, .dst = .{ .buffer = self.ibuf }, .size = self.frame_indices.items.len * @sizeOf(u32) });
        if (self.frame_verts.items.len > 0) sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.frame_verts.items.ptr, .size = self.frame_verts.items.len * @sizeOf(Vertex) } }, .dst = .{ .buffer = self.vbuf }, .size = self.frame_verts.items.len * @sizeOf(Vertex) });
        zpack.end();
        for (&self.canvases, 0..) |*cv, i| {
            if (cv.specular_drawn) self.lights2d.specular_wanted = true;
            if (cv.specular_unmet) self.lights2d.warnNoSpecularTarget();
            if (!plan.canvas_used[i]) continue;
            for (cv.customs.items) |cu| if (cu.prepare) |f| f(cu.data, self);
        }

        if (comptime debug.compiled) {
            self.debug_frame = o.debug.collect();
            self.debug_pass.upload(self.debug_frame.lines);
        }

        const shot = self.shotPeek();
        const metal_shot = shot != null and self.is_metal and !self.editor_mode and self.fixed_size == null;
        if (metal_shot) self.rt_shot.make(self.fb_w, self.fb_h, .RGBA8);

        var peek_step: ?usize = null;
        var peek_slot: u16 = 0;
        var peek_out = false;
        if (self.peek_want and self.editor_mode and std.mem.eql(u8, self.peek_name[0..self.peek_len], output_target)) {
            for (plan.steps, 0..) |st, i| if (st.data == .present and st.output == 0) {
                peek_step = i;
                peek_out = true;
            };
        } else if (self.peek_want and self.editor_mode) {
            for (plan.targets) |t| {
                if (!std.mem.eql(u8, t.name, self.peek_name[0..self.peek_len])) continue;
                if (t.slot) |sl| {
                    peek_step = t.last_write;
                    peek_slot = sl;
                }
            }
        }
        if (peek_step == null) self.peek_ready = false;
        self.peek_want = false;

        var peek_run: usize = 0;
        for (runs[0..n_runs], 0..) |r, ri| if (r.set == game_view_set) {
            peek_run = ri;
        };

        if (self.lights2d.soft_used and n_runs > 0) {
            var views: [lights2d.max_views]lights2d.View = undefined;
            var n_views: u8 = 0;
            const per_run: usize = if (self.editor_mode) 1 else plan.outputs;
            for (runs[0..n_runs], 0..) |r, ri| {
                if (r.unlit) continue;
                for (self.geos[ri][0..per_run]) |*gv| {
                    views[n_views] = .{ .eye = gv.eye, .zoom = gv.zoom, .w = gv.vw, .h = gv.vh, .ctx = self.showsContext(r) };
                    gv.shadow_view = n_views;
                    n_views += 1;
                }
            }
            lights2d.buildShadows(self, views[0..n_views]);
        }

        const saved = .{ self.fb_w, self.fb_h, self.frame };
        for (runs[0..n_runs], 0..) |r, ri| {
            const history_reset = self.r3d.takeHistoryReset(r.set);
            self.cur_ctx = self.showsContext(r);
            const batches_cur = if (self.cur_ctx) &self.batches_all else &self.batches;
            self.fb_w = r.fit.w;
            self.fb_h = r.fit.h;
            self.frame = r.fit;
            self.slot_imgs = self.slot_sets[r.set];
            self.realizeSlots();
            if (self.editor_mode) self.r3d.prepareView(.{ .gfx = self, .set = r.set, .view = r.view3d, .unlit = r.unlit }) else if (ri == 0) self.r3d.uploadFrame(self);
            for (plan.steps, self.rt_steps, 0..) |*st, *rt, step_i| {
                if (self.editor_mode and st.output != 0) continue;
                const zone = prof.zoneNamed(st.zone);
                defer zone.end();
                const g = &self.geos[ri][st.output];
                switch (st.data) {
                    .scene3d => |ss| {
                        const on = plan.passes[st.pass].on;
                        if (st.output == 0 and (on or ss.stage == .ssr or ss.stage == .glow or ss.stage == .dof or ss.stage == .exposure)) self.r3d.runStep(.{ .gfx = self, .plan = plan, .ss = ss, .on = on });
                        if (comptime profile.has3d) if (st.output == 0) self.r3d.resolveDepth(.{ .gfx = self, .plan = plan, .ss = ss });
                    },
                    .canvas => |cs| {
                        if (st.begin) self.beginOffscreen(cs.targets[0..cs.n_targets]);
                        if (plan.passes[st.pass].on and pl.visible(cs, g.mask)) {
                            const world = cs.space == .world;
                            self.drawBatches(.{ .list = batches_cur[cs.canvas][g.slot].items, .pipes_for = rt.sprite, .xf = if (world) g.xf_world else g.xf_screen, .rt = rt, .g = g, .canvas = &self.canvases[cs.canvas], .world = world, .assets = o.assets });
                        }
                        if (st.end) sg.endPass();
                    },
                    .lights => |ls| {
                        if (st.begin) self.beginOffscreen(&.{ls.target});
                        if (plan.passes[st.pass].on and !r.unlit) {
                            if (ls.soft) self.runSoftLights(ls, rt, g, light_first) else self.runLights(rt, g, light_first);
                        }
                        if (st.end) sg.endPass();
                    },
                    .fullscreen => |fs| {
                        const on = plan.passes[st.pass].on;
                        if (fs.fsr2) {
                            const live = on and !(self.editor_mode and r.set != game_view_set);
                            self.runFsr2(.{ .plan = plan, .fs = fs, .ctx = &self.fsr2_sets[r.set][step_i], .pass = &plan.passes[st.pass], .on = live, .reset = history_reset });
                        } else if (fs.history) {
                            self.runHistory(.{ .plan = plan, .fs = fs, .hs = &self.hist_sets[r.set][step_i], .rt = rt, .g = g, .pass = &plan.passes[st.pass], .on = on, .reset = history_reset, .assets = o.assets });
                        } else {
                            if (st.begin) self.beginOffscreen(&.{fs.target});
                            if (on or self.registry.get(fs.effect).bypass) self.drawEffectFullscreen(.{ .effect = fs.effect, .pass = &plan.passes[st.pass], .inputs = fs.inputs[0..fs.n_inputs], .pipe = rt.pipe, .g = g, .enabled = on, .unlit = r.unlit, .assets = o.assets });
                            if (st.end) sg.endPass();
                        }
                    },
                    .present => |ps| {
                        // The last frame's picture for the stages that read it: before the window's pass, which
                        // a screenshot reads back from the bound framebuffer on OpenGL.
                        self.r3d.endView(self);
                        if (comptime debug.compiled) if (self.debug_frame.lines.len > 0) self.prepareDebug(r, g, st.output);
                        self.runPresent(.{ .plan = plan, .ps = ps, .rt = rt, .g = g, .pass = &plan.passes[st.pass], .shot = shot, .metal_shot = metal_shot, .r = r, .enabled = plan.passes[st.pass].on, .smaa_set = &self.smaa_sets[r.set][step_i], .profiler = o.profiler, .assets = o.assets });
                    },
                }
                if (peek_step) |ps| if (ps == step_i and ri == peek_run and st.end) {
                    if (!peek_out) self.peekCapture(self.slot_imgs[peek_slot]) else if (r.target) |t| self.peekCapture(t.*);
                };
            }
        }
        self.fb_w = saved[0];
        self.fb_h = saved[1];
        self.frame = saved[2];
        self.slot_imgs = self.slot_sets[0];
        o.debug.frameDone();

        var editor_shot = false;
        if (self.editor_mode) {
            if (self.postFrame) |f| {
                const ww = self.windowSize().w;
                const wh = self.windowSize().h;
                var tgt: ShotTarget = .{ .w = ww, .h = wh, .window = !(self.offscreen and self.is_metal) };
                if (self.is_metal and (shot != null or self.offscreen)) {
                    self.rt_shot.make(ww, wh, self.shot_format);
                    tgt.att = self.rt_shot.att;
                    tgt.depth = self.ensureShotDepth(ww, wh);
                    editor_shot = true;
                } else if (shot) |path| {
                    if (!self.is_vk) tgt.gl_path = path;
                }
                f(self.post_ctx, tgt);
            }
        }

        if (prof.enabled) {
            const st = sg.queryStats().cur_frame;
            prof.counter("gpu.passes", st.num_passes);
            prof.counter("gpu.draws", st.num_draw);
            prof.counter("gpu.apply_pipeline", st.num_apply_pipeline);
            prof.counter("gpu.apply_bindings", st.num_apply_bindings);
            prof.counter("gpu.uniform_kb", st.size_apply_uniforms / 1024);
            prof.counter("gpu.buffer_writes", st.num_write_buffer_transient);
            prof.counter("gfx.vertices", self.frame_verts.items.len);
            prof.counter("gfx.indices", self.frame_indices.items.len);
            prof.counter("gfx.cull_items", self.cull_stats.items);
            prof.counter("gfx.culled_items", self.cull_stats.culled);
            prof.counter("gfx.culled_vertices", self.cull_stats.culled_vertices);
        }
        const zfinal = prof.zone("gfx.commit");
        const queue = if (self.gpuTiming()) self.timerQueue() else null;
        if (self.gpuTiming()) gpu_timer_end();
        sg.commit();
        self.uniforms.endFrame();
        if (self.gpuTiming()) {
            gpu_timer_after(queue);
            const v = gpu_timer_poll();
            if (v != 0 and (v >> 40) != self.last_gpu_seq) {
                self.last_gpu_seq = v >> 40;
                o.profiler.gpuSample(v & ((1 << 40) - 1));
            }
        }
        zfinal.end();
        self.vk_swapchain_taken = false;
        if (shot) |path| {
            const zshot = prof.zone("gfx.screenshot");
            if (self.is_vk) self.readbackVulkan(path) else if (metal_shot or editor_shot or self.fixed_size != null) self.readbackMetal(path, editor_shot and self.shot_format == .BGRA8);
            self.shotPop();
            zshot.end();
        }
        if (self.offscreen and self.is_vk) offscreen_vk.release();
    }

    /// The framebuffer size of a run with no window, which stands in for the window's.
    pub fn setHeadlessSize(self: *Gfx, size: m.Size) void {
        self.fb_w = size.w;
        self.fb_h = size.h;
        self.frame = self.view_policy.fit(.{ .w = self.fb_w, .h = self.fb_h });
    }

    /// The canvas point under the window pixel `px`, such as `ctx.input.mousePos()`. A run that draws into a
    /// fixed-size image shows it stretched over the window, and the point is read from that image. In the
    /// editor it is read from the game view's image, where the Game panel shows it.
    pub fn canvasPoint(self: *const Gfx, px: Vec2) Vec2 {
        if (self.editor_mode) {
            const shown = self.view_slots[game_view_set].req.shown;
            return self.frame.toCanvas(.{
                .x = (px.x - shown.pos.x) * @as(f32, @floatFromInt(self.fb_w)) / @max(shown.size.x, 1),
                .y = (px.y - shown.pos.y) * @as(f32, @floatFromInt(self.fb_h)) / @max(shown.size.y, 1),
            });
        }
        if (self.fixed_size == null or self.offscreen or self.headless) return self.frame.toCanvas(px);
        const sw: f32 = @floatFromInt(@max(sapp.width(), 1));
        const sh: f32 = @floatFromInt(@max(sapp.height(), 1));
        return self.frame.toCanvas(.{ .x = px.x * @as(f32, @floatFromInt(self.fb_w)) / sw, .y = px.y * @as(f32, @floatFromInt(self.fb_h)) / sh });
    }
};

const first_indices: usize = 1 << 16;
const first_verts: usize = 1 << 20;
/// A frame above `max_verts` (2^26, 3 GiB of vertices) is cut at that size and reported.
pub const max_verts: usize = 1 << 26;

pub fn textureFromPixels(w: i32, h: i32, pixels: []const u8, fmt: sg.PixelFormat) Texture {
    const img = sg.makeImage(.{ .width = w, .height = h, .pixel_format = fmt, .data = .{ .ptr = pixels.ptr, .size = pixels.len } });
    return .{ .img = img, .view = sg.makeView(.{ .texture = .{ .image = img } }), .w = @floatFromInt(w), .h = @floatFromInt(h) };
}

pub fn destroyTexture(t: *Texture) void {
    sg.destroyView(t.view);
    sg.destroyImage(t.img);
    t.* = .{};
}

pub const white_pixel = [4]u8{ 255, 255, 255, 255 };

const MaterialSampler = struct { settings: fxm.Sampler, sampler: sg.Sampler };

const Target = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,
    samples: u8 = 1,
    res: sg.Image = .{},
    res_att: sg.View = .{},
    storage: bool = false,
    store: sg.View = .{},
    depth_resolve: bool = false,
    ms_tex: sg.View = .{},

    fn make(t: *Target, w: i32, h: i32, fmt: sg.PixelFormat) void {
        t.makeMs(w, h, fmt, 1);
    }

    fn makeMs(t: *Target, w: i32, h: i32, fmt: sg.PixelFormat, samples: u8) void {
        const depth_resolve = t.depth_resolve and fmt == .DEPTH;
        if (t.w == w and t.h == h and t.img.id != 0 and t.samples == samples and (t.ms_tex.id != 0) == depth_resolve) return;
        const storage = t.storage;
        t.destroy();
        t.storage = storage;
        t.depth_resolve = depth_resolve;
        const sc: i32 = samples;
        if (fmt == .DEPTH) {
            t.img = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = w, .height = h, .pixel_format = fmt, .sample_count = sc });
            t.att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = t.img } });
            if (depth_resolve) {
                t.ms_tex = sg.makeView(.{ .texture = .{ .image = t.img } });
                t.res = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = w, .height = h, .pixel_format = fmt, .sample_count = 1 });
                t.res_att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = t.res } });
                t.tex = sg.makeView(.{ .texture = .{ .image = t.res } });
            }
        } else {
            t.img = sg.makeImage(.{ .usage = .{ .color_attachment = true, .storage_image = storage }, .width = w, .height = h, .pixel_format = fmt, .sample_count = sc });
            t.att = sg.makeView(.{ .color_attachment = .{ .image = t.img } });
            if (storage) t.store = sg.makeView(.{ .storage_image = .{ .image = t.img } });
        }
        if (samples > 1 and fmt != .DEPTH) {
            t.res = sg.makeImage(.{ .usage = .{ .resolve_attachment = true }, .width = w, .height = h, .pixel_format = fmt, .sample_count = 1 });
            t.res_att = sg.makeView(.{ .resolve_attachment = .{ .image = t.res } });
            t.tex = sg.makeView(.{ .texture = .{ .image = t.res } });
        } else if (samples == 1 and !depth_resolve) {
            t.tex = sg.makeView(.{ .texture = .{ .image = t.img } });
        }
        t.w = w;
        t.h = h;
        t.samples = samples;
        if (build_options.vk_native and sg.queryBackend() == .VULKAN) t.clearOnce(fmt);
    }

    /// Vulkan: a new image has no access state until a pass writes it, and sokol asserts when a pass
    /// samples such an image. A frame that skips a pass (the loading frame, or a pass with nothing
    /// to draw) still lets later passes read its target, so every target is written once at creation.
    fn clearOnce(t: *Target, fmt: sg.PixelFormat) void {
        var at = sg.Attachments{};
        var pa = sg.PassAction{};
        if (fmt == .DEPTH) {
            at.depth_stencil = t.att;
            pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
            if (t.res_att.id != 0) {
                sg.beginPass(.{ .action = pa, .attachments = .{ .depth_stencil = t.res_att } });
                sg.endPass();
            }
        } else {
            at.colors[0] = t.att;
            pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
            if (t.res_att.id != 0) at.resolves[0] = t.res_att;
        }
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.endPass();
    }

    fn destroy(t: *Target) void {
        if (t.img.id == 0) return;
        sg.destroyView(t.att);
        if (t.store.id != 0) sg.destroyView(t.store);
        if (t.tex.id != 0) sg.destroyView(t.tex);
        if (t.ms_tex.id != 0) sg.destroyView(t.ms_tex);
        if (t.res_att.id != 0) sg.destroyView(t.res_att);
        if (t.res.id != 0) sg.destroyImage(t.res);
        sg.destroyImage(t.img);
        t.* = .{};
    }
};

extern fn gpu_mtl_supports_samples(device: ?*const anyopaque, n: c_int) c_int;
extern fn gpu_vk_max_samples() c_int;

/// Bytes of sokol's uniform buffer, which holds every `sg.applyUniforms` of a frame (`app.Options.uniform_buffer_size`).
pub const default_uniform_buffer_size: u32 = 4 * 1024 * 1024;

/// What the draws of a frame whose number grows with the content take of sokol's uniform buffer: 3D meshes,
/// skinning and morph dispatches, particles and their trails, `Trail3D` ribbons, sprites, 2D effects and 2D
/// lights. Each block counts its size rounded up to `alignment`. These draws may fill all but an eighth of the
/// buffer, which is left for the fixed passes and the editor's interface. Once a block does not fit, every later
/// counted draw and dispatch of the frame is skipped, and the frame that starts an overflow logs one error with
/// the bytes its draws needed and the buffer's size.
pub const Uniforms = struct {
    /// The most any backend rounds a block up to (Metal's alignment).
    pub const alignment = 256;

    /// Bytes of the buffer; 0 where the backend has none (OpenGL, Direct3D 11), which bounds nothing.
    size: u64 = 0,
    /// Bytes the counted draws may fill.
    limit: u64 = 0,
    used: u64 = 0,
    /// Bytes the counted draws of this frame asked for, the blocks that did not fit too.
    needed: u64 = 0,
    /// A block did not fit: the frame's later blocks are refused and its later counted draws skipped.
    full: bool = false,
    skipped: u32 = 0,
    /// The last finished frame did not fit.
    overflowing: bool = false,

    fn of(o: struct { backend: sg.Backend, size: u32 }) Uniforms {
        return switch (o.backend) {
            .METAL_IOS, .METAL_MACOS, .METAL_SIMULATOR, .VULKAN, .WGPU => .{ .size = o.size, .limit = o.size - o.size / 8 },
            else => .{},
        };
    }

    /// Applies a block of a counted draw or dispatch, or sets `full` when it does not fit.
    pub fn apply(u: *Uniforms, o: struct { slot: u32, data: sg.Range }) void {
        const bytes = std.mem.alignForward(u64, o.data.size, alignment);
        u.needed += bytes;
        if (u.size != 0 and (u.full or u.used + bytes > u.limit)) {
            u.full = true;
            return;
        }
        u.used += bytes;
        sg.applyUniforms(o.slot, o.data);
    }

    /// False, and the draw counted as skipped, once a block of the frame did not fit. Call after the draw's blocks.
    pub fn drawable(u: *Uniforms) bool {
        if (!u.full) return true;
        u.skipped += 1;
        return false;
    }

    fn endFrame(u: *Uniforms) void {
        if (u.full and !u.overflowing) log.err("gfx: the draws of a frame need {d} bytes of uniforms and may fill {d} of the {d}-byte uniform buffer (app.Options.uniform_buffer_size): {d} draws are skipped, and more while it lasts\n", .{ u.needed, u.limit, u.size, u.skipped });
        u.* = .{ .size = u.size, .limit = u.limit, .overflowing = u.full };
    }
};
pub const default_buffer_pool_size: u32 = 4096;
pub const default_image_pool_size: u32 = 4096;
pub const default_view_pool_size: u32 = 8192;
extern fn gpu_vk_max_uniform_buffer_range() c_int;
extern fn gpu_vk_buffer_limits(buffer: *u64, storage: *u64) void;
extern fn gpu_mtl_max_buffer_length(device: ?*const anyopaque) u64;
extern "c" fn glGetIntegerv(pname: c_uint, data: *c_int) void;

/// The largest GPU buffer the device makes, and the largest it binds as a storage buffer, in bytes. Both are at most
/// the largest size sokol takes, `maxInt(i32)`.
pub const BufferLimits = struct { buffer: usize, storage: usize };

/// The buffer limits of the running device. Metal gives `maxBufferLength` for both. Vulkan gives the least of
/// `maxMemoryAllocationSize` and `maxBufferSize`, and `maxStorageBufferRange`; a build without the Vulkan headers
/// takes the least values the specification allows, 1 GiB and 128 MiB. Direct3D 11 takes 128 MiB, the resource size
/// every device holds (`D3D11_REQ_RESOURCE_SIZE_IN_MEGABYTES_EXPRESSION_A_TERM`). OpenGL gives
/// `GL_MAX_SHADER_STORAGE_BLOCK_SIZE` for storage in a build that links it, else 128 MiB.
pub fn bufferLimits() BufferLimits {
    const os = @import("builtin").os.tag;
    const sokol_max: usize = std.math.maxInt(i32);
    var buffer: u64 = sokol_max;
    var storage: u64 = sokol_max;
    switch (sg.queryBackend()) {
        .METAL_MACOS, .METAL_IOS, .METAL_SIMULATOR => if (comptime os == .macos) {
            const n = gpu_mtl_max_buffer_length(sg.mtlDevice());
            if (n > 0) {
                buffer = n;
                storage = n;
            }
        },
        .VULKAN => {
            buffer = 1 << 30;
            storage = 128 << 20;
            if (build_options.vk_native) gpu_vk_buffer_limits(&buffer, &storage);
        },
        .D3D11 => {
            buffer = 128 << 20;
            storage = buffer;
        },
        .GLCORE, .GLES3 => {
            storage = 128 << 20;
            if (comptime gl_capture) {
                var v: c_int = 0;
                glGetIntegerv(0x90DE, &v); // GL_MAX_SHADER_STORAGE_BLOCK_SIZE
                if (v > 0) storage = @intCast(v);
            }
        },
        else => {},
    }
    return .{ .buffer = @intCast(@min(buffer, sokol_max)), .storage = @intCast(@min(storage, buffer, sokol_max)) };
}

fn queryMaxSamples() u8 {
    const os = @import("builtin").os.tag;
    const raw: c_int = switch (sg.queryBackend()) {
        .METAL_MACOS, .METAL_IOS, .METAL_SIMULATOR => blk: {
            if (comptime os != .macos) break :blk 4;
            var n: c_int = 8;
            while (n > 1 and gpu_mtl_supports_samples(sg.mtlDevice(), n) != 1) n = @divTrunc(n, 2);
            break :blk n;
        },
        .GLCORE, .GLES3 => blk: {
            if (comptime !gl_capture) break :blk 4;
            var v: c_int = 1;
            glGetIntegerv(0x8D57, &v); // GL_MAX_SAMPLES
            break :blk v;
        },
        .D3D11 => 8,
        .VULKAN => if (build_options.vk_native) gpu_vk_max_samples() else 4,
        else => 4,
    };
    var n: u8 = 8;
    while (n > 1 and n > raw) n /= 2;
    return n;
}

const HistSet = struct {
    img: [2]Target = .{ .{}, .{} },
    cur: u1 = 0,
    valid: bool = false,

    fn destroy(h: *HistSet) void {
        h.img[0].destroy();
        h.img[1].destroy();
        h.* = .{};
    }
};
const SmaaSet = struct {
    edges: Target = .{},
    weights: Target = .{},

    fn destroy(s: *SmaaSet) void {
        s.edges.destroy();
        s.weights.destroy();
    }
};
fn sgFormat(f: rg.schema.Format) sg.PixelFormat {
    return switch (f) {
        .rgba8 => .RGBA8,
        .rgba16f => .RGBA16F,
        .rgba32f => .RGBA32F,
        .r8 => .R8,
        .rg8 => .RG8,
        .r16f => .R16F,
        .rg16f => .RG16F,
        .depth => .DEPTH,
    };
}

pub fn slotFormat(plan: *const pl.Plan, slot: u16) sg.PixelFormat {
    return sgFormat(plan.slots[slot].format);
}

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

pub fn blendState(b: fxm.BlendMode) sg.BlendState {
    return switch (b) {
        .none => .{},
        .alpha => alpha_blend,
        .add => add_blend,
        .premul => premul_blend,
    };
}

fn spriteLayout(o: struct { with_all: bool }) sg.VertexLayoutState {
    var l = sg.VertexLayoutState{};
    l.buffers[0].stride = @sizeOf(Vertex);
    l.attrs[0] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "x") };
    l.attrs[1] = .{ .format = .FLOAT2, .offset = @offsetOf(Vertex, "u") };
    if (o.with_all) {
        l.attrs[2] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "r") };
        l.attrs[3] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "mode") };
    }
    return l;
}

/// What a pipeline draws into: colour formats, or the swapchain.
const Dest = struct {
    n: u8 = 0,
    fmt: [2]sg.PixelFormat = .{ .DEFAULT, .DEFAULT },
    swapchain: bool = false,
    samples: u8 = 1,

    fn swap() Dest {
        return .{ .swapchain = true };
    }

    fn of(formats: []const sg.PixelFormat) Dest {
        var d = Dest{ .n = @intCast(formats.len) };
        for (formats, 0..) |f, i| d.fmt[i] = f;
        return d;
    }

    fn eql(a: Dest, b: Dest) bool {
        return a.n == b.n and a.swapchain == b.swapchain and a.samples == b.samples and a.fmt[0] == b.fmt[0] and a.fmt[1] == b.fmt[1];
    }
};

const PipeKind = enum { sprite, sprite_mrt, light, light2d, effect };
const PipeKey = struct { kind: PipeKind, effect: u16 = 0, blend: fxm.BlendMode = .none, dest: Dest, indexed: bool = false };
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };

/// What the renderer draws with for the programs that are not effects: the uniform blocks it fills.
fn fixedProgramFits(d: *const shdc.Dyn, diag: *rg.schema.Diag) ?bool {
    if (comptime !editor_build) return null;
    const Need = struct { slot: u8, size: usize };
    var need: [2]Need = undefined;
    var n: usize = 0;
    if (std.mem.eql(u8, d.name, fxm.builtin_prefix ++ "sprite") or std.mem.eql(u8, d.name, fxm.builtin_prefix ++ "sprite_mrt")) {
        need[0] = .{ .slot = shd_sprite.UB_vs_params, .size = @sizeOf(shd_sprite.VsParams) };
        n = 1;
    } else if (std.mem.eql(u8, d.name, fxm.builtin_prefix ++ "light")) {
        need[0] = .{ .slot = shd_light.UB_vs_params, .size = @sizeOf(shd_light.VsParams) };
        need[1] = .{ .slot = shd_light.UB_fs_params, .size = @sizeOf(shd_light.FsParams) };
        n = 2;
    } else return null;
    for (need[0..n]) |nd| {
        var ok = false;
        for (d.info.blocks) |b| if (b.slot == nd.slot and b.size == nd.size) {
            ok = true;
        };
        if (!ok) {
            diag.print("{s}: program '{s}' must keep uniform block {d} at {d} bytes (the renderer fills it): its code needs a rebuild\n", .{ d.file, d.name, nd.slot, nd.size });
            return false;
        }
    }
    return true;
}

pub const Antialiasing = rg.quality.Antialiasing;
pub const Upscaler = rg.quality.Upscaler;
pub const SmaaPreset = rg.quality.SmaaPreset;
pub const Fsr2Mode = rg.quality.Fsr2Mode;
pub const QualityFeature = rg.quality.Feature;
pub const Stage = rg.quality.Stage;
pub const QualityError = rg.quality.Error || error{NoGraph};

pub const GraphSource = rg.host.Source;
pub const Program = fxm.Program;

const max_canvases = pl.max_layers * pl.max_outputs;
/// One list for each canvas and each view that draws it: `slot = run * max_outputs + output`.
const max_slots = max_views * pl.max_outputs;
const SlotBatches = [max_slots]std.ArrayList(Batch);
fn floatCount(T: type) usize {
    return switch (@typeInfo(T)) {
        .float, .comptime_float, .int, .comptime_int => 1,
        .array => |a| a.len * floatCount(a.child),
        else => if (T == Vec2) 2 else if (T == m3.Vec3) 3 else if (T == m3.Vec4 or T == Color) 4 else if (T == m3.Mat4) 16 else @compileError("setUniform: use a float, Vec2, Vec3, Vec4, Color, Mat4, an array of one or a slice of floats"),
    };
}

fn flattenValue(v: anytype, out: []f32) void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .float, .comptime_float => out[0] = @floatCast(v),
        .int, .comptime_int => out[0] = @floatFromInt(v),
        .array => |a| {
            const n = floatCount(a.child);
            for (v, 0..) |el, i| flattenValue(el, out[i * n ..][0..n]);
        },
        else => if (T == Vec2) {
            out[0..2].* = .{ v.x, v.y };
        } else if (T == m3.Vec3) {
            out[0..3].* = .{ v.x, v.y, v.z };
        } else if (T == m3.Vec4) {
            out[0..4].* = .{ v.x, v.y, v.z, v.w };
        } else if (T == Color) {
            out[0..4].* = .{ v.r, v.g, v.b, v.a };
        } else if (T == m3.Mat4) {
            out[0..16].* = v.m;
        } else comptime unreachable,
    }
}

pub const LightKind = enum { point, directional };
pub const ShadowFilter = enum { hard, soft };

/// A light of this frame. The first fields are all the classic `lights` pass reads; a pass with
/// `soft = true` (`lights2d.zig`) reads the rest as well.
pub const Light = struct {
    pos: Vec2,
    color: Color,
    intensity: f32,
    /// Where the light has faded out; the farthest a blocker casts a shadow for a directional light.
    radius: f32,
    /// Classic: how dark a rect occluder makes the light (0 = no shadows). Soft: the same, for the
    /// occluder polygons; 0 turns the shadows of this light off.
    shadow: f32 = 0,
    /// Part of the editor's context preview: only the Scene view lights with it.
    context: bool = false,
    kind: LightKind = .point,
    /// Directional: the way the light travels.
    direction: Vec2 = .{ .x = 0, .y = 1 },
    /// Height above the canvas in px, for normal maps.
    height: f32 = 0,
    /// Exponent of the falloff: 1 is linear.
    falloff: f32 = 1,
    /// Radius of the light in px (degrees for a directional light): the penumbra grows with it.
    size: f32 = 0,
    filter: ShadowFilter = .soft,
    /// Penumbra px added to every shadow.
    smooth: f32 = 0,
    shadow_color: Color = .black,
    /// Bits 0 to 7 of the light layers of a sprite (`Canvas.light_layers`) the light touches.
    light_mask: u8 = 255,
    /// Bits of `OccluderSegment.mask` that cast a shadow.
    shadow_mask: u32 = 1,
};
/// One edge of an occluder polygon, for the soft lights.
/// `context`: a shadow caster of the editor's context preview, which only the Scene view's soft lights see.
pub const OccluderSegment = struct { a: Vec2, b: Vec2, mask: u32 = 1, context: bool = false };
/// The camera of one output: where it looks and which layers it shows.
pub const OutputView = struct {
    /// World point at the middle of the output.
    center: Vec2 = .{},
    zoom: f32 = 1,
    /// Bit `i` shows layer `i` of the graph.
    mask: u32 = 0xffff_ffff,
};
/// Vulkan stages every transient buffer write of a frame in one buffer (16 MB by default; more is
/// dropped with an error and a partial frame). 100k sprites cost about 19 MB of vertices, so 128 MB
/// (allocated twice) covers 400k. Ignored by the other backends.
const vulkan_desc: sg.VulkanDesc = .{ .transient_staging_buffer_size = 128 * 1024 * 1024 };

extern "c" fn MTLCreateSystemDefaultDevice() ?*anyopaque;

const offscreen_vk = struct {
    const Info = extern struct {
        instance: ?*const anyopaque,
        physical_device: ?*const anyopaque,
        device: ?*const anyopaque,
        queue: ?*const anyopaque,
        queue_family_index: u32,
        color_image: ?*const anyopaque,
        color_view: ?*const anyopaque,
        depth_image: ?*const anyopaque,
        depth_view: ?*const anyopaque,
        render_finished: ?*const anyopaque,
        present_complete: ?*const anyopaque,
        device_name: [256]u8,
    };
    extern fn offscreen_vk_create(w: c_int, h: c_int, out: *Info) c_int;
    extern fn offscreen_vk_acquire() void;
    extern fn offscreen_vk_release() void;
    extern fn offscreen_vk_destroy() void;

    fn acquire() void {
        if (build_options.vk_native) offscreen_vk_acquire();
    }

    fn release() void {
        if (build_options.vk_native) offscreen_vk_release();
    }

    fn swapchain(info: *const Info, w: i32, h: i32) sg.Swapchain {
        return .{
            .width = w,
            .height = h,
            .sample_count = 1,
            .color_format = .BGRA8,
            .depth_format = .DEPTH,
            .vulkan = .{
                .render_image = info.color_image,
                .render_view = info.color_view,
                .depth_stencil_image = info.depth_image,
                .depth_stencil_view = info.depth_view,
                .render_finished_semaphore = info.render_finished,
                .present_complete_semaphore = info.present_complete,
            },
        };
    }
};

/// Whether this build can render without a window: Metal on macOS, and Vulkan on Linux. OpenGL and
/// Direct3D 11 need a window for their context (or, for GL, an EGL setup this engine does not have).
pub fn offscreenSupported() bool {
    const os = @import("builtin").os.tag;
    return os == .macos or build_options.vk_native;
}

/// Frees the device of an offscreen run. Call after `sg.shutdown`.
pub fn destroyOffscreenDevice() void {
    if (comptime build_options.vk_native) offscreen_vk.offscreen_vk_destroy();
}

extern fn gpu_timer_begin(queue: ?*const anyopaque) void;
extern fn gpu_timer_end() void;
extern fn gpu_timer_after(queue: ?*const anyopaque) void;
extern fn gpu_timer_poll() u64;
extern fn gpu_vk_shutdown() void;
extern fn gpu_vk_init(instance: ?*const anyopaque, phys: ?*const anyopaque, device: ?*const anyopaque, queue: ?*const anyopaque, family: u32) void;
extern fn gpu_vk_read_swapchain_rgba8(image: ?*const anyopaque, render_finished: ?*const anyopaque, w: c_int, h: c_int, bgra: c_int, out: [*]u8) c_int;
extern fn gpu_read_texture_rgba8(queue: ?*const anyopaque, tex: ?*const anyopaque, w: c_int, h: c_int, out: [*]u8) c_int;

/// The reason shown where SDFGI is unavailable: the OpenGL backend does not run it.
pub const sdfgi_needs = "SDFGI needs Metal or Vulkan";

const max_inline = 4;

/// The sprite pipelines (alpha, add) of a destination. The indexed ones, for meshes, are made when a
/// mesh is first drawn into it.
const SpritePipes = struct {
    pipe: [3]sg.Pipeline = .{ .{}, .{}, .{} },
    kind: PipeKind = .sprite,
    dest: Dest = .{},

    fn make(gfx: *Gfx, kind: PipeKind, d: Dest) SpritePipes {
        return .{ .pipe = .{ gfx.pipeFor(.{ .kind = kind, .blend = .alpha, .dest = d }), gfx.pipeFor(.{ .kind = kind, .blend = .add, .dest = d }), gfx.pipeFor(.{ .kind = kind, .blend = .none, .dest = d }) }, .kind = kind, .dest = d };
    }

    fn get(sp: SpritePipes, gfx: *Gfx, blend_idx: u2, indexed: bool) sg.Pipeline {
        if (!indexed) return sp.pipe[blend_idx];
        return gfx.pipeFor(.{ .kind = sp.kind, .blend = switch (blend_idx) {
            0 => .alpha,
            1 => .add,
            else => .none,
        }, .dest = sp.dest, .indexed = true });
    }
};

/// GPU objects of one step of the plan.
const RtStep = struct {
    /// Sprite pipelines (alpha, add) for canvas steps; the effect, light or present pipeline in `pipe`.
    sprite: SpritePipes = .{},
    pipe: sg.Pipeline = .{},
    /// Present: the same image into an RGBA8 target (screenshots), and the overlay layers on both.
    pipe_off: sg.Pipeline = .{},
    sprite_swap: SpritePipes = .{},
    n_fx: u8 = 0,
    fx_id: [max_inline]u16 = undefined,
    fx_pipe: [max_inline]sg.Pipeline = undefined,
};
fn dest(plan: *const pl.Plan, a: pl.AttachUse) sg.PixelFormat {
    return sgFormat(plan.slots[a.slot].format);
}

pub const max_views = 3;
pub const game_view_set = 0;
pub const scene_view_set = 1;
pub const preview_view_set = 2;
pub const ViewSet = std.math.IntFittingRange(0, max_views - 1);

/// What an editor panel asks for: the frame drawn into an image of its own, shown in an ImGui panel.
pub const ViewRequest = struct {
    /// Size of the image in pixels. Applied at the start of the next frame.
    w: i32 = 0,
    h: i32 = 0,
    /// Pixels of the image per world unit, and the world point in its middle. 0 shows what the
    /// game's camera shows (the game view). A view with a camera of its own draws the world layers
    /// only: the screen-space layers (background, foreground, HUD) are laid out for the game's view.
    zoom_px: f32 = 0,
    center: Vec2 = .{},
    /// The camera of a 3D scene (`render3d`): the view draws the 3D passes from here instead of from the
    /// game's camera, whatever `zoom_px` says.
    view3d: ?View3D = null,
    view2d: ?OutputView = null,
    /// Where the panel shows the image, in window pixels. `canvasPoint` reads the mouse through the game view's.
    shown: m.Rect = .{},
    /// false keeps the size and draws nothing: the panel is not visible.
    draw: bool = true,
    /// Draws the view without lighting. The 2D light passes do not run for it and a `builtin:composite` pass
    /// takes a `modulate` of 1, so a sprite shows its texture colours. A 3D mesh shows its base colour, and the
    /// tonemap pass shows that colour as it is. The graph and the other view stay as they are.
    unlit: bool = false,
};

const ViewSlot = struct {
    req: ViewRequest = .{},
    want: bool = false,
    active: bool = false,
    run_w: i32 = 0,
    run_h: i32 = 0,
    target: Target = .{},
};
/// Where an editor's interface goes besides the window: an image for a screenshot (Metal) or the
/// path to read back from the window (GL).
pub const ShotTarget = struct {
    w: i32,
    h: i32,
    /// false in an offscreen run on Metal: the image of `att` is the whole frame, and no pass takes
    /// `frameSwapchain`.
    window: bool = true,
    /// Color and depth attachments of the screenshot image (Metal): draw the interface into them too.
    att: ?sg.View = null,
    depth: ?sg.View = null,
    /// GL: call `captureNow` inside the window's pass, after drawing, with this path.
    gl_path: ?[]const u8 = null,
};

/// How the canvas follows the window: its size in canvas units at the base shape, what a window of
/// another shape does to it, and how many pixels a canvas unit takes. The `.view` of `project.zon` sets it; a game
/// may change `Gfx.view_policy` between frames.
pub const ViewPolicy = struct {
    /// The canvas size in canvas units at the window shape it was made for.
    base: m.Size = .{ .w = 1280, .h = 720 },
    aspect: Aspect = .expand,
    scale: Scale = .fractional,

    pub const Aspect = enum {
        /// The canvas is always `base`. A window of another shape shows black bars on two sides.
        keep,
        /// The canvas grows on the long side to fill the window, so it is never smaller than `base`.
        expand,
    };

    pub const Scale = enum {
        /// A canvas unit takes as many pixels as fill the window, a fraction too.
        fractional,
        /// A canvas unit takes a whole number of pixels: the largest that fits, with the canvas
        /// centred and black bars around it. A window smaller than `base` scales by a fraction.
        integer,
    };

    /// Where the canvas goes in a window of `window` pixels.
    pub fn fit(p: ViewPolicy, window: m.Size) ViewFit {
        const ww: f32 = @floatFromInt(@max(window.w, 1));
        const wh: f32 = @floatFromInt(@max(window.h, 1));
        const bw: f32 = @floatFromInt(@max(p.base.w, 1));
        const bh: f32 = @floatFromInt(@max(p.base.h, 1));
        const s = @min(ww / bw, wh / bh);
        const k = if (p.scale == .integer and s >= 1) @floor(s) else s;
        if (p.aspect == .expand and p.scale == .fractional) return .{ .x = 0, .y = 0, .w = window.w, .h = window.h, .canvas = .{ .x = ww / k, .y = wh / k }, .scale = k };
        const canvas: Vec2 = if (p.aspect == .keep) .{ .x = bw, .y = bh } else .{ .x = @floor(ww / k), .y = @floor(wh / k) };
        const w: i32 = @min(@as(i32, @intFromFloat(@round(canvas.x * k))), window.w);
        const h: i32 = @min(@as(i32, @intFromFloat(@round(canvas.y * k))), window.h);
        return .{ .x = @divFloor(window.w - w, 2), .y = @divFloor(window.h - h, 2), .w = w, .h = h, .canvas = canvas, .scale = k };
    }
};

pub const ViewFit = struct {
    /// The pixel rectangle the canvas fills, from the top left of the window.
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    /// The canvas size in canvas units.
    canvas: Vec2,
    /// Pixels per canvas unit.
    scale: f32,

    /// The canvas point under the window pixel `px`. A pixel on a bar gives a point outside the canvas.
    pub fn toCanvas(f: ViewFit, px: Vec2) Vec2 {
        return .{
            .x = (px.x - @as(f32, @floatFromInt(f.x))) * f.canvas.x / @as(f32, @floatFromInt(@max(f.w, 1))),
            .y = (px.y - @as(f32, @floatFromInt(f.y))) * f.canvas.y / @as(f32, @floatFromInt(@max(f.h, 1))),
        };
    }
};

/// Layers the graph draws in world space only: a camera of the editor's can show them.
fn worldOnlyMask(plan: *const pl.Plan) u32 {
    var world: u32 = 0;
    var screen: u32 = 0;
    for (plan.steps) |st| switch (st.data) {
        .canvas => |cs| if (cs.space == .world) {
            world |= cs.layer_bit;
        } else {
            screen |= cs.layer_bit;
        },
        else => {},
    };
    return world & ~screen;
}

// ----------------------------------------------------------------------------- screenshots

const shot_slots = 4;
/// A decoded image: `px` is `w * h` RGBA8 texels, top row first.
pub const Rgba = struct {
    w: u32,
    h: u32,
    px: []u8,

    pub fn deinit(self: Rgba) void {
        alloc.free(self.px);
    }

    /// How many texels inside `rect` (x, y, w, h, clipped to the image) differ between two images.
    /// Null when the images differ in size.
    pub fn differingIn(a: Rgba, b: Rgba, rect: [4]f32) ?usize {
        if (a.w != b.w or a.h != b.h) return null;
        const x0: usize = @intFromFloat(@max(rect[0], 0));
        const y0: usize = @intFromFloat(@max(rect[1], 0));
        const x1: usize = @min(@as(usize, @intFromFloat(@max(rect[0] + rect[2], 0))), a.w);
        const y1: usize = @min(@as(usize, @intFromFloat(@max(rect[1] + rect[3], 0))), a.h);
        var n: usize = 0;
        for (y0..y1) |y| {
            if (x0 >= x1) break;
            for (x0..x1) |x| {
                const o = (y * a.w + x) * 4;
                if (!std.mem.eql(u8, a.px[o .. o + 4], b.px[o .. o + 4])) n += 1;
            }
        }
        return n;
    }

    /// How many texels around `at` have red, green and blue each within `tolerance` of `color`. `at`
    /// and `radius` are in points and `scale` is texels per point. The texels are those of the square
    /// that reaches `radius` to each side of `at`, clipped to the image.
    pub fn texelsLike(img: Rgba, o: struct { at: Vec2, radius: f32, scale: f32, color: Color, tolerance: i32 }) usize {
        const r: i64 = @intFromFloat(@ceil(o.radius * o.scale));
        const cx: i64 = @intFromFloat(o.at.x * o.scale);
        const cy: i64 = @intFromFloat(o.at.y * o.scale);
        const want = [3]i32{ @intFromFloat(o.color.r * 255), @intFromFloat(o.color.g * 255), @intFromFloat(o.color.b * 255) };
        var n: usize = 0;
        var y = cy - r;
        while (y <= cy + r) : (y += 1) {
            var x = cx - r;
            while (x <= cx + r) : (x += 1) {
                if (x < 0 or y < 0 or x >= img.w or y >= img.h) continue;
                const i = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
                var near = true;
                for (0..3) |ch| near = near and @abs(@as(i32, img.px[i + ch]) - want[ch]) <= o.tolerance;
                if (near) n += 1;
            }
        }
        return n;
    }
};

/// Reads a PNG back, such as a screenshot a check has taken. Null when it cannot be read.
pub fn readImageFile(path: [:0]const u8) ?Rgba {
    const data = fileio.readFile(path) orelse return null;
    defer alloc.free(data);
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(data.ptr, @intCast(data.len), &w, &h, &comp, 4) orelse return null;
    defer c.stbi_image_free(px);
    const n: usize = @intCast(w * h * 4);
    const out = alloc.dupe(u8, px[0..n]) catch return null;
    return .{ .w = @intCast(w), .h = @intCast(h), .px = out };
}

fn writePng(o: struct { path: []const u8, px: []u8, w: i32, h: i32, flip: bool }) void {
    var i: usize = 3;
    while (i < o.px.len) : (i += 4) o.px[i] = 255;
    var pb: [600]u8 = undefined;
    const z = std.mem.printSentinel(&pb, "{s}", .{o.path}, 0) catch return;
    fileio.makeParentDirs(o.path);
    c.stbi_flip_vertically_on_write(@intFromBool(o.flip));
    if (c.stbi_write_png(z.ptr, o.w, o.h, 4, o.px.ptr, o.w * 4) == 0) log.err("gfx: cannot write {s}\n", .{o.path});
}

// OpenGL exists on Linux only (-Dbackend=gl); glReadPixels is only linked in those builds. A Vulkan
// build links no GL.
const gl_capture = @import("builtin").os.tag == .linux and !build_options.vulkan;

const no_value: void = {};

extern "c" fn glGetString(name: c_uint) ?[*:0]const u8;
extern "c" fn glReadPixels(x: c_int, y: c_int, w: c_int, h: c_int, format: c_uint, typ: c_uint, data: ?*anyopaque) void;

fn captureGlSized(path: []const u8, w: i32, h: i32) void {
    if (!gl_capture) return;
    const n: usize = @intCast(w * h * 4);
    const px = alloc.alloc(u8, n) catch return;
    defer alloc.free(px);
    glReadPixels(0, 0, w, h, 0x1908, 0x1401, px.ptr); // GL_RGBA, GL_UNSIGNED_BYTE
    writePng(.{ .path = path, .px = px, .w = w, .h = h, .flip = true });
}

const Batch = struct {
    pipe_idx: u2 = 0,
    view: sg.View = .{},
    repeat: Wrap = .clamp,
    first: u32 = 0,
    count: u32 = 0,
    /// 0 for triangles, else 1 + registry index of an inline effect.
    fx: u8 = 0,
    fx_params: u32 = 0,
    /// `first` and `count` count indices of `frame_indices`, not vertices.
    indexed: bool = false,
    /// 1 + the index of a custom draw in `Canvas.customs`, else 0.
    custom: u32 = 0,
};

/// A draw whose bounds end within this many canvas units outside the view is kept anyway: the
/// rounding of the transform on the GPU may put its edge into the last pixel.
const cull_pad: f32 = 2;

/// What culling did to the last frame, summed over the views that drew a canvas.
pub const CullStats = struct {
    /// Draw calls tested.
    items: u32 = 0,
    /// Draw calls left out of a view.
    culled: u32 = 0,
    /// Vertices of the draws left out.
    culled_vertices: u32 = 0,
    /// Draw calls left out of the view of each output (of the first run).
    culled_by_output: [pl.max_outputs]u32 = @splat(0),
};
fn addBatch(out: *std.ArrayList(Batch), bidx: u2, cmd: Cmd, first: u32, count: u32) void {
    if (out.items.len > 0) {
        const last = &out.items[out.items.len - 1];
        if (last.fx == 0 and last.custom == 0 and last.indexed == cmd.indexed and last.pipe_idx == bidx and last.view.id == cmd.view.id and last.repeat == cmd.repeat and last.first + last.count == first) {
            last.count += count;
            return;
        }
    }
    out.append(alloc, .{ .pipe_idx = bidx, .view = cmd.view, .repeat = cmd.repeat, .first = first, .count = count, .indexed = cmd.indexed }) catch @panic("oom");
}

/// Per-output numbers of this frame.
const OutGeo = struct {
    /// Logical size of the output.
    vw: f32,
    vh: f32,
    xf_screen: [4]f32,
    xf_world: [4]f32,
    eye: Vec2,
    zoom: f32,
    mask: u32,
    /// Pixel rectangle in the window: x, y, w, h.
    px: [4]i32,
    full: bool,
    /// First vertex of the quads inline effects draw: screen space, then world space.
    quad_screen: u32 = 0,
    quad_world: u32 = 0,
    /// `run * max_outputs + output`: the index of this view in `batches`.
    slot: u8 = 0,
    shadow_view: u8 = 0,

    fn setViewport(g: *const OutGeo) void {
        // zlinter-disable-next-line no_literal_args - sokol sg.applyViewport takes the origin flag positionally
        if (!g.full) sg.applyViewport(g.px[0], g.px[1], g.px[2], g.px[3], true);
    }
};
/// One execution of the plan. A normal frame has one, on the window. The editor runs the plan once
/// for each visible view panel, on its own images and into its own target.
const Run = struct {
    dest: m.Size,
    fit: ViewFit,
    /// Output 0 looks here instead of where the game's camera does.
    look: ?struct { center: Vec2, zoom: f32 } = null,
    mask: ?u32 = null,
    overlays: bool = true,
    /// The 3D scene is drawn from this camera instead of the game's.
    view3d: ?View3D = null,
    /// null: the swapchain.
    target: ?*Target = null,
    set: usize = 0,
    unlit: bool = false,
};

/// Values the engine fills into uniform fields.
const Fill = struct {
    eye: Vec2,
    xform: [4]f32,
    draw: ?*const [8]f32 = null,
    inputs: []const pl.InputUse = &.{},
    /// The pass is switched on; a `bypass` effect gets 0 here and copies its input.
    enabled: bool = true,
    /// The history image of the pass holds the last frame.
    history_valid: bool = false,
    /// The `modulate` of the composite pass is 1 whatever the graph holds: an unlit view.
    full_ambient: bool = false,
    stage: ?fxm.Stage = null,
    assets: ?*Assets = null,
    counted: bool = false,
};

fn putFloats(out: []u8, offset: usize, vals: []const f32) void {
    for (vals, 0..) |v, i| @memcpy(out[offset + i * 4 ..][0..4], std.mem.asBytes(&v));
}

fn getFloat(buf: []const u8, offset: usize) f32 {
    var x: f32 = 0;
    @memcpy(std.mem.asBytes(&x), buf[offset..][0..4]);
    return x;
}

/// What the renderer needs to jitter the projection for the temporal pass of the graph.
pub const TaaConfig = struct {
    /// Jitter positions before the sequence repeats (1: no jitter).
    phases: u32,
    /// Size in pixels of the image the pass resolves, which the jitter is a fraction of.
    size: m.Size,
    fsr2: bool = false,
};

/// Which channels the target viewer shows.
pub const PeekChannel = enum(u8) { rgb, r, g, b, a };

pub const Peek = struct {
    /// An RGBA8 image for `sokol.imgui.imtextureid`. Stored bottom-up when `viewFlipped()`.
    view: sg.View,
    w: i32,
    h: i32,
};

/// The name the viewer asks for to see the final image of the view (what the last pass drew).
pub const output_target = "(output)";

test "reserveTris opens one command, merges the next and splits on another wrap" {
    var cv: Canvas = .{};
    defer cv.deinit();
    const a = cv.reserveTris(null, .clamp, 4);
    try std.testing.expectEqual(@as(usize, 12), a.len);
    for (a, 0..) |*v, i| v.* = .{ .x = @floatFromInt(i), .y = 0, .u = 0, .v = 0, .r = 1, .g = 1, .b = 1, .a = 1 };
    const b = cv.reserveTris(null, .clamp, 2);
    try std.testing.expectEqual(@as(usize, 6), b.len);
    try std.testing.expectEqual(@as(usize, 1), cv.cmds.items.len);
    try std.testing.expectEqual(@as(u32, 18), cv.cmds.items[0].count);
    try std.testing.expectEqual(@as(usize, 18), cv.verts.items.len);
    try std.testing.expectEqual(@as(f32, 5), cv.verts.items[5].x);
    _ = cv.reserveTris(null, .repeat_xy, 1);
    try std.testing.expectEqual(@as(usize, 2), cv.cmds.items.len);
    try std.testing.expectEqual(@as(u32, 18), cv.cmds.items[1].first);
    try std.testing.expectEqual(@as(u32, 3), cv.cmds.items[1].count);
}

test "flatten: the batches without context commands are the same with and without a context in the canvas" {
    const gfx = try Gfx.create(.{ .gpa = std.testing.allocator });
    defer gfx.destroy();
    var plain: Canvas = .{};
    var mixed: Canvas = .{};
    defer for ([_]*Canvas{ &plain, &mixed }) |cv| cv.deinit();
    const tri = [3]Vec2{ v2(0, 0), v2(4, 0), v2(0, 4) };
    for (0..3) |i| {
        const z: i32 = @intCast(i);
        plain.z = z;
        plain.polygon(&tri, Color.white, null, 0);
        mixed.z = z;
        mixed.polygon(&tri, Color.white, null, 0);
        // A context command at the same z, and one behind everything, between the real ones.
        mixed.context = true;
        mixed.z_bias = -100;
        mixed.polygon(&tri, Color.rgb(0.5, 0.5, 0.5), null, 0);
        mixed.z_bias = 0;
        mixed.polygon(&tri, Color.rgb(0.5, 0.5, 0.5), null, 0);
        mixed.context = false;
    }
    var out_plain: std.ArrayList(Batch) = .empty;
    var all_plain: std.ArrayList(Batch) = .empty;
    var out_mixed: std.ArrayList(Batch) = .empty;
    var all_mixed: std.ArrayList(Batch) = .empty;
    defer for ([_]*std.ArrayList(Batch){ &out_plain, &all_plain, &out_mixed, &all_mixed }) |l| l.deinit(alloc);
    gfx.flatten(&plain, &out_plain, &all_plain);
    try std.testing.expect(!gfx.ctx_frame);
    try std.testing.expectEqual(@as(usize, 0), all_plain.items.len);
    gfx.flatten(&mixed, &out_mixed, &all_mixed);
    try std.testing.expect(gfx.ctx_frame);
    // Drawing the plain batches in order draws the same triangles with and without the context's
    // commands in the canvas (the batches may split where the context's vertices sit between them).
    var bytes_plain: std.ArrayList(u8) = .empty;
    var bytes_mixed: std.ArrayList(u8) = .empty;
    defer bytes_plain.deinit(alloc);
    defer bytes_mixed.deinit(alloc);
    for (out_plain.items) |a| try bytes_plain.appendSlice(alloc, std.mem.sliceAsBytes(gfx.frame_verts.items[a.first..][0..a.count]));
    for (out_mixed.items) |b| try bytes_mixed.appendSlice(alloc, std.mem.sliceAsBytes(gfx.frame_verts.items[b.first..][0..b.count]));
    try std.testing.expect(std.mem.eql(u8, bytes_plain.items, bytes_mixed.items));
    // The Scene view's batches hold the context's commands too.
    var n_all: u32 = 0;
    for (all_mixed.items) |b| n_all += b.count;
    var n_plain: u32 = 0;
    for (out_mixed.items) |b| n_plain += b.count;
    var n_expect: u32 = 0;
    for (out_plain.items) |b| n_expect += b.count;
    try std.testing.expectEqual(n_expect, n_plain);
    try std.testing.expectEqual(n_expect * 3, n_all);
}

test "flatten: meshes with the same state share one indexed batch and keep their triangles" {
    const gfx = try Gfx.create(.{ .gpa = std.testing.allocator });
    defer gfx.destroy();
    var cv: Canvas = .{};
    defer cv.deinit();
    const tri = [3]MeshVertex{ .{ .pos = v2(0, 0) }, .{ .pos = v2(4, 0) }, .{ .pos = v2(0, 4) } };
    const idx = [3]u32{ 0, 1, 2 };
    // Two meshes, a quad of the same texture between two more meshes, and a mesh with another blend.
    cv.xf = .{ .ox = 10 };
    cv.mesh(null, .clamp, &tri, &idx);
    cv.xf = .{ .ox = 20 };
    cv.mesh(null, .clamp, &tri, &idx);
    cv.xf = .{};
    cv.rect(Rect.r(0, 0, 1, 1), .white);
    cv.xf = .{ .ox = 30 };
    cv.mesh(null, .clamp, &tri, &idx);
    cv.blend = .add;
    cv.xf = .{ .ox = 40 };
    cv.mesh(null, .clamp, &tri, &idx);
    var out: std.ArrayList(Batch) = .empty;
    var all: std.ArrayList(Batch) = .empty;
    defer out.deinit(alloc);
    defer all.deinit(alloc);
    gfx.flatten(&cv, &out, &all);
    try std.testing.expectEqual(@as(usize, 4), out.items.len);
    try std.testing.expect(out.items[0].indexed and out.items[0].count == 6);
    try std.testing.expect(!out.items[1].indexed and out.items[1].count == 6);
    try std.testing.expect(out.items[2].indexed and out.items[2].count == 3 and out.items[2].pipe_idx == 0);
    try std.testing.expect(out.items[3].indexed and out.items[3].count == 3 and out.items[3].pipe_idx == 1);
    // The indices of each batch name the vertices of its own triangles, whatever came before.
    const want_x = [_]f32{ 10, 20, 30, 40 };
    var seen: usize = 0;
    for (out.items) |b| {
        if (!b.indexed) continue;
        var k: u32 = 0;
        while (k < b.count) : (k += 3) {
            const v = gfx.frame_verts.items[gfx.frame_indices.items[b.first + k + 1]];
            try std.testing.expectEqual(want_x[seen] + 4, v.x);
            seen += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), seen);
}

test "culling: each view of a canvas keeps the draws it sees and the stream holds what some view sees" {
    const gfx = try Gfx.create(.{ .gpa = std.testing.allocator });
    defer gfx.destroy();
    var cv: Canvas = .{};
    defer cv.deinit();
    // Quads at x = 0, 100, 200, 300 and one far away, a mesh at 250, and a bulk draw with no bounds.
    for ([_]f32{ 0, 100, 200, 300, 5000 }) |x| cv.rect(Rect.r(x, 0, 10, 10), .white);
    const tri = [3]MeshVertex{ .{ .pos = v2(250, 0) }, .{ .pos = v2(260, 0) }, .{ .pos = v2(250, 10) } };
    cv.mesh(null, .clamp, &tri, &[3]u32{ 0, 1, 2 });
    _ = cv.reserveTris(null, .clamp, 1);
    const left = ViewRect{ .x0 = -5, .y0 = -5, .x1 = 150, .y1 = 50 };
    const right = ViewRect{ .x0 = 150, .y0 = -5, .x1 = 400, .y1 = 50 };
    gfx.pack(&cv, &.{ left, right });
    var out_l: std.ArrayList(Batch) = .empty;
    var out_r: std.ArrayList(Batch) = .empty;
    var all: std.ArrayList(Batch) = .empty;
    defer for ([_]*std.ArrayList(Batch){ &out_l, &out_r, &all }) |l| l.deinit(alloc);
    cv.build(.{ .view = left, .slot = 0, .out = &out_l, .all = &all, .stats = &gfx.cull_stats });
    cv.build(.{ .view = right, .slot = 1, .out = &out_r, .all = &all, .stats = &gfx.cull_stats });
    var n_l: u32 = 0;
    var n_r: u32 = 0;
    for (out_l.items) |b| n_l += if (b.indexed) 0 else b.count;
    for (out_r.items) |b| n_r += if (b.indexed) 0 else b.count;
    // Left: two quads and the unbounded draw. Right: two quads and the unbounded draw. The quad at
    // 5000 is in no view, so it is not in the stream: 4 quads, the mesh's 3 vertices and 3 more.
    try std.testing.expectEqual(@as(u32, 2 * 6 + 3), n_l);
    try std.testing.expectEqual(@as(u32, 2 * 6 + 3), n_r);
    try std.testing.expectEqual(@as(usize, 4 * 6 + 3 + 3), gfx.frame_verts.items.len);
    try std.testing.expectEqual(@as(u32, 4), gfx.cull_stats.culled_by_output[0]);
    try std.testing.expectEqual(@as(u32, 3), gfx.cull_stats.culled_by_output[1]);
    // The mesh is in the right view only.
    var mesh_l: usize = 0;
    var mesh_r: usize = 0;
    for (out_l.items) |b| mesh_l += @intFromBool(b.indexed);
    for (out_r.items) |b| mesh_r += @intFromBool(b.indexed);
    try std.testing.expectEqual(@as(usize, 0), mesh_l);
    try std.testing.expectEqual(@as(usize, 1), mesh_r);
}
