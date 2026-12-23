//! The 3D renderer and its parts, exported as `enginex.r3d`.
const std = @import("std");

pub const model = @import("model.zig");
pub const anim = @import("anim.zig");
pub const clip_library = @import("clip_library.zig");
pub const anim_lod = @import("anim_lod.zig");
pub const attach = @import("attach.zig");
pub const ik = @import("ik.zig");
pub const retarget = @import("retarget.zig");
pub const IkRig = ik.IkRig;
pub const JointAttachment = attach.JointAttachment;
pub const Animator = anim.Animator;
pub const morph = @import("morph.zig");
pub const MorphWeights = morph.MorphWeights;
pub const lights = @import("lights.zig");
pub const cluster = @import("cluster.zig");
pub const shadow = @import("shadow.zig");
pub const camera3d = @import("camera3d.zig");
pub const assets = @import("assets.zig");
pub const lod = @import("lod.zig");
pub const streaming = @import("streaming.zig");
pub const collider = @import("collider.zig");
const comps = @import("components.zig");
/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = comps.all;
pub const mesh_bits = comps.mesh_bits;
pub const occlusion = @import("occlusion.zig");
pub const render = @import("render.zig");
pub const environment = @import("environment.zig");
pub const hdr = @import("hdr.zig");
pub const ibl = @import("ibl.zig");
pub const volfog = @import("volfog.zig");
pub const decal = @import("decal.zig");
pub const Environment = environment.Environment;
pub const FogVolume = volfog.FogVolume;
pub const Decal = decal.Decal;
pub const particles = @import("particles.zig");
pub const GpuParticles3D = particles.GpuParticles3D;
pub const ParticleCollider = particles.ParticleCollider;
pub const trail = @import("trail.zig");
pub const Trail3D = trail.Trail3D;
pub const MeshRenderer = comps.MeshRenderer;
pub const DirectionalLight = lights.DirectionalLight;
pub const PointLight = lights.PointLight;
pub const SpotLight = lights.SpotLight;
pub const Camera3D = camera3d.Camera3D;
pub const DepthOfField = camera3d.DepthOfField;
pub const ThirdPersonOrbit = camera3d.ThirdPersonOrbit;
pub const FirstPerson = camera3d.FirstPerson;
pub const install = render.install;
pub const settings = &render.settings;

test {
    std.testing.refAllDecls(@This());
    _ = @import("fsr2.zig");
    _ = @import("../particles/process.zig");
    _ = @import("../particles/cpu.zig");
    _ = @import("scene_test.zig");
    _ = @import("attach_test.zig");
    _ = @import("ik_test.zig");
    _ = @import("clip_library_test.zig");
    _ = @import("retarget_test.zig");
}
