// Screen space indirect lighting (see `render3d/ssil.zig`), in five programs. Everything is a fragment shader.
//
// ssil_geo       The view space normal (octahedral), the view distance and the depth slope of each pixel,
//                from the single-sample depth image, at the size of the scene.
// ssil_trace     For each pixel (at the scene's size or half of it): points of a cosine weighted hemisphere
//                of `radius` metres. A point behind the depth buffer, within the radius of the pixel's
//                position, is a surface that bounces light and occludes: the light is the colour that
//                surface had in the last frame (reprojected), the occlusion is how many points hit.
// ssil_temporal  Blends the trace with the last frame's result at the same place in the world.
// ssil_blur      One pass of the edge-aware filter along x or y, at the size of the trace.
// ssil_up        The half size result back to the scene's size, weighting the four nearest texels by how
//                well their surface matches the pixel's.
//
// The images have the origin of the render targets: `cam.z` is 1 when row 0 is the bottom (OpenGL).

@vs vs_fs
layout(binding=0) uniform vs_params { float flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@block common
float lin_depth(float d) {
    return cam.x * cam.y / (cam.y - d * (cam.y - cam.x));
}

vec2 ndc_of_uv(vec2 q) {
    return vec2(q.x * 2.0 - 1.0, cam.z > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0);
}

vec2 uv_of_ndc(vec2 n) {
    return vec2(n.x * 0.5 + 0.5, cam.z > 0.5 ? n.y * 0.5 + 0.5 : 0.5 - n.y * 0.5);
}

vec3 view_pos(vec2 ndc, float t) {
    return vec3((ndc.x + proj.z) * t / proj.x, (ndc.y + proj.w) * t / proj.y, -t);
}

vec2 ndc_of_view(vec4 pj, vec3 p) {
    float t = -p.z;
    return vec2((pj.x * p.x - pj.z * t) / t, (pj.y * p.y - pj.w * t) / t);
}

vec2 oct_encode(vec3 n) {
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    vec2 e = n.xy;
    if (n.z < 0.0) e = (1.0 - abs(e.yx)) * vec2(e.x >= 0.0 ? 1.0 : -1.0, e.y >= 0.0 ? 1.0 : -1.0);
    return e;
}

vec3 oct_decode(vec2 e) {
    vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) n.xy = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return normalize(n);
}

// 0..15, each once in a 4 x 4 block.
float bayer4(ivec2 p) {
    int a = p.x & 3;
    int b = (p.x ^ p.y) & 3;
    return float(((b & 1) << 3) | ((a & 1) << 2) | (b & 2) | ((a & 2) >> 1)) / 16.0;
}
@end

@fs fs_geo
layout(binding=1) uniform ssil_geo_params {
    vec4 proj;             // P00, P11, P20, P21 of the projection the scene was drawn with (jitter included)
    vec4 cam;              // near, far, 1 when targets have their origin bottom left, 0
    vec4 size;             // width, height, 1 / width, 1 / height of the scene
};
layout(binding=0) uniform texture2D geo_depth;
layout(binding=0) uniform sampler geo_smp;
@image_sample_type geo_depth unfilterable_float
@sampler_type geo_smp nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block common

float view_t(ivec2 p) {
    return lin_depth(texelFetch(sampler2D(geo_depth, geo_smp), p, 0).r);
}

vec3 pos_at(ivec2 p, float t) {
    return view_pos(ndc_of_uv((vec2(p) + 0.5) * size.zw), t);
}

// The normal from the neighbour on each axis that is closer in depth, so it does not bend over an edge.
void main() {
    ivec2 isz = ivec2(size.xy + 0.5);
    ivec2 p = clamp(ivec2(uv * size.xy), ivec2(0), isz - 1);
    if (texelFetch(sampler2D(geo_depth, geo_smp), p, 0).r >= 1.0) {
        frag_color = vec4(0.0);
        return;
    }
    float t = view_t(p);
    vec3 pos = pos_at(p, t);
    ivec2 pl = clamp(p + ivec2(-1, 0), ivec2(0), isz - 1);
    ivec2 pr = clamp(p + ivec2(1, 0), ivec2(0), isz - 1);
    ivec2 pu = clamp(p + ivec2(0, -1), ivec2(0), isz - 1);
    ivec2 pd = clamp(p + ivec2(0, 1), ivec2(0), isz - 1);
    float tl = view_t(pl);
    float tr = view_t(pr);
    float tu = view_t(pu);
    float td = view_t(pd);
    vec3 dx = abs(tr - t) < abs(tl - t) ? pos_at(pr, tr) - pos : pos - pos_at(pl, tl);
    vec3 dy = abs(td - t) < abs(tu - t) ? pos_at(pd, td) - pos : pos - pos_at(pu, tu);
    vec3 c = cross(dx, dy);
    float l = length(c);
    vec3 n = l > 1e-9 ? c / l : -normalize(pos);
    if (dot(n, -pos) < 0.0) n = -n;
    // One pixel of position error along the view ray is a long way on a surface seen at a grazing angle.
    float slope = max(min(abs(tr - t), abs(tl - t)), min(abs(td - t), abs(tu - t)));
    frag_color = vec4(oct_encode(n), t, slope);
}
@end

@program ssil_geo vs_fs fs_geo

@fs fs_trace
layout(binding=1) uniform ssil_trace_params {
    vec4 proj;             // P00, P11, P20, P21 of the projection of this frame (jitter included)
    vec4 cam;              // near, far, 1 when targets have their origin bottom left, frame phase
    vec4 size;             // width, height, 1 / width, 1 / height of the scene
    vec4 work;             // width, height of this pass, scene pixels per pass pixel (1 or 2), samples
    vec4 prm;              // radius, brightest colour taken from the picture, 1 when the picture is valid, 0
    vec4 prev_proj;        // P00, P11, P20, P21 of the projection of the last frame
    vec4 m0;               // rows of the matrix from this frame's view space to last frame's
    vec4 m1;
    vec4 m2;
};
layout(binding=0) uniform texture2D tr_depth;
layout(binding=1) uniform texture2D tr_geo;
layout(binding=2) uniform texture2D tr_pgeo;
layout(binding=3) uniform texture2D tr_scene;
layout(binding=0) uniform sampler tr_fetch;
layout(binding=1) uniform sampler tr_lin;
@image_sample_type tr_depth unfilterable_float
@image_sample_type tr_geo unfilterable_float
@image_sample_type tr_pgeo unfilterable_float
@sampler_type tr_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block common

void main() {
    frag_color = vec4(0.0, 0.0, 0.0, 1.0);
    ivec2 isz = ivec2(size.xy + 0.5);
    ivec2 wp = ivec2(uv * work.xy);
    ivec2 fp = clamp(wp * int(work.z + 0.5), ivec2(0), isz - 1);
    float d0 = texelFetch(sampler2D(tr_depth, tr_fetch), fp, 0).r;
    if (d0 >= 1.0) return;
    float t0 = lin_depth(d0);
    vec3 pos = view_pos(ndc_of_uv((vec2(wp) + 0.5) / work.xy), t0);
    vec4 g0 = texelFetch(sampler2D(tr_geo, tr_fetch), fp, 0);
    vec3 n = oct_decode(g0.xy);
    float radius = prm.x;
    float bias = 0.03 + 0.003 * t0;

    vec3 up = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 tx = normalize(cross(up, n));
    vec3 ty = cross(n, tx);
    float angle = bayer4(ivec2(gl_FragCoord.xy)) * 6.2831853 + cam.w * 2.3999632;
    float jitter = fract(bayer4(ivec2(gl_FragCoord.xy).yx) * 3.0 + 0.37 + cam.w * 0.6180339);

    int count = int(clamp(work.w, 1.0, 24.0) + 0.5);
    vec3 light = vec3(0.0);
    float occ = 0.0;
    for (int i = 0; i < 24; i++) {
        if (i >= count) break;
        float f = (float(i) + 0.5) / float(count);
        float r = sqrt(f);
        float phi = float(i) * 2.3999632 + angle;
        vec3 h = vec3(r * cos(phi), r * sin(phi), sqrt(max(1.0 - f, 0.0)));
        float sc = 0.1 + 0.9 * fract(float(i) * 0.7548777 + jitter);
        vec3 s = pos + (tx * h.x + ty * h.y + n * h.z) * (radius * sc);
        float st = -s.z;
        if (st <= cam.x) continue;
        vec2 q = uv_of_ndc(ndc_of_view(proj, s));
        if (q.x < 0.0 || q.x > 1.0 || q.y < 0.0 || q.y > 1.0) continue;
        ivec2 sp = clamp(ivec2(q * size.xy), ivec2(0), isz - 1);
        float ds = texelFetch(sampler2D(tr_depth, tr_fetch), sp, 0).r;
        // The sky is open: it is neither a surface that bounces light nor one that occludes.
        if (ds >= 1.0) continue;
        float ts = lin_depth(ds);
        // Most points are in front of what the depth shows: the rest fetch the geometry of the pixel.
        if (st - ts < bias + 0.003 * ts) continue;
        vec4 gs = texelFetch(sampler2D(tr_geo, tr_fetch), sp, 0);
        // The depth of a surface seen at a grazing angle changes fast from pixel to pixel: the bias follows the
        // slope of the surface the point falls on.
        if (st - ts < bias + gs.w + 0.003 * ts) continue;
        vec3 hit = view_pos(ndc_of_uv((vec2(sp) + 0.5) * size.zw), ts);
        vec3 dv = hit - pos;
        float dist = length(dv);
        if (dist >= radius) continue;
        vec3 ne = oct_decode(gs.xy);
        // A point on the pixel's own plane is no occluder.
        if (dot(ne, n) > 0.95 && abs(dot(n, dv)) < 0.01 + 0.01 * t0 + 0.5 * (g0.w + gs.w)) continue;
        float fall = 1.0 - (dist * dist) / (radius * radius);
        occ += fall;
        if (prm.z < 0.5) continue;
        vec3 dir = dv / max(dist, 1e-4);
        // The points are cosine weighted already: a surface counts when it faces the pixel and lies above its plane.
        float emit = smoothstep(0.0, 0.25, dot(ne, -dir));
        float recv = smoothstep(0.0, 0.25, dot(n, dir));
        if (emit * recv <= 0.0) continue;
        // The colour this surface had in the last frame, where the same surface was then.
        vec3 pp = vec3(dot(m0.xyz, hit) + m0.w, dot(m1.xyz, hit) + m1.w, dot(m2.xyz, hit) + m2.w);
        float tp = -pp.z;
        if (tp <= cam.x) continue;
        vec2 puv = uv_of_ndc(ndc_of_view(prev_proj, pp));
        if (puv.x < 0.0 || puv.x > 1.0 || puv.y < 0.0 || puv.y > 1.0) continue;
        vec4 pg = texelFetch(sampler2D(tr_pgeo, tr_fetch), clamp(ivec2(puv * size.xy), ivec2(0), isz - 1), 0);
        if (pg.z <= 0.0 || abs(pg.z - tp) > 0.03 * tp + 0.04) continue;
        vec3 col = textureLod(sampler2D(tr_scene, tr_lin), puv, 0.0).rgb;
        col = min(col, vec3(prm.y));
        // A point at a random distance along its direction is behind a surface that lies `dist` away with a
        // chance that falls with `dist`: weighing the colour with the inverse makes the sum the light the
        // surfaces of that direction give, whatever their distance, fading out at the radius.
        float reach = 0.9 / max(1.0 - dist / radius, 0.25);
        light += col * (emit * recv * reach * smoothstep(0.0, 0.2, 1.0 - dist / radius));
    }
    frag_color = vec4(light / float(count), clamp(1.0 - occ / float(count), 0.0, 1.0));
}
@end

@program ssil_trace vs_fs fs_trace

@fs fs_temporal
layout(binding=1) uniform ssil_temporal_params {
    vec4 proj;
    vec4 cam;
    vec4 size;
    vec4 work;             // width, height of this pass, scene pixels per pass pixel (1 or 2), 0
    vec4 prm;              // share of the history that stays, 1 when there is a history, 0, 0
    vec4 prev_proj;
    vec4 m0;
    vec4 m1;
    vec4 m2;
};
layout(binding=0) uniform texture2D tp_raw;
layout(binding=1) uniform texture2D tp_geo;
layout(binding=2) uniform texture2D tp_pgeo;
layout(binding=3) uniform texture2D tp_hist;
layout(binding=0) uniform sampler tp_fetch;
layout(binding=1) uniform sampler tp_lin;
@image_sample_type tp_raw unfilterable_float
@image_sample_type tp_geo unfilterable_float
@image_sample_type tp_pgeo unfilterable_float
@sampler_type tp_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block common

void main() {
    ivec2 isz = ivec2(size.xy + 0.5);
    ivec2 wp = ivec2(uv * work.xy);
    vec4 raw = texelFetch(sampler2D(tp_raw, tp_fetch), wp, 0);
    frag_color = raw;
    if (prm.y < 0.5 || prm.x <= 0.0) return;
    ivec2 fp = clamp(wp * int(work.z + 0.5), ivec2(0), isz - 1);
    vec4 g = texelFetch(sampler2D(tp_geo, tp_fetch), fp, 0);
    if (g.z <= 0.0) return;
    vec3 pos = view_pos(ndc_of_uv((vec2(wp) + 0.5) / work.xy), g.z);
    vec3 pp = vec3(dot(m0.xyz, pos) + m0.w, dot(m1.xyz, pos) + m1.w, dot(m2.xyz, pos) + m2.w);
    float tp = -pp.z;
    if (tp <= cam.x) return;
    vec2 puv = uv_of_ndc(ndc_of_view(prev_proj, pp));
    if (puv.x < 0.0 || puv.x > 1.0 || puv.y < 0.0 || puv.y > 1.0) return;
    vec4 pg = texelFetch(sampler2D(tp_pgeo, tp_fetch), clamp(ivec2(puv * size.xy), ivec2(0), isz - 1), 0);
    if (pg.z <= 0.0 || abs(pg.z - tp) > 0.03 * tp + 0.04) return;
    vec4 hist = textureLod(sampler2D(tp_hist, tp_lin), puv, 0.0);
    frag_color = mix(raw, hist, prm.x);
}
@end

@program ssil_temporal vs_fs fs_temporal

@fs fs_blur
layout(binding=1) uniform ssil_blur_params {
    vec4 proj;
    vec4 cam;
    vec4 size;
    vec4 work;             // width, height of this pass, scene pixels per pass pixel (1 or 2), 0
    vec4 dir;              // 1, 0 for the horizontal pass and 0, 1 for the vertical one, 0, 0
    vec4 flt;              // how far a neighbour's position may be from this pixel's tangent plane (share of the distance), exponent of the normal match, how much of the result shows (1 unless this pass writes the stage's output while it fades in), 0
};
layout(binding=0) uniform texture2D bl_src;
layout(binding=1) uniform texture2D bl_geo;
layout(binding=0) uniform sampler bl_fetch;
@image_sample_type bl_src unfilterable_float
@image_sample_type bl_geo unfilterable_float
@sampler_type bl_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block common

void blur_main() {
    ivec2 isz = ivec2(size.xy + 0.5);
    ivec2 wsz = ivec2(work.xy + 0.5);
    int ratio = int(work.z + 0.5);
    ivec2 wp = ivec2(uv * work.xy);
    vec4 c0 = texelFetch(sampler2D(bl_src, bl_fetch), wp, 0);
    vec4 g0 = texelFetch(sampler2D(bl_geo, bl_fetch), clamp(wp * ratio, ivec2(0), isz - 1), 0);
    frag_color = c0;
    if (g0.z <= 0.0) return;
    vec3 n0 = oct_decode(g0.xy);
    vec3 p0 = view_pos(ndc_of_uv((vec2(wp) + 0.5) / work.xy), g0.z);
    float tol = flt.x * g0.z + 1e-4;
    vec4 sum = vec4(0.0);
    float wsum = 0.0;
    for (int i = -3; i <= 3; i++) {
        ivec2 q = clamp(wp + ivec2(dir.xy) * i, ivec2(0), wsz - 1);
        vec4 g = texelFetch(sampler2D(bl_geo, bl_fetch), clamp(q * ratio, ivec2(0), isz - 1), 0);
        if (g.z <= 0.0) continue;
        vec3 pq = view_pos(ndc_of_uv((vec2(q) + 0.5) / work.xy), g.z);
        float plane = abs(dot(n0, pq - p0)) / tol;
        float w = exp(-float(i * i) * 0.18) * exp(-plane * plane);
        if (flt.y > 0.0) w *= pow(max(dot(n0, oct_decode(g.xy)), 0.0) + 1e-4, flt.y);
        sum += texelFetch(sampler2D(bl_src, bl_fetch), q, 0) * w;
        wsum += w;
    }
    if (wsum > 1e-5) frag_color = sum / wsum;
}
void main() {
    blur_main();
    if (flt.z < 1.0) frag_color = vec4(frag_color.rgb * flt.z, 1.0 + (frag_color.a - 1.0) * flt.z);
}
@end

@program ssil_blur vs_fs fs_blur

@fs fs_up
layout(binding=1) uniform ssil_up_params {
    vec4 proj;
    vec4 cam;
    vec4 size;
    vec4 work;             // width, height of the half size image, 2, 0
    vec4 flt;              // as in the blur
};
layout(binding=0) uniform texture2D up_src;
layout(binding=1) uniform texture2D up_geo;
layout(binding=0) uniform sampler up_fetch;
@image_sample_type up_src unfilterable_float
@image_sample_type up_geo unfilterable_float
@sampler_type up_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block common

void up_main() {
    ivec2 isz = ivec2(size.xy + 0.5);
    ivec2 wsz = ivec2(work.xy + 0.5);
    ivec2 fp = clamp(ivec2(uv * size.xy), ivec2(0), isz - 1);
    vec4 g0 = texelFetch(sampler2D(up_geo, up_fetch), fp, 0);
    if (g0.z <= 0.0) {
        frag_color = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    vec3 n0 = oct_decode(g0.xy);
    vec3 p0 = view_pos(ndc_of_uv((vec2(fp) + 0.5) * size.zw), g0.z);
    float tol = flt.x * g0.z + 1e-4;
    vec2 w = (vec2(fp) + 0.5) * 0.5 - 0.5;
    ivec2 b = ivec2(floor(w));
    vec2 f = w - vec2(b);
    vec4 sum = vec4(0.0);
    float wsum = 0.0;
    for (int k = 0; k < 4; k++) {
        ivec2 d = ivec2(k & 1, k >> 1);
        ivec2 q = clamp(b + d, ivec2(0), wsz - 1);
        float bw = (d.x == 1 ? f.x : 1.0 - f.x) * (d.y == 1 ? f.y : 1.0 - f.y);
        vec4 g = texelFetch(sampler2D(up_geo, up_fetch), clamp(q * 2, ivec2(0), isz - 1), 0);
        if (g.z <= 0.0) continue;
        vec3 pq = view_pos(ndc_of_uv((vec2(q) + 0.5) / work.xy), g.z);
        float plane = abs(dot(n0, pq - p0)) / tol;
        float wt = bw * exp(-plane * plane);
        if (flt.y > 0.0) wt *= pow(max(dot(n0, oct_decode(g.xy)), 0.0) + 1e-4, flt.y);
        sum += texelFetch(sampler2D(up_src, up_fetch), q, 0) * wt;
        wsum += wt;
    }
    if (wsum > 1e-4) {
        frag_color = sum / wsum;
    } else {
        frag_color = texelFetch(sampler2D(up_src, up_fetch), clamp(fp / 2, ivec2(0), wsz - 1), 0);
    }
}
void main() {
    up_main();
    if (flt.z < 1.0) frag_color = vec4(frag_color.rgb * flt.z, 1.0 + (frag_color.a - 1.0) * flt.z);
}
@end

@program ssil_up vs_fs fs_up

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

@program ssil_copy vs_fs fs_copy
