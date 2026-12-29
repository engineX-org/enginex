// `@include`d by mesh.glsl and volfog.glsl; each declares `shadow_tap`, `cascade_far` and `cascade_texel` before it takes the block.
@block shadow_filter
const int PCF_TAPS = 8;
const float PCF_RADIUS = 2.0;
const float PCF_MAX_RADIUS = 10.0;
const float PCF_SEARCH_METRES = 6.0;
const int PCF_BISECT = 7;
const vec2 PCF_DISK[8] = vec2[8](
    vec2(0.25000, 0.00000), vec2(-0.31930, 0.29248), vec2(0.04891, -0.55687), vec2(0.40239, 0.52496),
    vec2(-0.73852, -0.13075), vec2(0.69969, -0.44490), vec2(-0.23420, 0.87043), vec2(-0.44605, -0.85938));

float pick(vec4 v, int i) {
    return i == 0 ? v.x : (i == 1 ? v.y : (i == 2 ? v.z : v.w));
}

float pcf_turn(vec2 px, float phase) {
    float n = fract(52.9829189 * fract(dot(px + 5.588238 * phase, vec2(0.06711056, 0.00583715))));
    return 6.2831853 * n;
}

float sun_filter_radius(int cascade, int count, float view_depth) {
    float t = pick(cascade_texel, cascade);
    float near_depth = cascade == 0 ? 0.0 : pick(cascade_far, cascade - 1);
    float far_depth = pick(cascade_far, cascade);
    float t_near = cascade == 0 ? t : sqrt(pick(cascade_texel, cascade - 1) * t);
    float t_far = cascade + 1 < count ? sqrt(t * pick(cascade_texel, cascade + 1)) : t;
    float w = clamp((view_depth - near_depth) / max(far_depth - near_depth, 1e-3), 0.0, 1.0);
    return PCF_RADIUS * mix(t_near, t_far, w) / t;
}

vec2 pcf_origin(int tile, vec2 uv, float atlas, float radius) {
    float texel = 2.0 / atlas;
    float margin = (radius + 1.5) * texel;
    uv = clamp(uv, vec2(margin), vec2(1.0 - margin));
    return (vec2(float(tile & 1), float(tile >> 1)) + uv) * 0.5;
}

vec2 pcf_offset(int i, vec2 rot) {
    vec2 p = PCF_DISK[i];
    return vec2(rot.x * p.x - rot.y * p.y, rot.y * p.x + rot.x * p.y);
}

float shadow_pcf(texture2D tex, int tile, vec2 uv, float ref, float atlas, float radius, float turn) {
    vec2 base = pcf_origin(tile, uv, atlas, radius);
    vec2 rot = vec2(cos(turn), sin(turn)) * (radius / atlas);
    float s = 0.0;
    for (int i = 0; i < PCF_TAPS; i++) s += shadow_tap(tex, base + pcf_offset(i, rot), ref);
    return s / float(PCF_TAPS);
}

vec2 shadow_probe(texture2D tex, int tile, vec2 uv, float ref, float atlas, float radius, float turn) {
    vec2 base = pcf_origin(tile, uv, atlas, radius);
    vec2 rot = vec2(cos(turn), sin(turn)) * (radius / atlas);
    float n = 0.0;
    float first = 0.0;
    for (int i = 0; i < PCF_TAPS; i++) {
        if (shadow_tap(tex, base + pcf_offset(i, rot), ref) < 0.99) {
            if (n == 0.0) first = float(i);
            n += 1.0;
        }
    }
    return vec2(n, first);
}

float sun_pcf(texture2D tex, int cascade, int count, float view_depth, vec2 uv, float ref, float atlas, float ndc_per_metre, float size, float turn) {
    float base = sun_filter_radius(cascade, count, view_depth);
    if (size <= 0.0) return shadow_pcf(tex, cascade, uv, ref, atlas, base, turn);
    float texel = pick(cascade_texel, cascade);
    float search = clamp(0.5 * size * PCF_SEARCH_METRES / texel, base, PCF_MAX_RADIUS);
    float st = turn + 1.7;
    vec2 pr = shadow_probe(tex, cascade, uv, ref, atlas, search, st);
    if (pr.x < 0.5) return 1.0;
    if (pr.x > float(PCF_TAPS) - 0.5) return 0.0;
    vec2 origin = pcf_origin(cascade, uv, atlas, search) + pcf_offset(int(pr.y), vec2(cos(st), sin(st)) * (search / atlas));
    float lo = ref - PCF_SEARCH_METRES * ndc_per_metre;
    float hi = ref;
    for (int k = 0; k < PCF_BISECT; k++) {
        float mid = 0.5 * (lo + hi);
        if (shadow_tap(tex, origin, mid) > 0.5) lo = mid; else hi = mid;
    }
    float r = clamp(0.5 * (ref - 0.5 * (lo + hi)) / ndc_per_metre * size / texel, base, PCF_MAX_RADIUS);
    return shadow_pcf(tex, cascade, uv, ref, atlas, r, turn);
}

float spot_pcf(texture2D tex, int slot, vec2 uv, float ref, float atlas, vec4 nf, float turn) {
    if (nf.z <= 0.0) return shadow_pcf(tex, slot, uv, ref, atlas, PCF_RADIUS, turn);
    float k = nf.y * nf.x;
    float d_r = k / (nf.y - ref * (nf.y - nf.x));
    float texel = 4.0 * d_r * nf.w / atlas;
    float search = clamp(2.0 * nf.z / texel, PCF_RADIUS, PCF_MAX_RADIUS);
    float st = turn + 1.7;
    vec2 pr = shadow_probe(tex, slot, uv, ref, atlas, search, st);
    if (pr.x < 0.5) return 1.0;
    if (pr.x > float(PCF_TAPS) - 0.5) return 0.0;
    vec2 origin = pcf_origin(slot, uv, atlas, search) + pcf_offset(int(pr.y), vec2(cos(st), sin(st)) * (search / atlas));
    float lo = nf.x;
    float hi = d_r;
    for (int j = 0; j < PCF_BISECT + 1; j++) {
        float mid = 0.5 * (lo + hi);
        float z = nf.y * (mid - nf.x) / (mid * (nf.y - nf.x));
        if (shadow_tap(tex, origin, z) > 0.5) lo = mid; else hi = mid;
    }
    float d_b = max(0.5 * (lo + hi), 1e-3);
    float r = clamp(nf.z * max(d_r - d_b, 0.0) / d_b / texel, PCF_RADIUS, PCF_MAX_RADIUS);
    return shadow_pcf(tex, slot, uv, ref, atlas, r, turn);
}
@end
