//! Components of the 3D renderer, and the list a game gives `scene.Registry.init` so 3D scenes are
//! `.scene` files too:
//!
//!     const reg = scene.Registry.init(r3d.components.scene_components ++ .{ Hero, Crystal });
const std = @import("std");
const tr = @import("../transform.zig");
const anim = @import("anim.zig");
const lights = @import("lights.zig");
const camera3d = @import("camera3d.zig");
const environment = @import("environment.zig");
const volfog = @import("volfog.zig");
const ecs = @import("../ecs/ecs.zig");

pub const Transform3D = tr.Transform3D;
pub const Animator = anim.Animator;
pub const DirectionalLight = lights.DirectionalLight;
pub const PointLight = lights.PointLight;
pub const SpotLight = lights.SpotLight;
pub const Environment = environment.Environment;
pub const FogVolume = volfog.FogVolume;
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
    };
};

/// Every 3D component the engine registers for scene files, in the order they are written.
pub const scene_components = .{
    Transform3D,
    MeshRenderer,
    Animator,
    DirectionalLight,
    PointLight,
    SpotLight,
    Environment,
    FogVolume,
    Camera3D,
    ThirdPersonOrbit,
    FirstPerson,
};
