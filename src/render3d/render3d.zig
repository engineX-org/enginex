//! The 3D renderer and its parts, exported as `enginex.render3d`.
const std = @import("std");

pub const anim = @import("anim.zig");
pub const anim_lod = @import("anim_lod.zig");
pub const attach = @import("attach.zig");
pub const clip_library = @import("clip_library.zig");
pub const ik = @import("ik.zig");
pub const model = @import("model.zig");
pub const retarget = @import("retarget.zig");
pub const IkRig = ik.IkRig;
pub const JointAttachment = attach.JointAttachment;
pub const Animator3D = anim.Animator3D;
pub const morph = @import("morph.zig");
pub const MorphWeights = morph.MorphWeights;
pub const assets = @import("assets.zig");
pub const cluster = @import("cluster.zig");
pub const collider = @import("collider.zig");
pub const lights = @import("lights.zig");
pub const lod = @import("lod.zig");
pub const shadow = @import("shadow.zig");
pub const streaming = @import("streaming.zig");
const comps = @import("components.zig");
/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = comps.all;
pub const mesh_bits = comps.mesh_bits;
pub const decal = @import("decal.zig");
pub const environment = @import("environment.zig");
pub const hdr = @import("hdr.zig");
pub const ibl = @import("ibl.zig");
pub const occlusion = @import("occlusion.zig");
pub const render = @import("render.zig");
pub const volfog = @import("volfog.zig");
pub const Environment = environment.Environment;
pub const FogVolume = volfog.FogVolume;
pub const Decal = decal.Decal;
pub const probe = @import("probe.zig");
pub const ReflectionProbe3D = probe.ReflectionProbe3D;
pub const particles = @import("particles.zig");
pub const GpuParticles3D = particles.GpuParticles3D;
pub const ParticleCollider = particles.ParticleCollider;
pub const trail = @import("trail.zig");
pub const Trail3D = trail.Trail3D;
pub const line = @import("line.zig");
pub const Line3D = line.Line3D;
pub const Mesh3D = comps.Mesh3D;
pub const DirectionalLight3D = lights.DirectionalLight3D;
pub const PointLight3D = lights.PointLight3D;
pub const SpotLight3D = lights.SpotLight3D;
pub const install = render.install;
pub const Render3d = render.Render3d;

test {
    std.testing.refAllDecls(@This());
    _ = @import("fsr2.zig");
    _ = @import("../particles/process.zig");
    _ = @import("../particles/cpu.zig");
    _ = @import("scene_test.zig");
    _ = @import("probe_test.zig");
    _ = @import("particles_seed_test.zig");
    _ = @import("attach_test.zig");
    _ = @import("ik_test.zig");
    _ = @import("clip_library_test.zig");
    _ = @import("retarget_test.zig");
    _ = @import("line_test.zig");
}
