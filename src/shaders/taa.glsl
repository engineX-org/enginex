// Temporal antialiasing of the HDR image of a 3D scene, before the tonemap. The scene is drawn with a
// sub-pixel offset of the projection that changes every frame (Halton 2, 3); this pass reprojects the
// last result with the velocity of the pixel, clips it to the colours around the pixel in the current
// frame, and blends the two. After Karis, "High Quality Temporal Supersampling" (SIGGRAPH 2014), with
// the variance clipping of Salvi, "An Excursion in Temporal Supersampling" (GDC 2016), the closest
// depth velocity of Pedersen (Playdead, "Temporal Reprojection Anti-Aliasing in INSIDE", GDC 2016)
// and a Catmull-Rom history filter (written from the published weights). Written for this engine.
//
// Everything is compared and blended on `c / (1 + luma(c))`, in YCoCg, so a very bright pixel (the
// sun, a specular highlight) cannot dominate the result or flicker through the clip: the blend does
// not depend on the exposure the tonemap applies later. The history is kept in linear HDR.
//
// `sys_history` is the image this pass wrote last frame; the pass writes two targets: location 0 is
// the image the graph sees (sharpened, at most 1 + `sharpen` times the unsharpened colour), location 1
// the history for the next frame (not sharpened).
// Members called sys_* are filled by the engine; the others are material parameters.
@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, sys_flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@fs fs_taa
layout(binding=1) uniform taa_params {
    float blend;            // @range 0.02 0.5
    float variance_clip;    // @range 0.5 2
    float sharpen;          // @range 0 1
    float phases;           // @range 1 16
    vec2 sys_texel_color;
    float sys_flip;
    float sys_enabled;
    float sys_history_valid;
    float sys_debug;
};
layout(binding=0) uniform texture2D color;
layout(binding=1) uniform texture2D velocity;
layout(binding=2) uniform texture2D depth;
layout(binding=3) uniform texture2D sys_history;
layout(binding=0) uniform sampler smp;
@image_sample_type depth unfilterable_float
@sampler_type smp nonfiltering
in vec2 uv;
layout(location=0) out vec4 frag_color;
layout(location=1) out vec4 frag_history;

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

vec3 squash(vec3 c) { return c / (1.0 + dot(c, LUMA)); }
vec3 unsquash(vec3 c) { return c / max(1.0 - dot(c, LUMA), 1e-3); }
vec3 to_ycocg(vec3 c) { return vec3(0.25 * c.r + 0.5 * c.g + 0.25 * c.b, 0.5 * c.r - 0.5 * c.b, -0.25 * c.r + 0.5 * c.g - 0.25 * c.b); }
vec3 from_ycocg(vec3 c) { return vec3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z); }

vec3 color_at(ivec2 p, ivec2 size) {
    return max(texelFetch(sampler2D(color, smp), clamp(p, ivec2(0), size - 1), 0).rgb, vec3(0.0));
}

// Catmull-Rom filter of the history at the texel position `pos` (16 fetches, squashed before the
// weights so a bright neighbour does not ring).
vec3 history_at(vec2 pos, ivec2 size) {
    vec2 c = pos - 0.5;
    vec2 i = floor(c);
    vec2 f = c - i;
    vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    vec2 w3 = f * f * (-0.5 + 0.5 * f);
    vec3 sum = vec3(0.0);
    for (int y = 0; y < 4; y++) {
        float wy = y == 0 ? w0.y : (y == 1 ? w1.y : (y == 2 ? w2.y : w3.y));
        for (int x = 0; x < 4; x++) {
            float wx = x == 0 ? w0.x : (x == 1 ? w1.x : (x == 2 ? w2.x : w3.x));
            ivec2 q = clamp(ivec2(i) + ivec2(x - 1, y - 1), ivec2(0), size - 1);
            sum += squash(max(texelFetch(sampler2D(sys_history, smp), q, 0).rgb, vec3(0.0))) * (wx * wy);
        }
    }
    return max(sum, vec3(0.0));
}

// Pulls `q` towards the middle of the box [lo, hi] until it is inside.
vec3 clip_to_box(vec3 lo, vec3 hi, vec3 q) {
    vec3 mid = 0.5 * (hi + lo);
    vec3 ext = 0.5 * (hi - lo) + 1e-5;
    vec3 v = q - mid;
    vec3 a = abs(v / ext);
    float m = max(a.x, max(a.y, a.z));
    return m > 1.0 ? mid + v / m : q;
}

void main() {
    ivec2 size = ivec2(1.0 / sys_texel_color + 0.5);
    ivec2 p = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    vec3 cur = color_at(p, size);
    // The renderer's occlusion view is the map itself: no history in it.
    if (sys_enabled < 0.5 || (sys_debug > 5.5 && sys_debug < 6.5)) {
        frag_color = vec4(cur, 1.0);
        frag_history = vec4(cur, 1.0);
        return;
    }

    // The 3x3 neighbourhood of the pixel in the current frame, and the closest of its depths: the
    // velocity of the closest surface moves the edge of an object with the object.
    vec3 box_min = vec3(1e9);
    vec3 box_max = vec3(-1e9);
    vec3 m1 = vec3(0.0);
    vec3 m2 = vec3(0.0);
    vec3 centre = vec3(0.0);
    vec3 cross_sum = vec3(0.0);
    ivec2 closest = p;
    float closest_d = 2.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            ivec2 q = clamp(p + ivec2(x, y), ivec2(0), size - 1);
            vec3 sq = squash(color_at(q, size));
            vec3 s = to_ycocg(sq);
            box_min = min(box_min, s);
            box_max = max(box_max, s);
            m1 += s;
            m2 += s * s;
            if (x == 0 && y == 0) centre = s;
            if ((x == 0) != (y == 0)) cross_sum += sq;
            float d = texelFetch(sampler2D(depth, smp), q, 0).r;
            if (d < closest_d) {
                closest_d = d;
                closest = q;
            }
        }
    }
    m1 /= 9.0;
    vec3 sigma = sqrt(max(m2 / 9.0 - m1 * m1, vec3(0.0)));
    vec3 lo = max(m1 - variance_clip * sigma, box_min);
    vec3 hi = min(m1 + variance_clip * sigma, box_max);
    lo = min(lo, centre);
    hi = max(hi, centre);

    vec2 vel = texelFetch(sampler2D(velocity, smp), closest, 0).rg;
    vec2 prev_uv = uv - vec2(vel.x, sys_flip > 0.5 ? vel.y : -vel.y);
    bool usable = sys_history_valid > 0.5 && all(greaterThan(prev_uv, vec2(0.0))) && all(lessThan(prev_uv, vec2(1.0)));
    if (!usable) {
        frag_history = vec4(cur, 1.0);
        frag_color = vec4(cur, 1.0);
        return;
    }

    vec3 h = to_ycocg(history_at(prev_uv * vec2(size), size));
    h = clip_to_box(lo, hi, h);
    // Less of the history where it differs from the pixel, and a little less in fast motion.
    float diff = abs(centre.x - h.x) / max(max(centre.x, h.x), 0.1);
    float k = 1.0 - clamp(diff, 0.0, 1.0);
    float w_max = 1.0 - blend;
    float w_min = max(1.0 - blend * 2.5, 0.0);
    float w = mix(w_min, w_max, k * k);
    float speed = length(vel * vec2(size));
    w *= 1.0 - 0.3 * clamp(speed / 16.0, 0.0, 1.0);
    vec3 sq = max(from_ycocg(mix(centre, h, w)), vec3(0.0));
    frag_history = vec4(unsquash(sq), 1.0);
    // Sharpening in the squashed space can reach luma 1, where `unsquash` blows up. Hold the squashed
    // luma below 1 and the result to the pixel's own value times 1 + sharpen: sharpening adds contrast,
    // it does not add more than that much light.
    vec3 sharp = max(sq + sharpen * (sq - cross_sum * 0.25), vec3(0.0));
    float sharp_luma = dot(sharp, LUMA);
    sharp *= min(1.0, 0.95 / max(sharp_luma, 1e-4));
    vec3 lin = unsquash(sq);
    frag_color = vec4(min(unsquash(sharp), lin * (1.0 + sharpen)), 1.0);
}
@end

// The velocity target as colour: grey where nothing moves, red and green for motion right and up
// (`scale` times a screen height per frame). For looking at the target in a screenshot.
@fs fs_view
layout(binding=1) uniform view_params {
    float scale;    // @range 1 200
};
layout(binding=1) uniform texture2D velocity;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec2 v = texture(sampler2D(velocity, smp), uv).rg * scale;
    frag_color = vec4(clamp(vec3(0.5 + v.x, 0.5 + v.y, 0.5), 0.0, 1.0), 1.0);
}
@end

@program taa vs fs_taa
@program velocity_view vs fs_view
