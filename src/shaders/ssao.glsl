// Screen space ambient occlusion from a single-sample depth image, in two passes. `ssao` rebuilds the view space
// position of the depth texels around each pixel and measures how much of the pixel's hemisphere the visible surface
// there hides (after Intel's ASSAO, F. Strugar 2016: taps on a disk of screen space offsets, each one an
// obscurance `max(0, cos - horizon) * falloff`, with a detail term from the four neighbours). Written for this engine.
// `ssao_blur` smooths the result over a 5 x 5 window, weighting each tap by how close its depth is to the centre's, so
// edges stay sharp. The disk is turned by a 4 x 4 pattern; the blur window covers it.
//
// `sys_camera` is filled from the 3D camera: tan of the half field of view (x, y), near, far. Both passes may run at a
// smaller size than the depth image.
@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, sys_flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@fs fs_ao
layout(binding=1) uniform ao_params {
    float radius;       // @range 0.05 3
    float intensity;    // @range 0 4
    float power;        // @range 0.5 4
    float bias;         // @range 0 0.1
    float samples;      // @range 1 16
    float horizon;      // @range 0 0.5
    float detail;       // @range 0 2
    float fade_from;    // @range 1 500
    float fade_to;      // @range 2 1000
    vec4 sys_camera;
    vec2 sys_texel_depth;
    float sys_flip;
};
layout(binding=0) uniform texture2D depth;
layout(binding=0) uniform sampler smp;
@image_sample_type depth unfilterable_float
@sampler_type smp nonfiltering
in vec2 uv;
out vec4 frag_color;

float view_dist(ivec2 p) {
    float d = texelFetch(sampler2D(depth, smp), p, 0).r;
    return sys_camera.z * sys_camera.w / (sys_camera.w - d * (sys_camera.w - sys_camera.z));
}

float raw_depth(ivec2 p) {
    return texelFetch(sampler2D(depth, smp), p, 0).r;
}

// View space position of the depth texel `p` whose view distance is `t`.
vec3 position(ivec2 p, float t, ivec2 size) {
    vec2 q = (vec2(p) + 0.5) / vec2(size);
    float ny = sys_flip > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0;
    return vec3((q.x * 2.0 - 1.0) * sys_camera.x * t, ny * sys_camera.y * t, -t);
}

// 0..15, each once in a 4 x 4 block.
float bayer4(ivec2 p) {
    int a = p.x & 3;
    int b = (p.x ^ p.y) & 3;
    return float(((b & 1) << 3) | ((a & 1) << 2) | (b & 2) | ((a & 2) >> 1)) / 16.0;
}

// How much a visible point at `d` from the pixel (view space) hides of the hemisphere around the normal `n`:
// the cosine of its elevation above the horizon cone, fading to nothing at the radius. `inv_r2` is -1 / radius^2.
float obscurance(vec3 n, vec3 d, float inv_r2) {
    float l2 = dot(d, d);
    if (l2 < 1e-10) return 0.0;
    float nd = dot(n, d) * inversesqrt(l2);
    return max(0.0, nd - horizon) * max(0.0, l2 * inv_r2 + 1.0);
}

void main() {
    ivec2 size = ivec2(1.0 / sys_texel_depth + 0.5);
    ivec2 p = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    if (sys_camera.z <= 0.0 || raw_depth(p) >= 1.0) {
        frag_color = vec4(1.0);
        return;
    }
    float t = view_dist(p);
    vec3 pos = position(p, t, size);

    // The normal from the neighbour on each axis that is closer in depth, so it does not bend over an edge.
    ivec2 pl = clamp(p + ivec2(-1, 0), ivec2(0), size - 1);
    ivec2 pr = clamp(p + ivec2(1, 0), ivec2(0), size - 1);
    ivec2 pu = clamp(p + ivec2(0, -1), ivec2(0), size - 1);
    ivec2 pd = clamp(p + ivec2(0, 1), ivec2(0), size - 1);
    float tl = view_dist(pl);
    float tr = view_dist(pr);
    float tu = view_dist(pu);
    float td = view_dist(pd);
    vec3 pos_l = position(pl, tl, size);
    vec3 pos_r = position(pr, tr, size);
    vec3 pos_u = position(pu, tu, size);
    vec3 pos_d = position(pd, td, size);
    bool use_r = abs(tr - t) < abs(tl - t);
    bool use_d = abs(td - t) < abs(tu - t);
    // At the screen border the neighbour clamps to the pixel itself: use the one on the other side.
    if (pl == p) use_r = true;
    if (pr == p) use_r = false;
    if (pu == p) use_d = true;
    if (pd == p) use_d = false;
    vec3 dx = use_r ? pos_r - pos : pos - pos_l;
    vec3 dy = use_d ? pos_d - pos : pos - pos_u;
    vec3 n = normalize(cross(dx, dy));
    if (dot(n, -pos) < 0.0) n = -n;

    // The pixel sits a little nearer the camera than its surface, so depth rounding does not shade a flat one.
    vec3 cpos = pos * (1.0 - bias);
    float inv_r2 = -1.0 / (radius * radius);

    // The disk of taps, in depth texels: the radius in metres over the size of a texel here, shrunk when the
    // camera is close (the disk would grow past the screen) and towards the screen border.
    float tex_m = 2.0 * sys_camera.x * t / float(size.x);
    float near_limit = clamp(length(pos) / (radius * 1.2), 0.0, 1.0) * 0.8 + 0.2;
    vec2 qc = (vec2(p) + 0.5) / vec2(size);
    float border = min(min(qc.x, 1.0 - qc.x), min(qc.y, 1.0 - qc.y));
    border = clamp(10.0 * border + 0.6, 0.0, 1.0);
    float reach = min(0.85 * radius * near_limit / tex_m, 0.35 * float(size.y)) * border;

    // Depth edges, so a silhouette does not darken what is behind it: 1 where the neighbour is on the same
    // surface (a plane counts), 0 over a jump.
    vec4 e = vec4(tl, tr, tu, td) - t;
    vec4 es = e + e.yxwz;
    e = min(abs(e), abs(es));
    vec4 edges = clamp(1.3 - e / (t * 0.04), 0.0, 1.0);

    float sum = 0.0;
    float wsum = 0.0;
    // The pixel's own neighbours at a quarter of the range: fine creases the disk is too coarse for.
    if (detail > 0.0) {
        float r2 = 4.0 * inv_r2;
        vec4 o = vec4(obscurance(n, pos_l - cpos, r2), obscurance(n, pos_r - cpos, r2),
                      obscurance(n, pos_u - cpos, r2), obscurance(n, pos_d - cpos, r2));
        sum += detail * dot(o, edges);
    }

    float rot = bayer4(ivec2(gl_FragCoord.xy)) * 6.2831853;
    float jit = fract(bayer4(ivec2(gl_FragCoord.xy).yx) * 3.0 + 0.37);
    int count = int(clamp(samples, 1.0, 16.0) + 0.5);
    for (int i = 0; i < 16; i++) {
        if (i >= count) break;
        float u = (float(i) + jit) / float(count);
        float ang = float(i) * 2.3999632 + rot;
        vec2 off = vec2(cos(ang), sin(ang)) * (reach * (0.1 + 0.9 * u));
        ivec2 o = ivec2(floor(off + 0.5));
        float w0 = 0.6 + 0.9 * (1.0 - u);
        for (int k = 0; k < 2; k++) {
            ivec2 sp = clamp(p + (k == 0 ? o : -o), ivec2(0), size - 1);
            float st = view_dist(sp);
            if (raw_depth(sp) >= 1.0) st = sys_camera.w;
            vec3 d = position(sp, st, size) - cpos;
            // A tap far in front of the pixel is another object: it counts less (no halo on what is behind it).
            float front = clamp(2.0 - max(0.0, -d.z) / radius, 0.0, 1.0);
            float w = w0 * (0.6 * front + 0.4);
            sum += obscurance(n, d, inv_r2) * w;
            wsum += w;
        }
    }
    float obs = sum / max(wsum, 1e-4);

    float fade = clamp((fade_to - t) / max(fade_to - fade_from, 1e-3), 0.0, 1.0);
    // Near a depth edge the estimate is less reliable: take it back.
    float edge_fade = clamp((1.0 - edges.x - edges.y) * 0.35, 0.0, 1.0) + clamp((1.0 - edges.z - edges.w) * 0.35, 0.0, 1.0);
    fade *= clamp(1.0 - edge_fade, 0.0, 1.0);

    obs = min(intensity * obs, 0.98) * fade;
    float ao = pow(clamp(1.0 - obs, 0.0, 1.0), power);
    frag_color = vec4(ao, ao, ao, 1.0);
}
@end

@fs fs_blur
layout(binding=1) uniform blur_params {
    vec4 sys_camera;
    vec2 sys_texel_ao;
    vec2 sys_texel_scene_depth;
};
layout(binding=0) uniform texture2D ao;
layout(binding=1) uniform texture2D scene_depth;
layout(binding=0) uniform sampler smp;
@image_sample_type ao unfilterable_float
@image_sample_type scene_depth unfilterable_float
in vec2 uv;
out vec4 frag_color;

float view_dist(vec2 q, ivec2 dsize) {
    ivec2 p = clamp(ivec2(q * vec2(dsize)), ivec2(0), dsize - 1);
    float d = texelFetch(sampler2D(scene_depth, smp), p, 0).r;
    return sys_camera.z * sys_camera.w / (sys_camera.w - d * (sys_camera.w - sys_camera.z));
}

void main() {
    ivec2 asize = ivec2(1.0 / sys_texel_ao + 0.5);
    ivec2 dsize = ivec2(1.0 / sys_texel_scene_depth + 0.5);
    ivec2 p = clamp(ivec2(uv * vec2(asize)), ivec2(0), asize - 1);
    float tc = view_dist((vec2(p) + 0.5) * sys_texel_ao, dsize);
    float sigma = 0.05 + 0.03 * tc;
    float sum = 0.0;
    float wsum = 0.0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            ivec2 q = clamp(p + ivec2(x, y), ivec2(0), asize - 1);
            float a = texelFetch(sampler2D(ao, smp), q, 0).r;
            float t = view_dist((vec2(q) + 0.5) * sys_texel_ao, dsize);
            float dt = (t - tc) / sigma;
            float w = exp(-dt * dt);
            sum += a * w;
            wsum += w;
        }
    }
    float v = wsum > 0.0 ? sum / wsum : 1.0;
    frag_color = vec4(v, v, v, 1.0);
}
@end

@program ssao vs fs_ao
@program ssao_blur vs fs_blur
