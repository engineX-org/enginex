const anim = @import("anim.zig");
const assets = @import("assets.zig");
const attach = @import("attach.zig");
const camera3d = @import("../camera3d.zig");
const data_files = @import("../data_files.zig");
const decal = @import("decal.zig");
const distance = @import("distance.zig");
const ecs = @import("../ecs/ecs.zig");
const environment = @import("environment.zig");
const gfx = @import("../gfx.zig");
const lights = @import("lights.zig");
const line = @import("line.zig");
const m = @import("../math.zig");
const model_mod = @import("model.zig");
const morph = @import("morph.zig");
const particles = @import("particles.zig");
const probe = @import("probe.zig");
const std = @import("std");
const terrain = @import("terrain.zig");
const tr = @import("../transform.zig");
const trail = @import("trail.zig");
const volfog = @import("volfog.zig");

pub const mesh_bits = "mesh3d";

pub const Transform3D = tr.Transform3D;
pub const Animator3D = anim.Animator3D;
pub const MorphWeights = morph.MorphWeights;
pub const JointAttachment = attach.JointAttachment;
pub const IkRig = @import("ik.zig").IkRig;
pub const DirectionalLight3D = lights.DirectionalLight3D;
pub const PointLight3D = lights.PointLight3D;
pub const SpotLight3D = lights.SpotLight3D;
pub const Environment = environment.Environment;
pub const FogVolume = volfog.FogVolume;
pub const FadeMode = distance.FadeMode;
pub const Decal = decal.Decal;
pub const ReflectionProbe3D = probe.ReflectionProbe3D;
pub const Terrain3D = terrain.Terrain3D;

pub const GpuParticles3D = particles.GpuParticles3D;
pub const ParticleCollider = particles.ParticleCollider;
pub const Trail3D = trail.Trail3D;
pub const Line3D = line.Line3D;
pub const Camera3D = camera3d.Camera3D;
pub const CameraSwingArm3D = camera3d.CameraSwingArm3D;
pub const CameraShake3D = camera3d.CameraShake3D;
pub const FirstPerson = camera3d.FirstPerson;

/// Draws a glTF model at the entity's world transform. A skinned model plays the clips of the
/// entity's `Animator3D`. A `PrevTransform3D` next to it (derived) makes it move smoothly between ticks.
pub const Mesh3D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"3d";
    pub const scene_derives = .{tr.PrevTransform3D};

    /// How a mesh takes part in SDFGI (the `sdfgi` stage, see `sdfgi.zig`). Without SDFGI it does nothing.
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

    /// The `.glb` or `.gltf` file, relative to the asset root, or a mesh the engine makes: `builtin:cube`,
    /// `builtin:sphere`, `builtin:cylinder`, `builtin:capsule`, `builtin:plane`, `builtin:quad` or `builtin:ground`
    /// (`model.Builtin`).
    mesh: []const u8 = "",
    /// A `.material` file that replaces the material of the render graph pass for this entity
    /// (relative to the graph's folder), on every surface that `materials` does not name. Empty uses the
    /// pass's. The glTF file still supplies the textures and factors the material multiplies. A material
    /// whose `blend` is not `.none` draws its surfaces in the transparent pass, without a shadow.
    material: []const u8 = "",
    /// A material for each surface of the model it names: the surfaces are the materials of the glTF file,
    /// by their names (`Model.surfaceName`). A surface it does not name draws with `material`. An entry whose
    /// surface the model does not have, such as after the model was exported again with the surface renamed,
    /// changes nothing; the Inspector marks it.
    materials: []const SurfaceMaterial = &.{},
    /// Names of nodes of the model that do not draw, cast shadows, occlude, light SDFGI, count in the bounds or take
    /// part in editor picking, with every node below them (`Model.nodeName`). A node of a skinned mesh is its mesh
    /// node: naming it hides that mesh, and naming a joint hides the meshes parented to the joint, not the skinned
    /// vertices it moves. It changes from frame to frame without a reload or a new pipeline. A name the model does
    /// not have hides nothing; the Inspector marks it.
    hidden_nodes: []const []const u8 = &.{},
    /// A colour (sRGB) that multiplies the base colour of the standard material, alpha included. A mesh shader reads
    /// it as `inst_tint` in its vertex stage and `v_tint` in its fragment stage (`enginex/mesh.glsl`), in linear
    /// values. Meshes of one model and material with different tints still draw as one instanced draw.
    tint: m.Color = .white,
    /// Four numbers of the entity's own for a mesh shader: `inst_params` in its vertex stage, `v_params` in its
    /// fragment stage. The standard material ignores them. Like `tint`, they change from frame to frame without a new
    /// model or pipeline, and meshes with different values still draw as one instanced draw.
    params: [4]f32 = .{ 0, 0, 0, 0 },
    /// False hides the mesh from the camera. It still casts a shadow while `cast_shadows` is true.
    visible: bool = true,
    cast_shadows: bool = true,
    /// How the mesh takes part in SDFGI: `.static` is baked into the field and bounces, occludes and receives
    /// light; `.dynamic` receives light but is not in the field, so it is free to move; `.disabled` is lit as if
    /// SDFGI were off.
    gi_mode: GiMode = .static,
    /// Draw distance, in metres from the camera to the centre of the mesh's bounds. The mesh is drawn from
    /// `visibility_range_begin` up to `visibility_range_end`; 0 means no limit on that side. The camera's
    /// `far` plane still applies.
    visibility_range_begin: f32 = 0,
    /// With a fade mode: the mesh fades in over this many metres past `begin`. With `.disabled`: a hidden mesh
    /// is shown only this far inside the range, and a shown one stays this far outside it.
    visibility_range_begin_margin: f32 = 0,
    /// The far end of the draw distance, in metres. 0 is no limit.
    visibility_range_end: f32 = 0,
    /// With a fade mode: the mesh fades out over this many metres before `end`. With `.disabled`: as for the begin.
    visibility_range_end_margin: f32 = 0,
    /// How the mesh crosses the limits of its draw distance: `.disabled` shows or hides it at once, `.self` fades it
    /// over the margins, and `.dependencies` fades the meshes that name it as their `visibility_parent` instead.
    visibility_range_fade_mode: FadeMode = .disabled,
    /// The mesh whose range this one follows, when that mesh has the `.dependencies` fade mode: this mesh is
    /// drawn as far as the parent's fade leaves room for it. Empty is no parent.
    visibility_parent: ecs.Entity = ecs.Entity.null_entity,
    /// Past this distance the mesh casts no shadow (it is still drawn); 0 is no limit. The shadow fades out
    /// over `shadow_distance_margin` metres before the distance, so it does not pop.
    shadow_distance: f32 = 0,
    /// Metres before `shadow_distance` over which the shadow fades out.
    shadow_distance_margin: f32 = 2,
    /// How much finer than the others this mesh keeps its levels of detail (see `render3d.lod`): 2 holds them
    /// to half the screen error, 0.5 allows twice as much. It multiplies `lod.Settings.bias`.
    lod_bias: f32 = 1,
    /// The layers the mesh is on, a bit each: a `Decal` marks it only when the two share a bit with its `mask`.
    layers: u32 = 1,
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .mesh = .{ .asset = .model, .ext = .{ ".glb", ".gltf" } },
        .material = .{ .asset = .material, .ext = data_files.material },
        .materials = .{ .hidden = true },
        .hidden_nodes = .{ .hidden = true },
        .layers = .{ .bits = mesh_bits },
        .visibility_parent = .{ .pick = .{ .entity_with = .{ .component = "Mesh3D" } } },
    };

    pub const Runtime = struct {
        /// The model, once resolved.
        asset: assets.Handle = assets.invalid,
        /// Registry index of the override material, or 0xffff.
        material: u16 = 0xffff,
        surfaces_loaded: []const SurfaceMaterial = &.{},
        blend: bool = false,
        /// The model or the material did not load. The renderer tries again once `Models.forgets` is past `failed_at`.
        failed: bool = false,
        failed_at: u32 = 0,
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

pub const SurfaceMaterial = struct {
    pub const scene_hints = .{ .material = .{ .asset = .material, .ext = data_files.material } };

    /// The surface's name, as `Model.surfaceName` gives it.
    surface: []const u8 = "",
    /// A `.material` file, as for `Mesh3D.material`. Empty draws the surface with the pass's material.
    material: []const u8 = "",

    pub fn find(list: []const SurfaceMaterial, surface: []const u8) ?[]const u8 {
        for (list) |sm| if (std.mem.eql(u8, sm.surface, surface)) return sm.material;
        return null;
    }

    /// The registry index of the material surface `surface` of `model` draws with: the loaded material `list` names
    /// for it, 0xffff (the pass's) for an empty one, and `default` when `list` does not name the surface or its
    /// material did not load.
    pub fn effectOf(list: []const SurfaceMaterial, o: struct { gx: *const gfx.Gfx, model: *const model_mod.Model, surface: usize, default: u16 }) u16 {
        var nb: [24]u8 = undefined;
        const path = find(list, o.model.surfaceName(o.surface, &nb)) orelse return o.default;
        if (path.len == 0) return 0xffff;
        return o.gx.registry.find(path) orelse o.default;
    }
};

/// Every 3D component the engine registers for scene files, in the order they are written.
pub const all = .{
    Transform3D,
    Mesh3D,
    Animator3D,
    MorphWeights,
    JointAttachment,
    IkRig,
    DirectionalLight3D,
    PointLight3D,
    SpotLight3D,
    Environment,
    FogVolume,
    Decal,
    ReflectionProbe3D,
    Terrain3D,
    GpuParticles3D,
    ParticleCollider,
    Trail3D,
    Line3D,
    Camera3D,
    CameraSwingArm3D,
    FirstPerson,
    CameraShake3D,
};
