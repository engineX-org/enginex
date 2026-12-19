// glTF metal-roughness shading, clustered forward. One sun with cascaded shadow maps, point and
// spot lights from the cluster lists, spot shadows from an atlas. Output is linear HDR.
//
// Members and resources named sys_* are filled by the engine every frame; the others are
// material parameters (`fs_material`, multiplied into what the glTF file gives) and the material's
// textures (base_tex is sRGB, the others are linear: normal_tex in OpenGL convention, orm_tex has
// occlusion in R, roughness in G, metalness in B).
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
layout(binding=1) uniform sys_vs_skin { vec4 bones[192]; };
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
    vec4 r0 = vec4(0.0), r1 = vec4(0.0), r2 = vec4(0.0);
    for (int k = 0; k < 4; k++) {
        int j = int(joints[k] * 255.0 + 0.5) * 3;
        float w = weights[k];
        r0 += w * bones[j];
        r1 += w * bones[j + 1];
        r2 += w * bones[j + 2];
    }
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

@fs fs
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
    vec4 draw;             // alpha cutoff (<0: opaque), dim (0 none, 1 grey and dark), 0, 0
};

layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D normal_tex;
layout(binding=2) uniform texture2D orm_tex;
layout(binding=3) uniform texture2D emissive_tex;
layout(binding=4) uniform texture2D sys_light_tex;
layout(binding=5) uniform utexture2D sys_cl_count;
layout(binding=6) uniform utexture2D sys_cl_list;
layout(binding=7) uniform texture2D sys_sun_shadow;
layout(binding=8) uniform texture2D sys_spot_shadow;
layout(binding=9) uniform texture2D sys_point_shadow;
layout(binding=10) uniform texture2D sys_env_tex;
layout(binding=11) uniform texture2D sys_brdf_tex;
layout(binding=12) uniform texture2D sys_ao_tex;
layout(binding=13) uniform texture2D sys_vf_tex;
layout(binding=14) uniform texture2D sys_ssil_tex;
layout(binding=0) uniform sampler smp;
layout(binding=1) uniform sampler sys_fetch_smp;
layout(binding=2) uniform sampler sys_shadow_smp;
layout(binding=3) uniform sampler sys_env_smp;
layout(binding=4) uniform sampler sys_lut_smp;
layout(binding=5) uniform sampler sys_vf_smp;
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

void main() {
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
    vec3 V = normalize(cam_pos.xyz - v_pos);
    float nv = max(dot(N, V), 1e-4);
    vec3 f0 = mix(vec3(0.04), albedo, metal);
    float view_depth = -dot(view_z, vec4(v_pos, 1.0));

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

    // Cluster of this fragment.
    vec2 ndc = vec2(gl_FragCoord.x * viewport.z * 2.0 - 1.0, gl_FragCoord.y * viewport.w * 2.0 - 1.0);
    if (cam_pos.w > 0.5) ndc.y = -ndc.y;
    ivec2 tile = ivec2(clamp(floor((ndc * 0.5 + 0.5) * vec2(float(GX), float(GY))), vec2(0.0), vec2(float(GX - 1), float(GY - 1))));
    int slice = int(clamp(floor(log(max(view_depth, cluster.x) / cluster.x) / cluster.z * float(GZ)), 0.0, float(GZ - 1)));
    int ci = (slice * GY + tile.y) * GX + tile.x;
    int count = int(texelFetch(usampler2D(sys_cl_count, sys_fetch_smp), ivec2(ci, 0), 0).r);
    for (int i = 0; i < count; i++) {
        int li = int(texelFetch(usampler2D(sys_cl_list, sys_fetch_smp), ivec2(i, ci), 0).r);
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

    if (ssil_params.x > 0.5) {
        // With the indirect light of the ssil stage: the ambient light as below, its diffuse part occluded by how
        // open the hemisphere is (an ambient occlusion map already occludes, so the smaller of the two counts),
        // plus the light that nearby surfaces bounce to the pixel.
        vec4 sv = texture(sampler2D(sys_ssil_tex, sys_lut_smp), gl_FragCoord.xy * viewport.zw);
        float open_amb = ao_params.x > 0.5 ? min(ao, sv.a) : sv.a;
        vec3 amb_diffuse;
        vec3 amb_spec;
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
            amb_diffuse = diffuse * albedo * (1.0 - metal) * (1.0 - spec_w);
            amb_spec = vec3(0.0);
            if (env_mode.y > 0.0) {
                vec3 pre = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb;
                amb_spec = pre * spec_w * env_mode.y;
            }
        }
        color += (amb_diffuse * open_amb + amb_spec * ao + sv.rgb * ssil_params.y * albedo * (1.0 - metal)) * occl;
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
        vec2 ab = textureLod(sampler2D(sys_brdf_tex, sys_lut_smp), vec2(nv, rough), 0.0).rg;
        vec3 spec_w = f0 * ab.x + ab.y;
        vec3 spec = vec3(0.0);
        if (env_mode.y > 0.0) {
            vec3 pre = textureLod(sampler2D(sys_env_tex, sys_env_smp), sky_uv(reflect(-V, N)), rough * env_mode.z).rgb;
            spec = pre * spec_w * env_mode.y;
        }
        color += (diffuse * albedo * (1.0 - metal) * (1.0 - spec_w) + spec) * occl * ao;
    }

    vec3 em = texture(sampler2D(emissive_tex, smp), v_uv).rgb * emissive * emissive_strength;
    color += em;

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

@program pbr vs_static fs
@program pbr_skinned vs_skinned fs
