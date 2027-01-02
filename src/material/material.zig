//! Materials as data. A `.material` file (ZON) names a shader program and gives the values of its
//! parameters. The engine checks the file against the reflection of the shader (`reflect.zig`)
//! and turns it into an effect of the render graph registry, so a pass can say
//! `.material = "materials/post.material"` instead of an effect.
//!
//!     .{
//!         .shader = "builtin:post",                       // an @program of a .glsl file
//!         .layout = .fullscreen,                  // the vertex layout the shader draws with
//!         .blend = .none,                         // none, alpha, add, premul
//!         .textures = .{ .{ .slot = "screen", .sampler = .{ .filter = .linear, .wrap = .clamp } } },
//!         .params = .{
//!             .{ .name = "vignette", .value = .{0.5} },
//!             .{ .name = "grain", .value = .{0.03} },
//!             .{ .name = "danger", .value = .{0} },
//!             .{ .name = "darkness", .value = .{0.2} },
//!             .{ .name = "hero_uv", .value = .{ 0.5, 0.6 } },
//!             .{ .name = "fringe", .value = .{0.0018} },
//!         },
//!     }
//!
//! A parameter is a float, vec2, vec3 or vec4 member of a uniform block of the shader. Every
//! parameter of the shader has to be given. Members called `sys_*` belong to the engine:
//! `sys_time` (seconds), `sys_flip` (1 when a sampled target is stored bottom-up), `sys_eye`
//! (world point at the middle of the output), `sys_xform` (canvas to clip space, quad layout),
//! `sys_camera` (vec4: tan of the half field of view in x and y, near and far of the 3D camera),
//! `sys_tonemap` (vec4: the curve number and the white point of the scene's `Environment`, zeros without one),
//! `sys_sky` (vec4: the energy, the rotation in radians and the mip levels of `builtin:sky`, 1 while the sky lights
//! the frame), `sys_texel_<texture>` (one over the size of that texture, in pixels) and `sys_enabled` (1 while the pass is
//! on). A shader with `sys_enabled` copies its input when the pass is switched off, and the editor lets a pass
//! of it be switched off without leaving a black target.
//! A texture called `sys_history` (fullscreen layout) holds what the pass wrote into its second target last
//! frame, and `sys_history_valid` is 0 on the first frame after it was lost (see `taa.glsl`). `sys_debug` is the
//! number of the renderer's debug view (0 none, 6 ambient occlusion), for passes that must not touch it.
//! A texture slot without a path in `textures` is filled by a pass input (a render target).
//!
//! The vertex layout is a parameter of the material, not of the shader file: `fullscreen` is one
//! triangle over the target and the shader has no vertex inputs, `quad` is a quad over a canvas
//! with `pos` and `uv0`, and `static_mesh` draws the meshes of the 3D renderer. A `.textures` entry
//! binds an image file to a texture slot instead: `.{ .slot = "<texture>", .path = "<asset path>" }`, with `srgb`
//! and `mips`; `.path = "builtin:sky"` binds the sky of the scene's `Environment`, and `sys_sky` describes it.
//! An entry's `sampler` sets the shader's sampler that the code pairs with the texture (`sampler2D(tex, smp)`).
//!
//! Errors carry `file:line:col`: syntax errors from the ZON parser, checks of names and sizes at
//! the place of the offending name.
const fx = @import("../rendergraph/effects.zig");
const log = @import("../log.zig");
const profile = @import("../profile.zig");
const reflect = @import("reflect.zig");
const schema = @import("../rendergraph/schema.zig");
const std = @import("std");
const writer = @import("../rendergraph/writer.zig");

pub const Diag = schema.Diag;

/// The vertex layout a material draws with. `static_mesh` is the layout of the 3D renderer: the vertex
/// stream is `render3d.model.Vertex` (pos, normal, tangent, uv0) and the per-instance matrix rows. A skinned mesh
/// draws with it too: the skin cache holds its skinned vertices.
pub const Layout = enum {
    fullscreen,
    quad,
    static_mesh,

    /// The profiles that have this layout: the mesh layouts need the 3D renderer.
    pub fn dims(l: Layout) profile.Dims {
        return switch (l) {
            .fullscreen => .any,
            .quad => .@"2d",
            .static_mesh => .@"3d",
        };
    }
};

pub const Param = struct {
    name: []const u8,
    value: []const f32,
};

pub const TextureParam = struct {
    slot: []const u8,
    /// An image file of the asset folder (PNG, JPEG or Radiance `.hdr`), or `builtin:sky`. Empty: a pass input or the
    /// model's image fills the slot, and the entry only sets the sampler.
    path: []const u8 = "",
    /// The settings of the shader's sampler that the code samples this texture with. Null: the layout's.
    sampler: ?fx.Sampler = null,
    /// The image file is colour stored as sRGB (a PNG or JPEG), so sampling it gives linear values.
    srgb: bool = false,
    mips: bool = false,
};

/// The texture `path` that binds the sky of the scene's `Environment`.
pub const sky_path = fx.builtin_prefix ++ "sky";

/// The file.
pub const File = struct {
    shader: []const u8,
    note: []const u8 = "",
    layout: Layout = .fullscreen,
    blend: fx.BlendMode = .none,
    /// Mesh layouts: which faces are not drawn. A glTF material marked double sided turns it off.
    cull: fx.Cull = .back,
    textures: []const TextureParam = &.{},
    params: []const Param = &.{},
    /// Mesh layouts: the program that draws the mesh into the depth prepass and the shadow maps. Required when the
    /// shader's vertex stage is its own (it may move the vertices); empty takes the engine's.
    depth_shader: []const u8 = "",
    /// Mesh layouts: the program that draws the mesh's motion into the velocity target. Required with `depth_shader`.
    velocity_shader: []const u8 = "",
};

/// A parameter the editor can draw a widget for.
pub const ParamInfo = struct {
    name: []const u8,
    floats: u16,
    hint: Hint,
    /// Where the value lives in the pass's uniform blocks: `Field` index in block `block`.
    block: u8,
    field: u8,
};

pub const Hint = struct {
    color: bool = false,
    has_range: bool = false,
    min: f32 = 0,
    max: f32 = 1,
};

pub const LoadError = error{ InvalidMaterial, OutOfMemory };

/// A loaded material. Owns its strings and slices.
pub const Material = struct {
    arena: std.heap.ArenaAllocator,
    /// The name in the registry: the path the graph refers to it by.
    name: []const u8,
    file: File,
    desc: fx.EffectDesc,
    /// Settable parameters, in shader order.
    params: []ParamInfo,
    values: []Value,

    pub const Value = struct {
        name: []const u8,
        value: []f32,
        /// The value the meshes draw with: the default of its field in `desc`. It is `value` until `setLive` changes it.
        live: []f32,
    };

    pub fn deinit(m: *Material) void {
        m.arena.deinit();
    }

    /// The current value of a parameter (the file's, or what the editor changed it to).
    pub fn get(m: *const Material, name: []const u8) ?[]const f32 {
        for (m.values) |p| if (std.mem.eql(u8, p.name, name)) return p.value;
        return null;
    }

    /// Sets the value of the file and the one the meshes draw with. Returns false for a name the material does not
    /// have or a `vals` of the wrong length.
    pub fn set(m: *Material, name: []const u8, vals: []const f32) bool {
        const p = m.valueOf(name, vals.len) orelse return false;
        @memcpy(p.value, vals);
        @memcpy(p.live, vals);
        return true;
    }

    /// Sets only the value the meshes draw with, so a Save still writes the file's. Returns false as `set` does.
    pub fn setLive(m: *Material, name: []const u8, vals: []const f32) bool {
        const p = m.valueOf(name, vals.len) orelse return false;
        @memcpy(p.live, vals);
        return true;
    }

    /// The value the meshes draw with, or null for a name the material does not have.
    pub fn getLive(m: *const Material, name: []const u8) ?[]const f32 {
        for (m.values) |p| if (std.mem.eql(u8, p.name, name)) return p.live;
        return null;
    }

    fn valueOf(m: *const Material, name: []const u8, len: usize) ?Value {
        for (m.values) |p| if (std.mem.eql(u8, p.name, name)) return if (p.value.len == len) p else null;
        return null;
    }

    /// The canonical text of the file with the current values.
    pub fn text(m: *const Material, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return writer.toOwned(gpa, m.file, .{});
    }
};

const Loc = struct { line: usize, col: usize };

/// Line and column (1-based) of the first place `needle` is in `source`, or the start of the file.
fn locate(source: []const u8, needle: []const u8) Loc {
    const at = std.mem.find(u8, source, needle) orelse return .{ .line = 1, .col = 1 };
    var line: usize = 1;
    var col: usize = 1;
    for (source[0..at]) |ch| {
        if (ch == '\n') {
            line += 1;
            col = 1;
        } else col += 1;
    }
    return .{ .line = line, .col = col };
}

const Ctx = struct {
    name: []const u8,
    source: []const u8,
    diag: *Diag,
    ok: bool = true,

    /// An error at the first occurrence of the quoted `word`.
    fn at(c: *Ctx, word: []const u8, comptime fmt: []const u8, args: anytype) void {
        var buf: [128]u8 = undefined;
        const q = std.mem.print(&buf, "\"{s}\"", .{word}) catch word;
        const l = locate(c.source, q);
        c.diag.print("{s}:{d}:{d}: error: " ++ fmt ++ "\n", .{ c.name, l.line, l.col } ++ args);
        c.ok = false;
    }

    fn uniformRoom(c: *Ctx, o: struct { lim: fx.UniformLimits, prog: *const reflect.Program, shader: []const u8 }) void {
        if (o.lim.block) |bound| for (o.prog.blocks) |b| if (b.size > bound.bytes) {
            c.at(o.shader, "uniform block '{s}' of shader '{s}' is {d} bytes; a block on {s} holds {d} ({s})", .{ b.name, o.shader, b.size, o.lim.backend_name, bound.bytes, bound.source_desc });
        };
        for ([_]?fx.UniformLimits.Bound{ o.lim.vertex_stage, o.lim.fragment_stage }, [_]reflect.Stage{ .vs, .fs }, [_][]const u8{ "vertex", "fragment" }) |stage_bound, stage, stage_name| {
            const bound = stage_bound orelse continue;
            var bytes: u32 = 0;
            for ([_][]const reflect.Block{ o.prog.blocks, o.prog.sys_blocks }) |list| for (list) |b| if (b.stage == stage) {
                bytes += b.size;
            };
            if (bytes > bound.bytes) c.at(o.shader, "the uniform blocks of the {s} stage of shader '{s}' are {d} bytes, the engine's included; a stage on {s} holds {d} ({s})", .{ stage_name, o.shader, bytes, o.lim.backend_name, bound.bytes, bound.source_desc });
        }
    }
};

const engine_fields = [_]struct { name: []const u8, ty: reflect.Ty, kind: fx.FieldKind }{
    .{ .name = "sys_time", .ty = .float, .kind = .time },
    .{ .name = "sys_flip", .ty = .float, .kind = .flip },
    .{ .name = "sys_enabled", .ty = .float, .kind = .enabled },
    .{ .name = "sys_history_valid", .ty = .float, .kind = .history_valid },
    .{ .name = "sys_debug", .ty = .float, .kind = .debug },
    .{ .name = "sys_eye", .ty = .vec2, .kind = .eye },
    .{ .name = "sys_xform", .ty = .vec4, .kind = .xform },
    .{ .name = "sys_camera", .ty = .vec4, .kind = .camera },
    .{ .name = "sys_tonemap", .ty = .vec4, .kind = .tonemap },
    .{ .name = "sys_view", .ty = .mat4, .kind = .view },
    .{ .name = "sys_inv_view_proj", .ty = .mat4, .kind = .inv_view_proj },
    .{ .name = "sys_camera_pos", .ty = .vec3, .kind = .camera_pos },
    .{ .name = "sys_sun_dir", .ty = .vec4, .kind = .sun_dir },
    .{ .name = "sys_sky", .ty = .vec4, .kind = .sky },
};

fn engineKind(ctx: *Ctx, prog: *const reflect.Program, m: reflect.Member) ?fx.FieldKind {
    const n = m.name;
    if (m.array_len == 1) {
        for (engine_fields) |ef| if (std.mem.eql(u8, n, ef.name) and m.ty == ef.ty) return ef.kind;
        if (std.mem.startsWith(u8, n, "sys_texel_") and m.ty == .vec2) {
            const img = n["sys_texel_".len..];
            for (prog.images, 0..) |im, i| if (std.mem.eql(u8, im.name, img)) return .{ .texel = @intCast(i) };
            ctx.diag.print("{s}: shader member '{s}': there is no texture '{s}'\n", .{ ctx.name, n, img });
            ctx.ok = false;
            return null;
        }
    }
    ctx.diag.print("{s}: shader member '{s}' is not an engine field (", .{ ctx.name, n });
    for (engine_fields) |ef| ctx.diag.print("{s} {s}, ", .{ ef.name, @tagName(ef.ty) });
    ctx.diag.print("sys_texel_<texture> vec2)\n", .{});
    ctx.ok = false;
    return null;
}

fn meshChecks(ctx: *Ctx, o: struct { file: File, prog: *const reflect.Program, reg: *const fx.Registry }) void {
    const shader = o.file.shader;
    for (o.prog.blocks) |b| if (fx.MeshSlot.at(fx.mesh_blocks, b.slot)) |eng| {
        ctx.at(shader, "uniform block '{s}' of shader '{s}' has binding {d}, which the engine's '{s}' holds (enginex/mesh.glsl)", .{ b.name, shader, b.slot, eng });
    };
    for (o.prog.images) |im| {
        if (fx.MeshSlot.at(fx.mesh_views, im.slot)) |eng| ctx.at(shader, "texture '{s}' of shader '{s}' has binding {d}, which the engine's '{s}' holds (enginex/mesh.glsl)", .{ im.name, shader, im.slot, eng });
        const from_model = fx.modelTexture(im.name) != null or fx.detailTexture(im.name) != null;
        const given = for (o.file.textures) |t| {
            if (std.mem.eql(u8, t.slot, im.name) and t.path.len > 0) break true;
        } else false;
        if (!from_model and !given) ctx.at(shader, "texture '{s}' of shader '{s}' has no image: a mesh material gives it in .textures, names it base_tex, normal_tex, orm_tex or emissive_tex for the model's, or detail_tex or detail_normal_tex for none", .{ im.name, shader });
    }
    for (o.prog.samplers) |sm| if (fx.MeshSlot.at(fx.mesh_samplers, sm.slot)) |eng| {
        ctx.at(shader, "sampler '{s}' of shader '{s}' has binding {d}, which the engine's '{s}' holds (enginex/mesh.glsl)", .{ sm.name, shader, sm.slot, eng });
    };
    const own_vertex = !std.mem.eql(u8, o.prog.vs_section, fx.mesh_vertex);
    for ([_][]const u8{ "depth_shader", "velocity_shader" }, [_][]const u8{ o.file.depth_shader, o.file.velocity_shader }) |field, name| {
        if (name.len == 0) {
            if (own_vertex) ctx.at(shader, "shader '{s}' has its own vertex stage '{s}', which may move the vertices: give .{s} (see enginex/mesh.glsl)", .{ shader, o.prog.vs_section, field });
            continue;
        }
        if (o.reg.findProgram(name) == null) {
            ctx.at(name, "unknown {s} '{s}'", .{ field, name });
            ctx.diag.len -= 1;
            ctx.diag.print(" (game:", .{});
            for (o.reg.programSlice()) |p| if (!std.mem.startsWith(u8, p.name, fx.builtin_prefix)) ctx.diag.print(" {s}", .{p.name});
            ctx.diag.print(")\n", .{});
        }
    }
}

/// Parses and checks `source` against the programs of `reg`. `name` is the registry name of the
/// effect and the file name in messages. On `InvalidMaterial` the reasons are in `diag`.
pub fn load(gpa: std.mem.Allocator, name: []const u8, source: [:0]const u8, reg: *const fx.Registry, diag: *Diag) LoadError!Material {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    var zd: std.zon.parse.Diagnostics = undefined;
    const parsed = std.zon.parse.fromSlice(File, .{ .gpa = gpa, .arena = a, .source = source, .diagnostics = &zd }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            const room = diag.buf[diag.len..];
            diag.len += (std.mem.print(room, "{f}\n", .{zd.fmt(name)}) catch room).len;
            return error.InvalidMaterial;
        },
    };

    var ctx = Ctx{ .name = name, .source = source, .diag = diag };
    const entry = reg.findProgram(parsed.shader) orelse {
        ctx.at(parsed.shader, "unknown shader '{s}'", .{parsed.shader});
        diag.len -= 1; // the newline; the list follows
        for ([_]bool{ true, false }) |engine| {
            diag.print("{s}", .{if (engine) " (engine:" else "; game:"});
            var none = true;
            for (reg.programSlice()) |p| if (std.mem.startsWith(u8, p.name, fx.builtin_prefix) == engine) {
                diag.print(" {s}", .{p.name});
                none = false;
            };
            if (none) diag.print(" none", .{});
        }
        diag.print(")\n", .{});
        return error.InvalidMaterial;
    };
    const prog = entry.info;

    // The vertex layout against the shader's inputs.
    switch (parsed.layout) {
        .fullscreen => if (prog.attrs.len != 0) ctx.at(parsed.shader, "shader '{s}' has vertex inputs; use .layout = .quad", .{parsed.shader}),
        .quad => if (!prog.hasAttr("pos") or !prog.hasAttr("uv0")) ctx.at(parsed.shader, "layout .quad needs the vertex inputs 'pos' and 'uv0' in shader '{s}'", .{parsed.shader}),
        .static_mesh => {
            if (!profile.has3d) ctx.at(parsed.shader, "layout .{s} is a 3D layout, but {s}", .{ @tagName(parsed.layout), profile.hint_3d });
            for ([_][]const u8{ "pos", "normal", "tangent", "uv0", "inst0", "inst1", "inst2" }) |attr| {
                if (!prog.hasAttr(attr)) ctx.at(parsed.shader, "a mesh layout needs the vertex input '{s}' in shader '{s}'", .{ attr, parsed.shader });
            }
            meshChecks(&ctx, .{ .file = parsed, .prog = prog, .reg = reg });
        },
    }
    if (parsed.layout != .static_mesh) for ([_][]const u8{ parsed.depth_shader, parsed.velocity_shader }) |companion| {
        if (companion.len > 0) ctx.at(companion, "'{s}': a depth or velocity shader is for a .static_mesh material", .{companion});
    };

    // Names in the file against the shader.
    for (parsed.params, 0..) |p, i| {
        for (parsed.params[0..i]) |q| if (std.mem.eql(u8, p.name, q.name)) ctx.at(p.name, "parameter '{s}' is given twice", .{p.name});
        var found = false;
        for (prog.blocks) |b| for (b.members) |m| {
            if (std.mem.eql(u8, m.name, p.name)) {
                found = true;
                if (m.isSys()) {
                    ctx.at(p.name, "'{s}' is filled by the engine and cannot be set", .{p.name});
                } else if (m.ty.floats() == 0) {
                    ctx.at(p.name, "parameter '{s}' has a type a material cannot set (float, vec2, vec3, vec4, mat4 or an array of one)", .{p.name});
                } else if (@as(usize, m.ty.floats()) * m.array_len != p.value.len) {
                    ctx.at(p.name, "parameter '{s}' takes {d} numbers, got {d}", .{ p.name, @as(usize, m.ty.floats()) * m.array_len, p.value.len });
                }
            }
        };
        if (!found) {
            ctx.at(p.name, "shader '{s}' has no parameter '{s}'", .{ parsed.shader, p.name });
            diag.len -= 1;
            diag.print(" (parameters:", .{});
            for (prog.blocks) |b| for (b.members) |m| if (!m.isSys() and m.ty.floats() != 0) diag.print(" {s}", .{m.name});
            diag.print(")\n", .{});
        }
    }
    for (parsed.textures, 0..) |t, i| {
        for (parsed.textures[0..i]) |q| if (std.mem.eql(u8, t.slot, q.slot)) ctx.at(t.slot, "texture '{s}' is given twice", .{t.slot});
        const im = prog.findImage(t.slot) orelse {
            ctx.at(t.slot, "shader '{s}' has no texture '{s}'", .{ parsed.shader, t.slot });
            diag.len -= 1;
            diag.print(" (textures:", .{});
            for (prog.images) |im| diag.print(" {s}", .{im.name});
            diag.print(")\n", .{});
            continue;
        };
        const sky = std.mem.eql(u8, t.path, sky_path);
        if (sky) {
            if (!profile.has3d) ctx.at(t.slot, "texture '{s}': {s} is the sky of the 3D renderer, but {s}", .{ t.slot, sky_path, profile.hint_3d });
            if (!std.mem.eql(u8, im.kind, "texture2D")) ctx.at(t.slot, "texture '{s}' of shader '{s}' is a {s}, and {s} is an equirect texture2D", .{ t.slot, parsed.shader, im.kind, sky_path });
            if (t.srgb or t.mips) ctx.at(t.slot, "texture '{s}': {s} is linear and has its mips; it takes no srgb or mips", .{ t.slot, sky_path });
        } else if (std.mem.startsWith(u8, t.path, fx.builtin_prefix)) {
            ctx.at(t.slot, "texture '{s}': unknown engine texture '{s}' (engine: {s})", .{ t.slot, t.path, sky_path });
        } else if (t.path.len == 0) {
            if (t.srgb or t.mips) ctx.at(t.slot, "texture '{s}' has no path: srgb and mips are for an image file", .{t.slot});
        } else if (t.srgb and std.ascii.endsWithIgnoreCase(t.path, ".hdr")) {
            ctx.at(t.slot, "texture '{s}': '{s}' is linear; srgb is for a PNG or JPEG", .{ t.slot, t.path });
        }
        if (t.sampler != null) {
            const paired = for (prog.pairs) |pr| {
                if (std.mem.eql(u8, pr.image, t.slot)) break true;
            } else false;
            if (!paired) ctx.at(t.slot, "texture '{s}' has a sampler, but the code of shader '{s}' samples it with no sampler of its own: the engine pairs them where the code says sampler2D({s}, <sampler>)", .{ t.slot, parsed.shader, t.slot });
        }
    }

    const samplers = try a.alloc(fx.SamplerSlot, prog.samplers.len);
    for (prog.samplers, samplers) |sm, *out| {
        var set: ?fx.Sampler = null;
        var from: []const u8 = "";
        for (prog.pairs) |pr| {
            if (!std.mem.eql(u8, pr.sampler, sm.name)) continue;
            for (parsed.textures) |t| {
                if (!std.mem.eql(u8, t.slot, pr.image)) continue;
                const given = t.sampler orelse continue;
                if (set) |prev| {
                    if (!std.meta.eql(prev, given)) ctx.at(t.slot, "textures '{s}' and '{s}' share sampler '{s}' of shader '{s}' and give it different settings", .{ from, t.slot, sm.name, parsed.shader });
                } else {
                    set = given;
                    from = t.slot;
                }
            }
        }
        switch (sm.kind) {
            .nonfiltering => if (set) |g| {
                if (g.filter == .linear or g.mip_filter == .linear) ctx.at(from, "sampler '{s}' of shader '{s}' is nonfiltering (@sampler_type): texture '{s}' gives it linear filtering", .{ sm.name, parsed.shader, from });
            } else {
                set = .{ .filter = .nearest };
            },
            .comparison => if (set == null or set.?.compare == .none) {
                ctx.at(parsed.shader, "sampler '{s}' of shader '{s}' is a comparison sampler (@sampler_type): a texture it samples gives .sampler = .{{ .compare = ... }}", .{ sm.name, parsed.shader });
            },
            .filtering => {},
        }
        if (sm.kind != .comparison) if (set) |g| if (g.compare != .none) {
            ctx.at(from, "texture '{s}' gives sampler '{s}' of shader '{s}' a compare, which is for a comparison sampler (@sampler_type {s} comparison)", .{ from, sm.name, parsed.shader, sm.name });
        };
        var model_texture: ?u8 = null;
        var shared = false;
        if (set == null and parsed.layout == .static_mesh) for (prog.pairs) |pr| {
            if (!std.mem.eql(u8, pr.sampler, sm.name)) continue;
            const k: u8 = @intCast(fx.modelTexture(pr.image) orelse {
                shared = true;
                continue;
            });
            if (model_texture != null and model_texture.? != k) shared = true;
            model_texture = k;
        };
        out.* = .{ .slot = sm.slot, .sampler = set, .model_texture = if (shared) null else model_texture };
    }

    if (reg.uniform_limits) |lim| ctx.uniformRoom(.{ .lim = lim, .prog = prog, .shader = parsed.shader });

    // Blocks, fields and the settable parameters.
    var blocks = try a.alloc(fx.Block, prog.blocks.len);
    var infos: std.ArrayList(ParamInfo) = .empty;
    var values: std.ArrayList(Material.Value) = .empty;
    for (prog.blocks, 0..) |b, bi| {
        var fields: std.ArrayList(fx.Field) = .empty;
        for (b.members) |m| {
            if (m.isSys()) {
                const kind = engineKind(&ctx, prog, m) orelse continue;
                try fields.append(a, .{ .name = try a.dupe(u8, m.name), .offset = m.offset, .count = m.ty.floats(), .kind = kind });
                continue;
            }
            if (m.ty.floats() == 0) {
                ctx.diag.print("{s}: shader member '{s}' has a type a material cannot set (float, vec2, vec3, vec4, mat4 or an array of one); name it sys_* if the engine fills it\n", .{ name, m.name });
                ctx.ok = false;
                continue;
            }
            var given: ?[]const f32 = null;
            for (parsed.params) |p| if (std.mem.eql(u8, p.name, m.name)) {
                given = p.value;
            };
            const value = try a.alloc(f32, @as(usize, m.ty.floats()) * m.array_len);
            @memset(value, 0);
            if (given) |g| {
                if (g.len == value.len) @memcpy(value, g);
            } else {
                ctx.at(parsed.shader, "parameter '{s}' of shader '{s}' is missing", .{ m.name, parsed.shader });
            }
            const live = try a.dupe(f32, value);
            try fields.append(a, .{ .name = try a.dupe(u8, m.name), .offset = m.offset, .count = m.ty.floats(), .len = m.array_len, .default = live });
            try infos.append(a, .{
                .name = try a.dupe(u8, m.name),
                .floats = @intCast(value.len),
                .hint = .{ .color = m.color, .has_range = m.has_range, .min = m.min, .max = m.max },
                .block = @intCast(bi),
                .field = @intCast(fields.items.len - 1),
            });
            try values.append(a, .{ .name = try a.dupe(u8, m.name), .value = value, .live = live });
        }
        blocks[bi] = .{ .stage = if (b.stage == .vs) .vs else .fs, .slot = b.slot, .size = b.size, .fields = fields.items };
    }

    var tex = try a.alloc(fx.TexSlot, prog.images.len);
    for (prog.images, 0..) |im, i| {
        const history = std.mem.eql(u8, im.name, "sys_history");
        if (history and parsed.layout != .fullscreen) ctx.at(parsed.shader, "texture 'sys_history' is the pass's history, which only a .fullscreen material has", .{});
        tex[i] = .{ .name = try a.dupe(u8, im.name), .view = im.slot, .history = history };
        for (parsed.textures) |t| if (std.mem.eql(u8, t.slot, im.name)) {
            if (history and t.path.len > 0) ctx.at(t.slot, "texture 'sys_history' is the pass's history and takes no path", .{});
            const sky = std.mem.eql(u8, t.path, sky_path);
            tex[i].fixed = if (sky) "" else try a.dupe(u8, t.path);
            tex[i].sky = sky;
            tex[i].srgb = t.srgb;
            tex[i].mips = t.mips;
        };
    }
    var bypass = false;
    for (blocks) |b| for (b.fields) |f| if (f.kind == .enabled) {
        bypass = true;
    };

    if (!ctx.ok) return error.InvalidMaterial;

    // The file as the material keeps it: the same strings, the values in shader order, so a save
    // writes them in the order of the shader.
    var file = parsed;
    const file_params = try a.alloc(Param, values.items.len);
    for (file_params, values.items) |*fp, v| fp.* = .{ .name = v.name, .value = v.value };
    file.params = file_params;
    var tex_params = try a.alloc(TextureParam, parsed.textures.len);
    for (parsed.textures, 0..) |t, i| tex_params[i] = t;
    file.textures = tex_params;

    const own_name = try a.dupe(u8, name);
    const desc_name = try a.dupe(u8, name);
    const program_name = try a.dupe(u8, parsed.shader);
    return .{
        .arena = arena,
        .name = own_name,
        .file = file,
        .desc = .{
            .name = desc_name,
            .kind = switch (parsed.layout) {
                .fullscreen => .fullscreen,
                .quad => .inline_quad,
                .static_mesh => .mesh_static,
            },
            .blend = parsed.blend,
            .cull = parsed.cull,
            .textures = tex,
            .samplers = samplers,
            .blocks = blocks,
            .shader = entry.shader,
            .program = program_name,
            .from_material = true,
            .bypass = bypass and parsed.layout == .fullscreen,
            .depth_program = try a.dupe(u8, parsed.depth_shader),
            .velocity_program = try a.dupe(u8, parsed.velocity_shader),
        },
        .params = infos.items,
        .values = values.items,
    };
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;
const tgpa = testing.allocator;

fn expectError(src: [:0]const u8, needle: []const u8) !void {
    var reg = try fx.Registry.withBuiltins(tgpa);
    defer reg.deinit();
    var d = Diag{};
    if (load(tgpa, "t.material", src, &reg, &d)) |*m| {
        var mm = m.*;
        mm.deinit();
        return error.TestExpectedError;
    } else |err| log.debug("expected error: {s}", .{@errorName(err)});
    testing.expect(std.mem.find(u8, d.message(), needle) != null) catch |e| {
        log.err("message was:\n{s}", .{d.message()});
        return e;
    };
}

const post_material: [:0]const u8 =
    \\.{
    \\    .shader = "builtin:post",
    \\    .params = .{
    \\        .{ .name = "vignette", .value = .{0.5} },
    \\        .{ .name = "grain", .value = .{0.03} },
    \\        .{ .name = "danger", .value = .{0} },
    \\        .{ .name = "darkness", .value = .{0.2} },
    \\        .{ .name = "hero_uv", .value = .{ 0.5, 0.6 } },
    \\        .{ .name = "fringe", .value = .{0.0018} },
    \\    },
    \\}
    \\
;

test "material: loads, becomes an effect, writes back the same bytes" {
    var reg = try fx.Registry.withBuiltins(tgpa);
    defer reg.deinit();
    var d = Diag{};
    var m = try load(tgpa, "materials/post.material", post_material, &reg, &d);
    defer m.deinit();
    try testing.expectEqual(@as(usize, 6), m.params.len);
    try testing.expectEqual(fx.Kind.fullscreen, m.desc.kind);
    try testing.expectEqual(@as(usize, 1), m.desc.textures.len);
    try testing.expectEqual(@as(u16, 48), m.desc.blocks[1].size);
    // sys_time and sys_flip are filled by the engine, not settable.
    var user: usize = 0;
    for (m.desc.blocks[1].fields) |f| if (f.kind == .user) {
        user += 1;
    };
    try testing.expectEqual(@as(usize, 6), user);
    const out = try m.text(tgpa);
    defer tgpa.free(out);
    try testing.expectEqualStrings(post_material, out);
}

test "material: set changes the value and the effect default" {
    var reg = try fx.Registry.withBuiltins(tgpa);
    defer reg.deinit();
    var d = Diag{};
    var m = try load(tgpa, "m.material", post_material, &reg, &d);
    defer m.deinit();
    try testing.expect(m.set("grain", &.{0.25}));
    try testing.expect(!m.set("grain", &.{ 1, 2 }));
    try testing.expect(!m.set("nope", &.{1}));
    try testing.expectEqual(@as(f32, 0.25), m.get("grain").?[0]);
    const out = try m.text(tgpa);
    defer tgpa.free(out);
    try testing.expect(std.mem.find(u8, out, ".{ .name = \"grain\", .value = .{0.25} }") != null);
}

test "material: two materials on one program keep their own values and effect defaults" {
    var reg = try fx.Registry.withBuiltins(tgpa);
    defer reg.deinit();
    var d = Diag{};
    var a = try load(tgpa, "a.material", post_material, &reg, &d);
    defer a.deinit();
    var b = try load(tgpa, "b.material", post_material, &reg, &d);
    defer b.deinit();
    try testing.expect(a.set("grain", &.{0.25}));
    try testing.expect(b.set("grain", &.{0.75}));
    try testing.expectEqual(@as(f32, 0.25), a.get("grain").?[0]);
    try testing.expectEqual(@as(f32, 0.75), b.get("grain").?[0]);
    for ([_]*const Material{ &a, &b }, [_]f32{ 0.25, 0.75 }) |m, want| {
        const info = m.params[1];
        try testing.expectEqualStrings("grain", info.name);
        try testing.expectEqual(want, m.desc.blocks[info.block].fields[info.field].default[0]);
    }
}

test "material: errors say file, line and column" {
    try expectError(".{ .shader = \"nope\" }", "t.material:1:");
    try expectError(".{ .shader = \"nope\" }", "unknown shader 'nope'");
    try expectError(
        \\.{
        \\    .shader = "builtin:post",
        \\    .params = .{
        \\        .{ .name = "vignette", .value = .{ 0.5, 1 } },
        \\    },
        \\}
    , "t.material:4:20: error: parameter 'vignette' takes 1 numbers, got 2");
    try expectError(
        \\.{
        \\    .shader = "builtin:post",
        \\    .params = .{ .{ .name = "sys_time", .value = .{1} } },
        \\}
    , "filled by the engine");
    try expectError(
        \\.{ .shader = "builtin:post", .params = .{ .{ .name = "bogus", .value = .{1} } } }
    , "has no parameter 'bogus' (parameters: vignette grain");
    try expectError(".{ .shader = \"builtin:post\" }", "parameter 'vignette' of shader 'builtin:post' is missing");
    try expectError(".{ .shader = \"builtin:post\", .layout = .quad }", "layout .quad needs the vertex inputs");
    // A syntax error comes from the ZON parser, also with a position.
    try expectError(".{ .shader = \"builtin:post\", .nope = 1 }", "t.material:1:");
}

const pair_glsl =
    \\@vs vs
    \\layout(binding=0) uniform vs_params { float sys_flip; };
    \\out vec2 uv;
    \\void main() {
    \\    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    \\    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    \\    uv = p;
    \\}
    \\@end
    \\@fs fs
    \\layout(binding=1) uniform fs_params { vec4 sys_sky; };
    \\layout(binding=0) uniform texture2D depth;
    \\layout(binding=1) uniform texture2D colour;
    \\layout(binding=2) uniform texture2D sky;
    \\layout(binding=3) uniform texture2D unused;
    \\layout(binding=0) uniform sampler pt;
    \\layout(binding=1) uniform sampler lin;
    \\@image_sample_type depth unfilterable_float
    \\@sampler_type pt nonfiltering
    \\in vec2 uv;
    \\out vec4 frag_color;
    \\void main() {
    \\    float d = texture(sampler2D(depth, pt), uv).r;
    \\    vec3 c = texture(sampler2D(colour, lin), uv).rgb + texture(sampler2D(sky, lin), uv).rgb * sys_sky.x;
    \\    frag_color = vec4(c * d, 1.0);
    \\}
    \\@end
    \\@program pair vs fs
;

const pair_material: [:0]const u8 =
    \\.{
    \\    .shader = "pair",
    \\    .textures = .{
    \\        .{
    \\            .slot = "colour",
    \\            .path = "ramp.png",
    \\            .sampler = .{ .wrap = .repeat },
    \\            .srgb = true,
    \\            .mips = true,
    \\        },
    \\        .{ .slot = "sky", .path = "builtin:sky", .sampler = .{ .wrap = .repeat } },
    \\    },
    \\}
    \\
;

fn withPair(arena: std.mem.Allocator) !fx.Registry {
    var reg = try fx.Registry.withBuiltins(tgpa);
    errdefer reg.deinit();
    var d = Diag{};
    const file = try reflect.parse(.{ .arena = arena, .file = "pair.glsl", .src = pair_glsl, .d = &d });
    try reg.addProgram(.{ .name = "pair", .info = file.find("pair").?, .shader = null, .file = "pair.glsl" });
    return reg;
}

fn expectPairError(src: [:0]const u8, needle: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(tgpa);
    defer arena.deinit();
    var reg = try withPair(arena.allocator());
    defer reg.deinit();
    var d = Diag{};
    if (load(tgpa, "t.material", src, &reg, &d)) |*m| {
        var mm = m.*;
        mm.deinit();
        return error.TestExpectedError;
    } else |err| log.debug("expected error: {s}", .{@errorName(err)});
    testing.expect(std.mem.find(u8, d.message(), needle) != null) catch |e| {
        log.err("message was:\n{s}", .{d.message()});
        return e;
    };
}

test "material: each sampler takes the settings of the textures the shader samples with it" {
    if (comptime !profile.has3d) return expectPairError(pair_material, "texture 'sky': builtin:sky is the sky of the 3D renderer");
    var arena = std.heap.ArenaAllocator.init(tgpa);
    defer arena.deinit();
    var reg = try withPair(arena.allocator());
    defer reg.deinit();
    var d = Diag{};
    var m = try load(tgpa, "pair.material", pair_material, &reg, &d);
    defer m.deinit();
    try testing.expectEqual(@as(usize, 2), m.desc.samplers.len);
    const pt = m.desc.samplers[0];
    const lin = m.desc.samplers[1];
    try testing.expectEqual(@as(u8, 0), pt.slot);
    try testing.expectEqual(fx.Sampler{ .filter = .nearest }, pt.sampler.?);
    try testing.expectEqual(@as(u8, 1), lin.slot);
    try testing.expectEqual(fx.Sampler{ .wrap = .repeat }, lin.sampler.?);
    for (m.desc.textures) |t| {
        if (std.mem.eql(u8, t.name, "colour")) {
            try testing.expectEqualStrings("ramp.png", t.fixed);
            try testing.expect(t.srgb and t.mips and !t.sky);
        } else if (std.mem.eql(u8, t.name, "sky")) {
            try testing.expect(t.sky and t.fixed.len == 0 and t.engineBound());
        } else try testing.expect(!t.engineBound());
    }
    const out = try m.text(tgpa);
    defer tgpa.free(out);
    try testing.expectEqualStrings(pair_material, out);
}

test "material: texture and sampler mistakes say which texture and why" {
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "depth", .sampler = .{ .filter = .linear } } } }
    , "sampler 'pt' of shader 'pair' is nonfiltering (@sampler_type): texture 'depth' gives it linear filtering");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{
        \\    .{ .slot = "colour", .sampler = .{ .wrap = .repeat } },
        \\    .{ .slot = "sky", .sampler = .{ .wrap = .clamp } },
        \\} }
    , "textures 'colour' and 'sky' share sampler 'lin' of shader 'pair' and give it different settings");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "unused", .sampler = .{} } } }
    , "texture 'unused' has a sampler, but the code of shader 'pair' samples it with no sampler of its own");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "colour", .sampler = .{ .compare = .less } } } }
    , "texture 'colour' gives sampler 'lin' of shader 'pair' a compare");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "colour", .path = "sky.hdr", .srgb = true } } }
    , "texture 'colour': 'sky.hdr' is linear; srgb is for a PNG or JPEG");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "colour", .mips = true } } }
    , "texture 'colour' has no path: srgb and mips are for an image file");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "colour", .path = "builtin:moon" } } }
    , "texture 'colour': unknown engine texture 'builtin:moon' (engine: builtin:sky)");
    try expectPairError(
        \\.{ .shader = "pair", .textures = .{ .{ .slot = "sky", .path = "builtin:sky", .mips = true } } }
    , "texture 'sky': builtin:sky is linear and has its mips; it takes no srgb or mips");
}
