//! The effect registry: the shaders a render graph can name, with their texture slots and uniform
//! blocks. The graph compiler reads only the descriptions. `gfx` uses the shader functions.
//!
//! Games register their own effects with `Registry.add` (see `gfx.registerEffect`).
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;

const shd_composite = @import("../shaders/composite.glsl.zig");
const shd_fog = @import("../shaders/fog.glsl.zig");
const shd_post = @import("../shaders/post.glsl.zig");
const shd_bloom = @import("../shaders/bloom.glsl.zig");

pub const BlendMode = enum { none, alpha, add, premul };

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
};

pub const Kind = enum {
    /// One triangle over the whole target. Used by `fullscreen` and `present` passes.
    fullscreen,
    /// A quad over the whole canvas, recorded in a canvas with `Canvas.effect`. The shader takes
    /// position and uv attributes.
    inline_quad,
};

pub const EffectDesc = struct {
    name: []const u8,
    kind: Kind,
    blend: BlendMode = .none,
    textures: []const TexSlot = &.{},
    sampler_slot: u8 = 0,
    blocks: []const Block,
    /// Floats an inline draw passes (at most 8).
    draw_floats: u8 = 0,
    shader: *const fn (sg.Backend) sg.ShaderDesc,
};

pub const max_effects = 32;

/// Indices of the built-in effects in `builtin`.
pub const Builtin = enum(u8) { composite, post, bloom_down, bloom_blur, bloom_final, fog };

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
                .{ .name = "vignette", .offset = off(shd_post.FsParams, "a") + 0, .count = 1, .default = .{ 0.5, 0, 0, 0 } },
                .{ .name = "grain", .offset = off(shd_post.FsParams, "a") + 4, .count = 1, .default = .{ 0.03, 0, 0, 0 } },
                .{ .name = "danger", .offset = off(shd_post.FsParams, "a") + 8, .count = 1 },
                .{ .name = "darkness", .offset = off(shd_post.FsParams, "a") + 12, .count = 1, .default = .{ 0.2, 0, 0, 0 } },
                .{ .name = "hero_uv", .offset = off(shd_post.FsParams, "b"), .count = 2, .default = .{ 0.5, 0.6, 0, 0 } },
                .{ .name = "fringe", .offset = off(shd_post.FsParams, "b") + 8, .count = 1, .default = .{ 0.0018, 0, 0, 0 } },
                .{ .name = "time", .offset = off(shd_post.FsParams, "b") + 12, .count = 1, .kind = .time },
                .{ .name = "flipv", .offset = off(shd_post.FsParams, "flipv"), .count = 1, .kind = .flip },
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
            .{ .stage = .fs, .slot = shd_bloom.UB_final_params, .size = @sizeOf(shd_bloom.FinalParams), .fields = &.{
                // Godot's glow_intensity; the shader wants half of it.
                .{ .name = "intensity", .offset = 0, .count = 1, .default = .{ 0.75, 0, 0, 0 }, .scale = 0.5 },
            } },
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
};

/// The effects a graph can name: the built-ins first, then the ones a game added.
pub const Registry = struct {
    items: [max_effects]EffectDesc = undefined,
    len: usize = 0,

    pub fn withBuiltins() Registry {
        var r: Registry = .{};
        for (builtin) |e| {
            r.items[r.len] = e;
            r.len += 1;
        }
        return r;
    }

    pub fn slice(r: *const Registry) []const EffectDesc {
        return r.items[0..r.len];
    }

    pub const AddError = error{ DuplicateName, RegistryFull, BadDescription };

    /// Slices in `desc` must outlive the registry (use comptime constants).
    pub fn add(r: *Registry, desc: EffectDesc) AddError!void {
        if (r.find(desc.name) != null) return error.DuplicateName;
        if (r.len == max_effects) return error.RegistryFull;
        if (desc.draw_floats > 8) return error.BadDescription;
        for (desc.blocks) |b| if (b.size > 256) return error.BadDescription;
        for (desc.blocks) |b| for (b.fields) |f| {
            if (f.count < 1 or f.count > 4 or f.offset + f.count * 4 > b.size) return error.BadDescription;
        };
        r.items[r.len] = desc;
        r.len += 1;
    }

    pub fn find(r: *const Registry, name: []const u8) ?u16 {
        for (r.slice(), 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return @intCast(i);
        return null;
    }
};
