// The output of a mesh program of the `ssr` stage's mesh pass (see ssr.glsl), for `ssr.glsl` and `terrain.glsl`.
// The fragment stage declares the vertex outputs of `enginex/mesh.glsl` before it takes the block, and calls
// `ssr_g_write` with what its surface is.
@block ssr_gbuf
layout(binding=2) uniform ssr_g_frame {
    vec4 cam_pos;          // xyz eye, w = 1 when render targets have their origin top left
    vec4 viewport;         // width, height, 1 / width, 1 / height of the target
    vec4 view_z;           // row 2 of the view matrix: view depth = -dot(view_z, vec4(pos, 1))
    vec4 fog_a;            // as in pbr.glsl
    vec4 ao_params;        // 1 when an ambient occlusion map is bound
    vec4 vf_a;             // volumetric fog, as in pbr.glsl
    vec4 vf_c;
};
layout(binding=3) uniform texture2D g_brdf_tex;
layout(binding=4) uniform texture2D g_ao_tex;
layout(binding=5) uniform texture2D g_vf_tex;
layout(binding=1) uniform sampler g_lut_smp;
layout(binding=2) uniform sampler g_vf_smp;

layout(location=0) out vec4 out_nr;
layout(location=1) out vec4 out_w;

vec2 oct_encode(vec3 n) {
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    vec2 e = n.xy;
    if (n.z < 0.0) e = (1.0 - abs(e.yx)) * vec2(e.x >= 0.0 ? 1.0 : -1.0, e.y >= 0.0 ? 1.0 : -1.0);
    return e;
}

@include_block fog

vec4 vf_tap(float z, vec2 px) {
    vec2 tile = vec2(mod(z, vf_c.z), floor(z / vf_c.z));
    return textureLod(sampler2D(g_vf_tex, g_vf_smp), (tile * vf_c.xy + px) / (vf_c.xy * vf_c.zw), 0.0);
}

vec4 vf_volume(vec3 uvw) {
    float zf = clamp(uvw.z * vf_a.w - 0.5, 0.0, vf_a.w - 1.0);
    float z0 = floor(zf);
    float z1 = min(z0 + 1.0, vf_a.w - 1.0);
    vec2 px = clamp(uvw.xy * vf_c.xy, vec2(0.5), vf_c.xy - 0.5);
    return mix(vf_tap(z0, px), vf_tap(z1, px), zf - z0);
}

float vf_transmittance(vec2 uv, float depth) {
    float t = pow(clamp(depth / vf_a.y, 0.0, 1.0), vf_a.z);
    float half_cell = 0.5 / vf_a.w;
    float v = vf_volume(vec3(uv, max(t, half_cell))).a;
    return mix(1.0, v, clamp(t / half_cell, 0.0, 1.0));
}

// Writes the pixel of a surface at world position `pos` with the world normal `n`, roughness `rough`, reflectance
// `f0` at normal incidence and occlusion `occl`.
void ssr_g_write(vec3 pos, vec3 n, float rough, vec3 f0, float occl) {
    float ao = 1.0;
    if (ao_params.x > 0.5) ao = texture(sampler2D(g_ao_tex, g_lut_smp), gl_FragCoord.xy * viewport.zw).r;
    vec3 V = normalize(cam_pos.xyz - pos);
    float nv = max(dot(n, V), 1e-4);
    vec2 ab = textureLod(sampler2D(g_brdf_tex, g_lut_smp), vec2(nv, rough), 0.0).rg;
    vec3 w = (f0 * ab.x + ab.y) * occl * ao;

    float view_depth = -dot(view_z, vec4(pos, 1.0));
    if (vf_a.x > 0.5) {
        vec2 ndc = vec2(gl_FragCoord.x * viewport.z * 2.0 - 1.0, gl_FragCoord.y * viewport.w * 2.0 - 1.0);
        if (cam_pos.w > 0.5) ndc.y = -ndc.y;
        w *= vf_transmittance(ndc * 0.5 + 0.5, view_depth);
    } else if (fog_a.x > 0.0) {
        vec3 to_p = pos - cam_pos.xyz;
        float dist = length(to_p);
        w *= 1.0 - fog_amount(cam_pos.y, to_p.y / max(dist, 1e-4), dist);
    }
    out_nr = vec4(oct_encode(n), rough, 1.0);
    out_w = vec4(w, 1.0);
}
@end
