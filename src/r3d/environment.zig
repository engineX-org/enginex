//! The `Environment` component (one per scene, like a world environment node) and the CPU half of
//! image based lighting: the sky as an equirectangular image, its mip chain, the 9 spherical
//! harmonics coefficients of diffuse ambient light, and the split-sum BRDF table.
//!
//! The sky is baked to an equirectangular HDR image whichever source it has. `ibl.zig` uploads it and
//! prefilters it on the GPU; the sky pass draws it. Brightness settings (`energy`,
//! `ambient_energy`, `reflection_energy`) are applied when drawing, so changing them rebakes nothing.
//!
//! Colours: the `Environment` component holds sRGB colours as written. `Environment.toLinear` gives the
//! linear form the renderer lights with, and every function below (`proceduralSky`, `bake`, `fogColor`)
//! takes that linear form, so a colour is converted once.
//!
//! Directions: world space, +Y up, -Z forward. The image maps `u` to the longitude of the direction,
//! `atan2(x, -z)`, so the middle column looks along -Z, and `v` to the angle from +Y (row 0 is the
//! zenith). `rotation_deg` turns the sky about +Y.
const std = @import("std");
const c = @import("cdeps");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const fileio = @import("../fileio.zig");
const hdr = @import("hdr.zig");

const Vec3 = m3.Vec3;
pub const Color = m.Color;

pub const SkyKind = enum {
    /// Three colours (zenith, horizon, ground) blended by a curve, plus the sun's disc.
    procedural,
    /// An equirectangular image: `.hdr` (Radiance RGBE), `.png` or `.jpg`.
    panorama,
};

/// How the glow is combined with the image (`Environment.glow_blend_mode`).
pub const GlowBlend = enum {
    /// `colour + glow`.
    additive,
    /// `colour + glow - colour * glow`: brightens without passing the white point.
    screen,
    /// Soft light: the glow lifts the colours below 1 and leaves the brighter ones alone.
    softlight,
    /// The glow alone, for looking at it.
    replace,
    /// `colour * (1 - glow_mix) + glow * glow_mix`.
    mix,
};

/// The curve that takes the HDR image to the display (`Environment.tonemap`), in a graph whose tonemap material
/// reads `sys_tonemap` (the shipped one does). A scene without an `Environment` gets `.aces_fit`.
pub const Tonemap = enum {
    /// The fit of the ACES curve by Narkowicz: the look every graph had before the curves were selectable.
    aces_fit,
    /// No curve: the value is clamped at 1.
    linear,
    /// Reinhard's extended formula, which maps the white point to 1; with a white of 1 it clips like `.linear`.
    reinhard,
    /// The filmic curve of Hable, with the white point mapped to 1.
    filmic,
    /// The ACES reference rendering and output transform (Hill's fit), with the white point mapped to 1.
    aces,
    /// AgX: Blender's inset and outset matrices around a toe and shoulder curve. Desaturates toward white instead of
    /// shifting hue.
    agx,
};

pub const AmbientMode = enum {
    /// Diffuse light from the sky (spherical harmonics).
    sky,
    /// One flat colour.
    color,
    off,
};

/// What surrounds the scene: the sky behind it and the light the sky casts on it. A graph with a
/// `sky` stage draws the sky and lights meshes from it; a graph without one ignores the component.
/// The first enabled one found is used.
pub const Environment = struct {
    pub const scene_dims = .@"3d";
    enabled: bool = true,
    sky: SkyKind = .procedural,
    /// Multiplies the sky seen directly, the sky's ambient light and its reflections.
    energy: f32 = 1,

    /// Straight up. Every colour of the environment is sRGB as written, like a hex code in an image
    /// editor; the renderer converts it to linear light once (`toLinear`). The defaults are the sRGB
    /// form of the linear values (0.14, 0.3, 0.7), (0.55, 0.68, 0.85) and (0.14, 0.13, 0.12).
    zenith: Color = .{ .r = 0.4100209, .g = 0.5838315, .b = 0.8543058, .a = 1 },
    horizon: Color = .{ .r = 0.7673756, .g = 0.84338915, .b = 0.93092453, .a = 1 },
    ground: Color = .{ .r = 0.4100209, .g = 0.39588124, .b = 0.38109183, .a = 1 },
    /// Shapes the sky above the horizon: the horizon colour's share at height `y` (the sine of the
    /// elevation, 0 at the horizon, 1 overhead) is `(1 - y)^(1 / curve)`. Below 1 the horizon colour
    /// stays near the horizon; above 1 it spreads towards the zenith.
    curve: f32 = 0.3,
    /// Take the colour where the ground meets the horizon from `horizon`. Turn it off to give the
    /// ground its own colour there (`ground_horizon`).
    ground_follow_horizon: bool = true,
    /// sRGB; the colour of the ground at the horizon, used while `ground_follow_horizon` is off. The
    /// default is `horizon`'s.
    ground_horizon: Color = .{ .r = 0.7673756, .g = 0.84338915, .b = 0.93092453, .a = 1 },
    /// As `curve`, below the horizon: `ground_horizon`'s share at depth `y` is `(1 - y)^(1 / ground_curve)`.
    /// 0 uses `curve`. A small value (0.03) keeps the ground's horizon colour to a thin band.
    ground_curve: f32 = 0,
    /// Angular radius of the sun's disc in degrees. The first `DirectionalLight` gives its direction
    /// and colour; 0 draws no disc.
    sun_size_deg: f32 = 1.2,
    /// Mean radiance of the disc: the light's colour times its intensity, times this. The disc is darker towards its
    /// limb, and the default keeps its centre inside the tonemap's shoulder so it shows a gradient.
    sun_energy: f32 = 0.2,

    /// Asset path of the panorama.
    panorama: []const u8 = "",
    /// Turns the panorama about the vertical axis, in degrees.
    rotation_deg: f32 = 0,

    ambient: AmbientMode = .sky,
    /// sRGB; the default is linear 0.2.
    ambient_color: Color = .{ .r = 0.4845292, .g = 0.4845292, .b = 0.4845292, .a = 1 },
    ambient_energy: f32 = 1,

    reflections: bool = true,
    reflection_energy: f32 = 1,

    /// Distance fog in the lit passes and the sky: the share of a surface's colour replaced by the fog
    /// colour is `1 - exp(-density * length of the ray through the fog)`. Not volumetric: nothing
    /// scatters the light of the lamps.
    fog: bool = false,
    /// sRGB; the default is linear (0.6, 0.68, 0.8). Ignored while `fog_follow_sky` is on.
    fog_color: Color = .{ .r = 0.7977377, .g = 0.84338915, .b = 0.9063317, .a = 1 },
    /// Take the colour from the sky's horizon (times `energy`) instead of `fog_color`. A panorama
    /// gives the average of its ambient light around the horizon.
    fog_follow_sky: bool = false,
    /// Per metre, at `fog_height`.
    fog_density: f32 = 0.02,
    /// Metres from the camera before the fog begins.
    fog_start: f32 = 0,
    /// World height at which the density is `fog_density`.
    fog_height: f32 = 0,
    /// Per metre of height: the density falls by this exponent going up and grows going down. 0 is
    /// uniform fog.
    fog_height_falloff: f32 = 0,
    /// 0 to 1: tint the fog with the sun's colour when looking towards the sun.
    fog_sun_scatter: f32 = 0,
    /// 0 to 1: how much of the fog the sky takes. The sky lies at the far plane, so with a height
    /// falloff the horizon fogs and the zenith stays clear.
    fog_sky_affect: f32 = 1,

    /// Fog that lights scatter in, on a grid of cells along the view (see `volfog.zig`), in a graph
    /// with a `volumetric_fog` stage. It replaces the distance fog above while it runs, which a
    /// device without compute shaders never does. `fog_height` and `fog_height_falloff` shape its
    /// global density; `FogVolume` entities add local fog.
    volumetric_fog: bool = false,
    /// Per metre, at `fog_height`.
    volumetric_fog_density: f32 = 0.05,
    /// sRGB: the colour of the light the fog scatters.
    volumetric_fog_albedo: Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    /// sRGB light the fog gives off per metre at density 1, whatever lights it.
    volumetric_fog_emission: Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    /// Henyey Greenstein asymmetry, -1 to 1: above 0 the fog scatters light on towards where it was
    /// going (shafts when looking at a light), below 0 back at it.
    volumetric_fog_anisotropy: f32 = 0.2,
    /// Metres from the camera the grid covers; farther surfaces and the sky get the fog of its end.
    volumetric_fog_length: f32 = 64,
    /// Where the depth cells go: the depth of cell coordinate `t` is `length * t^detail_spread`, so
    /// 1 spaces them evenly and higher values put more of them near the camera.
    volumetric_fog_detail_spread: f32 = 2,
    /// Scales the ambient light of the environment scattered by the fog; 0 leaves the fog dark
    /// where no light reaches it.
    volumetric_fog_ambient_inject: f32 = 0,
    /// 0 to 1: how much of the fog at the end of the grid the sky takes.
    volumetric_fog_sky_affect: f32 = 1,
    /// Blend each frame's grid with the last one's at the same place in the world, which removes the
    /// noise of the jittered samples. A camera cut starts the history again.
    volumetric_fog_temporal_reprojection: bool = true,
    /// 0 to 0.99: the share of the history that stays.
    volumetric_fog_temporal_amount: f32 = 0.9,

    /// Screen space reflections in a graph with an `ssr` stage (see `ssr.zig`): glossy surfaces reflect
    /// what the camera sees, and where the ray leaves the screen or misses the environment's reflection
    /// stays. Needs the `sky` stage, which gives the meshes their environment light.
    ssr: bool = false,
    /// Steps of the ray march through the depth; the stride grows with the length of the ray on screen.
    ssr_max_steps: u32 = 64,
    /// Metres of ray from the surface over which the reflection fades in, which hides the contact.
    ssr_fade_in: f32 = 0.15,
    /// Exponent of the fade towards the end of the ray: `1 - (distance / length)^fade_out`. Higher
    /// keeps the reflection strong until closer to the end; 0 does not fade.
    ssr_fade_out: f32 = 2.0,
    /// Metres behind a surface within which a ray counts as hitting it; a ray passing farther behind goes on.
    ssr_depth_tolerance: f32 = 0.2,
    /// Surfaces rougher than this get no reflection (they fade out over the last 30%).
    ssr_roughness_cutoff: f32 = 0.5,
    /// Traces at half the size of the picture and upsamples the result.
    ssr_half_resolution: bool = false,

    /// Screen space indirect lighting in a graph with an `ssil` stage (see `ssil.zig`): one bounce of
    /// diffuse light from what the camera sees, added to the ambient light of the opaque meshes. Nearby
    /// geometry also occludes the environment's ambient light.
    ssil: bool = false,
    /// Metres around a pixel that bounce light reaches it from.
    ssil_radius: f32 = 5.0,
    /// Scales the bounced light. Above 1 the bounce can feed on itself in an enclosed room, which the
    /// stage bounds by clamping the brightness it takes from the picture.
    ssil_intensity: f32 = 1.0,
    /// 0 to 1: how much the denoise keeps edges. Higher takes fewer neighbours across a change of depth.
    ssil_sharpness: f32 = 0.98,
    /// 0 to 8: how much the denoise rejects neighbours whose surface faces another way. 0 ignores normals.
    ssil_normal_rejection: f32 = 1.0,
    /// Computes the light at half the size of the picture and upsamples it.
    ssil_half_resolution: bool = false,

    /// Signed distance field global illumination in a graph with an `sdfgi` stage (see `sdfgi.zig`):
    /// light bounces between the meshes whose `gi_mode` is `.static`, at any distance and off screen, and
    /// replaces the ambient diffuse light and part of the ambient reflections. Needs compute shaders and
    /// the `sky` stage.
    sdfgi: bool = false,
    /// Nested grids around the camera, 1 to 8; each covers twice the extent of the one before.
    sdfgi_cascades: u32 = 4,
    /// Metres per cell of the finest cascade.
    sdfgi_min_cell_size: f32 = 0.2,
    /// Vertical size of a cascade relative to its horizontal size, 0.5 to 1.
    sdfgi_y_scale: f32 = 0.75,
    /// Weighs a probe by whether it sees the point it lights, which keeps light from leaking through walls.
    sdfgi_use_occlusion: bool = true,
    /// Light the sky gives the scene. Off for an interior that the sky does not reach.
    sdfgi_read_sky_light: bool = true,
    /// 0 to 4: how much of the light that reaches a surface bounces on. Above 1 an enclosed room brightens.
    sdfgi_bounce_feedback: f32 = 0.5,
    /// Scales the light the probes give.
    sdfgi_energy: f32 = 1,
    /// Cells a lit point moves along its normal before the probes are read.
    sdfgi_normal_bias: f32 = 2.5,
    /// Rounds of probe updates (each is a frame of rays, so a cascade fills its 24 history slots in the first 24 and the
    /// light of the rest bounces on) that run in the first frame of a cascade that starts from nothing (the first frame with SDFGI
    /// on, a reset, a jump of the camera farther than the cascade is wide), so that the light is settled when it first shows.
    /// 0 spreads the work over the following frames instead; a game can pay for it behind a loading screen.
    sdfgi_warmup_sweeps: u32 = 48,
    /// Rays per probe and frame of the finest cascade, 1 to 64 (rounded down to a power of two); the next cascade has a
    /// quarter as many and the others 4. Every probe of every cascade is traced in every frame, so this is the cost of
    /// SDFGI and does not depend on what changes: 28 rays per probe position a frame at the default (16, 4, 4, 4).
    /// A probe shows the average of the last 24 frames of rays, so fewer rays are noisier; they do not make the light
    /// follow a change more slowly.
    sdfgi_probe_ray_count: u32 = 16,

    /// Glow (bloom) in a graph with a `glow` stage (see `glow.zig`): bright parts of the HDR image bleed light into
    /// their surroundings. The image is filtered down into 7 levels (each half the size of the last), each level
    /// is blurred, and the levels are added with the weights below. The settings are the usual ones of a glow:
    /// levels with their weights, intensity, strength, bloom, blend mode, threshold, scale and luminance cap.
    glow: bool = false,
    /// The weight of level 1 (half the size of the image), 2 (a quarter) and so on to 7. 0 skips a level; the
    /// stage does not compute the levels above the last one with a weight.
    glow_level_1: f32 = 0.0,
    glow_level_2: f32 = 0.8,
    glow_level_3: f32 = 0.4,
    glow_level_4: f32 = 0.1,
    glow_level_5: f32 = 0.0,
    glow_level_6: f32 = 0.0,
    glow_level_7: f32 = 0.0,
    /// Divide the level weights by their sum, so that changing one does not change the total.
    glow_normalized: bool = false,
    /// Scales the glow before it is blended (the share of the image in `.mix` is `glow_mix` instead).
    glow_intensity: f32 = 0.3,
    /// Scales the glow at every level as it is blurred: it widens the glow and makes it stronger.
    glow_strength: f32 = 1.0,
    /// The share of the glow in `.mix`.
    glow_mix: f32 = 0.05,
    /// Glow that does not depend on the brightness: this share of every pixel bleeds. 0 glows only what is above
    /// the threshold.
    glow_bloom: f32 = 0.0,
    glow_blend_mode: GlowBlend = .screen,
    /// Linear brightness (the largest colour channel) from which a pixel glows. The glow fades in over
    /// `glow_hdr_scale` above it.
    glow_hdr_threshold: f32 = 1.0,
    glow_hdr_scale: f32 = 2.0,
    /// The most a pixel contributes, so that a very bright lamp or the sun does not wash the screen out. The
    /// bright pixels are also compressed by it before the first blur (a firefly filter): a pixel moving across the
    /// screen does not make the glow flicker.
    glow_hdr_luminance_cap: f32 = 12.0,
    /// Asset path of an image (a lens dirt texture) that the glow is multiplied with, stretched over the screen.
    glow_map: []const u8 = "",
    /// 0 to 1: how much of the glow takes the map's colour and brightness.
    glow_map_strength: f32 = 0.8,

    /// The curve of the tonemap (in a graph whose tonemap material reads `sys_tonemap`). The exposure, saturation and
    /// vignette of the material, and the exposure of the camera (`Camera3D.exposure`), come before it.
    tonemap: Tonemap = .aces_fit,
    /// The scene value that the curve maps to white, for `.reinhard`, `.filmic`, `.aces` and `.agx`. 0 takes the default of
    /// the curve: 1, and 16.29 for AgX. Below 1 (below 2 for AgX) it is raised to it.
    tonemap_white: f32 = 0,

    pub const scene_hints = .{
        .tonemap_white = .{ .min = 0, .max = 16.5, .step = 0.05 },
        .energy = .{ .min = 0, .max = 8, .step = 0.02 },
        .zenith = .{ .when = .{ .sky = .{.procedural} } },
        .horizon = .{ .when = .{ .sky = .{.procedural} } },
        .ground = .{ .when = .{ .sky = .{.procedural} } },
        .curve = .{ .min = 0.02, .max = 4, .step = 0.01, .when = .{ .sky = .{.procedural} } },
        .ground_follow_horizon = .{ .when = .{ .sky = .{.procedural} } },
        .ground_horizon = .{ .when = .{ .ground_follow_horizon = .{false} } },
        .ground_curve = .{ .min = 0, .max = 4, .step = 0.005, .when = .{ .sky = .{.procedural} } },
        .sun_size_deg = .{ .min = 0, .max = 20, .step = 0.05, .when = .{ .sky = .{.procedural} } },
        .sun_energy = .{ .min = 0, .max = 400, .step = 0.5, .when = .{ .sky = .{.procedural} } },
        .panorama = .{ .asset = .panorama, .when = .{ .sky = .{.panorama} } },
        .rotation_deg = .{ .min = -360, .max = 360, .step = 0.5, .when = .{ .sky = .{.panorama} } },
        .ambient_color = .{ .when = .{ .ambient = .{.color} } },
        .ambient_energy = .{ .min = 0, .max = 8, .step = 0.02 },
        .reflection_energy = .{ .min = 0, .max = 8, .step = 0.02, .when = .{ .reflections = .{true} } },
        .fog_color = .{ .when = .{ .fog = .{true} } },
        .fog_follow_sky = .{ .when = .{ .fog = .{true} } },
        .fog_density = .{ .min = 0, .max = 0.5, .step = 0.0005, .when = .{ .fog = .{true} } },
        .fog_start = .{ .min = 0, .max = 500, .step = 0.5, .when = .{ .fog = .{true} } },
        .fog_height = .{ .min = -100, .max = 100, .step = 0.1, .when = .{ .fog = .{true} } },
        .fog_height_falloff = .{ .min = 0, .max = 2, .step = 0.005, .when = .{ .fog = .{true} } },
        .fog_sun_scatter = .{ .min = 0, .max = 1, .step = 0.01, .when = .{ .fog = .{true} } },
        .fog_sky_affect = .{ .min = 0, .max = 1, .step = 0.01, .when = .{ .fog = .{true} } },
        .ssr_max_steps = .{ .min = 8, .max = 256, .step = 1, .when = .{ .ssr = .{true} } },
        .ssr_fade_in = .{ .min = 0, .max = 5, .step = 0.01, .when = .{ .ssr = .{true} } },
        .ssr_fade_out = .{ .min = 0, .max = 8, .step = 0.05, .when = .{ .ssr = .{true} } },
        .ssr_depth_tolerance = .{ .min = 0.01, .max = 5, .step = 0.01, .when = .{ .ssr = .{true} } },
        .ssr_roughness_cutoff = .{ .min = 0.05, .max = 1, .step = 0.01, .when = .{ .ssr = .{true} } },
        .ssr_half_resolution = .{ .when = .{ .ssr = .{true} } },
        .ssil_radius = .{ .min = 0.1, .max = 50, .step = 0.05, .when = .{ .ssil = .{true} } },
        .ssil_intensity = .{ .min = 0, .max = 8, .step = 0.01, .when = .{ .ssil = .{true} } },
        .ssil_sharpness = .{ .min = 0, .max = 1, .step = 0.005, .when = .{ .ssil = .{true} } },
        .ssil_normal_rejection = .{ .min = 0, .max = 8, .step = 0.05, .when = .{ .ssil = .{true} } },
        .ssil_half_resolution = .{ .when = .{ .ssil = .{true} } },
        .sdfgi_cascades = .{ .min = 1, .max = 8, .step = 1, .when = .{ .sdfgi = .{true} } },
        .sdfgi_min_cell_size = .{ .min = 0.02, .max = 4, .step = 0.01, .when = .{ .sdfgi = .{true} } },
        .sdfgi_y_scale = .{ .min = 0.5, .max = 1, .step = 0.05, .when = .{ .sdfgi = .{true} } },
        .sdfgi_use_occlusion = .{ .when = .{ .sdfgi = .{true} } },
        .sdfgi_read_sky_light = .{ .when = .{ .sdfgi = .{true} } },
        .sdfgi_bounce_feedback = .{ .min = 0, .max = 4, .step = 0.01, .when = .{ .sdfgi = .{true} } },
        .sdfgi_energy = .{ .min = 0, .max = 8, .step = 0.02, .when = .{ .sdfgi = .{true} } },
        .sdfgi_normal_bias = .{ .min = 0, .max = 4, .step = 0.05, .when = .{ .sdfgi = .{true} } },
        .sdfgi_warmup_sweeps = .{ .min = 0, .max = 64, .step = 1, .when = .{ .sdfgi = .{true} } },
        .sdfgi_probe_ray_count = .{ .min = 1, .max = 64, .step = 1, .when = .{ .sdfgi = .{true} } },
        .glow_level_1 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_2 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_3 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_4 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_5 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_6 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_level_7 = .{ .min = 0, .max = 16, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_normalized = .{ .when = .{ .glow = .{true} } },
        .glow_intensity = .{ .min = 0, .max = 8, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_strength = .{ .min = 0, .max = 2, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_mix = .{ .min = 0, .max = 1, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_bloom = .{ .min = 0, .max = 1, .step = 0.005, .when = .{ .glow = .{true} } },
        .glow_blend_mode = .{ .when = .{ .glow = .{true} } },
        .glow_hdr_threshold = .{ .min = 0, .max = 4, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_hdr_scale = .{ .min = 0, .max = 4, .step = 0.01, .when = .{ .glow = .{true} } },
        .glow_hdr_luminance_cap = .{ .min = 0, .max = 256, .step = 0.5, .when = .{ .glow = .{true} } },
        .glow_map = .{ .asset = .texture, .when = .{ .glow = .{true} } },
        .glow_map_strength = .{ .min = 0, .max = 1, .step = 0.01, .when = .{ .glow = .{true} } },
        .volumetric_fog_density = .{ .min = 0, .max = 2, .step = 0.001, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_albedo = .{ .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_emission = .{ .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_anisotropy = .{ .min = -0.95, .max = 0.95, .step = 0.01, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_length = .{ .min = 4, .max = 1000, .step = 0.5, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_detail_spread = .{ .min = 0.25, .max = 8, .step = 0.01, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_ambient_inject = .{ .min = 0, .max = 4, .step = 0.01, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_sky_affect = .{ .min = 0, .max = 1, .step = 0.01, .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_temporal_reprojection = .{ .when = .{ .volumetric_fog = .{true} } },
        .volumetric_fog_temporal_amount = .{ .min = 0, .max = 0.99, .step = 0.01, .when = .{ .volumetric_fog = .{true} } },
    };

    /// The environment as the renderer lights with it: every colour field converted from sRGB to
    /// linear light. `sky`, `fog`, `ambient` and the sky bake below take this form; they never convert
    /// again.
    pub fn toLinear(e: Environment) Environment {
        var out = e;
        inline for (.{ "zenith", "horizon", "ground", "ground_horizon", "ambient_color", "fog_color", "volumetric_fog_albedo", "volumetric_fog_emission" }) |f| {
            @field(out, f) = @field(e, f).toLinear();
        }
        return out;
    }
};

/// True when two settings bake to the same image: only these fields change what the GPU prefilters.
pub fn sameBake(a: *const Environment, b: *const Environment) bool {
    if (a.sky != b.sky) return false;
    return switch (a.sky) {
        .procedural => std.meta.eql(a.zenith, b.zenith) and std.meta.eql(a.horizon, b.horizon) and std.meta.eql(a.ground, b.ground) and a.curve == b.curve and
            a.ground_follow_horizon == b.ground_follow_horizon and std.meta.eql(a.ground_horizon, b.ground_horizon) and a.ground_curve == b.ground_curve,
        .panorama => std.mem.eql(u8, a.panorama, b.panorama) and a.rotation_deg == b.rotation_deg,
    };
}

// ------------------------------------------------------------------------------ sky

/// Procedural sky radiance towards `d` (unit length). Above the horizon the colour runs from the
/// horizon colour to the zenith colour, below it from `ground_horizon` (the horizon colour unless
/// `ground_follow_horizon` is off) to the ground colour. With `y` the height of `d`, the near colour's
/// share is `(1 - |y|)^(1 / curve)` above the horizon and `(1 - |y|)^(1 / ground_curve)` below it.
/// Drawing the sky and lighting the scene both read the image this bakes, so they cannot disagree.
pub fn proceduralSky(e: *const Environment, d: Vec3) [3]f32 {
    const y = std.math.clamp(d.y, -1, 1);
    const up = y >= 0;
    const near = if (up or e.ground_follow_horizon) e.horizon else e.ground_horizon;
    const far = if (up) e.zenith else e.ground;
    const curve = if (up or e.ground_curve <= 0) e.curve else e.ground_curve;
    const t = 1.0 - std.math.pow(f32, 1.0 - @abs(y), 1.0 / @max(curve, 0.01));
    return .{
        near.r + (far.r - near.r) * t,
        near.g + (far.g - near.g) * t,
        near.b + (far.b - near.b) * t,
    };
}

/// Direction of the centre of an equirect texel. `u` and `v` are in 0..1, `yaw` in radians.
pub fn texelDirection(u: f32, v: f32, yaw: f32) Vec3 {
    const lon = (u - 0.5) * (2 * std.math.pi) + yaw;
    const th = v * std.math.pi;
    const s = @sin(th);
    return Vec3.v(s * @sin(lon), @cos(th), -s * @cos(lon));
}

pub const proc_w = 512;
pub const proc_h = 256;
/// Panoramas wider than this are halved until they fit.
pub const max_panorama_w = 2048;

/// A baked sky: the equirect mip chain as RGBA half floats (all levels packed, level 0 first), and the
/// diffuse ambient light it casts.
pub const Source = struct {
    w: u32,
    h: u32,
    mips: u32,
    rgba16: []u16,
    sh: Sh,
    /// Turns the lookups of shaders so the image sits as the settings say (`texelDirection`).
    yaw: f32,

    pub fn deinit(s: Source, gpa: std.mem.Allocator) void {
        gpa.free(s.rgba16);
    }
};

/// Bakes the sky the settings describe. A panorama that cannot be read gives null (the reason is
/// printed): the caller keeps what it had.
pub fn bake(gpa: std.mem.Allocator, e: *const Environment) ?Source {
    switch (e.sky) {
        .procedural => {
            const px = gpa.alloc(f32, proc_w * proc_h * 3) catch return null;
            defer gpa.free(px);
            for (0..proc_h) |j| {
                const v = (@as(f32, @floatFromInt(j)) + 0.5) / proc_h;
                for (0..proc_w) |i| {
                    const u = (@as(f32, @floatFromInt(i)) + 0.5) / proc_w;
                    px[(j * proc_w + i) * 3 ..][0..3].* = proceduralSky(e, texelDirection(u, v, 0));
                }
            }
            return buildSource(gpa, .{ .w = proc_w, .h = proc_h, .rgb = px }, 0) catch null;
        },
        .panorama => {
            const img = loadPanorama(gpa, e.panorama) orelse return null;
            defer img.deinit(gpa);
            return buildSource(gpa, img, std.math.degreesToRadians(e.rotation_deg)) catch null;
        },
    }
}

/// Reads an `.hdr`, or a png or jpg (decoded from sRGB to linear), from the asset folder.
pub fn loadPanorama(gpa: std.mem.Allocator, path: []const u8) ?hdr.Image {
    if (path.len == 0) return null;
    const bytes = fileio.readAsset(path) orelse {
        std.debug.print("r3d: cannot read panorama '{s}'\n", .{path});
        return null;
    };
    defer fileio.alloc.free(bytes);
    if (hdr.looksLikeHdr(bytes)) {
        return hdr.decode(gpa, bytes) catch |err| {
            std.debug.print("r3d: cannot decode panorama '{s}': {s}\n", .{ path, @errorName(err) });
            return null;
        };
    }
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 3) orelse {
        std.debug.print("r3d: cannot decode panorama '{s}'\n", .{path});
        return null;
    };
    defer c.stbi_image_free(px);
    const n: usize = @intCast(w * h * 3);
    const out = gpa.alloc(f32, n) catch return null;
    for (out, px[0..n]) |*o, b| o.* = srgbToLinear(@as(f32, @floatFromInt(b)) / 255.0);
    return .{ .w = @intCast(w), .h = @intCast(h), .rgb = out };
}

fn srgbToLinear(x: f32) f32 {
    return if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
}

fn toHalf(x: f32) u16 {
    const clamped = std.math.clamp(x, 0, 60000);
    return @bitCast(@as(f16, @floatCast(clamped)));
}

/// Mip chain of `img` (starting no wider than `max_panorama_w`) as half floats, the spherical
/// harmonics from a small level of it.
pub fn buildSource(gpa: std.mem.Allocator, img: hdr.Image, yaw: f32) !Source {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var levels: std.ArrayList(hdr.Image) = .empty;
    var cur = img;
    // Halve until it fits (the caller's image stays untouched).
    while (cur.w > max_panorama_w) cur = try halve(arena, cur);
    const base = cur;
    try levels.append(arena, base);
    while (cur.w > 1 or cur.h > 1) {
        cur = try halve(arena, cur);
        try levels.append(arena, cur);
    }
    var total: usize = 0;
    for (levels.items) |l| total += @as(usize, l.w) * l.h * 4;
    const out = try gpa.alloc(u16, total);
    errdefer gpa.free(out);
    var o: usize = 0;
    var sh_level = levels.items[0];
    for (levels.items) |l| {
        for (0..@as(usize, l.w) * l.h) |i| {
            out[o] = toHalf(l.rgb[i * 3]);
            out[o + 1] = toHalf(l.rgb[i * 3 + 1]);
            out[o + 2] = toHalf(l.rgb[i * 3 + 2]);
            out[o + 3] = toHalf(1);
            o += 4;
        }
        if (l.w >= 128) sh_level = l;
    }
    return .{ .w = base.w, .h = base.h, .mips = @intCast(levels.items.len), .rgba16 = out, .sh = project(sh_level, yaw), .yaw = yaw };
}

/// A level half the size (at least 1 x 1), each texel the mean of up to 2 x 2.
fn halve(arena: std.mem.Allocator, src: hdr.Image) !hdr.Image {
    const w = @max(src.w / 2, 1);
    const h = @max(src.h / 2, 1);
    const rgb = try arena.alloc(f32, @as(usize, w) * h * 3);
    for (0..h) |y| for (0..w) |x| {
        var acc = [3]f32{ 0, 0, 0 };
        var n: f32 = 0;
        for (0..2) |dy| for (0..2) |dx| {
            const sx = @min(x * 2 + dx, src.w - 1);
            const sy = @min(y * 2 + dy, src.h - 1);
            const p = src.rgb[(sy * src.w + sx) * 3 ..][0..3];
            acc[0] += p[0];
            acc[1] += p[1];
            acc[2] += p[2];
            n += 1;
        };
        rgb[(y * w + x) * 3 ..][0..3].* = .{ acc[0] / n, acc[1] / n, acc[2] / n };
    };
    return .{ .w = w, .h = h, .rgb = rgb };
}

// ------------------------------------------------------------------------------ spherical harmonics

/// Diffuse ambient light as 9 spherical harmonics coefficients per colour channel, already
/// convolved with the cosine lobe: `evalSh(sh, n)` is the radiance a white diffuse surface facing
/// `n` reflects, so a sky of constant radiance L gives L.
pub const Sh = [9][3]f32;

/// The real spherical harmonics basis up to l = 2 at unit direction `d`.
pub fn shBasis(d: Vec3) [9]f32 {
    return .{
        0.282095,
        0.488603 * d.y,
        0.488603 * d.z,
        0.488603 * d.x,
        1.092548 * d.x * d.y,
        1.092548 * d.y * d.z,
        0.315392 * (3 * d.z * d.z - 1),
        1.092548 * d.x * d.z,
        0.546274 * (d.x * d.x - d.y * d.y),
    };
}

/// Cosine lobe factor of each coefficient divided by pi.
const sh_lobe = [9]f32{ 1, 2.0 / 3.0, 2.0 / 3.0, 2.0 / 3.0, 0.25, 0.25, 0.25, 0.25, 0.25 };

/// Projects an equirect image onto the basis, weighting each texel by its solid angle.
pub fn project(img: hdr.Image, yaw: f32) Sh {
    var acc: [9][3]f64 = @splat(@splat(0));
    var weight: f64 = 0;
    for (0..img.h) |j| {
        const v = (@as(f32, @floatFromInt(j)) + 0.5) / @as(f32, @floatFromInt(img.h));
        const dw: f64 = @sin(v * std.math.pi);
        for (0..img.w) |i| {
            const u = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(img.w));
            const b = shBasis(texelDirection(u, v, yaw));
            const p = img.rgb[(j * img.w + i) * 3 ..][0..3];
            weight += dw;
            for (0..9) |k| for (0..3) |ch| {
                acc[k][ch] += @as(f64, p[ch]) * b[k] * dw;
            };
        }
    }
    // The texels' weights sum to the sphere's area, 4 pi, up to the sampling error.
    const norm = 4.0 * std.math.pi / weight;
    var out: Sh = undefined;
    for (0..9) |k| for (0..3) |ch| {
        out[k][ch] = @floatCast(acc[k][ch] * norm * sh_lobe[k]);
    };
    return out;
}

/// What the shader does: the ambient radiance a white diffuse surface facing `n` reflects.
pub fn evalSh(sh: Sh, n: Vec3) [3]f32 {
    const b = shBasis(n);
    var out = [3]f32{ 0, 0, 0 };
    for (0..9) |k| for (0..3) |ch| {
        out[ch] += sh[k][ch] * b[k];
    };
    return out;
}

/// The fog colour: `fog_color`, or with `fog_follow_sky` the sky at the horizon times `energy`. A
/// panorama has no analytic horizon, so it takes the mean of `sh` (the baked sky's ambient light)
/// around the horizon ring, and `fog_color` while `sh` is not there yet.
pub fn fogColor(e: *const Environment, sh: ?Sh) [3]f32 {
    const own = [3]f32{ e.fog_color.r, e.fog_color.g, e.fog_color.b };
    if (!e.fog_follow_sky) return own;
    switch (e.sky) {
        .procedural => return .{ e.horizon.r * e.energy, e.horizon.g * e.energy, e.horizon.b * e.energy },
        .panorama => {
            const s = sh orelse return own;
            var sum = [3]f32{ 0, 0, 0 };
            const n = 8;
            for (0..n) |i| {
                const a = @as(f32, @floatFromInt(i)) / n * 2 * std.math.pi;
                const irr = evalSh(s, Vec3.v(@cos(a), 0, @sin(a)));
                for (0..3) |ch| sum[ch] += irr[ch] / n;
            }
            return .{ sum[0] * e.energy, sum[1] * e.energy, sum[2] * e.energy };
        },
    }
}

// ------------------------------------------------------------------------------ BRDF table

pub const brdf_size = 64;
const brdf_samples = 128;

fn hammersley(i: u32, n: u32) [2]f32 {
    return .{ @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)), @as(f32, @floatFromInt(@bitReverse(i))) * 2.3283064365386963e-10 };
}

/// The split-sum scale and bias of the specular reflectance for `n.v` and perceptual roughness:
/// F0 * scale + bias is the share of the prefiltered light a surface reflects.
pub fn integrateBrdf(nv: f32, rough: f32) [2]f32 {
    const a = @max(rough * rough, 1e-4);
    const vx = @sqrt(1 - nv * nv);
    const vz = nv;
    var scale: f32 = 0;
    var bias: f32 = 0;
    for (0..brdf_samples) |i| {
        const xi = hammersley(@intCast(i), brdf_samples);
        const phi = 2 * std.math.pi * xi[0];
        const cos_t = @sqrt((1 - xi[1]) / (1 + (a * a - 1) * xi[1]));
        const sin_t = @sqrt(1 - cos_t * cos_t);
        const hx = sin_t * @cos(phi);
        const hz = cos_t;
        const vh = vx * hx + vz * hz;
        const lz = 2 * vh * hz - vz;
        if (lz <= 0 or vh <= 0) continue;
        const k = a / 2;
        const gv = nv / (nv * (1 - k) + k);
        const gl = lz / (lz * (1 - k) + k);
        const g_vis = gv * gl * vh / @max(hz * nv, 1e-5);
        const fc = std.math.pow(f32, 1 - vh, 5);
        scale += (1 - fc) * g_vis;
        bias += fc * g_vis;
    }
    return .{ scale / brdf_samples, bias / brdf_samples };
}

/// The table as RG half floats: x is n.v, y the perceptual roughness (texel centres).
pub fn buildBrdfTable(gpa: std.mem.Allocator) ![]u16 {
    const out = try gpa.alloc(u16, brdf_size * brdf_size * 2);
    for (0..brdf_size) |j| for (0..brdf_size) |i| {
        const nv = std.math.clamp((@as(f32, @floatFromInt(i)) + 0.5) / brdf_size, 0.001, 1);
        const rough = (@as(f32, @floatFromInt(j)) + 0.5) / brdf_size;
        const r = integrateBrdf(nv, rough);
        out[(j * brdf_size + i) * 2] = toHalf(r[0]);
        out[(j * brdf_size + i) * 2 + 1] = toHalf(r[1]);
    };
    return out;
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn flatSky(col: Color) Environment {
    return .{ .zenith = col, .horizon = col, .ground = col };
}

test "environment: a constant sky lights every normal with its own colour" {
    // The public interface (a rendered frame) shows this only after the shader, the tonemap and 8 bit
    // quantisation; the coefficients need an exact check of their own.
    const col = Color{ .r = 0.8, .g = 0.4, .b = 0.1, .a = 1 };
    const env = flatSky(col);
    const src = bake(testing.allocator, &env).?;
    defer src.deinit(testing.allocator);
    const normals = [_]Vec3{ Vec3.v(0, 1, 0), Vec3.v(0, -1, 0), Vec3.v(1, 0, 0), Vec3.v(0, 0, -1), Vec3.v(0.6, 0.0, 0.8), Vec3.v(0.3, -0.5, 0.812403) };
    for (normals) |n| {
        const l = evalSh(src.sh, n.normalized());
        try testing.expectApproxEqAbs(col.r, l[0], 2e-3);
        try testing.expectApproxEqAbs(col.g, l[1], 2e-3);
        try testing.expectApproxEqAbs(col.b, l[2], 2e-3);
    }
}

test "environment: a sky lit from above lights up-facing normals most" {
    // Same reason: exact numbers for the projection, which no pixel check pins down.
    var env = flatSky(Color.black);
    env.zenith = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
    env.horizon = Color.black;
    env.curve = 1;
    const src = bake(testing.allocator, &env).?;
    defer src.deinit(testing.allocator);
    const Case = struct { n: Vec3, min: f32, max: f32 };
    const table = [_]Case{
        .{ .n = Vec3.v(0, 1, 0), .min = 0.5, .max = 1.0 },
        .{ .n = Vec3.v(1, 0, 0), .min = 0.1, .max = 0.35 },
        .{ .n = Vec3.v(0, -1, 0), .min = -0.02, .max = 0.02 },
    };
    var prev: f32 = 2;
    for (table) |cs| {
        const l = evalSh(src.sh, cs.n);
        try testing.expect(l[0] >= cs.min and l[0] <= cs.max);
        try testing.expect(l[0] < prev);
        prev = l[0];
    }
}

test "environment: the source chain has every level and the bake settings decide a rebake" {
    const env = Environment{};
    const src = bake(testing.allocator, &env).?;
    defer src.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, proc_w), src.w);
    try testing.expectEqual(@as(u32, 10), src.mips);
    var n: usize = 0;
    var w: usize = src.w;
    var h: usize = src.h;
    for (0..src.mips) |_| {
        n += w * h * 4;
        w = @max(w / 2, 1);
        h = @max(h / 2, 1);
    }
    try testing.expectEqual(n, src.rgba16.len);

    var other = env;
    other.energy = 3;
    other.sun_energy = 5;
    other.ambient = .color;
    try testing.expect(sameBake(&env, &other));
    other.horizon.r += 0.1;
    try testing.expect(!sameBake(&env, &other));
}

test "environment: the split-sum table stays in range and grows with grazing angle" {
    const head_on = integrateBrdf(0.95, 0.3);
    const grazing = integrateBrdf(0.1, 0.3);
    try testing.expect(head_on[0] > 0.8 and head_on[0] <= 1.0);
    try testing.expect(head_on[1] < 0.1);
    try testing.expect(grazing[1] > head_on[1]);
    const rough = integrateBrdf(0.5, 1.0);
    try testing.expect(rough[0] + rough[1] < 1.0 and rough[0] + rough[1] > 0.1);
}
