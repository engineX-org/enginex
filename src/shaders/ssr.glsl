// Screen space reflections (see `render3d/ssr.zig`), in five programs.
//
// ssr_gbuf_*  The opaque meshes again, into two images: the world normal (octahedral) and roughness, and
//             the weight of the environment's specular light in the pixel (what `pbr.glsl` multiplies the
//             prefiltered sky with: split-sum scale, occlusion, ambient occlusion map and fog). A single
//             sample, whatever the scene's multisampling.
// ssr_down    One level of the blurred copies of the lit scene.
// ssr_trace   Marches the reflection ray of each glossy pixel through the depth and gives the colour it
//             finds, blurred by roughness and by how far the ray went, times how sure the hit is.
// ssr_comp    The scene with the reflection in place of the environment's specular light where a ray hit:
//             `scene + weight * (reflection - confidence * prefiltered sky)`.
// ssr_copy    The scene as it is.

@include enginex/fog.glsl
@include enginex/fade.glsl
@include enginex/uv.glsl

@vs vs_g_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
layout(location=0) in vec3 pos;
layout(location=1) in vec3 normal;
layout(location=2) in vec4 tangent;
layout(location=3) in vec2 uv0;
layout(location=4) in vec4 inst0;
layout(location=5) in vec4 inst1;
layout(location=6) in vec4 inst2;
layout(location=7) in vec2 uv1;
layout(location=8) in vec4 color;
out vec3 v_pos;
out vec3 v_nor;
out vec4 v_tan;
out vec2 v_uv;
out vec2 v_uv1;
out vec4 v_color;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec3 wp = vec3(dot(inst0, p), dot(inst1, p), dot(inst2, p));
    v_pos = wp;
    v_nor = vec3(dot(inst0.xyz, normal), dot(inst1.xyz, normal), dot(inst2.xyz, normal));
    v_tan = vec4(dot(inst0.xyz, tangent.xyz), dot(inst1.xyz, tangent.xyz), dot(inst2.xyz, tangent.xyz), tangent.w);
    v_uv = uv0;
    v_uv1 = uv1;
    v_color = color;
    gl_Position = view_proj * vec4(wp, 1.0);
}
@end

@fs fs_g
layout(binding=2) uniform ssr_g_frame {
    vec4 cam_pos;          // xyz eye, w = 1 when render targets have their origin top left
    vec4 viewport;         // width, height, 1 / width, 1 / height of the target
    vec4 view_z;           // row 2 of the view matrix: view depth = -dot(view_z, vec4(pos, 1))
    vec4 fog_a;            // as in pbr.glsl
    vec4 ao_params;        // 1 when an ambient occlusion map is bound
    vec4 vf_a;             // volumetric fog, as in pbr.glsl
    vec4 vf_c;
};
// The block of `pbr.glsl`: the materials of the meshes fill it.
layout(binding=3) uniform fs_material {
    vec4 base_color;       // @color
    vec3 emissive;         // @color
    float emissive_strength;   // @range 0 20
    float metallic;        // @range 0 2
    float roughness;       // @range 0 2
    float normal_scale;    // @range 0 2
    float occlusion;       // @range 0 1
    float detail_scale;    // @range 0 256
    float detail_uv;       // @range 0 1
    vec2 detail_fade;
};
layout(binding=4) uniform ssr_g_draw {
    vec4 draw;             // alpha cutoff (<0: opaque), 0, 0, share drawn in a fade (0: all)
    vec4 uv_map[8];        // as in enginex/mesh.glsl's sys_fs_draw
};
layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D normal_tex;
layout(binding=2) uniform texture2D orm_tex;
layout(binding=3) uniform texture2D g_brdf_tex;
layout(binding=4) uniform texture2D g_ao_tex;
layout(binding=5) uniform texture2D g_vf_tex;
layout(binding=0) uniform sampler smp;
layout(binding=3) uniform sampler normal_smp;
layout(binding=4) uniform sampler orm_smp;
layout(binding=1) uniform sampler g_lut_smp;
layout(binding=2) uniform sampler g_vf_smp;

in vec3 v_pos;
in vec3 v_nor;
in vec4 v_tan;
in vec2 v_uv;
in vec2 v_uv1;
in vec4 v_color;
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

@include_block enginex_dither
@include_block enginex_uv

void main() {
    if (draw.w > 0.0 && draw.w <= fade_threshold(gl_FragCoord.xy)) discard;
    vec4 bc = texture(sampler2D(base_tex, smp), enginex_map_uv(uv_map[0], uv_map[1], v_uv, v_uv1)) * base_color * v_color;
    if (draw.x >= 0.0 && bc.a < draw.x) discard;
    vec3 orm = texture(sampler2D(orm_tex, orm_smp), enginex_map_uv(uv_map[4], uv_map[5], v_uv, v_uv1)).rgb;
    float occl = mix(1.0, orm.r, occlusion);
    float ao = 1.0;
    if (ao_params.x > 0.5) ao = texture(sampler2D(g_ao_tex, g_lut_smp), gl_FragCoord.xy * viewport.zw).r;
    float rough = clamp(orm.g * roughness, 0.04, 1.0);
    float metal = clamp(orm.b * metallic, 0.0, 1.0);

    vec3 N = normalize(v_nor);
    vec3 T = normalize(v_tan.xyz - N * dot(N, v_tan.xyz));
    vec3 B = cross(N, T) * v_tan.w;
    vec3 nt = texture(sampler2D(normal_tex, normal_smp), enginex_map_uv(uv_map[2], uv_map[3], v_uv, v_uv1)).xyz * 2.0 - 1.0;
    nt.xy *= normal_scale;
    N = normalize(mat3(T, B, N) * nt);
    if (!gl_FrontFacing) N = -N;
    vec3 V = normalize(cam_pos.xyz - v_pos);
    float nv = max(dot(N, V), 1e-4);
    vec3 f0 = mix(vec3(0.04), bc.rgb, metal);
    vec2 ab = textureLod(sampler2D(g_brdf_tex, g_lut_smp), vec2(nv, rough), 0.0).rg;
    vec3 w = (f0 * ab.x + ab.y) * occl * ao;

    float view_depth = -dot(view_z, vec4(v_pos, 1.0));
    if (vf_a.x > 0.5) {
        vec2 ndc = vec2(gl_FragCoord.x * viewport.z * 2.0 - 1.0, gl_FragCoord.y * viewport.w * 2.0 - 1.0);
        if (cam_pos.w > 0.5) ndc.y = -ndc.y;
        w *= vf_transmittance(ndc * 0.5 + 0.5, view_depth);
    } else if (fog_a.x > 0.0) {
        vec3 to_p = v_pos - cam_pos.xyz;
        float dist = length(to_p);
        w *= 1.0 - fog_amount(cam_pos.y, to_p.y / max(dist, 1e-4), dist);
    }
    out_nr = vec4(oct_encode(N), rough, 1.0);
    out_w = vec4(w, 1.0);
}
@end

@program ssr_gbuf_static vs_g_static fs_g

// ----------------------------------------------------------------------------- fullscreen passes

@vs vs_fs
layout(binding=0) uniform vs_params { float flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@fs fs_down
layout(binding=1) uniform ssr_down_params {
    vec4 texel;            // 1 / width, 1 / height of the source
};
layout(binding=0) uniform texture2D dn_src;
layout(binding=0) uniform sampler dn_smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec2 d = texel.xy;
    vec3 c = texture(sampler2D(dn_src, dn_smp), uv + vec2(-d.x, -d.y)).rgb
           + texture(sampler2D(dn_src, dn_smp), uv + vec2(d.x, -d.y)).rgb
           + texture(sampler2D(dn_src, dn_smp), uv + vec2(-d.x, d.y)).rgb
           + texture(sampler2D(dn_src, dn_smp), uv + vec2(d.x, d.y)).rgb;
    frag_color = vec4(c * 0.25, 1.0);
}
@end

@program ssr_down vs_fs fs_down

@fs fs_copy
layout(binding=0) uniform texture2D cp_src;
layout(binding=0) uniform sampler cp_smp;
@image_sample_type cp_src unfilterable_float
@sampler_type cp_smp nonfiltering
in vec2 uv;
out vec4 frag_color;
void main() {
    frag_color = texelFetch(sampler2D(cp_src, cp_smp), ivec2(gl_FragCoord.xy), 0);
}
@end

@program ssr_copy vs_fs fs_copy

@fs fs_trace
layout(binding=1) uniform ssr_trace_params {
    vec4 proj;             // P00, P11, P20, P21 of the projection the scene was drawn with (jitter included)
    vec4 cam;              // near, far, 1 when targets have their origin bottom left, noise phase
    vec4 rot0;            // rows of the rotation of the view matrix
    vec4 rot1;
    vec4 rot2;
    vec4 size;             // width, height, 1 / width, 1 / height of the scene
    vec4 p0;               // steps, depth tolerance, fade in, fade out
    vec4 p1;               // roughness cutoff, 0, 0, 0
};
layout(binding=0) uniform texture2D tr_nr;
layout(binding=1) uniform texture2D tr_w;
layout(binding=2) uniform texture2D tr_depth;
layout(binding=3) uniform texture2D tr_c0;
layout(binding=4) uniform texture2D tr_c1;
layout(binding=5) uniform texture2D tr_c2;
layout(binding=6) uniform texture2D tr_c3;
layout(binding=7) uniform texture2D tr_c4;
layout(binding=0) uniform sampler tr_fetch;
layout(binding=1) uniform sampler tr_lin;
@image_sample_type tr_nr unfilterable_float
@image_sample_type tr_w unfilterable_float
@image_sample_type tr_depth unfilterable_float
@sampler_type tr_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

vec3 oct_decode(vec2 e) {
    vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) n.xy = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return normalize(n);
}

float lin_depth(float d) {
    return cam.x * cam.y / (cam.y - d * (cam.y - cam.x));
}

// The y of the view's clip space is up; texture rows run the other way unless the origin is bottom left.
vec2 ndc_of_uv(vec2 q) {
    return vec2(q.x * 2.0 - 1.0, cam.z > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0);
}

vec2 uv_of_ndc(vec2 n) {
    return vec2(n.x * 0.5 + 0.5, cam.z > 0.5 ? n.y * 0.5 + 0.5 : 0.5 - n.y * 0.5);
}

vec3 view_pos(vec2 ndc, float t) {
    return vec3((ndc.x + proj.z) * t / proj.x, (ndc.y + proj.w) * t / proj.y, -t);
}

vec2 ndc_of_view(vec3 p) {
    float t = -p.z;
    return vec2((proj.x * p.x - proj.z * t) / t, (proj.y * p.y - proj.w * t) / t);
}

float scene_t(ivec2 ip) {
    return lin_depth(texelFetch(sampler2D(tr_depth, tr_fetch), ip, 0).r);
}

float noise(vec2 p) {
    return fract(52.9829189 * fract(dot(p + 5.588238 * cam.w, vec2(0.06711056, 0.00583715))));
}

vec3 tap(int i, vec2 q) {
    if (i == 0) return textureLod(sampler2D(tr_c0, tr_lin), q, 0.0).rgb;
    if (i == 1) return textureLod(sampler2D(tr_c1, tr_lin), q, 0.0).rgb;
    if (i == 2) return textureLod(sampler2D(tr_c2, tr_lin), q, 0.0).rgb;
    if (i == 3) return textureLod(sampler2D(tr_c3, tr_lin), q, 0.0).rgb;
    return textureLod(sampler2D(tr_c4, tr_lin), q, 0.0).rgb;
}

vec3 scene_color(vec2 q, float lod) {
    float l = clamp(lod, 0.0, 4.0);
    int i = int(floor(l));
    float f = l - float(i);
    vec3 a = tap(i, q);
    return f > 0.001 ? mix(a, tap(min(i + 1, 4), q), f) : a;
}

void main() {
    frag_color = vec4(0.0);
    ivec2 fp = ivec2(uv * size.xy);
    vec4 nr = texelFetch(sampler2D(tr_nr, tr_fetch), fp, 0);
    vec3 wgt = texelFetch(sampler2D(tr_w, tr_fetch), fp, 0).rgb;
    float rough = nr.b;
    float cutoff = p1.x;
    if (nr.a < 0.5 || rough >= cutoff || max(wgt.r, max(wgt.g, wgt.b)) <= 0.0) return;
    float d0 = texelFetch(sampler2D(tr_depth, tr_fetch), fp, 0).r;
    if (d0 >= 1.0) return;

    vec3 N = oct_decode(nr.xy);
    vec3 Nv = vec3(dot(rot0.xyz, N), dot(rot1.xyz, N), dot(rot2.xyz, N));
    float t0 = lin_depth(d0);
    vec2 ndc0 = ndc_of_uv((vec2(fp) + 0.5) * size.zw);
    vec3 P0 = view_pos(ndc0, t0);
    vec3 R = reflect(normalize(P0), Nv);

    // Rays that go back towards the camera can only hit what lies between, which the pixel does not show.
    float facing = 1.0 - smoothstep(0.0, 0.2, R.z);
    if (facing <= 0.0) return;

    float len = cam.y;
    if (R.z > 0.0) len = min(len, (-cam.x - P0.z) / R.z);
    if (len <= 0.0) return;
    vec3 P1 = P0 + R * len;
    float k0 = 1.0 / t0;
    float k1 = 1.0 / -P1.z;
    vec2 S0 = uv_of_ndc(ndc0) * size.xy;
    vec2 S1 = uv_of_ndc(ndc_of_view(P1)) * size.xy;
    vec2 dS = S1 - S0;
    float span = length(dS);
    if (span < 1.0) return;

    // Where the segment leaves the picture.
    float smax = 1.0;
    if (dS.x > 0.0) smax = min(smax, (size.x - S0.x) / dS.x);
    else if (dS.x < 0.0) smax = min(smax, -S0.x / dS.x);
    if (dS.y > 0.0) smax = min(smax, (size.y - S0.y) / dS.y);
    else if (dS.y < 0.0) smax = min(smax, -S0.y / dS.y);
    float px = 1.0 / span;
    if (smax <= 2.0 * px) return;
    float steps = max(floor(min(p0.x, (smax - px) * span)), 1.0);
    float ds = (smax - px) / steps;
    float jitter = noise(vec2(fp));

    float tol = p0.y;
    vec3 Q0 = P0 * k0;
    vec3 Q1 = P1 * k1;
    float s_prev = 0.0;
    float f_prev = -1.0;
    bool have_prev = false;
    float s_hit = -1.0;
    for (float i = 0.0; i < steps; i += 1.0) {
        float s = px + (i + jitter) * ds;
        if (s > smax) break;
        vec2 S = S0 + dS * s;
        ivec2 ipx = ivec2(S);
        float k = mix(k0, k1, s);
        float f = 1.0 / k - scene_t(ipx);
        if (have_prev && f_prev < 0.0 && f >= 0.0) {
            float lo = s_prev;
            float hi = s;
            for (int b = 0; b < 6; b++) {
                float mid = 0.5 * (lo + hi);
                float fm = 1.0 / mix(k0, k1, mid) - scene_t(ivec2(S0 + dS * mid));
                if (fm < 0.0) lo = mid; else hi = mid;
            }
            float fh = 1.0 / mix(k0, k1, hi) - scene_t(ivec2(S0 + dS * hi));
            if (fh < tol) {
                s_hit = hi;
                break;
            }
        }
        f_prev = f;
        s_prev = s;
        have_prev = true;
    }
    if (s_hit < 0.0) return;

    vec2 hit_px = S0 + dS * s_hit;
    vec2 huv = hit_px * size.zw;
    vec3 Ph = mix(Q0, Q1, s_hit) / mix(k0, k1, s_hit);
    float dist = length(Ph - P0);

    float fade = facing;
    fade *= 1.0 - smoothstep(0.7 * cutoff, cutoff, rough);
    vec2 e = min(huv, 1.0 - huv);
    fade *= smoothstep(0.0, 0.08, min(e.x, e.y));
    if (p0.z > 0.0) fade *= smoothstep(0.0, p0.z, dist);
    if (p0.w > 0.0) {
        vec3 Pe = mix(Q0, Q1, smax) / mix(k0, k1, smax);
        fade *= 1.0 - pow(clamp(dist / max(length(Pe - P0), 1e-3), 0.0, 1.0), p0.w);
    }
    if (fade <= 0.0) return;

    // The cone of the glossy lobe, in pixels at the hit: its angle grows with the square of roughness.
    float th = -Ph.z;
    float r_px = dist * rough * rough * 0.5 * proj.y * size.y / max(th, 1e-3);
    float lod = log2(1.0 + 2.0 * r_px);
    vec3 col = scene_color(huv, lod);
    col = min(col, vec3(64.0));
    frag_color = vec4(col * fade, fade);
}
@end

@program ssr_trace vs_fs fs_trace

@fs fs_resolve
layout(binding=1) uniform ssr_resolve_params {
    vec4 proj;             // P00, P11, P20, P21 of the projection of the scene
    vec4 cam;              // near, far, 1 when targets have their origin bottom left, 0
    vec4 rot0;             // rows of the rotation of the view matrix
    vec4 rot1;
    vec4 rot2;
    vec4 size;             // width, height, 1 / width, 1 / height of the scene
    vec4 dir;              // 1, 0 for the horizontal pass and 0, 1 for the vertical one, 0, 0
    vec4 k;                // roughness cutoff, filter radius in pixels at roughness 0, and added per unit of roughness squared (at most 16), 0
};
layout(binding=0) uniform texture2D rs_trace;
layout(binding=1) uniform texture2D rs_nr;
layout(binding=2) uniform texture2D rs_depth;
layout(binding=0) uniform sampler rs_fetch;
layout(binding=1) uniform sampler rs_lin;
@image_sample_type rs_nr unfilterable_float
@image_sample_type rs_depth unfilterable_float
@sampler_type rs_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

vec3 oct_decode(vec2 e) {
    vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) n.xy = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return normalize(n);
}

// View space position of the pixel `ip`, whose raw depth is `d`.
vec3 pixel_pos(ivec2 ip, float d) {
    float t = cam.x * cam.y / (cam.y - d * (cam.y - cam.x));
    vec2 q = (vec2(ip) + 0.5) * size.zw;
    vec2 ndc = vec2(q.x * 2.0 - 1.0, cam.z > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0);
    return vec3((ndc.x + proj.z) * t / proj.x, (ndc.y + proj.w) * t / proj.y, -t);
}

// The reflection of a pixel averaged with its neighbours on the same surface along one axis (two passes make the
// filter), over a radius that grows with roughness: the hit-or-miss decision of the march follows the depth buffer's pixel grid, and this turns the
// steps along a silhouette into a smooth fade. A neighbour counts as much as the distance of its position from
// this pixel's tangent plane and the angle between the normals allow, so the edge of the surface stays.
void main() {
    frag_color = vec4(0.0);
    ivec2 fp = ivec2(uv * size.xy);
    vec4 nr = texelFetch(sampler2D(rs_nr, rs_fetch), fp, 0);
    float d0 = texelFetch(sampler2D(rs_depth, rs_fetch), fp, 0).r;
    if (nr.a < 0.5 || nr.b >= k.x || d0 >= 1.0) return;
    vec3 N = oct_decode(nr.xy);
    vec3 Nv = vec3(dot(rot0.xyz, N), dot(rot1.xyz, N), dot(rot2.xyz, N));
    vec3 P = pixel_pos(fp, d0);
    float tol = 0.02 * -P.z + 0.01;
    float radius = min(k.y + k.z * nr.b * nr.b, 16.0);
    float step_px = radius / 3.0;
    vec4 sum = vec4(0.0);
    float wsum = 0.0;
    for (int i = -3; i <= 3; i++) {
        ivec2 tp = fp + ivec2(floor(dir.xy * (float(i) * step_px) + 0.5));
        if (any(lessThan(tp, ivec2(0))) || any(greaterThanEqual(tp, ivec2(size.xy)))) continue;
        vec4 tn = texelFetch(sampler2D(rs_nr, rs_fetch), tp, 0);
        float td = texelFetch(sampler2D(rs_depth, rs_fetch), tp, 0).r;
        if (tn.a < 0.5 || tn.b >= k.x || td >= 1.0) continue;
        float w = exp(-0.2 * float(i * i));
        w *= 1.0 - smoothstep(0.02, 0.12, length(tn.xy - nr.xy));
        if (w <= 0.0) continue;
        w *= exp(-abs(dot(pixel_pos(tp, td) - P, Nv)) / tol);
        vec4 h = textureLod(sampler2D(rs_trace, rs_lin), (vec2(tp) + 0.5) * size.zw, 0.0);
        sum += w * h;
        wsum += w;
    }
    frag_color = sum / max(wsum, 1e-4);
}
@end

@program ssr_resolve vs_fs fs_resolve

@fs fs_comp
layout(binding=1) uniform ssr_comp_params {
    vec4 rot0;            // rows of the rotation of the view matrix
    vec4 rot1;
    vec4 rot2;
    vec4 proj;             // P00, P11, P20, P21 of the projection of the scene
    vec4 cam;              // near, far, 1 when targets have their origin bottom left, 0
    vec4 size;             // width, height, 1 / width, 1 / height of the scene
    vec4 env;              // reflection scale of the environment, top mip of its map, 0, 0
    vec4 cam_pos;          // xyz the camera in the world
    vec4 probe;            // reflection probes: number in the light texture (0: none), their row of it, texels of a probe, 0
};
layout(binding=0) uniform texture2D cm_scene;
layout(binding=1) uniform texture2D cm_nr;
layout(binding=2) uniform texture2D cm_w;
layout(binding=3) uniform texture2D cm_depth;
layout(binding=4) uniform texture2D cm_trace;
layout(binding=5) uniform texture2D cm_env;
layout(binding=6) uniform texture2D cm_light;
layout(binding=7) uniform texture2DArray cm_probe;
layout(binding=0) uniform sampler cm_fetch;
layout(binding=1) uniform sampler cm_lin;
layout(binding=2) uniform sampler cm_env_smp;
@image_sample_type cm_scene unfilterable_float
@image_sample_type cm_nr unfilterable_float
@image_sample_type cm_w unfilterable_float
@image_sample_type cm_depth unfilterable_float
@image_sample_type cm_light unfilterable_float
@sampler_type cm_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

const float PI = 3.14159265;

vec3 oct_decode(vec2 e) {
    vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) n.xy = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return normalize(n);
}

vec2 sky_uv(vec3 d) {
    return vec2(atan(d.x, -d.z) / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}

vec4 fetch_probe(int p, int k) {
    return texelFetch(sampler2D(cm_light, cm_fetch), ivec2(p * int(probe.z + 0.5) + k, int(probe.y + 0.5)), 0);
}

vec3 probe_reflection(vec3 pos, vec3 rv, float rough, vec3 sky) {
    int count = int(probe.x + 0.5);
    vec3 s = vec3(0.0);
    float taken = 0.0;
    for (int pi = 0; pi < count; pi++) {
        if (taken >= 0.999) break;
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
            dir = pos + rv * max(min(t3.x, min(t3.y, t3.z)), 0.0) - c.xyz;
        }
        s += w * pp.x * textureLod(sampler2DArray(cm_probe, cm_env_smp), vec3(sky_uv(normalize(dir)), floor(c.w + 0.5)), rough * env.y).rgb;
        taken += w;
    }
    if (taken <= 0.0) return sky;
    return s + (1.0 - taken) * sky;
}

void main() {
    ivec2 fp = ivec2(uv * size.xy);
    vec4 scene = texelFetch(sampler2D(cm_scene, cm_fetch), fp, 0);
    frag_color = scene;
    vec4 hit = texture(sampler2D(cm_trace, cm_lin), uv);
    if (hit.a <= 0.0) return;
    vec4 nr = texelFetch(sampler2D(cm_nr, cm_fetch), fp, 0);
    vec3 wgt = texelFetch(sampler2D(cm_w, cm_fetch), fp, 0).rgb;
    float d = texelFetch(sampler2D(cm_depth, cm_fetch), fp, 0).r;
    if (nr.a < 0.5 || d >= 1.0) return;

    vec3 N = oct_decode(nr.xy);
    float t = cam.x * cam.y / (cam.y - d * (cam.y - cam.x));
    vec2 ndc = vec2(uv.x * 2.0 - 1.0, cam.z > 0.5 ? uv.y * 2.0 - 1.0 : 1.0 - uv.y * 2.0);
    vec3 p = vec3((ndc.x + proj.z) * t / proj.x, (ndc.y + proj.w) * t / proj.y, -t);
    vec3 v = normalize(p);
    vec3 vw = rot0.xyz * v.x + rot1.xyz * v.y + rot2.xyz * v.z;
    vec3 sky = vec3(0.0);
    if (env.x > 0.0) {
        sky = textureLod(sampler2D(cm_env, cm_env_smp), sky_uv(reflect(vw, N)), nr.b * env.y).rgb * env.x;
    }
    if (probe.x > 0.5) {
        vec3 pw = cam_pos.xyz + rot0.xyz * p.x + rot1.xyz * p.y + rot2.xyz * p.z;
        sky = probe_reflection(pw, reflect(vw, N), nr.b, sky);
    }
    frag_color = vec4(max(scene.rgb + wgt * (hit.rgb - hit.a * sky), vec3(0.0)), scene.a);
}
@end

@program ssr_comp vs_fs fs_comp
