//! Components of the 3D renderer, and the list a game gives `scene.Registry.init` so 3D scenes are
//! `.scene` files too:
//!
//!     const reg = scene.Registry.init(r3d.components.scene_components ++ .{ Hero, Crystal });
const std = @import("std");
const tr = @import("../transform.zig");
const anim = @import("anim.zig");
const attach = @import("attach.zig");
const morph = @import("morph.zig");
const lights = @import("lights.zig");
const camera3d = @import("camera3d.zig");
const environment = @import("environment.zig");
const volfog = @import("volfog.zig");
const decal = @import("decal.zig");
const particles = @import("particles.zig");
const trail = @import("trail.zig");
const ecs = @import("../ecs/ecs.zig");
const distance = @import("distance.zig");

pub const Transform3D = tr.Transform3D;
pub const Animator = anim.Animator;
pub const MorphWeights = morph.MorphWeights;
pub const JointAttachment = attach.JointAttachment;
pub const IkRig = @import("ik.zig").IkRig;
pub const DirectionalLight = lights.DirectionalLight;
pub const PointLight = lights.PointLight;
pub const SpotLight = lights.SpotLight;
pub const Environment = environment.Environment;
pub const FogVolume = volfog.FogVolume;
pub const FadeMode = distance.FadeMode;
pub const Decal = decal.Decal;

pub const GpuParticles3D = particles.GpuParticles3D;
pub const ParticleCollider = particles.ParticleCollider;
pub const Trail3D = trail.Trail3D;
pub const Camera3D = camera3d.Camera3D;
pub const ThirdPersonOrbit = camera3d.ThirdPersonOrbit;
pub const FirstPerson = camera3d.FirstPerson;

/// Draws a glTF model at the entity's world transform. A skinned model plays the clips of the
/// entity's `Animator`.
pub const MeshRenderer = struct {
    pub const scene_dims = .@"3d";

    /// How a mesh takes part in SDFGI (`Environment.sdfgi`, see `sdfgi.zig`). Without SDFGI it does nothing.
    pub const GiMode = enum {
        /// Baked into the signed distance field: the mesh bounces light, occludes it and receives it. Moving,
        /// hiding or changing it re-bakes the region it touches. A skinned mesh is never baked.
        static,
        /// Receives SDFGI light but is not in the field: it neither occludes nor bounces light, so it is free
        /// to move.
        dynamic,
        /// Not in the field and lit as if SDFGI were off: the sky's ambient light and no bounce.
        disabled,
    };

    /// The `.glb` or `.gltf` file, relative to the asset root.
    mesh: []const u8 = "",
    /// A `.material` file that replaces the material of the render graph pass for this entity
    /// (relative to the graph's folder). Empty uses the pass's. The glTF file still supplies the
    /// textures and factors the material multiplies.
    material: []const u8 = "",
    visible: bool = true,
    cast_shadows: bool = true,
    gi_mode: GiMode = .static,
    /// Draw distance, in metres from the camera to the centre of the mesh's bounds. The mesh is drawn from
    /// `visibility_range_begin` up to `visibility_range_end`; 0 means no limit on that side. The camera's
    /// `far` plane still applies.
    visibility_range_begin: f32 = 0,
    /// With a fade mode: the mesh fades in over this many metres past `begin`. With `.disabled`: a hidden mesh
    /// is shown only this far inside the range, and a shown one stays this far outside it.
    visibility_range_begin_margin: f32 = 0,
    visibility_range_end: f32 = 0,
    /// With a fade mode: the mesh fades out over this many metres before `end`. With `.disabled`: as for the begin.
    visibility_range_end_margin: f32 = 0,
    visibility_range_fade_mode: FadeMode = .disabled,
    /// The mesh whose range this one follows, when that mesh has the `.dependencies` fade mode: this mesh is
    /// drawn as far as the parent's fade leaves room for it. Empty is no parent.
    visibility_parent: ecs.Entity = ecs.Entity.null_entity,
    /// Past this distance the mesh casts no shadow (it is still drawn); 0 is no limit. The shadow fades out
    /// over `shadow_distance_margin` metres before the distance, so it does not pop.
    shadow_distance: f32 = 0,
    shadow_distance_margin: f32 = 2,
    /// How much finer than the others this mesh keeps its levels of detail (see `r3d.lod`): 2 holds them
    /// to half the screen error, 0.5 allows twice as much. It multiplies the global `lod.settings.bias`.
    lod_bias: f32 = 1,
    /// The layers the mesh is on, a bit each: a `Decal` marks it only when the two share a bit with its `cull_mask`.
    layers: u32 = 1,
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .mesh = .{ .asset = .other },
        .material = .{ .asset = .other },
    };

    pub const Runtime = struct {
        /// Index in `assets`, once resolved.
        asset: u32 = std.math.maxInt(u32),
        /// Registry index of the override material, or 0xffff.
        material: u16 = 0xffff,
        failed: bool = false,
        /// Hysteresis of a mesh with a margin and no fade (see `distance.Shown`).
        shown: distance.Shown = .unknown,
        /// The levels of detail the last frame chose for the camera and for the shadow maps; they carry the
        /// hysteresis (see `lod.zig`).
        lod: u8 = 0xff,
        shadow_lod: u8 = 0xff,
        /// Index of the model in the streamer's table (`streaming.zig`), or none.
        stream: u32 = std.math.maxInt(u32),
    };
};

/// Every 3D component the engine registers for scene files, in the order they are written.
pub const scene_components = .{
    Transform3D,
    MeshRenderer,
    Animator,
    MorphWeights,
    JointAttachment,
    IkRig,
    DirectionalLight,
    PointLight,
    SpotLight,
    Environment,
    FogVolume,
    Decal,
    GpuParticles3D,
    ParticleCollider,
    Trail3D,
    Camera3D,
    ThirdPersonOrbit,
    FirstPerson,
};
