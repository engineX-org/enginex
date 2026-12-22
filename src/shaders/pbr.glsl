// glTF metal-roughness shading, clustered forward. One sun with cascaded shadow maps, point and
// spot lights from the cluster lists, spot shadows from an atlas. Output is linear HDR.
//
// Members and resources named sys_* are filled by the engine every frame; the others are
// material parameters (`fs_material`, multiplied into what the glTF file gives) and the material's
// textures (base_tex is sRGB, the others are linear: normal_tex in OpenGL convention, orm_tex has
// occlusion in R, roughness in G, metalness in B).
@include skin_palette.glsl

@vs vs_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
layout(location=0) in vec3 pos;
layout(location=1) in vec3 normal;
layout(location=2) in vec4 tangent;
layout(location=3) in vec2 uv0;
layout(location=4) in vec4 inst0;
layout(location=5) in vec4 inst1;
layout(location=6) in vec4 inst2;
out vec3 v_pos;
out vec3 v_nor;
out vec4 v_tan;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec3 wp = vec3(dot(inst0, p), dot(inst1, p), dot(inst2, p));
    v_pos = wp;
    v_nor = vec3(dot(inst0.xyz, normal), dot(inst1.xyz, normal), dot(inst2.xyz, normal));
    v_tan = vec4(dot(inst0.xyz, tangent.xyz), dot(inst1.xyz, tangent.xyz), dot(inst2.xyz, tangent.xyz), tangent.w);
    v_uv = uv0;
    gl_Position = view_proj * vec4(wp, 1.0);
}
@end

@vs vs_skinned
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec3 normal;
layout(location=2) in vec4 tangent;
layout(location=3) in vec2 uv0;
layout(location=4) in vec4 inst0;
layout(location=5) in vec4 inst1;
layout(location=6) in vec4 inst2;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
out vec3 v_pos;
out vec3 v_nor;
out vec4 v_tan;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 r0, r1, r2;
    skin_blend(sys_pal_base.x, joints, weights, r0, r1, r2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec3 n = vec3(dot(r0.xyz, normal), dot(r1.xyz, normal), dot(r2.xyz, normal));
    vec3 t = vec3(dot(r0.xyz, tangent.xyz), dot(r1.xyz, tangent.xyz), dot(r2.xyz, tangent.xyz));
    vec3 wp = vec3(dot(inst0, q), dot(inst1, q), dot(inst2, q));
    v_pos = wp;
    v_nor = vec3(dot(inst0.xyz, n), dot(inst1.xyz, n), dot(inst2.xyz, n));
    v_tan = vec4(dot(inst0.xyz, t), dot(inst1.xyz, t), dot(inst2.xyz, t), tangent.w);
    v_uv = uv0;
    gl_Position = view_proj * vec4(wp, 1.0);
}
@end

@vs vs_skinned8
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec3 normal;
layout(location=2) in vec4 tangent;
layout(location=3) in vec2 uv0;
layout(location=4) in vec4 inst0;
layout(location=5) in vec4 inst1;
layout(location=6) in vec4 inst2;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
layout(location=9) in vec4 joints1;
layout(location=10) in vec4 weights1;
out vec3 v_pos;
out vec3 v_nor;
out vec4 v_tan;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 r0, r1, r2;
    skin_blend8(sys_pal_base.x, joints, weights, joints1, weights1, r0, r1, r2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec3 n = vec3(dot(r0.xyz, normal), dot(r1.xyz, normal), dot(r2.xyz, normal));
    vec3 t = vec3(dot(r0.xyz, tangent.xyz), dot(r1.xyz, tangent.xyz), dot(r2.xyz, tangent.xyz));
    vec3 wp = vec3(dot(inst0, q), dot(inst1, q), dot(inst2, q));
    v_pos = wp;
    v_nor = vec3(dot(inst0.xyz, n), dot(inst1.xyz, n), dot(inst2.xyz, n));
    v_tan = vec4(dot(inst0.xyz, t), dot(inst1.xyz, t), dot(inst2.xyz, t), tangent.w);
    v_uv = uv0;
    gl_Position = view_proj * vec4(wp, 1.0);
}
@end

// The fragment shader is a block so that the program with the roughness limiter is a separate compile of it: the
// program without it holds no trace of it.
@block fs_body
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
    vec4 sun_params;       // depth bias, normal offset in texels, atlas size in texels, debug mode
    mat4 spot_vp[4];
    vec4 spot_params;      // atlas size in texels
    vec4 spot_bias;        // depth bias of each spot shadow slot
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
};
layout(binding=3) uniform fs_material {
    vec4 base_color;       // @color
    vec3 emissive;         // @color
    float emissive_strength;   // @range 0 20
    float metallic;        // @range 0 2
    float roughness;       // @range 0 2
    float normal_scale;    // @range 0 2
    float occlusion;       // @range 0 1
};
layout(binding=4) uniform sys_fs_draw {
    vec4 draw;             // alpha cutoff (<0: opaque), dim (0 none, 1 grey and dark), 1 to take SDFGI light, share drawn in a fade (0: all)
    vec4 draw_b;           // layers of the mesh, 0, 0, 0
};

layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D normal_tex;
layout(binding=2) uniform texture2D orm_tex;
layout(binding=3) uniform texture2D emissive_tex;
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
layout(binding=0) uniform sampler smp;
layout(binding=1) uniform sampler sys_fetch_smp;
layout(binding=2) uniform sampler sys_shadow_smp;
layout(binding=3) uniform sampler sys_env_smp;
layout(binding=4) uniform sampler sys_lut_smp;
layout(binding=5) uniform sampler sys_vf_smp;
layout(binding=6) uniform sampler sys_decal_smp;
@image_sample_type sys_light_tex unfilterable_float
@sampler_type sys_fetch_smp nonfiltering

in vec3 v_pos;
in vec3 v_nor;
in vec4 v_tan;
in vec2 v_uv;
out vec4 frag_color;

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

// Percentage-closer filter over 3 x 3 hardware-filtered taps inside one tile of a 2 x 2 atlas.
float shadow_pcf(texture2D tex, int tile, vec2 uv, float ref, float atlas) {
    float texel = 2.0 / atlas;
    uv = clamp(uv, vec2(2.0 * texel), vec2(1.0 - 2.0 * texel));
    vec2 base = (vec2(float(tile & 1), float(tile >> 1)) + uv) * 0.5;
    float s = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            s += shadow_tap(tex, base + vec2(float(x), float(y)) / atlas, ref);
        }
    }
    return s / 9.0;
}

float pick(vec4 v, int i) {
    return i == 0 ? v.x : (i == 1 ? v.y : (i == 2 ? v.z : v.w));
}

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
    for (int c = 0; c < 4; c++) {
        if (c < count && view_depth < pick(cascade_far, c)) { cascade = c; break; }
    }
    if (cascade >= count) return 1.0;
    float texel = pick(cascade_texel, cascade);
    vec3 p = wpos + n * (texel * sun_params.y * (1.0 - ndl));
    vec4 clip = cascade_vp[cascade] * vec4(p, 1.0);
    vec3 ndc = clip.xyz / clip.w;
    return shadow_pcf(sys_sun_shadow, cascade, to_shadow_uv(ndc), ndc.z - sun_params.x, sun_params.z);
}

float spot_shadow(int slot, vec3 wpos, vec3 n, float ndl) {
    vec4 clip = spot_vp[slot] * vec4(wpos + n * (0.02 * (1.0 - ndl)), 1.0);
    vec3 ndc = clip.xyz / clip.w;
    if (clip.w <= 0.0 || abs(ndc.x) > 1.0 || abs(ndc.y) > 1.0) return 1.0;
    return shadow_pcf(sys_spot_shadow, slot, to_shadow_uv(ndc), ndc.z - pick(spot_bias, slot), spot_params.x);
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

// Position of a direction in the equirect sky images (see `r3d/environment.zig`).
vec2 sky_uv(vec3 d) {
    return vec2(atan(d.x, -d.z) / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}

// Share of the colour that the fog replaces along a ray of length `dist` from a point at height
// `cam_y` going up by `dir_y` per unit: 1 - exp(-optical depth). The density is
// density * exp(-falloff * (height - reference height)), integrated along the ray.
float fog_amount(float cam_y, float dir_y, float dist) {
    float d = max(dist - fog_a.y, 0.0);
    float k = fog_a.w;
    float dens = fog_a.x * exp(clamp(-k * (cam_y - fog_a.z), -20.0, 20.0));
    float x = clamp(k * dir_y * d, -30.0, 30.0);
    float integral = abs(x) < 1e-3 ? d * (1.0 - 0.5 * x) : d * (1.0 - exp(-x)) / x;
    return 1.0 - exp(-dens * integral);
}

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

// SDFGI (see r3d/sdfgi.zig and sdfgi.glsl): the light of the probe image. A probe has an octahedral radiance tile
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

// The 8 x 8 ordered dither of a fade: a threshold in (0, 1) for the pixel at `p` (`distance.zig`).
float fade_threshold(vec2 p) {
    ivec2 i = ivec2(p) & 7;
    int x = i.x ^ i.y;
    int y = i.y;
    int b = ((y & 1) << 5) | ((x & 1) << 4) | ((y & 2) << 2) | ((x & 2) << 1) | ((y & 4) >> 1) | ((x & 4) >> 2);
    return (float(b) + 0.5) / 64.0;
}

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

void main() {
    if (draw.w > 0.0 && draw.w <= fade_threshold(gl_FragCoord.xy)) discard;
    vec4 bc = texture(sampler2D(base_tex, smp), v_uv) * base_color;
    if (draw.x >= 0.0 && bc.a < draw.x) discard;
    vec3 orm = texture(sampler2D(orm_tex, smp), v_uv).rgb;
    float occl = mix(1.0, orm.r, occlusion);
    float ao = 1.0;
    if (ao_params.x > 0.5) ao = texture(sampler2D(sys_ao_tex, sys_lut_smp), gl_FragCoord.xy * viewport.zw).r;
    float rough = clamp(orm.g * roughness, 0.04, 1.0);
    float metal = clamp(orm.b * metallic, 0.0, 1.0);
    vec3 albedo = bc.rgb;

    vec3 N = normalize(v_nor);
    vec3 T = normalize(v_tan.xyz - N * dot(N, v_tan.xyz));
    vec3 B = cross(N, T) * v_tan.w;
    vec3 nt = texture(sampler2D(normal_tex, smp), v_uv).xyz * 2.0 - 1.0;
    nt.xy *= normal_scale;
    N = normalize(mat3(T, B, N) * nt);
    if (!gl_FrontFacing) N = -N;
    // Cluster of this fragment.
    float view_depth = -dot(view_z, vec4(v_pos, 1.0));
    vec2 ndc = vec2(gl_FragCoord.x * viewport.z * 2.0 - 1.0, gl_FragCoord.y * viewport.w * 2.0 - 1.0);
    if (cam_pos.w > 0.5) ndc.y = -ndc.y;
    ivec2 tile = ivec2(clamp(floor((ndc * 0.5 + 0.5) * vec2(float(GX), float(GY))), vec2(0.0), vec2(float(GX - 1), float(GY - 1))));
    int slice = int(clamp(floor(log(max(view_depth, cluster.x) / cluster.x) / cluster.z * float(GZ)), 0.0, float(GZ - 1)));
    int ci = (slice * GY + tile.y) * GX + tile.x;

    // Decals: they change the surface before it is lit. The position's derivatives come from outside the loop and the
    // lookups take explicit gradients, so that the mip level and the filtering are those of the surface, not of the
    // pixel's neighbours in other clusters.
    vec3 decal_em = vec3(0.0);
    if (decal_a.x > 0.5) {
        vec3 dpdx = dFdx(v_pos);
        vec3 dpdy = dFdy(v_pos);
        vec3 ng = normalize(v_nor);
        if (!gl_FrontFacing) ng = -ng;
        int layers = int(draw_b.x + 0.5);
        int dcount = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(MAX_PER, NC + ci), 0).r);
        for (int i = 0; i < dcount; i++) {
            int di = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(i, NC + ci), 0).r);
            vec4 t5 = fetch_decal(di, 5);
            if ((layers & int(t5.w + 0.5)) == 0) continue;
            vec4 r0 = fetch_decal(di, 0);
            vec4 r1 = fetch_decal(di, 1);
            vec4 r2 = fetch_decal(di, 2);
            vec3 q = vec3(dot(r0.xyz, v_pos) + r0.w, dot(r1.xyz, v_pos) + r1.w, dot(r2.xyz, v_pos) + r2.w);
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
                albedo = mix(albedo, srgb_to_linear(tx.rgb) * md.rgb, a * t5.y);
            }
            if (t3.y > -0.5) {
                vec3 tn = decal_tex(t3.y, q.xz, gx, gy).xyz;
                vec2 nxy = tn.xy * vec2(2.0, -2.0) - vec2(1.0, -1.0);
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                vec3 dn = normalize(r0.xyz) * nxy.x + normalize(r1.xyz) * nz + normalize(r2.xyz) * nxy.y;
                N = normalize(mix(N, dn, a));
            }
            if (t3.z > -0.5) {
                vec3 o = decal_tex(t3.z, q.xz, gx, gy).xyz;
                occl = mix(occl, o.r, a);
                rough = max(mix(rough, o.g, a), 0.04);
                metal = mix(metal, o.b, a);
            }
            if (t3.w > -0.5) decal_em += srgb_to_linear(decal_tex(t3.w, q.xz, gx, gy).rgb) * (t5.x * fade);
        }
    }
#ifdef ROUGHNESS_LIMITER
    {
        // Specular antialiasing: the more the normal changes across a pixel, the wider the highlight the pixel must
        // show. Adds the variance of the normal to the squared roughness (Tokuyoshi and Kaplanyan 2019).
        vec3 dndx = dFdx(N);
        vec3 dndy = dFdy(N);
        float variance = rough_limit.y * (dot(dndx, dndx) + dot(dndy, dndy));
        float widen = min(2.0 * variance, rough_limit.z);
        rough = sqrt(min(1.0, rough * rough + widen));
    }
#endif
    vec3 V = normalize(cam_pos.xyz - v_pos);
    float nv = max(dot(N, V), 1e-4);
    vec3 f0 = mix(vec3(0.04), albedo, metal);

    vec3 color = vec3(0.0);
    int cascade = 0;
    float sun_sh = 1.0;
    if (sun_dir.w > 0.5) {
        vec3 L = sun_dir.xyz;
        float ndl = clamp(dot(N, L), 0.0, 1.0);
        float sh = ndl > 0.0 ? sun_shadow(v_pos, normalize(v_nor), ndl, view_depth, cascade) : 1.0;
        sun_sh = sh;
        color += brdf(N, V, L, albedo, metal, rough, f0, nv) * sun_color.rgb * sh;
    }

    int count = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(MAX_PER, ci), 0).r);
    for (int i = 0; i < count; i++) {
        int li = int(texelFetch(usampler2D(sys_cl_tex, sys_fetch_smp), ivec2(i, ci), 0).r);
        vec4 t0 = fetch_light(li, 0);
        vec4 t1 = fetch_light(li, 1);
        vec3 to_l = t0.xyz - v_pos;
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
            if (t3.y > -0.5 && slot < 4) radiance *= spot_shadow(slot, v_pos, normalize(v_nor), clamp(ndl, 0.0, 1.0));
        } else {
            vec4 t3 = fetch_light(li, 3);
            int slot = int(t3.y + 0.5);
            if (t3.y > -0.5 && slot < 4) radiance *= point_shadow(slot, t0, t3.z, v_pos, normalize(v_nor), clamp(ndl, 0.0, 1.0));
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
        gi_eval(v_pos, N, rv, rough > gi_b.z, gi_irr, gi_rad, gi_cover, gi_first);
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
            if (env_mode.y > 0.0) {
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
        if (gi_on) diffuse *= 1.0 - gi_cover;
        vec2 ab = textureLod(sampler2D(sys_brdf_tex, sys_lut_smp), vec2(nv, rough), 0.0).rg;
        vec3 spec_w = f0 * ab.x + ab.y;
        vec3 spec = vec3(0.0);
        if (env_mode.y > 0.0) {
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

    vec3 em = texture(sampler2D(emissive_tex, smp), v_uv).rgb * emissive * emissive_strength;
    color += em + decal_em;

    if (vf_a.x > 0.5) {
        vec4 vf = vf_lookup(ndc * 0.5 + 0.5, view_depth);
        color = color * vf.a + vf.rgb;
    } else if (fog_a.x > 0.0) {
        vec3 to_p = v_pos - cam_pos.xyz;
        float dist = length(to_p);
        vec3 dir = to_p / max(dist, 1e-4);
        color = mix(color, fog_colour(dir), fog_amount(cam_pos.y, dir.y, dist));
    }

    int dbg = int(sun_params.w + 0.5);
    if (dbg == 1) {
        vec3 tints[5] = vec3[5](vec3(1.0, 0.2, 0.2), vec3(0.2, 1.0, 0.2), vec3(0.2, 0.4, 1.0), vec3(1.0, 1.0, 0.2), vec3(0.5));
        color = mix(color, tints[clamp(cascade, 0, 4)], 0.5);
    } else if (dbg == 2) {
        float h = float(count) / 12.0;
        color = mix(vec3(0.0, 0.0, 0.3), vec3(1.0, 0.2, 0.0), clamp(h, 0.0, 1.0)) * (0.3 + 0.7 * ndc.x * ndc.x * 0.0 + 0.7);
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
        color = gi_on ? gi_irr + (1.0 - gi_cover) * sh_ambient(N) : vec3(0.0);
    } else if (dbg == 8) {
        vec3 tints[8] = vec3[8](vec3(1.0, 0.2, 0.2), vec3(0.2, 1.0, 0.2), vec3(0.2, 0.4, 1.0), vec3(1.0, 1.0, 0.2), vec3(1.0, 0.2, 1.0), vec3(0.2, 1.0, 1.0), vec3(1.0, 0.6, 0.2), vec3(0.8));
        color = mix(color, gi_first >= 0 ? tints[min(gi_first, 7)] : vec3(0.1), 0.5);
    } else if (dbg == 4) {
        int c = clamp(cascade, 0, 3);
        vec4 clip = cascade_vp[c] * vec4(v_pos, 1.0);
        vec3 n3 = clip.xyz / clip.w;
        vec2 uv = to_shadow_uv(n3);
        float a = shadow_pcf(sys_sun_shadow, c, uv, n3.z - 0.2, sun_params.z);
        float b = shadow_pcf(sys_sun_shadow, c, uv, n3.z, sun_params.z);
        float d = shadow_pcf(sys_sun_shadow, c, uv, n3.z + 0.2, sun_params.z);
        color = vec3(a, b, d);
        if (n3.z > 1.0 || n3.z < 0.0) color = vec3(1.0, 0.0, 1.0);
    }
    // A context model of an editor view: less colour, less light.
    float dim = draw.y;
    if (dim > 0.0) {
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        color = mix(color, vec3(luma), dim) * (1.0 - 0.6 * dim);
    }
    frag_color = vec4(color, bc.a);
}
@end

@fs fs
@include_block fs_body
@end

@fs fs_limiter
#define ROUGHNESS_LIMITER 1
@include_block fs_body
@end

@program pbr vs_static fs
@program pbr_skinned vs_skinned fs
@program pbr_limiter vs_static fs_limiter
@program pbr_skinned_limiter vs_skinned fs_limiter
@program pbr_skinned8 vs_skinned8 fs
@program pbr_skinned8_limiter vs_skinned8 fs_limiter
