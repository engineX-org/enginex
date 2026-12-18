// Screen space ambient occlusion from a single-sample depth image, in two passes. `ssao` rebuilds the
// view space position and normal of each pixel from depth and counts how many points of a
// hemisphere around it lie behind the depth buffer. `ssao_blur` smooths the result over a 5 x 5
// window, weighting each tap by how close its depth is to the centre's, so edges stay sharp. The
// hemisphere is turned by a 4 x 4 pattern; the blur window covers it.
//
// `sys_camera` is filled from the 3D camera: tan of the half field of view (x, y), near, far.
// Both passes may run at a smaller size than the depth image.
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
    float bias;         // @range 0 0.3
    float samples;      // @range 1 32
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

void main() {
    ivec2 size = ivec2(1.0 / sys_texel_depth + 0.5);
    ivec2 p = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    if (sys_camera.z <= 0.0 || raw_depth(p) >= 1.0) {
        frag_color = vec4(1.0);
        return;
    }
    float t = view_dist(p);
    vec3 pos = position(p, t, size);

    // The normal from the neighbour on each axis that is closer in depth, so it does not bend over
    // an edge.
    ivec2 pl = clamp(p + ivec2(-1, 0), ivec2(0), size - 1);
    ivec2 pr = clamp(p + ivec2(1, 0), ivec2(0), size - 1);
    ivec2 pu = clamp(p + ivec2(0, -1), ivec2(0), size - 1);
    ivec2 pd = clamp(p + ivec2(0, 1), ivec2(0), size - 1);
    float tl = view_dist(pl);
    float tr = view_dist(pr);
    float tu = view_dist(pu);
    float td = view_dist(pd);
    vec3 dx = abs(tr - t) < abs(tl - t) ? position(pr, tr, size) - pos : pos - position(pl, tl, size);
    vec3 dy = abs(td - t) < abs(tu - t) ? position(pd, td, size) - pos : pos - position(pu, tu, size);
    vec3 n = normalize(cross(dx, dy));
    if (dot(n, -pos) < 0.0) n = -n;

    // One pixel of position error along the view ray is a long way on a surface seen at a grazing
    // angle: the bias grows with the depth change per pixel (the smaller side, so an edge does not
    // switch the occlusion off around it).
    float slope = max(min(abs(tr - t), abs(tl - t)), min(abs(td - t), abs(tu - t)));
    float eff_bias = bias + slope;

    vec3 up = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 tx = normalize(cross(up, n));
    vec3 ty = cross(n, tx);

    float angle = bayer4(ivec2(gl_FragCoord.xy)) * 6.2831853;
    float jitter = fract(bayer4(ivec2(gl_FragCoord.xy).yx) * 3.0 + 0.37);
    int count = int(clamp(samples, 1.0, 32.0) + 0.5);
    float occ = 0.0;
    for (int i = 0; i < 32; i++) {
        if (i >= count) break;
        float f = (float(i) + 0.5) / float(count);
        float r = sqrt(f);
        float phi = float(i) * 2.3999632 + angle;
        vec3 h = vec3(r * cos(phi), r * sin(phi), sqrt(max(1.0 - f, 0.0)));
        float sc = 0.15 + 0.85 * fract(float(i) * 0.7548777 + jitter);
        vec3 s = pos + (tx * h.x + ty * h.y + n * h.z) * (radius * sc);
        float st = -s.z;
        if (st <= sys_camera.z) continue;
        vec2 ndc = vec2(s.x / (st * sys_camera.x), s.y / (st * sys_camera.y));
        vec2 q = vec2(ndc.x * 0.5 + 0.5, sys_flip > 0.5 ? ndc.y * 0.5 + 0.5 : 0.5 - ndc.y * 0.5);
        if (q.x < 0.0 || q.x > 1.0 || q.y < 0.0 || q.y > 1.0) continue;
        ivec2 sp = clamp(ivec2(q * vec2(size)), ivec2(0), size - 1);
        float scene_t = view_dist(sp);
        if (raw_depth(sp) >= 1.0) continue;
        float range = smoothstep(0.0, 1.0, radius / max(abs(t - scene_t), 1e-4));
        occ += (scene_t < st - eff_bias ? 1.0 : 0.0) * range;
    }
    float ao = pow(clamp(1.0 - occ / float(count), 0.0, 1.0), intensity);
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
