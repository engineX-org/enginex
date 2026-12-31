//! The effect registry: the shaders a render graph can name, with their texture slots and uniform
//! blocks. The graph compiler reads only the descriptions. `gfx` uses the shader functions.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;

const shd_bloom = @import("shd_bloom");
const shd_composite = @import("shd_composite");
const shd_fog = @import("shd_fog");
const shd_fxaa = @import("shd_fxaa");
const shd_pbr = @import("shd_pbr");
const shd_post = @import("shd_post");
const shd_resample = @import("shd_resample");
const shd_ssao = @import("shd_ssao");
const shd_taa = @import("shd_taa");
const shd_tonemap = @import("shd_tonemap");
const shd_smaa = if (profile.has_smaa) @import("shd_smaa") else struct {};
const profile = @import("../profile.zig");
const reflect = @import("../material/reflect.zig");

pub const BlendMode = enum { none, alpha, add, premul };

/// Which triangles of a mesh are skipped: `back` those that face away from the camera.
pub const Cull = enum { back, front, none };

/// Where a uniform field gets its value.
pub const FieldKind = union(enum) {
    /// Set by the graph (`set`) or by the game (`Gfx.setUniform`). Keeps its value across frames.
    user,
    /// 1 when the sampled texture is stored bottom-up, else 0.
    flip,
    /// `Gfx.time`.
    time,
    /// The world point at the middle of the output (view centre plus shake), x and y.
    eye,
    /// Canvas to clip space scale and offset of the canvas pass that draws the effect.
    xform,
    /// Component `n` of the parameters of one inline draw (`Canvas.effect`).
    draw: u8,
    /// The user value divided by the size in pixels of input texture `n`, per axis.
    per_texel: u8,
    /// 1 / size in pixels of input texture `n`, per axis (a material's `sys_texel_<image>`).
    texel: u8,
    /// The 3D camera of the frame: tan of the half field of view in x and y, near and far (a material's
    /// `sys_camera`). Zeros when no 3D frame was recorded.
    camera,
    /// 1 when the pass is enabled, else 0. A pass whose effect is `bypass` still draws when it is
    /// switched off, and its shader copies the input.
    enabled,
    /// 1 when the history image holds the last frame of this pass, 0 for the first frame after the
    /// graph, the size or the camera changed (a material's `sys_history_valid`).
    history_valid,
    /// The renderer's debug view as a number (`render3d.Debug`, 0 for none), so a pass can step aside while a
    /// debug view draws into the scene colour (a material's `sys_debug`).
    debug,
    /// The tonemap of the scene's `Environment`: curve number in x (`render3d.environment.Tonemap`), white point in y, 0 and 0
    /// without an environment (a material's `sys_tonemap`).
    tonemap,
    /// The view matrix of the 3D camera (a material's `sys_view`). The identity when no 3D frame was recorded.
    view,
    /// The inverse of the view projection the scene was drawn with, the jitter of a temporal pass included, so a depth
    /// sample turns back into a world position (a material's `sys_inv_view_proj`). The identity when no 3D frame was
    /// recorded.
    inv_view_proj,
    /// The position of the 3D camera in the world (a material's `sys_camera_pos`). Zeros when no 3D frame was recorded.
    camera_pos,
    /// The unit vector toward the sun in xyz, w = 1 when the scene has a sun (a material's `sys_sun_dir`). Zeros
    /// without one.
    sun_dir,
    /// The sky of the scene's `Environment` as a texture `builtin:sky` binds it: its energy, its rotation in radians,
    /// its number of mip levels, and 1 while the environment lights the frame (a material's `sys_sky`). Zeros
    /// without one.
    sky,
};

pub const Field = struct {
    name: []const u8,
    /// Byte offset in the uniform block.
    offset: u32,
    /// Floats of one element: 1 to 4, or 16 for a `mat4`.
    count: u8,
    /// Elements of an array member, 1 for a single value.
    len: u16 = 1,
    kind: FieldKind = .user,
    /// The value, `floats()` numbers element by element; the ones it lacks are 0.
    default: []const f32 = &.{},
    /// Multiplied into a user value when it is written to the block.
    scale: f32 = 1,
    /// A slider range for the editor: min, max. Equal values mean none.
    range: [2]f32 = .{ 0, 0 },
    /// Names of the whole values 0, 1, ... the field takes; the editor shows a list instead of a slider.
    choices: []const []const u8 = &.{},

    pub fn floats(f: Field) usize {
        return @as(usize, f.count) * f.len;
    }

    /// The byte offset in the block of number `i` of the value. An element of an array starts on 16 bytes (std140).
    pub fn at(f: Field, i: usize) usize {
        if (f.len == 1) return f.offset + i * 4;
        const stride = (@as(usize, f.count) * 4 + 15) / 16 * 16;
        return f.offset + i / f.count * stride + i % f.count * 4;
    }
};

pub const Stage = enum { vs, fs };

pub const Block = struct {
    stage: Stage,
    /// Uniform block slot from the shader reflection (`UB_*`).
    slot: u8,
    /// Size in bytes (`@sizeOf` of the reflected struct).
    size: u32,
    fields: []const Field,
};

/// What the GPU backend holds of a material's uniform blocks: each block, and all the blocks of one stage together,
/// the engine's `sys_*` ones included.
pub const UniformLimits = struct {
    backend_name: []const u8,
    block: ?Bound = null,
    vertex_stage: ?Bound = null,
    fragment_stage: ?Bound = null,

    pub const Bound = struct { bytes: u32, source_desc: []const u8 };

    /// `_SG_VK_MAX_UNIFORM_UPDATE_SIZE` of sokol_gfx.
    const sokol_vk_update = 1 << 16;

    /// The limits of `backend`. `gl_vertex_components` (GL_MAX_VERTEX_UNIFORM_COMPONENTS) and `vk_uniform_range`
    /// (maxUniformBufferRange) are what the device reports, 0 when unknown; `uniform_buffer_size` is what the engine
    /// gave `sg.setup`.
    pub fn of(o: struct { backend: sg.Backend, gl_vertex_components: i32 = 0, vk_uniform_range: u32 = 0, uniform_buffer_size: u32 }) UniformLimits {
        // sokol's GL backend has no uniform buffers: sokol-shdc makes each block a vec4 array, which sokol uploads with
        // glUniform4fv, so the blocks of a stage share its uniform components. sokol reports the vertex stage's count
        // of the device, not the fragment stage's.
        const vertex: ?Bound = if (o.gl_vertex_components > 0) .{ .bytes = @intCast(o.gl_vertex_components * 4), .source_desc = "GL_MAX_VERTEX_UNIFORM_COMPONENTS of the device" } else null;
        return switch (o.backend) {
            .GLCORE => .{
                .backend_name = "OpenGL",
                .vertex_stage = vertex orelse .{ .bytes = 4096, .source_desc = "GL_MAX_VERTEX_UNIFORM_COMPONENTS, the 1024 floats OpenGL 4.1 guarantees" },
                .fragment_stage = .{ .bytes = 4096, .source_desc = "GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, the 1024 floats OpenGL 4.1 guarantees" },
            },
            .GLES3 => .{
                .backend_name = "OpenGL ES",
                .vertex_stage = vertex orelse .{ .bytes = 4096, .source_desc = "GL_MAX_VERTEX_UNIFORM_COMPONENTS, the 1024 floats OpenGL ES 3.0 guarantees" },
                .fragment_stage = .{ .bytes = 3584, .source_desc = "GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, the 896 floats OpenGL ES 3.0 guarantees" },
            },
            .VULKAN => .{ .backend_name = "Vulkan", .block = if (o.vk_uniform_range >= sokol_vk_update)
                .{ .bytes = sokol_vk_update, .source_desc = "the most sokol writes in one sg_apply_uniforms" }
            else if (o.vk_uniform_range > 0)
                .{ .bytes = o.vk_uniform_range, .source_desc = "maxUniformBufferRange of the device" }
            else
                .{ .bytes = 16384, .source_desc = "maxUniformBufferRange, the least Vulkan guarantees" } },
            .D3D11 => .{ .backend_name = "Direct3D 11", .block = .{ .bytes = 65536, .source_desc = "a constant buffer of 4096 vec4" } },
            .METAL_IOS, .METAL_MACOS, .METAL_SIMULATOR => .{ .backend_name = "Metal", .block = .{ .bytes = o.uniform_buffer_size, .source_desc = "sokol's uniform buffer of a frame" } },
            else => .{ .backend_name = @tagName(o.backend) },
        };
    }
};

pub const TexSlot = struct {
    name: []const u8,
    /// View slot from the shader reflection (`VIEW_*`).
    view: u8,
    /// An image file (asset path) bound instead of a render target. A graph pass gives no input
    /// for it. Set by materials.
    fixed: []const u8 = "",
    /// The image the pass wrote into its second target last frame (a material's `sys_history`). The
    /// engine binds it; a graph pass gives no input for it, and the pass writes two targets.
    history: bool = false,
    /// An image the engine makes for the pass and binds (the blending weights of SMAA). A graph
    /// pass gives no input for it.
    owned: bool = false,
    /// The sky the scene's `Environment` baked (a material's `builtin:sky`). A graph pass gives no input for it.
    sky: bool = false,
    /// `fixed` is colour stored as sRGB: the GPU turns it linear as the shader samples it.
    srgb: bool = false,
    mips: bool = false,

    pub fn engineBound(t: TexSlot) bool {
        return t.fixed.len > 0 or t.history or t.owned or t.sky;
    }
};

pub const Sampler = struct {
    filter: Filter = .linear,
    mip_filter: Filter = .nearest,
    wrap: Wrap = .clamp,
    /// A comparison sampler (`@sampler_type <name> comparison`) compares the reference value with the texel
    /// this way; any other sampler has `none`.
    compare: Compare = .none,

    pub const Filter = enum { nearest, linear };
    pub const Wrap = enum { clamp, repeat, mirror };
    pub const Compare = enum { none, less, less_equal, equal, greater_equal, greater, not_equal, always };
};

/// A sampler binding of an effect. `sampler` null takes the layout's: linear and clamping for a fullscreen
/// effect; for a mesh, the sampler of the model's textures (linear with linear mips, repeating, anisotropic).
pub const SamplerSlot = struct {
    slot: u8,
    sampler: ?Sampler = null,
    /// For a mesh sampler without settings that samples one of `mesh_model_textures` and no other texture: its
    /// index there. The draw binds the sampler the model's file gives that texture.
    model_texture: ?u8 = null,
};

pub const Kind = enum {
    /// One triangle over the whole target. Used by `fullscreen` and `present` passes.
    fullscreen,
    /// A quad over the whole canvas, recorded in a canvas with `Canvas.effect`. The shader takes
    /// position and uv attributes.
    inline_quad,
    /// Meshes of the 3D renderer: a static mesh with per-instance matrices.
    mesh_static,
};

pub const EffectDesc = struct {
    name: []const u8,
    kind: Kind,
    blend: BlendMode = .none,
    cull: Cull = .back,
    textures: []const TexSlot = &.{},
    samplers: []const SamplerSlot = &.{},
    blocks: []const Block,
    /// Floats an inline draw passes (at most 8).
    draw_floats: u8 = 0,
    /// The precompiled shader. Null for an effect whose shader comes from the program of the same
    /// name in `Registry.programs` (materials).
    shader: ?*const fn (sg.Backend) sg.ShaderDesc = null,
    /// The shader program this effect draws with; the effect's name when empty. A program is what
    /// shader hot reload replaces.
    program: []const u8 = "",
    /// Built from a material file; `name` is the material's path.
    from_material: bool = false,
    /// The effect is FSR2, a chain of compute passes that `gfx` runs itself; it has no shader here,
    /// only the fields and texture slots the graph names. The pass keeps its own history like a
    /// temporal pass, and its target is also a storage image.
    fsr2: bool = false,
    /// The effect is SMAA 1x, a `present` effect: before it draws, `gfx` runs the edge detection and the
    /// blending weight pass of the effect's `src` input into images it owns, and the effect draws the
    /// neighborhood blending with them. Needs `bypass`.
    smaa: bool = false,
    /// A fullscreen effect that can be switched off in the editor without leaving a black target:
    /// a disabled pass still draws, with a field of kind `enabled` at 0 so the shader copies its
    /// input. The effect needs one input and a target of the same size.
    bypass: bool = false,
    /// Not empty for an effect that stands in for one this build does not have: it copies its input,
    /// and the plan warns with this text while a pass of it is on.
    stand_in: []const u8 = "",
    /// A mesh material: the programs that draw it into the depth prepass and the shadow maps, and into the velocity
    /// target, when its vertex stage moves vertices (`depth_shader`, `velocity_shader`). Empty: the engine's.
    depth_program: []const u8 = "",
    velocity_program: []const u8 = "",

    /// A fullscreen effect with a `history` texture: the pass keeps its result for the next frame (temporal
    /// antialiasing). It draws into its target and into a second image of the same size and format that
    /// the engine owns.
    pub fn usesHistory(e: *const EffectDesc) bool {
        for (e.textures) |t| if (t.history) return true;
        return false;
    }

    pub fn programName(e: *const EffectDesc) []const u8 {
        return if (e.program.len > 0) e.program else e.name;
    }
};

pub const Program = struct {
    name: []const u8,
    info: *const reflect.Program,
    /// Null for a program only shader hot reload compiled, which the binary does not have.
    shader: ?*const fn (sg.Backend) sg.ShaderDesc,
    /// The `.glsl` file, for hot reload and messages.
    file: []const u8,

    /// The program `name` (an `@program` of the file) of a shader module that `Game.addShader` or
    /// `Enginex.shaderModule` made, reflected at comptime from the file's text in the module. A material names it by
    /// `name` once the game lists it in `app.Options.shaders`. A mistake in the file, or a program it does not have,
    /// is a compile error.
    pub fn of(Shd: type, comptime name: []const u8) Program {
        const info = comptime blk: {
            const file = &Reflected(Shd).file;
            const p = file.find(name) orelse @compileError(Shd.glsl_file ++ " has no @program " ++ name);
            for (p.blocks) |b| {
                if (@field(Shd, "UB_" ++ b.name) != b.slot) @compileError("reflection of " ++ name ++ ": block " ++ b.name ++ " has another slot in the generated module");
            }
            for (p.images) |im| {
                if (@field(Shd, "VIEW_" ++ im.name) != im.slot) @compileError("reflection of " ++ name ++ ": texture " ++ im.name ++ " has another slot in the generated module");
            }
            @setEvalBranchQuota(200_000);
            if (profile.has3d) for (@typeInfo(Shd).@"struct".decl_names) |dn| {
                for ([_][]const u8{ "UB_", "VIEW_", "SMP_" }, [_][]const MeshSlot{ mesh_blocks, mesh_views, mesh_samplers }) |prefix, table| {
                    if (!std.mem.startsWith(u8, dn, prefix)) continue;
                    const sys = dn[prefix.len..];
                    const want = MeshSlot.find(table, sys) orelse continue;
                    const got = @field(Shd, dn);
                    if (got != want) @compileError(std.fmt.comptimePrint("{s}: {s} has binding {d}; the 3D renderer binds it at {d} (enginex/mesh.glsl)", .{ Shd.glsl_file, sys, got, want }));
                }
            };
            break :blk p;
        };
        const desc_fn = comptime blk: {
            var camel: []const u8 = "";
            var up = false;
            for (name) |c| {
                if (c == '_') {
                    up = true;
                    continue;
                }
                camel = camel ++ .{if (up) std.ascii.toUpper(c) else c};
                up = false;
            }
            break :blk camel ++ "ShaderDesc";
        };
        return .{ .name = name, .info = info, .shader = @field(Shd, desc_fn), .file = Shd.glsl_file };
    }
};

/// A binding of `enginex/mesh.glsl`: an engine block, texture or sampler of a mesh program.
pub const MeshSlot = struct {
    name: []const u8,
    slot: u8,

    pub fn find(table: []const MeshSlot, name: []const u8) ?u8 {
        for (table) |e| if (std.mem.eql(u8, e.name, name)) return e.slot;
        return null;
    }

    /// The name of the engine binding in `table` at `slot`, or null when a material's own resource may take it.
    pub fn at(table: []const MeshSlot, slot: u8) ?[]const u8 {
        for (table) |e| if (e.slot == slot) return e.name;
        return null;
    }
};

fn sysSlots(comptime prefix: []const u8) []const MeshSlot {
    comptime {
        var out: []const MeshSlot = &.{};
        for (@typeInfo(shd_pbr).@"struct".decl_names) |dn| {
            if (!std.mem.startsWith(u8, dn, prefix ++ "sys_")) continue;
            out = out ++ [_]MeshSlot{.{ .name = dn[prefix.len..], .slot = @field(shd_pbr, dn) }};
        }
        return out;
    }
}

/// The texture bindings of `enginex_scene_color` and `enginex_scene_depth` in `enginex/mesh.glsl`.
pub const mesh_view_scene_color = 16;
pub const mesh_view_scene_depth = 17;

/// The engine's uniform blocks, textures and samplers of a mesh program, at the bindings `enginex/mesh.glsl` gives
/// them. Empty without the 3D renderer.
pub const mesh_blocks: []const MeshSlot = if (profile.has3d) sysSlots("UB_") else &.{};
pub const mesh_views: []const MeshSlot = if (profile.has3d) sysSlots("VIEW_") ++ &[_]MeshSlot{
    .{ .name = "sys_scene_color", .slot = mesh_view_scene_color },
    .{ .name = "sys_scene_depth", .slot = mesh_view_scene_depth },
} else &.{};
pub const mesh_samplers: []const MeshSlot = if (profile.has3d) sysSlots("SMP_") else &.{};

/// The textures of a mesh material that the model's primitive fills, in the order of its images: base colour,
/// normal, occlusion-roughness-metalness, emission.
pub const mesh_model_textures = [_][]const u8{ "base_tex", "normal_tex", "orm_tex", "emissive_tex" };

/// The index in `mesh_model_textures` of the texture `name`, or null for one the model does not fill.
pub fn modelTexture(name: []const u8) ?usize {
    for (mesh_model_textures, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

/// The detail textures of a mesh material: albedo, then normal. A material file may leave them out; the renderer then
/// binds a default image and sets `draw_b.y` (albedo) or `draw_b.z` (normal) of `sys_fs_draw` to 0, else 1.
pub const mesh_detail_textures = [_][]const u8{ "detail_tex", "detail_normal_tex" };

pub fn detailTexture(name: []const u8) ?usize {
    for (mesh_detail_textures, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

/// The vertex stage of `enginex/mesh.glsl` that draws a mesh where its vertices are. A mesh program with any other
/// vertex stage may move them, and its material names a depth and a velocity program.
pub const mesh_vertex = "enginex_vs_mesh";

/// The start of the name of every program and effect of the engine (`builtin:post`). Any other name is the game's.
pub const builtin_prefix = "builtin:";

fn engine(Shd: type, comptime name: []const u8) Program {
    var p = Program.of(Shd, name);
    p.name = builtin_prefix ++ name;
    return p;
}

fn Reflected(Shd: type) type {
    return struct {
        const file = reflect.comptimeFile(.{ .file = Shd.glsl_file, .included = Shd.glsl_included, .src = Shd.glsl });
    };
}

const programs_2d = [_]Program{
    engine(shd_composite, "composite"),
    engine(shd_post, "post"),
    engine(shd_bloom, "bloom_down"),
    engine(shd_bloom, "bloom_blur"),
    engine(shd_bloom, "bloom_final"),
    engine(shd_fog, "fog"),
    engine(shd_fxaa, "fxaa"),
};

/// The programs of the 3D renderer; a 2D project has no such shaders.
const programs_3d: []const Program = if (profile.has3d) &.{
    engine(shd_tonemap, "tonemap"),
    engine(shd_ssao, "ssao"),
    engine(shd_ssao, "ssao_blur"),
    engine(shd_taa, "taa"),
    engine(shd_taa, "velocity_view"),
    engine(shd_resample, "resample"),
    engine(shd_pbr, "pbr"),
} else &.{};

pub const builtin_programs = programs_2d ++ programs_3d;

/// Indices of the built-in effects in `builtin`.
pub const Builtin = enum(u8) { composite, post, bloom_down, bloom_blur, bloom_final, fog, fxaa };

fn off(T: type, comptime field: []const u8) u32 {
    return @offsetOf(T, field);
}

const flip_vs = Block{ .stage = .vs, .slot = 0, .size = 16, .fields = &.{.{ .name = "flip", .offset = 0, .count = 1, .kind = .flip }} };

pub const builtin = [_]EffectDesc{
    .{
        .name = builtin_prefix ++ "composite",
        .kind = .fullscreen,
        .blend = .premul,
        .textures = &.{
            .{ .name = "albedo_tex", .view = shd_composite.VIEW_albedo_tex },
            .{ .name = "lit_tex", .view = shd_composite.VIEW_lit_tex },
            .{ .name = "light_tex", .view = shd_composite.VIEW_light_tex },
        },
        .samplers = &.{.{ .slot = shd_composite.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_composite.UB_fs_params, .size = @sizeOf(shd_composite.FsParams), .fields = &.{
                .{ .name = "modulate", .offset = 0, .count = 4, .default = &.{ 1, 1, 1, 1 } },
            } },
        },
        .shader = shd_composite.compositeShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "post",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "screen", .view = shd_post.VIEW_screen }},
        .samplers = &.{.{ .slot = shd_post.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_post.UB_fs_params, .size = @sizeOf(shd_post.FsParams), .fields = &.{
                .{ .name = "vignette", .offset = off(shd_post.FsParams, "vignette"), .count = 1, .default = &.{0.5} },
                .{ .name = "grain", .offset = off(shd_post.FsParams, "grain"), .count = 1, .default = &.{0.03} },
                .{ .name = "danger", .offset = off(shd_post.FsParams, "danger"), .count = 1 },
                .{ .name = "darkness", .offset = off(shd_post.FsParams, "darkness"), .count = 1, .default = &.{0.2} },
                .{ .name = "hero_uv", .offset = off(shd_post.FsParams, "hero_uv"), .count = 2, .default = &.{ 0.5, 0.6 } },
                .{ .name = "fringe", .offset = off(shd_post.FsParams, "fringe"), .count = 1, .default = &.{0.0018} },
                .{ .name = "time", .offset = off(shd_post.FsParams, "sys_time"), .count = 1, .kind = .time },
                .{ .name = "flipv", .offset = off(shd_post.FsParams, "sys_flip"), .count = 1, .kind = .flip },
            } },
        },
        .shader = shd_post.postShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "bloom_down",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "src", .view = shd_bloom.VIEW_src }},
        .samplers = &.{.{ .slot = shd_bloom.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_bloom.UB_down_params, .size = @sizeOf(shd_bloom.DownParams), .fields = &.{
                .{ .name = "texel", .offset = 0, .count = 2, .kind = .{ .per_texel = 0 }, .default = &.{ 0.5, 0.5 } },
                .{ .name = "bright_pass", .offset = 8, .count = 1 },
            } },
        },
        .shader = shd_bloom.bloomDownShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "bloom_blur",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "src", .view = shd_bloom.VIEW_src }},
        .samplers = &.{.{ .slot = shd_bloom.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_bloom.UB_blur_params, .size = @sizeOf(shd_bloom.BlurParams), .fields = &.{
                .{ .name = "dir", .offset = 0, .count = 2, .kind = .{ .per_texel = 0 }, .default = &.{ 1, 0 } },
            } },
        },
        .shader = shd_bloom.bloomBlurShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "bloom_final",
        .kind = .fullscreen,
        .textures = &.{
            .{ .name = "base_tex", .view = shd_bloom.VIEW_base_tex },
            .{ .name = "g1", .view = shd_bloom.VIEW_g1 },
            .{ .name = "g2", .view = shd_bloom.VIEW_g2 },
            .{ .name = "g3", .view = shd_bloom.VIEW_g3 },
            .{ .name = "g4", .view = shd_bloom.VIEW_g4 },
        },
        .samplers = &.{.{ .slot = shd_bloom.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{
                .stage = .fs,
                .slot = shd_bloom.UB_final_params,
                .size = @sizeOf(shd_bloom.FinalParams),
                .fields = &.{
                    // The shader wants half of the glow intensity.
                    .{ .name = "intensity", .offset = 0, .count = 1, .default = &.{0.75}, .scale = 0.5 },
                },
            },
        },
        .shader = shd_bloom.bloomFinalShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "fog",
        .kind = .inline_quad,
        .blend = .alpha,
        .draw_floats = 7,
        .blocks = &.{
            .{ .stage = .vs, .slot = shd_fog.UB_vs_params, .size = @sizeOf(shd_fog.VsParams), .fields = &.{.{ .name = "xform", .offset = 0, .count = 4, .kind = .xform }} },
            .{ .stage = .fs, .slot = shd_fog.UB_fs_params, .size = @sizeOf(shd_fog.FsParams), .fields = &.{
                .{ .name = "color", .offset = 0, .count = 4, .kind = .{ .draw = 0 } },
                .{ .name = "eye", .offset = 16, .count = 2, .kind = .eye },
                .{ .name = "depth", .offset = 24, .count = 1, .kind = .{ .draw = 4 } },
                .{ .name = "speed", .offset = 28, .count = 1, .kind = .{ .draw = 5 } },
                .{ .name = "time", .offset = 32, .count = 1, .kind = .time },
                .{ .name = "density", .offset = 36, .count = 1, .default = &.{1} },
                .{ .name = "alpha", .offset = 40, .count = 1, .kind = .{ .draw = 6 } },
            } },
        },
        .shader = shd_fog.fogShaderDesc,
    },
    .{
        .name = builtin_prefix ++ "fxaa",
        .kind = .fullscreen,
        .bypass = true,
        .textures = &.{.{ .name = "src", .view = shd_fxaa.VIEW_src }},
        .samplers = &.{.{ .slot = shd_fxaa.SMP_smp }},
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_fxaa.UB_fs_params, .size = @sizeOf(shd_fxaa.FsParams), .fields = &.{
                .{ .name = "subpix", .offset = off(shd_fxaa.FsParams, "subpix"), .count = 1, .default = &.{0.75}, .range = .{ 0, 1 } },
                .{ .name = "edge_threshold", .offset = off(shd_fxaa.FsParams, "edge_threshold"), .count = 1, .default = &.{0.166}, .range = .{ 0.063, 0.333 } },
                .{ .name = "edge_threshold_min", .offset = off(shd_fxaa.FsParams, "edge_threshold_min"), .count = 1, .default = &.{0.0833}, .range = .{ 0.0312, 0.0833 } },
                .{ .name = "search_steps", .offset = off(shd_fxaa.FsParams, "search_steps"), .count = 1, .default = &.{12}, .range = .{ 1, 12 } },
                .{ .name = "texel", .offset = off(shd_fxaa.FsParams, "sys_texel_src"), .count = 2, .kind = .{ .texel = 0 } },
                .{ .name = "enabled", .offset = off(shd_fxaa.FsParams, "sys_enabled"), .count = 1, .kind = .enabled },
            } },
        },
        .shader = shd_fxaa.fxaaShaderDesc,
    },
};

/// The ways to ask for the resolution FSR2 renders at, as `quality` of the `fsr2` effect. `custom`
/// leaves it to the graph's `render_scale`.
pub const Fsr2Quality = enum(u8) { custom, quality, balanced, performance, ultra_performance };

/// Pixels per output pixel on each axis for a quality mode (`ffxFsr2GetUpscaleRatioFromQualityMode`),
/// or null for `custom`.
pub fn fsr2Ratio(q: Fsr2Quality) ?f32 {
    return switch (q) {
        .custom => null,
        .quality => 1.5,
        .balanced => 1.7,
        .performance => 2.0,
        .ultra_performance => 3.0,
    };
}

/// The mode a `quality` field value stands for; values off the list round to the nearest.
pub fn fsr2QualityOf(v: f32) Fsr2Quality {
    const n: u8 = @intFromFloat(std.math.clamp(@round(v), 0, 4));
    return @fromBackingInt(@intCast(n));
}

/// AMD FidelityFX Super Resolution 2 (3D projects). Inputs: `color` (the jittered HDR scene, float),
/// `velocity` (an `rg16f` target of a `velocity` stage) and `depth` (the single-sample depth of that
/// stage), all at the size of the scene. The target is an `rgba16f` image at the size of the output.
pub const fsr2_effect = EffectDesc{
    .name = builtin_prefix ++ "fsr2",
    .kind = .fullscreen,
    .fsr2 = true,
    .textures = &.{
        .{ .name = "color", .view = 0 },
        .{ .name = "velocity", .view = 1 },
        .{ .name = "depth", .view = 2 },
    },
    .blocks = &.{.{ .stage = .fs, .slot = 0, .size = 16, .fields = &.{
        .{ .name = "quality", .offset = 0, .count = 1, .range = .{ 0, 4 } },
        .{ .name = "sharpness", .offset = 4, .count = 1, .default = &.{0.5}, .range = .{ 0, 1 } },
    } }},
};

/// SMAA 1x (projects built with SMAA), the third pass of the three. Inputs: `src`, a single-sample `rgba8` image of
/// the output's size that is already tonemapped; `weights` is the engine's. `preset` is 0 low, 1 medium,
/// 2 high, 3 ultra; `edge_threshold` 0 takes the preset's (0.15, 0.1, 0.1, 0.05).
pub const smaa_effect = if (profile.has_smaa) EffectDesc{
    .name = builtin_prefix ++ "smaa",
    .kind = .fullscreen,
    .smaa = true,
    .bypass = true,
    .textures = &.{
        .{ .name = "src", .view = shd_smaa.VIEW_src },
        .{ .name = "weights", .view = shd_smaa.VIEW_weights, .owned = true },
    },
    .samplers = &.{ .{ .slot = shd_smaa.SMP_smp_lin }, .{ .slot = shd_smaa.SMP_smp_pt, .sampler = .{ .filter = .nearest } } },
    .blocks = &.{
        flip_vs,
        .{ .stage = .fs, .slot = shd_smaa.UB_fs_params, .size = @sizeOf(shd_smaa.FsParams), .fields = &.{
            .{ .name = "preset", .offset = off(shd_smaa.FsParams, "preset"), .count = 1, .default = &.{2}, .range = .{ 0, 3 }, .choices = &.{ "low", "medium", "high", "ultra" } },
            .{ .name = "edge_threshold", .offset = off(shd_smaa.FsParams, "edge_threshold"), .count = 1, .range = .{ 0, 0.5 } },
            .{ .name = "texel", .offset = off(shd_smaa.FsParams, "sys_texel_src"), .count = 2, .kind = .{ .texel = 0 } },
            .{ .name = "enabled", .offset = off(shd_smaa.FsParams, "sys_enabled"), .count = 1, .kind = .enabled },
        } },
    },
    .shader = shd_smaa.smaaBlendShaderDesc,
} else EffectDesc{
    .name = builtin_prefix ++ "smaa",
    .kind = .fullscreen,
    .bypass = true,
    .stand_in = profile.no_smaa,
    .program = builtin_prefix ++ "fxaa",
    .textures = &.{.{ .name = "src", .view = shd_fxaa.VIEW_src }},
    .samplers = &.{.{ .slot = shd_fxaa.SMP_smp }},
    .blocks = &.{
        flip_vs,
        .{ .stage = .fs, .slot = shd_fxaa.UB_fs_params, .size = @sizeOf(shd_fxaa.FsParams), .fields = &.{
            .{ .name = "preset", .offset = off(shd_fxaa.FsParams, "subpix"), .count = 1, .default = &.{2}, .range = .{ 0, 3 }, .choices = &.{ "low", "medium", "high", "ultra" } },
            .{ .name = "edge_threshold", .offset = off(shd_fxaa.FsParams, "edge_threshold"), .count = 1, .range = .{ 0, 0.5 } },
            .{ .name = "copy", .offset = off(shd_fxaa.FsParams, "sys_enabled"), .count = 1 },
            .{ .name = "texel", .offset = off(shd_fxaa.FsParams, "sys_texel_src"), .count = 2, .kind = .{ .texel = 0 } },
        } },
    },
    .shader = shd_fxaa.fxaaShaderDesc,
};

/// Each effect and program has its own allocation, which lives until `deinit`: a pointer to one stays valid while
/// the registry grows, and reads the current description after `put` replaces it.
pub const Registry = struct {
    gpa: std.mem.Allocator,
    effects: std.ArrayList(*EffectDesc) = .empty,
    programs: std.ArrayList(*Program) = .empty,
    /// What the GPU backend holds of a material's uniform blocks, which a material is checked against. Null without
    /// a device (a headless run), which checks none.
    uniform_limits: ?UniformLimits = null,

    pub fn withBuiltins(gpa: std.mem.Allocator) std.mem.Allocator.Error!Registry {
        var r: Registry = .{ .gpa = gpa };
        errdefer r.deinit();
        for (builtin) |e| try r.append(e);
        for (builtin_programs) |p| try r.addProgram(p);
        if (profile.has3d) try r.append(fsr2_effect);
        try r.append(smaa_effect);
        return r;
    }

    pub fn deinit(r: *Registry) void {
        for (r.effects.items) |e| r.gpa.destroy(e);
        for (r.programs.items) |p| r.gpa.destroy(p);
        r.effects.deinit(r.gpa);
        r.programs.deinit(r.gpa);
    }

    pub fn clone(r: *const Registry) std.mem.Allocator.Error!Registry {
        var c: Registry = .{ .gpa = r.gpa };
        errdefer c.deinit();
        for (r.effects.items) |e| try c.append(e.*);
        for (r.programs.items) |p| try c.addProgram(p.*);
        return c;
    }

    fn append(r: *Registry, desc: EffectDesc) std.mem.Allocator.Error!void {
        try r.effects.ensureUnusedCapacity(r.gpa, 1);
        const slot = try r.gpa.create(EffectDesc);
        slot.* = desc;
        r.effects.appendAssumeCapacity(slot);
    }

    pub fn programSlice(r: *const Registry) []const *const Program {
        return r.programs.items;
    }

    pub fn findProgram(r: *const Registry, name: []const u8) ?*const Program {
        for (r.programSlice()) |p| if (std.mem.eql(u8, p.name, name)) return p;
        return null;
    }

    /// Adds a program, or replaces the one of that name (a shader that was recompiled).
    pub fn addProgram(r: *Registry, p: Program) std.mem.Allocator.Error!void {
        for (r.programs.items) |q| if (std.mem.eql(u8, q.name, p.name)) {
            q.* = p;
            return;
        };
        try r.programs.ensureUnusedCapacity(r.gpa, 1);
        const slot = try r.gpa.create(Program);
        slot.* = p;
        r.programs.appendAssumeCapacity(slot);
    }

    /// Adds the effect, or replaces the one of that name. Slices in `desc` must outlive the registry.
    pub fn put(r: *Registry, desc: EffectDesc) AddError!void {
        if (r.find(desc.name)) |i| {
            try check(desc);
            r.effects.items[i].* = desc;
            return;
        }
        return r.add(desc);
    }

    fn check(desc: EffectDesc) AddError!void {
        if (desc.draw_floats > 8) return error.BadDescription;
        for (desc.blocks) |b| for (b.fields) |f| {
            if (f.count < 1 or (f.count > 4 and f.count != 16) or f.len < 1 or f.at(f.floats() - 1) + 4 > b.size) return error.BadDescription;
        };
    }

    pub fn slice(r: *const Registry) []const *const EffectDesc {
        return r.effects.items;
    }

    pub fn get(r: *const Registry, i: u16) *const EffectDesc {
        return r.effects.items[i];
    }

    pub const AddError = error{ DuplicateName, BadDescription, OutOfMemory };

    /// Slices in `desc` must outlive the registry (use comptime constants).
    pub fn add(r: *Registry, desc: EffectDesc) AddError!void {
        if (r.find(desc.name) != null) return error.DuplicateName;
        try check(desc);
        try r.append(desc);
    }

    pub fn find(r: *const Registry, name: []const u8) ?u16 {
        for (r.slice(), 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return @intCast(i);
        return null;
    }
};
