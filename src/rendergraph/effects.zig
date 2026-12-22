//! The effect registry: the shaders a render graph can name, with their texture slots and uniform
//! blocks. The graph compiler reads only the descriptions. `gfx` uses the shader functions.
//!
//! Games register their own effects with `Registry.add` (see `gfx.registerEffect`).
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;

const shd_composite = @import("shd_composite");
const shd_fog = @import("shd_fog");
const shd_post = @import("shd_post");
const shd_bloom = @import("shd_bloom");
const shd_fxaa = @import("shd_fxaa");
const shd_pbr = @import("shd_pbr");
const shd_tonemap = @import("shd_tonemap");
const shd_ssao = @import("shd_ssao");
const shd_taa = @import("shd_taa");
const shd_resample = @import("shd_resample");
const shd_smaa = if (profile.has_smaa) @import("shd_smaa") else struct {};
const reflect = @import("../material/reflect.zig");
const profile = @import("../profile.zig");

pub const BlendMode = enum { none, alpha, add, premul };

/// Which triangles of a mesh are skipped: `back` those that face away from the camera.
pub const Cull = enum { back, front, none };

/// Where a uniform field gets its value.
pub const FieldKind = union(enum) {
    /// Set by the graph (`set`) or by the game (`gfx.setUniform`). Keeps its value across frames.
    user,
    /// 1 when the sampled texture is stored bottom-up, else 0.
    flip,
    /// `gfx.time`.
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
    /// The renderer's debug view as a number (`r3d.Debug`, 0 for none), so a pass can step aside while a
    /// debug view draws into the scene colour (a material's `sys_debug`).
    debug,
    /// The tonemap of the scene's `Environment`: curve number in x (`r3d.environment.Tonemap`), white point in y, 0 and 0
    /// without an environment (a material's `sys_tonemap`).
    tonemap,
};

pub const Field = struct {
    name: []const u8,
    /// Byte offset in the uniform block.
    offset: u16,
    /// Floats, 1 to 4.
    count: u8,
    kind: FieldKind = .user,
    default: [4]f32 = .{ 0, 0, 0, 0 },
    /// Multiplied into a user value when it is written to the block.
    scale: f32 = 1,
    /// A slider range for the editor: min, max. Equal values mean none.
    range: [2]f32 = .{ 0, 0 },
    /// Names of the whole values 0, 1, ... the field takes; the editor shows a list instead of a slider.
    choices: []const []const u8 = &.{},
};

pub const Stage = enum { vs, fs };

pub const Block = struct {
    stage: Stage,
    /// Uniform block slot from the shader reflection (`UB_*`).
    slot: u8,
    /// Size in bytes (`@sizeOf` of the reflected struct).
    size: u16,
    fields: []const Field,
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
};

pub const Sampler = struct {
    filter: enum { linear, nearest } = .linear,
    wrap: enum { clamp, repeat } = .clamp,
};

pub const Kind = enum {
    /// One triangle over the whole target. Used by `fullscreen` and `present` passes.
    fullscreen,
    /// A quad over the whole canvas, recorded in a canvas with `Canvas.effect`. The shader takes
    /// position and uv attributes.
    inline_quad,
    /// Meshes of the 3D renderer: a static mesh with per-instance matrices.
    mesh_static,
    /// Meshes with a skin: the bone palette of the entity's `Animator`.
    mesh_skinned,
};

pub const EffectDesc = struct {
    name: []const u8,
    kind: Kind,
    blend: BlendMode = .none,
    cull: Cull = .back,
    textures: []const TexSlot = &.{},
    sampler_slot: u8 = 0,
    blocks: []const Block,
    /// Floats an inline draw passes (at most 8).
    draw_floats: u8 = 0,
    /// The precompiled shader. Null for an effect whose shader comes from the program of the same
    /// name in `Registry.programs` (materials).
    shader: ?*const fn (sg.Backend) sg.ShaderDesc = null,
    /// The shader program this effect draws with; the effect's name when empty. A program is what
    /// shader hot reload replaces.
    program: []const u8 = "",
    sampler: Sampler = .{},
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

pub const max_effects = 48;
pub const max_programs = 24;

const refl_composite = reflect.comptimeFile("composite.glsl", @embedFile("../shaders/composite.glsl"));
const refl_post = reflect.comptimeFile("post.glsl", @embedFile("../shaders/post.glsl"));
const refl_bloom = reflect.comptimeFile("bloom.glsl", @embedFile("../shaders/bloom.glsl"));
const refl_fxaa = reflect.comptimeFile("fxaa.glsl", @embedFile("../shaders/fxaa.glsl"));
const refl_fog = reflect.comptimeFile("fog.glsl", @embedFile("../shaders/fog.glsl"));
const refl_pbr = reflect.comptimeFileWith("pbr.glsl", @embedFile("../shaders/skin_palette.glsl") ++ "\n" ++ @embedFile("../shaders/fog_amount.glsl"), @embedFile("../shaders/pbr.glsl"));
const refl_ssao = reflect.comptimeFile("ssao.glsl", @embedFile("../shaders/ssao.glsl"));
const refl_tonemap = reflect.comptimeFile("tonemap.glsl", @embedFile("../shaders/tonemap.glsl"));
const refl_taa = reflect.comptimeFile("taa.glsl", @embedFile("../shaders/taa.glsl"));
const refl_resample = reflect.comptimeFile("resample.glsl", @embedFile("../shaders/resample.glsl"));

/// A shader program a material can name: its reflection and, when the binary has it, the
/// precompiled shader.
pub const ProgramEntry = struct {
    name: []const u8,
    info: *const reflect.Program,
    shader: ?*const fn (sg.Backend) sg.ShaderDesc,
    /// The `.glsl` file, for hot reload and messages.
    file: []const u8,
};

const programs_2d = [_]ProgramEntry{
    .{ .name = "composite", .info = refl_composite.find("composite").?, .shader = shd_composite.compositeShaderDesc, .file = "composite.glsl" },
    .{ .name = "post", .info = refl_post.find("post").?, .shader = shd_post.postShaderDesc, .file = "post.glsl" },
    .{ .name = "bloom_down", .info = refl_bloom.find("bloom_down").?, .shader = shd_bloom.bloomDownShaderDesc, .file = "bloom.glsl" },
    .{ .name = "bloom_blur", .info = refl_bloom.find("bloom_blur").?, .shader = shd_bloom.bloomBlurShaderDesc, .file = "bloom.glsl" },
    .{ .name = "bloom_final", .info = refl_bloom.find("bloom_final").?, .shader = shd_bloom.bloomFinalShaderDesc, .file = "bloom.glsl" },
    .{ .name = "fog", .info = refl_fog.find("fog").?, .shader = shd_fog.fogShaderDesc, .file = "fog.glsl" },
    .{ .name = "fxaa", .info = refl_fxaa.find("fxaa").?, .shader = shd_fxaa.fxaaShaderDesc, .file = "fxaa.glsl" },
};

/// The programs of the 3D renderer; a 2D project has no such shaders.
const programs_3d: []const ProgramEntry = if (profile.has3d) &.{
    .{ .name = "tonemap", .info = refl_tonemap.find("tonemap").?, .shader = shd_tonemap.tonemapShaderDesc, .file = "tonemap.glsl" },
    .{ .name = "ssao", .info = refl_ssao.find("ssao").?, .shader = shd_ssao.ssaoShaderDesc, .file = "ssao.glsl" },
    .{ .name = "ssao_blur", .info = refl_ssao.find("ssao_blur").?, .shader = shd_ssao.ssaoBlurShaderDesc, .file = "ssao.glsl" },
    .{ .name = "taa", .info = refl_taa.find("taa").?, .shader = shd_taa.taaShaderDesc, .file = "taa.glsl" },
    .{ .name = "velocity_view", .info = refl_taa.find("velocity_view").?, .shader = shd_taa.velocityViewShaderDesc, .file = "taa.glsl" },
    .{ .name = "resample", .info = refl_resample.find("resample").?, .shader = shd_resample.resampleShaderDesc, .file = "resample.glsl" },
    .{ .name = "pbr", .info = refl_pbr.find("pbr").?, .shader = shd_pbr.pbrShaderDesc, .file = "pbr.glsl" },
    .{ .name = "pbr_skinned", .info = refl_pbr.find("pbr_skinned").?, .shader = shd_pbr.pbrSkinnedShaderDesc, .file = "pbr.glsl" },
} else &.{};

pub const builtin_programs = programs_2d ++ programs_3d;

comptime {
    // The generated module and the reflection of the source must agree on slots and sizes.
    checkProgram(refl_composite.find("composite").?, shd_composite);
    checkProgram(refl_post.find("post").?, shd_post);
    checkProgram(refl_fog.find("fog").?, shd_fog);
    checkProgram(refl_bloom.find("bloom_down").?, shd_bloom);
    checkProgram(refl_fxaa.find("fxaa").?, shd_fxaa);
    if (profile.has3d) {
        checkProgram(refl_tonemap.find("tonemap").?, shd_tonemap);
        checkProgram(refl_pbr.find("pbr").?, shd_pbr);
        checkProgram(refl_ssao.find("ssao").?, shd_ssao);
        checkProgram(refl_ssao.find("ssao_blur").?, shd_ssao);
        checkProgram(refl_taa.find("taa").?, shd_taa);
        checkProgram(refl_taa.find("velocity_view").?, shd_taa);
        checkProgram(refl_resample.find("resample").?, shd_resample);
    }
}

fn checkProgram(comptime p: *const reflect.Program, comptime mod: type) void {
    for (p.blockList()) |b| {
        if (@field(mod, "UB_" ++ b.name) != b.slot) @compileError("reflection of " ++ p.name ++ ": block " ++ b.name ++ " has another slot in the generated module");
    }
    for (p.imageList()) |im| {
        if (@field(mod, "VIEW_" ++ im.name) != im.slot) @compileError("reflection of " ++ p.name ++ ": texture " ++ im.name ++ " has another slot in the generated module");
    }
}

/// Indices of the built-in effects in `builtin`.
pub const Builtin = enum(u8) { composite, post, bloom_down, bloom_blur, bloom_final, fog, fxaa };

fn off(comptime T: type, comptime field: []const u8) u16 {
    return @offsetOf(T, field);
}

const flip_vs = Block{ .stage = .vs, .slot = 0, .size = 16, .fields = &.{.{ .name = "flip", .offset = 0, .count = 1, .kind = .flip }} };

pub const builtin = [_]EffectDesc{
    .{
        .name = "composite",
        .kind = .fullscreen,
        .blend = .premul,
        .textures = &.{
            .{ .name = "albedo_tex", .view = shd_composite.VIEW_albedo_tex },
            .{ .name = "lit_tex", .view = shd_composite.VIEW_lit_tex },
            .{ .name = "light_tex", .view = shd_composite.VIEW_light_tex },
        },
        .sampler_slot = shd_composite.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_composite.UB_fs_params, .size = @sizeOf(shd_composite.FsParams), .fields = &.{
                .{ .name = "modulate", .offset = 0, .count = 4, .default = .{ 1, 1, 1, 1 } },
            } },
        },
        .shader = shd_composite.compositeShaderDesc,
    },
    .{
        .name = "post",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "screen", .view = shd_post.VIEW_screen }},
        .sampler_slot = shd_post.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_post.UB_fs_params, .size = @sizeOf(shd_post.FsParams), .fields = &.{
                .{ .name = "vignette", .offset = off(shd_post.FsParams, "vignette"), .count = 1, .default = .{ 0.5, 0, 0, 0 } },
                .{ .name = "grain", .offset = off(shd_post.FsParams, "grain"), .count = 1, .default = .{ 0.03, 0, 0, 0 } },
                .{ .name = "danger", .offset = off(shd_post.FsParams, "danger"), .count = 1 },
                .{ .name = "darkness", .offset = off(shd_post.FsParams, "darkness"), .count = 1, .default = .{ 0.2, 0, 0, 0 } },
                .{ .name = "hero_uv", .offset = off(shd_post.FsParams, "hero_uv"), .count = 2, .default = .{ 0.5, 0.6, 0, 0 } },
                .{ .name = "fringe", .offset = off(shd_post.FsParams, "fringe"), .count = 1, .default = .{ 0.0018, 0, 0, 0 } },
                .{ .name = "time", .offset = off(shd_post.FsParams, "sys_time"), .count = 1, .kind = .time },
                .{ .name = "flipv", .offset = off(shd_post.FsParams, "sys_flip"), .count = 1, .kind = .flip },
            } },
        },
        .shader = shd_post.postShaderDesc,
    },
    .{
        .name = "bloom_down",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "src", .view = shd_bloom.VIEW_src }},
        .sampler_slot = shd_bloom.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_bloom.UB_down_params, .size = @sizeOf(shd_bloom.DownParams), .fields = &.{
                .{ .name = "texel", .offset = 0, .count = 2, .kind = .{ .per_texel = 0 }, .default = .{ 0.5, 0.5, 0, 0 } },
                .{ .name = "bright_pass", .offset = 8, .count = 1 },
            } },
        },
        .shader = shd_bloom.bloomDownShaderDesc,
    },
    .{
        .name = "bloom_blur",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "src", .view = shd_bloom.VIEW_src }},
        .sampler_slot = shd_bloom.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_bloom.UB_blur_params, .size = @sizeOf(shd_bloom.BlurParams), .fields = &.{
                .{ .name = "dir", .offset = 0, .count = 2, .kind = .{ .per_texel = 0 }, .default = .{ 1, 0, 0, 0 } },
            } },
        },
        .shader = shd_bloom.bloomBlurShaderDesc,
    },
    .{
        .name = "bloom_final",
        .kind = .fullscreen,
        .textures = &.{
            .{ .name = "base_tex", .view = shd_bloom.VIEW_base_tex },
            .{ .name = "g1", .view = shd_bloom.VIEW_g1 },
            .{ .name = "g2", .view = shd_bloom.VIEW_g2 },
            .{ .name = "g3", .view = shd_bloom.VIEW_g3 },
            .{ .name = "g4", .view = shd_bloom.VIEW_g4 },
        },
        .sampler_slot = shd_bloom.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{
                .stage = .fs,
                .slot = shd_bloom.UB_final_params,
                .size = @sizeOf(shd_bloom.FinalParams),
                .fields = &.{
                    // The shader wants half of the glow intensity.
                    .{ .name = "intensity", .offset = 0, .count = 1, .default = .{ 0.75, 0, 0, 0 }, .scale = 0.5 },
                },
            },
        },
        .shader = shd_bloom.bloomFinalShaderDesc,
    },
    .{
        .name = "fog",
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
                .{ .name = "density", .offset = 36, .count = 1, .default = .{ 1, 0, 0, 0 } },
                .{ .name = "alpha", .offset = 40, .count = 1, .kind = .{ .draw = 6 } },
            } },
        },
        .shader = shd_fog.fogShaderDesc,
    },
    .{
        .name = "fxaa",
        .kind = .fullscreen,
        .bypass = true,
        .textures = &.{.{ .name = "src", .view = shd_fxaa.VIEW_src }},
        .sampler_slot = shd_fxaa.SMP_smp,
        .blocks = &.{
            flip_vs,
            .{ .stage = .fs, .slot = shd_fxaa.UB_fs_params, .size = @sizeOf(shd_fxaa.FsParams), .fields = &.{
                .{ .name = "subpix", .offset = off(shd_fxaa.FsParams, "subpix"), .count = 1, .default = .{ 0.75, 0, 0, 0 }, .range = .{ 0, 1 } },
                .{ .name = "edge_threshold", .offset = off(shd_fxaa.FsParams, "edge_threshold"), .count = 1, .default = .{ 0.166, 0, 0, 0 }, .range = .{ 0.063, 0.333 } },
                .{ .name = "edge_threshold_min", .offset = off(shd_fxaa.FsParams, "edge_threshold_min"), .count = 1, .default = .{ 0.0833, 0, 0, 0 }, .range = .{ 0.0312, 0.0833 } },
                .{ .name = "search_steps", .offset = off(shd_fxaa.FsParams, "search_steps"), .count = 1, .default = .{ 12, 0, 0, 0 }, .range = .{ 1, 12 } },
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
    .name = "fsr2",
    .kind = .fullscreen,
    .fsr2 = true,
    .textures = &.{
        .{ .name = "color", .view = 0 },
        .{ .name = "velocity", .view = 1 },
        .{ .name = "depth", .view = 2 },
    },
    .blocks = &.{.{ .stage = .fs, .slot = 0, .size = 16, .fields = &.{
        .{ .name = "quality", .offset = 0, .count = 1, .default = .{ 0, 0, 0, 0 }, .range = .{ 0, 4 } },
        .{ .name = "sharpness", .offset = 4, .count = 1, .default = .{ 0.5, 0, 0, 0 }, .range = .{ 0, 1 } },
    } }},
};

/// SMAA 1x (projects built with SMAA), the third pass of the three. Inputs: `src`, a single-sample `rgba8` image of
/// the output's size that is already tonemapped; `weights` is the engine's. `preset` is 0 low, 1 medium,
/// 2 high, 3 ultra; `edge_threshold` 0 takes the preset's (0.15, 0.1, 0.1, 0.05).
pub const smaa_effect = if (profile.has_smaa) EffectDesc{
    .name = "smaa",
    .kind = .fullscreen,
    .smaa = true,
    .bypass = true,
    .textures = &.{
        .{ .name = "src", .view = shd_smaa.VIEW_src },
        .{ .name = "weights", .view = shd_smaa.VIEW_weights, .owned = true },
    },
    .sampler_slot = shd_smaa.SMP_smp_lin,
    .blocks = &.{
        flip_vs,
        .{ .stage = .fs, .slot = shd_smaa.UB_fs_params, .size = @sizeOf(shd_smaa.FsParams), .fields = &.{
            .{ .name = "preset", .offset = off(shd_smaa.FsParams, "preset"), .count = 1, .default = .{ 2, 0, 0, 0 }, .range = .{ 0, 3 }, .choices = &.{ "low", "medium", "high", "ultra" } },
            .{ .name = "edge_threshold", .offset = off(shd_smaa.FsParams, "edge_threshold"), .count = 1, .range = .{ 0, 0.5 } },
            .{ .name = "texel", .offset = off(shd_smaa.FsParams, "sys_texel_src"), .count = 2, .kind = .{ .texel = 0 } },
            .{ .name = "enabled", .offset = off(shd_smaa.FsParams, "sys_enabled"), .count = 1, .kind = .enabled },
        } },
    },
    .shader = shd_smaa.smaaBlendShaderDesc,
} else EffectDesc{
    .name = "smaa",
    .kind = .fullscreen,
    .bypass = true,
    .stand_in = profile.no_smaa,
    .program = "fxaa",
    .textures = &.{.{ .name = "src", .view = shd_fxaa.VIEW_src }},
    .sampler_slot = shd_fxaa.SMP_smp,
    .blocks = &.{
        flip_vs,
        .{ .stage = .fs, .slot = shd_fxaa.UB_fs_params, .size = @sizeOf(shd_fxaa.FsParams), .fields = &.{
            .{ .name = "preset", .offset = off(shd_fxaa.FsParams, "subpix"), .count = 1, .default = .{ 2, 0, 0, 0 }, .range = .{ 0, 3 }, .choices = &.{ "low", "medium", "high", "ultra" } },
            .{ .name = "edge_threshold", .offset = off(shd_fxaa.FsParams, "edge_threshold"), .count = 1, .range = .{ 0, 0.5 } },
            .{ .name = "copy", .offset = off(shd_fxaa.FsParams, "sys_enabled"), .count = 1, .default = .{ 0, 0, 0, 0 } },
            .{ .name = "texel", .offset = off(shd_fxaa.FsParams, "sys_texel_src"), .count = 2, .kind = .{ .texel = 0 } },
        } },
    },
    .shader = shd_fxaa.fxaaShaderDesc,
};

/// The effects a graph can name: the built-ins first, then the ones a game added.
pub const Registry = struct {
    items: [max_effects]EffectDesc = undefined,
    len: usize = 0,
    programs: [max_programs]ProgramEntry = undefined,
    n_programs: usize = 0,

    pub fn withBuiltins() Registry {
        var r: Registry = .{};
        for (builtin) |e| {
            r.items[r.len] = e;
            r.len += 1;
        }
        for (builtin_programs) |p| r.addProgram(p) catch unreachable;
        if (profile.has3d) {
            r.add(fsr2_effect) catch unreachable;
        }
        r.add(smaa_effect) catch unreachable;
        return r;
    }

    pub fn programSlice(r: *const Registry) []const ProgramEntry {
        return r.programs[0..r.n_programs];
    }

    pub fn findProgram(r: *const Registry, name: []const u8) ?*const ProgramEntry {
        for (r.programSlice()) |*p| if (std.mem.eql(u8, p.name, name)) return p;
        return null;
    }

    /// Adds a program, or replaces the one of that name (a shader that was recompiled).
    pub fn addProgram(r: *Registry, p: ProgramEntry) error{RegistryFull}!void {
        for (r.programs[0..r.n_programs]) |*q| if (std.mem.eql(u8, q.name, p.name)) {
            q.* = p;
            return;
        };
        if (r.n_programs == max_programs) return error.RegistryFull;
        r.programs[r.n_programs] = p;
        r.n_programs += 1;
    }

    /// Adds the effect, or replaces the one of that name. Slices in `desc` must outlive the registry.
    pub fn put(r: *Registry, desc: EffectDesc) AddError!void {
        if (r.find(desc.name)) |i| {
            try check(desc);
            r.items[i] = desc;
            return;
        }
        return r.add(desc);
    }

    fn check(desc: EffectDesc) AddError!void {
        if (desc.draw_floats > 8) return error.BadDescription;
        for (desc.blocks) |b| if (b.size > 256) return error.BadDescription;
        for (desc.blocks) |b| for (b.fields) |f| {
            if (f.count < 1 or f.count > 4 or f.offset + f.count * 4 > b.size) return error.BadDescription;
        };
    }

    pub fn slice(r: *const Registry) []const EffectDesc {
        return r.items[0..r.len];
    }

    pub const AddError = error{ DuplicateName, RegistryFull, BadDescription };

    /// Slices in `desc` must outlive the registry (use comptime constants).
    pub fn add(r: *Registry, desc: EffectDesc) AddError!void {
        if (r.find(desc.name) != null) return error.DuplicateName;
        if (r.len == max_effects) return error.RegistryFull;
        try check(desc);
        r.items[r.len] = desc;
        r.len += 1;
    }

    pub fn find(r: *const Registry, name: []const u8) ?u16 {
        for (r.slice(), 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return @intCast(i);
        return null;
    }
};
