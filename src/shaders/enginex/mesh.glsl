// The engine's side of a mesh program: the vertex inputs, the engine's uniform blocks, textures and samplers at
// the bindings the 3D renderer fills, and the lighting of pbr.glsl as functions. pbr.glsl is built on it, and so
// is a game's mesh shader, which takes it with `@include enginex/mesh.glsl`.
//
// Everything named sys_* belongs to the engine. A game's own uniform blocks, textures and samplers use the other
// bindings: blocks 1, 3, 5 to 7, textures 0 to 3 and 19 to 31, samplers 0 and 7 to 13.
//
// Per entity, the vertex stage has `inst_tint` (the `Mesh3D.tint`, linear) and `inst_params` (the `Mesh3D.params`), and
// `enginex_emit` passes them to the fragment stage as `v_tint` and `v_params`. They come with each instance, so
// entities with different values still draw in one instanced draw.
//
// A vertex stage takes `@include_block enginex_vs` and writes its own `main`, or the program uses `enginex_vs_mesh`.
// A vertex stage that moves vertices defines `vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time)`
// in a block of its own and has two more vertex stages: `#define ENGINEX_DEPTH` and `#define ENGINEX_VELOCITY`, each
// with `@include_block enginex_vs` and its block, paired with `enginex_fs_depth` and `enginex_fs_velocity`. Its block
// may come before `enginex_vs` or after it; after it, the function can read the vertex inputs, such as `inst_params`.
// The velocity stage moves last frame's position with the same function, unless it also has
// `#define ENGINEX_DISPLACE_PREV` and its block defines `vec3 enginex_displace_prev(vec3 world_pos, vec3 world_normal,
// float time)` for a motion that depends on more of last frame than `time.y`.
@include enginex/fog.glsl
@include enginex/shadow_filter.glsl
@include enginex/fade.glsl
@include enginex/uv.glsl

@block enginex_vs
layout(binding=0) uniform sys_vs_frame {
    mat4 view_proj;        // jittered when a temporal pass runs: what the scene targets are drawn with
    mat4 cur_vp;           // this frame's view projection without the jitter (velocity)
    mat4 prev_vp;          // last frame's, without the jitter (velocity)
    vec4 time;             // seconds this frame (`Gfx.time`), seconds last frame, 0, 0
};
// A pass that tests against the depth prepass draws a mesh with another program than the prepass did. `precise` keeps
// the projection from being reordered under fast math (Metal's default), so that both round it alike.
precise gl_Position;
layout(location=0) in vec3 pos;
layout(location=1) in vec3 normal;
layout(location=2) in vec4 tangent;
layout(location=3) in vec2 uv0;
layout(location=4) in vec4 inst0;
layout(location=5) in vec4 inst1;
layout(location=6) in vec4 inst2;
layout(location=7) in vec2 uv1;
layout(location=8) in vec4 color;
layout(location=9) in vec4 inst_tint;      // the entity's `Mesh3D.tint`, linear
layout(location=10) in vec4 inst_params;   // the entity's `Mesh3D.params`
#ifdef ENGINEX_VELOCITY
layout(location=11) in vec4 prev0;
layout(location=12) in vec4 prev1;
layout(location=13) in vec4 prev2;
layout(location=14) in vec3 ppos;
out vec3 v_cur;
out vec3 v_prev;
#elif !defined(ENGINEX_DEPTH)
out vec3 v_pos;
out vec3 v_nor;
out vec4 v_tan;
out vec2 v_uv;
out vec2 v_uv1;
out vec4 v_color;
flat out vec4 v_tint;
flat out vec4 v_params;
#endif

// The rows of a 3x4 world matrix applied to a point.
vec3 enginex_rows(vec4 r0, vec4 r1, vec4 r2, vec3 p) {
    vec4 q = vec4(p, 1.0);
    return vec3(dot(r0, q), dot(r1, q), dot(r2, q));
}

vec3 enginex_world_pos() {
    return enginex_rows(inst0, inst1, inst2, pos);
}

vec3 enginex_world_normal() {
    return vec3(dot(inst0.xyz, normal), dot(inst1.xyz, normal), dot(inst2.xyz, normal));
}

vec4 enginex_world_tangent() {
    return vec4(dot(inst0.xyz, tangent.xyz), dot(inst1.xyz, tangent.xyz), dot(inst2.xyz, tangent.xyz), tangent.w);
}

#if !defined(ENGINEX_DEPTH) && !defined(ENGINEX_VELOCITY)
// Writes the outputs `enginex_fs` reads and the position, from a world position, normal and tangent.
void enginex_emit(vec3 wp, vec3 n, vec4 t) {
    v_pos = wp;
    v_nor = n;
    v_tan = t;
    v_uv = uv0;
    v_uv1 = uv1;
    v_color = color;
    v_tint = inst_tint;
    v_params = inst_params;
    gl_Position = view_proj * vec4(wp, 1.0);
}
#endif

#if defined(ENGINEX_DEPTH) || defined(ENGINEX_VELOCITY)
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time);
#ifdef ENGINEX_DISPLACE_PREV
vec3 enginex_displace_prev(vec3 world_pos, vec3 world_normal, float time);
#endif
#endif

#ifdef ENGINEX_DEPTH
void main() {
    vec3 wp = enginex_displace(enginex_world_pos(), enginex_world_normal(), time.x);
    gl_Position = view_proj * vec4(wp, 1.0);
}
#endif

#ifdef ENGINEX_VELOCITY
void main() {
    vec3 n = enginex_world_normal();
    vec4 wc = vec4(enginex_displace(enginex_world_pos(), n, time.x), 1.0);
#ifdef ENGINEX_DISPLACE_PREV
    vec4 wp = vec4(enginex_displace_prev(enginex_rows(prev0, prev1, prev2, ppos), n, time.y), 1.0);
#else
    vec4 wp = vec4(enginex_displace(enginex_rows(prev0, prev1, prev2, ppos), n, time.y), 1.0);
#endif
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 q = prev_vp * wp;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
}
#endif
@end

@vs enginex_vs_mesh
@glsl_options fixup_clipspace
@include_block enginex_vs
void main() {
    enginex_emit(enginex_world_pos(), enginex_world_normal(), enginex_world_tangent());
}
@end

// The fragment stage of a moving mesh's depth program: the prepass and the shadow maps.
@fs enginex_fs_depth
@include_block enginex_fs_fade
void main() {
    if (fade.x < 1.0 && fade.x <= fade_threshold(gl_FragCoord.xy)) discard;
}
@end

// The fragment stage of a moving mesh's velocity program: the clip space motion of the pixel, halved.
@fs enginex_fs_velocity
@include_block enginex_fs_fade
in vec3 v_cur;
in vec3 v_prev;
out vec4 frag_color;
void main() {
    if (fade.x < 1.0 && fade.x <= fade_threshold(gl_FragCoord.xy)) discard;
    vec2 a = v_cur.xy / v_cur.z;
    vec2 b = v_prev.z > 1e-5 ? v_prev.xy / v_prev.z : a;
    frag_color = vec4((a - b) * 0.5, 0.0, 1.0);
}
@end

@block enginex_fs
layout(binding=2) uniform sys_fs_frame {
    vec4 cam_pos;          // xyz eye, w = 1 when render targets have their origin top left
    vec4 viewport;         // width, height, 1 / width, 1 / height of the target
    vec4 view_z;           // row 2 of the view matrix: view depth = -dot(view_z, vec4(pos, 1))
    vec4 cluster;          // near, far, ln(far / near), lights in the texture
    vec4 sun_dir;          // unit vector toward the sun, w = 1 when there is a sun
    vec4 sun_color;        // linear radiance, w = number of cascades (0 without shadows)
    vec4 ambient_sky;
    vec4 ambient_ground;
    mat4 cascade_vp[4];
    vec4 cascade_far;      // view depth at which each cascade ends
    vec4 cascade_texel;    // world size of one texel of each cascade
    vec4 sun_params;       // depth bias in metres along the light, normal offset in texels, atlas size in texels, debug mode
    mat4 spot_vp[4];
    vec4 spot_params;      // atlas size in texels
    vec4 spot_bias;        // depth bias in metres along the axis of each spot shadow slot
    vec4 point_params;     // tile size, atlas width, atlas height, tan of the half angle of a tile (0 tile: no map)
    vec4 env_mode;         // ambient (0 the two colours above, 1 sky, 2 flat colour, 3 none), reflection scale (0 off), top mip of the reflection map, 0
    vec4 env_color;        // flat ambient radiance
    vec4 env_sh[9];        // sky ambient: spherical harmonics coefficients, convolved with the cosine lobe
    vec4 fog_a;            // density at the reference height (0: no fog), start distance, reference height, height falloff
    vec4 fog_b;            // fog colour, sun scatter
    vec4 fog_c;            // unit vector toward the sun, 1 when there is a sun
    vec4 fog_d;            // colour of the sun's light for the fog tint
    vec4 ao_params;        // 1 when an ambient occlusion map is bound, 0, 0, 0
    vec4 vf_a;             // volumetric fog: 1 when its volume is bound, length, 1 / spread, number of depth slices
    vec4 vf_b;             // x: how much of the fog the sky takes (see sky.glsl)
    vec4 vf_c;             // size of a slice in texels, slices across and down the volume image
    vec4 ssil_params;      // 1 when the indirect light of the ssil stage is bound, its intensity, 0, 0
    vec4 gi_a;             // SDFGI: 1 when the probe image is bound, energy, normal bias in cells, 0
    vec4 gi_b;             // cascades, 1 to test probes against surfaces, roughness where probe reflections start, where they are complete
    vec4 gi_c;             // probe tiles per row, tile rows per cascade, radiance tile size, irradiance tile size
    vec4 gi_d;             // size of the probe image, first row of its irradiance tiles, 0
    vec4 gi_e;             // probes per cascade in x, y and z, spacing in cells
    vec4 gi_f;             // cells of a cascade in x, y and z, cell columns of its slice atlas
    vec4 gi_g;             // first row of the visibility of the cells in the probe image, rows of a cascade of it
    vec4 gi_cas[8];        // per cascade: lattice of its first probe, metres per cell
    vec4 rough_limit;      // roughness limiter: 1 when on, amount, limit, 0
    vec4 decal_a;          // decals: number in the light texture (0: none), texels per decal, decals per texture row, 0
    vec4 shadow_a;         // x: 0 while no temporal pass runs, else 1 to 16, moving the noise of the shadow filter every frame; y: tan of the sun's angular size (0: shadows that do not soften with distance); z: 1 to pick the sun's cascade by where the point falls in it, not by its view depth (a probe's capture)
    vec4 spot_nf[4];       // per spot shadow slot: near, far, radius of the source in metres, tan of half the field of view
    vec4 scene_a;          // 1 when the copies of the scene colour and depth are bound (`scene_copy`), 1 when a scene depth is bound (the copy, or the resolve of the pass's depth), 0, 0
    vec4 probe_a;          // reflection probes: number in the light texture (0: none), their row of it, layer of the spherical harmonics in sys_probe_tex, texels of a probe
};
layout(binding=4) uniform sys_fs_draw {
    vec4 draw;             // alpha cutoff (<0: opaque), dim (0 none, 1 grey and dark), 1 to take SDFGI light, share drawn in a fade (0: all)
    vec4 draw_b;           // layers of the mesh, 1 when the material binds a detail_tex, 1 when it binds a detail_normal_tex, 0
    vec4 uv_map[8];        // per material texture (base colour, normal, orm, emissive), two rows: see `enginex_uv`
};

layout(binding=4) uniform texture2D sys_light_tex;
layout(binding=5) uniform utexture2D sys_cl_tex;
layout(binding=6) uniform texture2DArray sys_decal_tex;
layout(binding=7) uniform texture2D sys_sun_shadow;
layout(binding=8) uniform texture2D sys_spot_shadow;
layout(binding=9) uniform texture2D sys_point_shadow;
layout(binding=10) uniform texture2D sys_env_tex;
layout(binding=11) uniform texture2D sys_brdf_tex;
layout(binding=12) uniform texture2D sys_ao_tex;
layout(binding=13) uniform texture2D sys_vf_tex;
layout(binding=14) uniform texture2D sys_ssil_tex;
layout(binding=15) uniform texture2D sys_gi_tex;
layout(binding=16) uniform texture2D sys_scene_color;
layout(binding=17) uniform texture2D sys_scene_depth;
layout(binding=18) uniform texture2DArray sys_probe_tex;
layout(binding=1) uniform sampler sys_fetch_smp;
layout(binding=2) uniform sampler sys_shadow_smp;
layout(binding=3) uniform sampler sys_env_smp;
layout(binding=4) uniform sampler sys_lut_smp;
layout(binding=5) uniform sampler sys_vf_smp;
layout(binding=6) uniform sampler sys_decal_smp;
@image_sample_type sys_light_tex unfilterable_float
@image_sample_type sys_scene_depth unfilterable_float
@sampler_type sys_fetch_smp nonfiltering

in vec3 v_pos;
in vec3 v_nor;
in vec4 v_tan;
in vec2 v_uv;
in vec2 v_uv1;
in vec4 v_color;
flat in vec4 v_tint;
flat in vec4 v_params;
@include_block enginex_uv

// The texture coordinates of material texture `k` (0 base colour, 1 normal, 2 orm, 3 emissive): its set of
// coordinates and its transform.
vec2 enginex_uv(int k) {
    return enginex_map_uv(uv_map[2 * k], uv_map[2 * k + 1], v_uv, v_uv1);
}

const float PI = 3.14159265;
const int GX = 16;
const int GY = 9;
const int GZ = 24;
const int MAX_PER = 64;
const int NC = GX * GY * GZ;
const int DECAL_TEXELS = 12;

vec4 fetch_light(int i, int k) {
    return texelFetch(sampler2D(sys_light_tex, sys_fetch_smp), ivec2(i * 4 + k, 0), 0);
}

float shadow_tap(texture2D tex, vec2 uv, float ref) {
    return texture(sampler2DShadow(tex, sys_shadow_smp), vec3(uv, ref));
}

@include_block shadow_filter

vec2 to_shadow_uv(vec3 ndc) {
    vec2 uv = ndc.xy * 0.5 + 0.5;
    if (cam_pos.w > 0.5) uv.y = 1.0 - uv.y;
    return uv;
}

float sun_shadow(vec3 wpos, vec3 n, float ndl, float view_depth, out int cascade) {
    cascade = 0;
    int count = int(sun_color.w + 0.5);
    if (count == 0) return 1.0;
    cascade = count;
    if (shadow_a.z > 0.5) {
        for (int c = 0; c < 4; c++) {
            if (c >= count) break;
            vec4 cl = cascade_vp[c] * vec4(wpos, 1.0);
            if (all(lessThan(abs(cl.xy / cl.w), vec2(0.97)))) { cascade = c; break; }
        }
        if (cascade >= count) return 1.0;
        view_depth = cascade == 0 ? 0.0 : pick(cascade_far, cascade - 1);
    } else {
        for (int c = 0; c < 4; c++) {
            if (c < count && view_depth < pick(cascade_far, c)) { cascade = c; break; }
        }
    }
    if (cascade >= count) return 1.0;
    float texel = pick(cascade_texel, cascade);
    vec3 p = wpos + n * (texel * sun_params.y * (1.0 - ndl));
    vec4 clip = cascade_vp[cascade] * vec4(p, 1.0);
    vec3 ndc = clip.xyz / clip.w;
    mat4 vp = cascade_vp[cascade];
    float ndc_per_metre = length(vec3(vp[0][2], vp[1][2], vp[2][2]));
    return sun_pcf(sys_sun_shadow, cascade, count, view_depth, to_shadow_uv(ndc), ndc.z - sun_params.x * ndc_per_metre, sun_params.z, ndc_per_metre, shadow_a.y, pcf_turn(gl_FragCoord.xy, shadow_a.x));
}

float spot_shadow(int slot, vec3 wpos, vec3 n, float ndl) {
    mat4 vp = spot_vp[slot];
    vec3 p = wpos + n * (0.02 * (1.0 - ndl));
    vec4 clip = vp * vec4(p, 1.0);
    vec3 ndc = clip.xyz / clip.w;
    if (clip.w <= 0.0 || abs(ndc.x) > 1.0 || abs(ndc.y) > 1.0) return 1.0;
    vec3 axis = vec3(vp[0][3], vp[1][3], vp[2][3]);
    vec4 nearer = vp * vec4(p - axis * pick(spot_bias, slot), 1.0);
    float ref = nearer.w > 1e-4 ? nearer.z / nearer.w : 0.0;
    return spot_pcf(sys_spot_shadow, slot, to_shadow_uv(ndc), ref, spot_params.x, spot_nf[slot], pcf_turn(gl_FragCoord.xy, shadow_a.x));
}

// The six faces of a point light's shadow map, as `shadow.point_faces` has them: a 90 degree
// projection (widened by the guard band) along the dominant axis of the fragment's offset from the
// light, near plane `shadow.pointNear`, far plane the range, one tile each in a 6 x 4 grid
// (column = face, row = slot).
float point_shadow(int slot, vec4 light, float bias, vec3 wpos, vec3 n, float ndl) {
    float tile = point_params.x;
    if (tile < 1.0) return 1.0;
    float th = point_params.w;
    float range = light.w;
    float near = max(0.05, range * 0.01);
    vec3 d = wpos - light.xyz;
    vec3 a = abs(d);
    d += n * (2.0 * max(a.x, max(a.y, a.z)) * th / tile * 1.5 * (1.0 - ndl));
    a = abs(d);
    vec3 fwd_t[6] = vec3[6](vec3(1.0, 0.0, 0.0), vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 0.0, -1.0));
    vec3 up_t[6] = vec3[6](vec3(0.0, 1.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, -1.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0), vec3(0.0, 1.0, 0.0));
    int face;
    if (a.x >= a.y && a.x >= a.z) face = d.x >= 0.0 ? 0 : 1;
    else if (a.y >= a.z) face = d.y >= 0.0 ? 2 : 3;
    else face = d.z >= 0.0 ? 4 : 5;
    vec3 fwd = fwd_t[face];
    vec3 up = up_t[face];
    vec3 right = cross(fwd, up);
    float depth = dot(d, fwd);
    if (depth <= near) return 1.0;
    vec2 ndc = vec2(dot(d, right), dot(d, up)) / (depth * th);
    vec2 uv = to_shadow_uv(vec3(ndc, 0.0));
    float dd = max(depth - bias, near);
    float ref = range * (dd - near) / ((range - near) * dd);
    vec2 atlas = point_params.yz;
    vec2 base = (vec2(float(face), float(slot)) + uv) * tile / atlas;
    float s = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            s += shadow_tap(sys_point_shadow, base + vec2(float(x), float(y)) / atlas, ref);
        }
    }
    return s / 9.0;
}

float d_ggx(float nh, float a) {
    float a2 = a * a;
    float d = nh * nh * (a2 - 1.0) + 1.0;
    return a2 / (PI * d * d);
}

float v_smith(float nv, float nl, float a) {
    float a2 = a * a;
    float gv = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float gl = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    return 0.5 / max(gv + gl, 1e-4);
}

vec3 f_schlick(vec3 f0, float vh) {
    return f0 + (1.0 - f0) * pow(clamp(1.0 - vh, 0.0, 1.0), 5.0);
}

// The metal-roughness BRDF of glTF (GGX, Smith, Schlick) times n.l, for light from `l`.
vec3 brdf(vec3 n, vec3 v, vec3 l, vec3 albedo, float metal, float rough, vec3 f0, float nv) {
    vec3 h = normalize(v + l);
    float nl = clamp(dot(n, l), 0.0, 1.0);
    float nh = clamp(dot(n, h), 0.0, 1.0);
    float vh = clamp(dot(v, h), 0.0, 1.0);
    float a = max(rough * rough, 0.002);
    vec3 f = f_schlick(f0, vh);
    vec3 spec = d_ggx(nh, a) * v_smith(nv, nl, a) * f;
    vec3 diff = (1.0 - f) * (1.0 - metal) * albedo / PI;
    return (diff + spec) * nl;
}

// Diffuse ambient light of the sky for a surface facing n.
vec3 sh_ambient(vec3 n) {
    float b[9] = float[9](0.282095, 0.488603 * n.y, 0.488603 * n.z, 0.488603 * n.x, 1.092548 * n.x * n.y, 1.092548 * n.y * n.z,
        0.315392 * (3.0 * n.z * n.z - 1.0), 1.092548 * n.x * n.z, 0.546274 * (n.x * n.x - n.y * n.y));
    vec3 c = vec3(0.0);
    for (int i = 0; i < 9; i++) c += env_sh[i].rgb * b[i];
    return max(c, vec3(0.0));
}

// Position of a direction in the equirect sky images (see `render3d/environment.zig`).
vec2 sky_uv(vec3 d) {
    return vec2(atan(d.x, -d.z) / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}

@include_block fog

vec3 fog_colour(vec3 dir) {
    float lobe = pow(max(dot(dir, fog_c.xyz), 0.0), 8.0) * fog_c.w * fog_b.w;
    return mix(fog_b.rgb, fog_b.rgb * fog_d.rgb * 2.0 + fog_d.rgb * 0.1, lobe);
}

// The fog volume is a 2D image of its depth slices side by side, `vf_c.z` across and `vf_c.w` down
// (see volfog.glsl): a lookup blends the two nearest slices by hand.
vec4 vf_tap(float z, vec2 px) {
    vec2 tile = vec2(mod(z, vf_c.z), floor(z / vf_c.z));
    return textureLod(sampler2D(sys_vf_tex, sys_vf_smp), (tile * vf_c.xy + px) / (vf_c.xy * vf_c.zw), 0.0);
}

vec4 vf_volume(vec3 uvw) {
    float zf = clamp(uvw.z * vf_a.w - 0.5, 0.0, vf_a.w - 1.0);
    float z0 = floor(zf);
    float z1 = min(z0 + 1.0, vf_a.w - 1.0);
    vec2 px = clamp(uvw.xy * vf_c.xy, vec2(0.5), vf_c.xy - 0.5);
    return mix(vf_tap(z0, px), vf_tap(z1, px), zf - z0);
}

// Volumetric fog towards a pixel: the light the fog adds (rgb) and the share of the surface's light
// that gets through (a). `uv` is the pixel in 0..1 with y up, `depth` the planar view depth. The
// volume holds the sums up to the centre of each depth cell, so the first half cell blends from
// nothing.
vec4 vf_lookup(vec2 uv, float depth) {
    float t = pow(clamp(depth / vf_a.y, 0.0, 1.0), vf_a.z);
    float half_cell = 0.5 / vf_a.w;
    vec4 v = vf_volume(vec3(uv, max(t, half_cell)));
    float f = clamp(t / half_cell, 0.0, 1.0);
    return vec4(v.rgb * f, mix(1.0, v.a, f));
}

// SDFGI (see render3d/sdfgi.zig and sdfgi.glsl): the light of the probe image. A probe has an octahedral radiance tile
// (the light seen along each direction, and the distance to what was seen in w) and an irradiance tile, in
// the bands of one image. `gi_oct` is the position of a direction in the tile.
vec2 gi_oct(vec3 d) {
    vec3 m = d / (abs(d.x) + abs(d.y) + abs(d.z));
    vec2 e = m.xy;
    if (m.z < 0.0) e = (1.0 - abs(m.yx)) * vec2(m.x >= 0.0 ? 1.0 : -1.0, m.y >= 0.0 ? 1.0 : -1.0);
    return e * 0.5 + 0.5;
}

vec4 gi_tex(vec2 px) {
    return textureLod(sampler2D(sys_gi_tex, sys_vf_smp), px / gi_d.xy, 0.0);
}

int gi_pmod(int a, int n) {
    return ((a % n) + n) % n;
}

// How much each of the 8 probes around `pb` sees it, from the visibility the cells around it store (one value for each
// probe of the cube of the cell: see `cs_occlusion` in sdfgi.glsl), blended trilinearly between the cells that have
// any. `k0` is the lattice of the probe at the low corner of the cube of the point.
float gi_pick(vec4 a, vec4 b, int ch) {
    int k = ch & 3;
    return ch < 4 ? a[k] : b[k];
}

void gi_visibility(int c, vec3 pb, ivec3 k0, out float vis[8]) {
    float cs = gi_cas[c].w;
    int S = int(gi_e.w + 0.5);
    ivec3 d = ivec3(gi_f.xyz + 0.5);
    int cols = int(gi_f.w + 0.5);
    vec3 qc = pb / cs - 0.5;
    ivec3 c0 = ivec3(floor(qc));
    vec3 fc = qc - vec3(c0);
    // The two cells along each axis: where they are in the image, and whether the second is in the next cube over (the
    // first is in the cube of the point).
    ivec3 a0 = ivec3(gi_pmod(c0.x, d.x), gi_pmod(c0.y, d.y), gi_pmod(c0.z, d.z));
    ivec3 a1 = ivec3(a0.x + 1 == d.x ? 0 : a0.x + 1, a0.y + 1 == d.y ? 0 : a0.y + 1, a0.z + 1 == d.z ? 0 : a0.z + 1);
    ivec3 h0 = c0 - S / 2;
    ivec3 m0 = ivec3(gi_pmod(h0.x, S), gi_pmod(h0.y, S), gi_pmod(h0.z, S));
    ivec3 nxt = ivec3(m0.x + 1 == S ? 1 : 0, m0.y + 1 == S ? 1 : 0, m0.z + 1 == S ? 1 : 0);
    int rows_c = int(gi_g.x + 0.5) + int(gi_g.y + 0.5) * c;
    float acc[8];
    float wacc[8];
    for (int i = 0; i < 8; i++) {
        acc[i] = 0.0;
        wacc[i] = 0.0;
    }
    for (int j = 0; j < 8; j++) {
        bool hx = (j & 1) == 1;
        bool hy = ((j >> 1) & 1) == 1;
        bool hz = (j >> 2) == 1;
        float cw = (hx ? fc.x : 1.0 - fc.x) * (hy ? fc.y : 1.0 - fc.y) * (hz ? fc.z : 1.0 - fc.z);
        ivec3 a = ivec3(hx ? a1.x : a0.x, hy ? a1.y : a0.y, hz ? a1.z : a0.z);
        ivec2 px = ivec2(a.x + (a.z % cols) * d.x, a.y + (a.z / cols) * d.y + rows_c);
        vec4 t = texelFetch(sampler2D(sys_gi_tex, sys_vf_smp), px, 0);
        vec4 oa = vec4(floor(t.x / 32.0), t.x - 32.0 * floor(t.x / 32.0), floor(t.y / 32.0), t.y - 32.0 * floor(t.y / 32.0)) / 31.0;
        vec4 ob = vec4(floor(t.z / 32.0), t.z - 32.0 * floor(t.z / 32.0), floor(t.w / 32.0), t.w - 32.0 * floor(t.w / 32.0)) / 31.0;
        if (dot(oa, vec4(1.0)) + dot(ob, vec4(1.0)) < 0.01) continue;
        // The axes in which the cell is in the next cube: only the probes at the high end of those are shared, and
        // the cell stores them at the low end.
        int m = (hx ? nxt.x : 0) | ((hy ? nxt.y : 0) << 1) | ((hz ? nxt.z : 0) << 2);
        for (int i = 0; i < 8; i++) {
            if ((i & m) != m) continue;
            acc[i] += cw * gi_pick(oa, ob, i & ~m);
            wacc[i] += cw;
        }
    }
    for (int i = 0; i < 8; i++) vis[i] = wacc[i] > 1e-4 ? acc[i] / wacc[i] : 0.0;
}

// What the probes of cascade `c` say about point `p` with normal `n` and reflection direction `rv`: the
// irradiance, the radiance (when `want_rad`), and how far to rely on them (0 outside the cascade).
void gi_cascade(int c, vec3 p, vec3 n, vec3 rv, bool want_rad, out vec3 irr, out vec3 rad, out float cover) {
    irr = vec3(0.0);
    rad = vec3(0.0);
    cover = 0.0;
    float cs = gi_cas[c].w;
    float spacing = cs * gi_e.w;
    vec3 pb = p + n * (gi_a.z * cs);
    vec3 q = (pb / cs - 0.5 - 0.5 * gi_e.w) / gi_e.w - gi_cas[c].xyz;
    vec3 pmax = gi_e.xyz - 1.0;
    if (any(lessThan(q, vec3(0.0))) || any(greaterThan(q, pmax))) return;
    // The cascade gives way to the next around the camera, not at the edge of its grid, which moves in steps: the
    // blend does not jump when the grid does. The grid, which is never more than half a probe spacing off the camera,
    // always holds the camera's surroundings out to a spacing short of its half size.
    vec3 reach = (pmax * 0.5 - 1.0) * spacing;
    vec3 away = abs(pb - cam_pos.xyz) / max(reach, vec3(1e-3));
    float fade = 1.0 - smoothstep(0.85, 1.0, max(away.x, max(away.y, away.z)));
    if (fade <= 0.0) return;
    ivec3 base = ivec3(floor(min(q, pmax - 0.001)));
    vec3 f = q - vec3(base);
    f = f * f * (3.0 - 2.0 * f);
    ivec3 pn = ivec3(gi_e.xyz + 0.5);
    ivec3 kp = ivec3(gi_cas[c].xyz);
    int per_row = int(gi_c.x + 0.5);
    float tr = gi_c.z;
    float ti = gi_c.w;
    float rad_rows = gi_c.y * tr;
    float y0 = gi_d.z + float(c) * gi_c.y * ti;
    vec2 o_n = gi_oct(n);
    vec2 o_r = gi_oct(rv);
    float vis[8];
    for (int i = 0; i < 8; i++) vis[i] = 1.0;
    if (gi_b.y > 0.5) gi_visibility(c, pb, kp + base, vis);
    vec3 irr_sum = vec3(0.0);
    vec3 rad_sum = vec3(0.0);
    float wsum = 0.0;
    float wall = 0.0;
    for (int i = 0; i < 8; i++) {
        ivec3 off = ivec3(i & 1, (i >> 1) & 1, i >> 2);
        vec3 w3 = mix(vec3(1.0) - f, f, vec3(off));
        float w_open = w3.x * w3.y * w3.z;
        if (w_open <= 1e-5) continue;
        ivec3 k = base + off + kp;
        int pid = gi_pmod(k.x, pn.x) + pn.x * (gi_pmod(k.y, pn.y) + pn.y * gi_pmod(k.z, pn.z));
        int tx = pid % per_row;
        int ty = pid / per_row;
        vec4 pit = gi_tex(vec2(float(tx) * ti, y0 + float(ty) * ti) + 1.0 + o_n * (ti - 2.0));
        // A probe that has no place (it is inside something) does not count at all.
        if (pit.a < 0.5) continue;
        vec3 pi = pit.rgb;
        float w = w_open * vis[i];
        wall += w_open;
        irr_sum += w * pi;
        wsum += w;
        if (want_rad) {
            vec2 rt = vec2(float(tx) * tr, float(c) * rad_rows + float(ty) * tr) + 1.0;
            vec3 pr = gi_tex(rt + o_r * (tr - 2.0)).rgb;
            rad_sum += w * pr;
        }
    }
    if (wall < 1e-4) {
        // None of the 8 probes has a place: the point is in a gap between thin surfaces. Take half the light of the
        // placed probes around it, nearer ones counting more, rather than none.
        vec3 near_sum = vec3(0.0);
        float near_w = 0.0;
        for (int i = 0; i < 64; i++) {
            ivec3 k = base + ivec3(i & 3, (i >> 2) & 3, i >> 4) - 1 + kp;
            int pid = gi_pmod(k.x, pn.x) + pn.x * (gi_pmod(k.y, pn.y) + pn.y * gi_pmod(k.z, pn.z));
            vec4 pit = gi_tex(vec2(float(pid % per_row) * ti, y0 + float(pid / per_row) * ti) + 1.0 + o_n * (ti - 2.0));
            if (pit.a < 0.5) continue;
            float dd = length((vec3(k) * gi_e.w + 0.5 * gi_e.w + 0.5) * cs - pb) / spacing;
            float wd = 1.0 / (dd * dd * dd * dd + 0.01);
            near_sum += wd * pit.rgb;
            near_w += wd;
        }
        if (near_w < 1e-6) return;
        irr = 0.5 * near_sum / near_w;
        rad = irr;
        cover = fade;
        return;
    }
    // Where the probes around a point are all hidden from it, it goes dark, not lit by the sky.
    float norm = max(wsum, 0.08 * wall);
    irr = irr_sum / norm;
    rad = rad_sum / norm;
    cover = fade * smoothstep(0.0, 0.002, wall);
}

// The probes' light at a point: the finest cascade that has it, blended into the next at its edge. `cover` is
// the share of the light the probes give (the rest is the sky's), `first` the finest cascade that took part.
void gi_eval(vec3 p, vec3 n, vec3 rv, bool want_rad, out vec3 irr, out vec3 rad, out float cover, out int first) {
    irr = vec3(0.0);
    rad = vec3(0.0);
    cover = 0.0;
    first = -1;
    float remaining = 1.0;
    int count = int(gi_b.x + 0.5);
    for (int c = 0; c < 8; c++) {
        if (c >= count || remaining <= 0.002) break;
        vec3 ci;
        vec3 cr;
        float cw;
        gi_cascade(c, p, n, rv, want_rad, ci, cr, cw);
        if (cw <= 0.0) continue;
        if (first < 0) first = c;
        float a = cw * remaining;
        irr += a * ci;
        rad += a * cr;
        cover += a;
        remaining -= a;
    }
}

@include_block enginex_dither

// A decal's texel k (see `decal.Packed`): rows of the light texture after the lights'.
vec4 fetch_decal(int d, int k) {
    int per_row = int(decal_a.z + 0.5);
    return texelFetch(sampler2D(sys_light_tex, sys_fetch_smp), ivec2((d % per_row) * DECAL_TEXELS + k, 1 + d / per_row), 0);
}

vec3 srgb_to_linear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

vec4 decal_tex(float layer, vec2 uv, vec2 gx, vec2 gy) {
    return textureGrad(sampler2DArray(sys_decal_tex, sys_decal_smp), vec3(uv, layer), gx, gy);
}

// The material of a point of a mesh, as the lighting takes it. `normal` faces the camera's side, `geo_normal` is
// the interpolated normal of the triangle on that side (the shadow lookups offset along it).
struct EnginexShade {
    vec3 pos;
    vec3 normal;
    vec3 geo_normal;
    vec3 albedo;
    float metallic;
    float roughness;
    float occlusion;
};

// Where a fragment is on the screen: its planar view depth, its position in normalised device coordinates
// (y up), the cluster it is in, and the ambient occlusion of the pass's map (1 without one).
struct EnginexPixel {
    float view_depth;
    vec2 ndc;
    int cluster;
    float ao;
};

// What the lighting found besides the light: the cascade of the sun's shadow, the lights of the cluster and the
// SDFGI light, which the debug views show.
struct EnginexLit {
    vec3 color;
    int cascade;
    int lights;
    bool gi_on;
    vec3 gi_irr;
    float gi_cover;
    int gi_first;
};

// The fade of a mesh crossing its draw distance: drops the pixels the dither leaves out.
void enginex_fade() {
    if (draw.w > 0.0 && draw.w <= fade_threshold(gl_FragCoord.xy)) discard;
}

EnginexPixel enginex_pixel(vec3 wpos) {
    EnginexPixel px;
    px.ao = 1.0;
    if (ao_params.x > 0.5) px.ao = texture(sampler2D(sys_ao_tex, sys_lut_smp), gl_FragCoord.xy * viewport.zw).r;
    px.view_depth = -dot(view_z, vec4(wpos, 1.0));
    vec2 ndc = vec2(gl_FragCoord.x * viewport.z * 2.0 - 1.0, gl_FragCoord.y * viewport.w * 2.0 - 1.0);
    if (cam_pos.w > 0.5) ndc.y = -ndc.y;
    px.ndc = ndc;
    ivec2 tile = ivec2(clamp(floor((ndc * 0.5 + 0.5) * vec2(float(GX), float(GY))), vec2(0.0), vec2(float(GX - 1), float(GY - 1))));
    int slice = int(clamp(floor(log(max(px.view_depth, cluster.x) / cluster.x) / cluster.z * float(GZ)), 0.0, float(GZ - 1)));
    px.cluster = (slice * GY + tile.y) * GX + tile.x;
    return px;
}

// The decals over the point, in the order of the cluster's list: they change its material before it is lit, and
// add their emission to `emission`. The position's derivatives come from outside the loop and the lookups take
// explicit gradients, so that the mip level and the filtering are those of the point, not of the pixel's
// neighbours in other clusters.
void enginex_decals(inout EnginexShade s, EnginexPixel px, inout vec3 emission) {
    if (decal_a.x > 0.5) {
        vec3 dpdx = dFdxFine(s.pos);
        vec3 dpdy = dFdyFine(s.pos);
        vec3 ng = s.geo_normal;
        int layers = int(draw_b.x + 0.5);
        int ci = px.cluster;
        int dcount = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(MAX_PER, NC + ci), 0).r);
        for (int i = 0; i < dcount; i++) {
            int di = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(i, NC + ci), 0).r);
            vec4 t5 = fetch_decal(di, 5);
            if ((layers & int(t5.w + 0.5)) == 0) continue;
            vec4 r0 = fetch_decal(di, 0);
            vec4 r1 = fetch_decal(di, 1);
            vec4 r2 = fetch_decal(di, 2);
            vec3 q = vec3(dot(r0.xyz, s.pos) + r0.w, dot(r1.xyz, s.pos) + r1.w, dot(r2.xyz, s.pos) + r2.w);
            vec2 gx = vec2(dot(r0.xyz, dpdx), dot(r2.xyz, dpdx));
            vec2 gy = vec2(dot(r0.xyz, dpdy), dot(r2.xyz, dpdy));
            // The sides of the box are one pixel wide ramps, so that its edge does not crawl when it is not transparent.
            vec2 edge = clamp((0.5 - abs(q.xz - 0.5)) / max(abs(gx) + abs(gy), vec2(1e-5)) + 0.5, 0.0, 1.0);
            float cover = edge.x * edge.y;
            if (cover <= 0.0 || abs(q.y) >= 1.0) continue;
            vec4 t6 = fetch_decal(di, 6);
            float fade = pow(1.0 - abs(q.y), q.y > 0.0 ? t6.x : t6.y);
            if (t5.z > 0.0) fade *= smoothstep(t5.z, 1.0, dot(ng, normalize(r1.xyz)) * 0.5 + 0.5);
            fade *= cover;
            vec4 t3 = fetch_decal(di, 3);
            vec4 md = fetch_decal(di, 4);
            float a = md.a * fade;
            if (t3.x > -0.5) {
                vec4 tx = decal_tex(t3.x, q.xz, gx, gy);
                a *= tx.a;
                s.albedo = mix(s.albedo, srgb_to_linear(tx.rgb) * md.rgb, a * t5.y);
            }
            if (t3.y > -0.5) {
                vec3 tn = decal_tex(t3.y, q.xz, gx, gy).xyz;
                vec2 nxy = tn.xy * vec2(2.0, -2.0) - vec2(1.0, -1.0);
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                vec3 dn = normalize(r0.xyz) * nxy.x + normalize(r1.xyz) * nz + normalize(r2.xyz) * nxy.y;
                s.normal = normalize(mix(s.normal, dn, a));
            }
            if (t3.z > -0.5) {
                vec3 o = decal_tex(t3.z, q.xz, gx, gy).xyz;
                s.occlusion = mix(s.occlusion, o.r, a);
                s.roughness = max(mix(s.roughness, o.g, a), 0.04);
                s.metallic = mix(s.metallic, o.b, a);
            }
            if (t3.w > -0.5) emission += srgb_to_linear(decal_tex(t3.w, q.xz, gx, gy).rgb) * (t5.x * fade);
        }
    }
}

vec4 fetch_probe(int p, int k) {
    return texelFetch(sampler2D(sys_light_tex, sys_fetch_smp), ivec2(p * int(probe_a.w + 0.5) + k, int(probe_a.y + 0.5)), 0);
}

vec3 probe_sh(int layer, vec3 n) {
    float b[9] = float[9](0.282095, 0.488603 * n.y, 0.488603 * n.z, 0.488603 * n.x, 1.092548 * n.x * n.y, 1.092548 * n.y * n.z,
        0.315392 * (3.0 * n.z * n.z - 1.0), 1.092548 * n.x * n.z, 0.546274 * (n.x * n.x - n.y * n.y));
    int sh = int(probe_a.z + 0.5);
    vec3 c = vec3(0.0);
    for (int i = 0; i < 9; i++) c += texelFetch(sampler2DArray(sys_probe_tex, sys_env_smp), ivec3(i, layer, sh), 0).rgb * b[i];
    return max(c, vec3(0.0));
}

float enginex_probes(vec3 pos, vec3 n, vec3 rv, float rough, int ci, inout vec3 spec, inout vec3 diffuse) {
    if (probe_a.x < 0.5) return 0.0;
    int count = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(MAX_PER, 2 * NC + ci), 0).r);
    vec3 s = vec3(0.0);
    vec3 d = vec3(0.0);
    float taken = 0.0;
    for (int i = 0; i < count; i++) {
        if (taken >= 0.999) break;
        int pi = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(i, 2 * NC + ci), 0).r);
        vec4 r0 = fetch_probe(pi, 0);
        vec4 r1 = fetch_probe(pi, 1);
        vec4 r2 = fetch_probe(pi, 2);
        vec3 q = vec3(dot(r0.xyz, pos) + r0.w, dot(r1.xyz, pos) + r1.w, dot(r2.xyz, pos) + r2.w);
        if (any(greaterThan(abs(q), vec3(1.0)))) continue;
        vec4 ext = fetch_probe(pi, 3);
        vec3 inside = (1.0 - abs(q)) * ext.xyz;
        float w = ext.w > 0.0 ? clamp(min(inside.x, min(inside.y, inside.z)) / ext.w, 0.0, 1.0) : 1.0;
        w = min(w, 1.0 - taken);
        if (w <= 0.0) continue;
        vec4 c = fetch_probe(pi, 4);
        vec4 pp = fetch_probe(pi, 5);
        vec3 dir = rv;
        if (pp.y > 0.5) {
            vec3 dl = vec3(dot(r0.xyz, rv), dot(r1.xyz, rv), dot(r2.xyz, rv));
            vec3 safe = vec3(abs(dl.x) < 1e-6 ? 1e-6 : dl.x, abs(dl.y) < 1e-6 ? 1e-6 : dl.y, abs(dl.z) < 1e-6 ? 1e-6 : dl.z);
            vec3 face = vec3(safe.x > 0.0 ? 1.0 : -1.0, safe.y > 0.0 ? 1.0 : -1.0, safe.z > 0.0 ? 1.0 : -1.0);
            vec3 t3 = (face - q) / safe;
            float t = max(min(t3.x, min(t3.y, t3.z)), 0.0);
            dir = pos + rv * t - c.xyz;
        }
        int layer = int(c.w + 0.5);
        s += w * pp.x * textureLod(sampler2DArray(sys_probe_tex, sys_env_smp), vec3(sky_uv(normalize(dir)), float(layer)), rough * env_mode.z).rgb;
        vec3 amb = diffuse;
        if (pp.z > 1.5) amb = probe_sh(layer, n) * pp.w;
        else if (pp.z > 0.5) amb = fetch_probe(pi, 6).rgb;
        d += w * amb;
        taken += w;
    }
    if (taken <= 0.0) return 0.0;
    spec = s + (1.0 - taken) * spec;
    diffuse = d + (1.0 - taken) * diffuse;
    return taken;
}

// The light the point sends to the camera: the sun with its cascaded shadow, the point and spot lights of the
// cluster with their shadows, and the ambient light (sky or flat colour, the environment's reflections, SDFGI,
// the ssil stage's indirect light, ambient occlusion). Without emission and fog.
EnginexLit enginex_light(EnginexShade s, EnginexPixel px) {
    vec3 N = s.normal;
    vec3 n_shadow = s.geo_normal;
    vec3 albedo = s.albedo;
    float metal = s.metallic;
    float rough = s.roughness;
    float occl = s.occlusion;
    float ao = px.ao;
    float view_depth = px.view_depth;
    int ci = px.cluster;
    vec3 V = normalize(cam_pos.xyz - s.pos);
    float nv = max(dot(N, V), 1e-4);
    vec3 f0 = mix(vec3(0.04), albedo, metal);

    vec3 color = vec3(0.0);
    int cascade = 0;
    float sun_sh = 1.0;
    if (sun_dir.w > 0.5) {
        vec3 L = sun_dir.xyz;
        float ndl = clamp(dot(N, L), 0.0, 1.0);
        float sh = ndl > 0.0 ? sun_shadow(s.pos, n_shadow, ndl, view_depth, cascade) : 1.0;
        sun_sh = sh;
        color += brdf(N, V, L, albedo, metal, rough, f0, nv) * sun_color.rgb * sh;
    }

    int count = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(MAX_PER, ci), 0).r);
    for (int i = 0; i < count; i++) {
        int li = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(i, ci), 0).r);
        vec4 t0 = fetch_light(li, 0);
        vec4 t1 = fetch_light(li, 1);
        vec3 to_l = t0.xyz - s.pos;
        float d2 = dot(to_l, to_l);
        float range = t0.w;
        if (d2 >= range * range) continue;
        float d = sqrt(d2);
        vec3 L = to_l / max(d, 1e-4);
        float ndl = dot(N, L);
        if (ndl <= 0.0) continue;
        float win = clamp(1.0 - (d2 / (range * range)) * (d2 / (range * range)), 0.0, 1.0);
        float att = win * win / max(d2, 0.01);
        vec3 radiance = t1.rgb * att;
        if (t1.w > 0.5) {
            vec4 t2 = fetch_light(li, 2);
            vec4 t3 = fetch_light(li, 3);
            float cd = dot(-L, t2.xyz);
            float spot = smoothstep(t2.w, max(t3.x, t2.w + 1e-3), cd);
            if (spot <= 0.0) continue;
            radiance *= spot;
            int slot = int(t3.y + 0.5);
            if (t3.y > -0.5 && slot < 4) radiance *= spot_shadow(slot, s.pos, n_shadow, clamp(ndl, 0.0, 1.0));
        } else {
            vec4 t3 = fetch_light(li, 3);
            int slot = int(t3.y + 0.5);
            if (t3.y > -0.5 && slot < 4) radiance *= point_shadow(slot, t0, t3.z, s.pos, n_shadow, clamp(ndl, 0.0, 1.0));
        }
        color += brdf(N, V, L, albedo, metal, rough, f0, nv) * radiance;
    }

    // SDFGI: the probes' light replaces the sky's ambient diffuse light and part of its reflection.
    vec3 gi_irr = vec3(0.0);
    vec3 gi_rad = vec3(0.0);
    float gi_cover = 0.0;
    int gi_first = -1;
    bool gi_on = gi_a.x > 0.5 && draw.z > 0.5 && env_mode.x > 0.5;
    if (gi_on) {
        vec3 rv = reflect(-V, N);
        gi_eval(s.pos, N, rv, rough > gi_b.z, gi_irr, gi_rad, gi_cover, gi_first);
        gi_irr *= gi_a.y;
        gi_rad *= gi_a.y;
        gi_rad = mix(gi_rad, gi_irr, smoothstep(0.6, 1.0, rough));
    }
    float gi_spec_w = gi_on ? smoothstep(gi_b.z, gi_b.w, rough) : 0.0;

    if (ssil_params.x > 0.5) {
        // With the indirect light of the ssil stage: the ambient light as below, its diffuse part occluded by how
        // open the hemisphere is (an ambient occlusion map already occludes, so the smaller of the two counts),
        // plus the light that nearby surfaces bounce to the pixel.
        vec4 sv = texture(sampler2D(sys_ssil_tex, sys_lut_smp), gl_FragCoord.xy * viewport.zw);
        float open_amb = ao_params.x > 0.5 ? min(ao, sv.a) : sv.a;
        vec3 amb_diffuse;
        vec3 amb_spec;
        vec3 amb_gi = vec3(0.0);
        if (env_mode.x < 0.5) {
            float up = N.y * 0.5 + 0.5;
            vec3 amb = mix(ambient_ground.rgb, ambient_sky.rgb, up);
            vec3 f_amb = f0 + (max(vec3(1.0 - rough), f0) - f0) * pow(clamp(1.0 - nv, 0.0, 1.0), 5.0);
            vec3 refl_amb = mix(ambient_ground.rgb, ambient_sky.rgb, clamp(reflect(-V, N).y * 0.5 + 0.5, 0.0, 1.0));
            amb_diffuse = amb * albedo * (1.0 - metal);
            amb_spec = refl_amb * f_amb * (1.0 - rough * 0.7);
        } else {
            vec3 diffuse = vec3(0.0);
            if (env_mode.x < 1.5) diffuse = sh_ambient(N);
            else if (env_mode.x < 2.5) diffuse = env_color.rgb;
            vec3 probe_spec = vec3(0.0);
            if (probe_a.x > 0.5 && env_mode.y > 0.0) probe_spec = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb * env_mode.y;
            float probe_share = enginex_probes(s.pos, N, reflect(-V, N), rough, ci, probe_spec, diffuse);
            vec2 ab = textureLod(sampler2D(sys_brdf_tex, sys_lut_smp), vec2(nv, rough), 0.0).rg;
            vec3 spec_w = f0 * ab.x + ab.y;
            amb_spec = vec3(0.0);
            if (gi_on) {
                // The probes' light has the occlusion in it already: only the sky's share is occluded by the openness.
                amb_gi = gi_irr * albedo * (1.0 - metal) * (1.0 - spec_w);
                amb_diffuse = (1.0 - gi_cover) * diffuse * albedo * (1.0 - metal) * (1.0 - spec_w);
            } else {
                amb_diffuse = diffuse * albedo * (1.0 - metal) * (1.0 - spec_w);
            }
            if (probe_share > 0.0) {
                if (gi_on) amb_spec = mix(probe_spec, gi_rad + (1.0 - gi_cover) * probe_spec, gi_spec_w) * spec_w;
                else amb_spec = probe_spec * spec_w;
            } else if (env_mode.y > 0.0) {
                vec3 pre = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb;
                if (gi_on) amb_spec = mix(pre * env_mode.y, gi_rad + (1.0 - gi_cover) * pre * env_mode.y, gi_spec_w) * spec_w;
                else amb_spec = pre * spec_w * env_mode.y;
            }
        }

        if (gi_on) color += (amb_diffuse * open_amb + amb_gi * ao + amb_spec * ao + sv.rgb * ssil_params.y * albedo * (1.0 - metal)) * occl;
        else color += (amb_diffuse * open_amb + amb_spec * ao + sv.rgb * ssil_params.y * albedo * (1.0 - metal)) * occl;
    } else if (env_mode.x < 0.5) {
        // Ambient: a sky / ground gradient, with a rough specular term.
        float up = N.y * 0.5 + 0.5;
        vec3 amb = mix(ambient_ground.rgb, ambient_sky.rgb, up);
        vec3 f_amb = f0 + (max(vec3(1.0 - rough), f0) - f0) * pow(clamp(1.0 - nv, 0.0, 1.0), 5.0);
        vec3 refl_amb = mix(ambient_ground.rgb, ambient_sky.rgb, clamp(reflect(-V, N).y * 0.5 + 0.5, 0.0, 1.0));
        color += (amb * albedo * (1.0 - metal) + refl_amb * f_amb * (1.0 - rough * 0.7)) * occl * ao;
    } else {
        // Image based ambient: the sky's diffuse light, and its prefiltered reflection scaled by the
        // split-sum table.
        vec3 diffuse = vec3(0.0);
        if (env_mode.x < 1.5) diffuse = sh_ambient(N);
        else if (env_mode.x < 2.5) diffuse = env_color.rgb;
        vec3 probe_spec = vec3(0.0);
        if (probe_a.x > 0.5 && env_mode.y > 0.0) probe_spec = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb * env_mode.y;
        float probe_share = enginex_probes(s.pos, N, reflect(-V, N), rough, ci, probe_spec, diffuse);
        if (gi_on) diffuse *= 1.0 - gi_cover;
        vec2 ab = textureLod(sampler2D(sys_brdf_tex, sys_lut_smp), vec2(nv, rough), 0.0).rg;
        vec3 spec_w = f0 * ab.x + ab.y;
        vec3 spec = vec3(0.0);
        if (probe_share > 0.0) {
            spec = probe_spec * spec_w;
            if (gi_on) spec = mix(probe_spec, gi_rad + (1.0 - gi_cover) * probe_spec, gi_spec_w) * spec_w;
        } else if (env_mode.y > 0.0) {
            vec3 pre = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb;
            spec = pre * spec_w * env_mode.y;
            if (gi_on) spec = mix(pre * env_mode.y, gi_rad + (1.0 - gi_cover) * pre * env_mode.y, gi_spec_w) * spec_w;
        }
        if (gi_on) {
            // The probes' light has the occlusion in it already.
            color += (diffuse * albedo * (1.0 - metal) * (1.0 - spec_w) + spec) * occl * ao + gi_irr * albedo * (1.0 - metal) * (1.0 - spec_w) * occl * ao;
        } else {
            color += (diffuse * albedo * (1.0 - metal) * (1.0 - spec_w) + spec) * occl * ao;
        }
    }

    EnginexLit lit;
    lit.color = color;
    lit.cascade = cascade;
    lit.lights = count;
    lit.gi_on = gi_on;
    lit.gi_irr = gi_irr;
    lit.gi_cover = gi_cover;
    lit.gi_first = gi_first;
    return lit;
}

// `color` seen through the fog between the camera and the point: the volumetric fog when its stage runs, else the
// height fog of the `Environment`.
vec3 enginex_fog(vec3 color, vec3 wpos, EnginexPixel px) {
    if (vf_a.x > 0.5) {
        vec4 vf = vf_lookup(px.ndc * 0.5 + 0.5, px.view_depth);
        color = color * vf.a + vf.rgb;
    } else if (fog_a.x > 0.0) {
        vec3 to_p = wpos - cam_pos.xyz;
        float dist = length(to_p);
        vec3 dir = to_p / max(dist, 1e-4);
        color = mix(color, fog_colour(dir), fog_amount(cam_pos.y, dir.y, dist));
    }
    return color;
}

// The renderer's debug views (`render3d.Debug`) and the dimming of a context model in an editor view, over the
// finished colour.
vec3 enginex_finish(vec3 color, EnginexShade s, EnginexPixel px, EnginexLit lit) {
    vec3 N = s.normal;
    int cascade = lit.cascade;
    float ao = px.ao;
    int dbg = int(sun_params.w + 0.5);
    if (dbg == 1) {
        vec3 tints[5] = vec3[5](vec3(1.0, 0.2, 0.2), vec3(0.2, 1.0, 0.2), vec3(0.2, 0.4, 1.0), vec3(1.0, 1.0, 0.2), vec3(0.5));
        color = mix(color, tints[clamp(cascade, 0, 4)], 0.5);
    } else if (dbg == 2) {
        float h = float(lit.lights) / 12.0;
        color = mix(vec3(0.0, 0.0, 0.3), vec3(1.0, 0.2, 0.0), clamp(h, 0.0, 1.0)) * (0.3 + 0.7 * px.ndc.x * px.ndc.x * 0.0 + 0.7);
    } else if (dbg == 3) {
        color = N * 0.5 + 0.5;
    } else if (dbg == 5) {
        vec2 auv = vec2(gl_FragCoord.x * viewport.z, gl_FragCoord.y * viewport.w);
        float lo = 0.0;
        float hi = 1.0;
        for (int i = 0; i < 10; i++) {
            float mid = 0.5 * (lo + hi);
            float t = shadow_tap(sys_sun_shadow, auv, mid);
            if (t > 0.5) lo = mid; else hi = mid;
        }
        color = vec3(lo);
    } else if (dbg == 6) {
        color = vec3(ao);
    } else if (dbg == 7) {
        color = lit.gi_on ? lit.gi_irr + (1.0 - lit.gi_cover) * sh_ambient(N) : vec3(0.0);
    } else if (dbg == 8) {
        vec3 tints[8] = vec3[8](vec3(1.0, 0.2, 0.2), vec3(0.2, 1.0, 0.2), vec3(0.2, 0.4, 1.0), vec3(1.0, 1.0, 0.2), vec3(1.0, 0.2, 1.0), vec3(0.2, 1.0, 1.0), vec3(1.0, 0.6, 0.2), vec3(0.8));
        color = mix(color, lit.gi_first >= 0 ? tints[min(lit.gi_first, 7)] : vec3(0.1), 0.5);
    } else if (dbg == 4) {
        int c = clamp(cascade, 0, 3);
        vec4 clip = cascade_vp[c] * vec4(s.pos, 1.0);
        vec3 n3 = clip.xyz / clip.w;
        vec2 uv = to_shadow_uv(n3);
        float a = shadow_pcf(sys_sun_shadow, c, uv, n3.z - 0.2, sun_params.z, 1.0, 0.0);
        float b = shadow_pcf(sys_sun_shadow, c, uv, n3.z, sun_params.z, 1.0, 0.0);
        float d = shadow_pcf(sys_sun_shadow, c, uv, n3.z + 0.2, sun_params.z, 1.0, 0.0);
        color = vec3(a, b, d);
        if (n3.z > 1.0 || n3.z < 0.0) color = vec3(1.0, 0.0, 1.0);
    } else if (dbg == 9) {
        color = s.albedo;
    }
    // A context model of an editor view: less colour, less light.
    float dim = draw.y;
    if (dim > 0.0) {
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        color = mix(color, vec3(luma), dim) * (1.0 - 0.6 * dim);
    }
    return color;
}

// The screen position of the fragment in the scene targets, 0 to 1.
vec2 enginex_screen_uv() {
    return gl_FragCoord.xy * viewport.zw;
}

// 1 when the transparent pass took copies of the scene colour and depth (its `scene_copy`), else 0: then
// `enginex_scene_color` gives black.
float enginex_scene_inputs() {
    return scene_a.x;
}

// 1 when `enginex_scene_depth` reads the scene: the copy of `scene_copy`, or the resolve of the depth the transparent
// pass tests against (`depth_resolve` on a pass before it). 0: it gives the far plane.
float enginex_scene_depth_input() {
    return scene_a.y;
}

// The lit scene behind the transparent meshes at `uv`, linear HDR.
vec3 enginex_scene_color(vec2 uv) {
    return textureLod(sampler2D(sys_scene_color, sys_lut_smp), uv, 0.0).rgb;
}

// The planar view depth in metres of the opaque scene at `uv`, the far plane where nothing was drawn. A perspective
// camera only.
float enginex_scene_depth(vec2 uv) {
    float d = texelFetch(sampler2D(sys_scene_depth, sys_fetch_smp), ivec2(clamp(uv, vec2(0.0), vec2(1.0)) * (viewport.xy - 1.0) + 0.5), 0).r;
    return cluster.x * cluster.y / (cluster.y - d * (cluster.y - cluster.x));
}
@end
