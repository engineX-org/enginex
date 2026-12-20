//! The 3D renderer and its parts, exported as `enginex.r3d`.
pub const model = @import("model.zig");
pub const anim = @import("anim.zig");
pub const Animator = anim.Animator;
pub const lights = @import("lights.zig");
pub const cluster = @import("cluster.zig");
pub const shadow = @import("shadow.zig");
pub const camera3d = @import("camera3d.zig");
pub const assets = @import("assets.zig");
pub const lod = @import("lod.zig");
pub const streaming = @import("streaming.zig");
pub const collider = @import("collider.zig");
pub const components = @import("components.zig");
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
pub const MeshRenderer = components.MeshRenderer;
pub const DirectionalLight = lights.DirectionalLight;
pub const PointLight = lights.PointLight;
pub const SpotLight = lights.SpotLight;
pub const Camera3D = camera3d.Camera3D;
pub const DepthOfField = camera3d.DepthOfField;
pub const ThirdPersonOrbit = camera3d.ThirdPersonOrbit;
pub const FirstPerson = camera3d.FirstPerson;
pub const install = render.install;
pub const beginFrame = render.beginFrame;
pub const env = &render.env;

test {
    _ = model;
    _ = anim;
    _ = lights;
    _ = cluster;
    _ = shadow;
    _ = camera3d;
    _ = collider;
    _ = assets;
    _ = lod;
    _ = streaming;
    _ = render;
    _ = environment;
    _ = volfog;
    _ = decal;
    _ = particles;
    _ = trail;
    _ = @import("../particles/process.zig");
    _ = @import("../particles/cpu.zig");
    _ = hdr;
    _ = @import("scene_test.zig");
}


