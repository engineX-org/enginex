// Soft 2D lights (lights2d.zig). Two programs.
//
// light2d_shadow builds the shadow maps: one row of the map per shadow casting light, one column per
// ray. A point light casts a ray at each angle from its centre; a directional light casts parallel rays
// across the view. A texel holds the distance from the ray's origin to the first occluder segment.
//
// light2d draws one light as an additive quad: falloff, normal map, light mask and a shadow term that
// widens with the size of the light (a blocker search finds the distance of the blocker, then a
// percentage-closer filter averages taps across the penumbra that distance gives).

@vs vs_shadow
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
@end

@fs fs_shadow
layout(binding=0) uniform shadow_params {
    vec4 info;       // x = columns, y = rows in use
    vec4 rows[64];   // per row, two vec4: (origin xy, range or max distance, kind), (dir xy, count, extent)
};
layout(binding=0) uniform texture2D seg_tex;
layout(binding=0) uniform sampler seg_smp;
@image_sample_type seg_tex unfilterable_float
@sampler_type seg_smp nonfiltering
out vec4 frag_color;
void main() {
    int col = int(gl_FragCoord.x);
    int row = int(gl_FragCoord.y);
    float far = 1.0e9;
    if (float(row) >= info.y) { frag_color = vec4(far); return; }
    vec4 a = rows[row * 2];
    vec4 b = rows[row * 2 + 1];
    float f = (float(col) + 0.5) / info.x;
    vec2 org;
    vec2 dir;
    if (a.w < 0.5) {
        float th = f * 6.28318530718;
        dir = vec2(cos(th), sin(th));
        org = a.xy;
    } else {
        vec2 l = b.xy;
        vec2 perp = vec2(-l.y, l.x);
        org = a.xy + perp * ((f * 2.0 - 1.0) * b.w) + l * a.z;
        dir = -l;
    }
    int n = int(b.z);
    float best = far;
    for (int i = 0; i < 1024; i++) {
        if (i >= n) break;
        vec4 s = texelFetch(sampler2D(seg_tex, seg_smp), ivec2(i, row), 0);
        vec2 e = s.zw - s.xy;
        float den = dir.x * e.y - dir.y * e.x;
        if (abs(den) < 1.0e-9) continue;
        vec2 w = s.xy - org;
        float t = (w.x * e.y - w.y * e.x) / den;
        float u = (w.x * dir.y - w.y * dir.x) / den;
        if (t > 0.0 && u >= -1.0e-4 && u <= 1.0001) best = min(best, t);
    }
    frag_color = vec4(best);
}
@end

@vs vs
layout(binding=0) uniform vs_params { vec4 xform; };
in vec2 pos;
out vec2 wpos;
out vec2 ndc;
void main() {
    gl_Position = vec4(pos * xform.xy + xform.zw, 0.0, 1.0);
    wpos = pos;
    ndc = gl_Position.xy;
}
@end

@fs fs
layout(binding=1) uniform fs_params {
    vec4 light;    // xy = position (centre of the view for a directional light), z = range, w = kind (0 point, 1 directional)
    vec4 color;    // rgb = colour * energy, a = height
    vec4 shape;    // x = falloff exponent, y = size, z = smoothing in px, w = filter taps (0, 5 or 13)
    vec4 shadow;   // rgb = shadow colour, a = how dark the shadow is (0 = no shadows)
    vec4 dirx;     // xy = unit vector to the light (directional), z = extent of the map in px, w = shadow row (-1 = none)
    vec4 misc;     // x = light mask, y = 1 when the target is stored bottom up, z = map columns, w = bias in px
};
layout(binding=0) uniform texture2D shadow_tex;
layout(binding=1) uniform texture2D lit_tex;
layout(binding=2) uniform texture2D normal_tex;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1) uniform sampler smp;
@image_sample_type shadow_tex unfilterable_float
@sampler_type fetch_smp nonfiltering
in vec2 wpos;
in vec2 ndc;
out vec4 frag_color;

float map_depth(float c) {
    int w = int(misc.z);
    int col = int(floor(c));
    if (light.w > 0.5) {
        if (col < 0 || col >= w) return 1.0e9;
    } else {
        col = col % w;
        if (col < 0) col += w;
    }
    return texelFetch(sampler2D(shadow_tex, fetch_smp), ivec2(col, int(dirx.w)), 0).r;
}

float visibility() {
    float wf = misc.z;
    float dr;
    float c;
    float cols_per_px;
    if (light.w < 0.5) {
        vec2 d = wpos - light.xy;
        dr = length(d);
        float th = atan(d.y, d.x);
        if (th < 0.0) th += 6.28318530718;
        c = th / 6.28318530718 * wf;
        cols_per_px = wf / (6.28318530718 * max(dr, 1.0));
    } else {
        vec2 rel = wpos - light.xy;
        vec2 l = dirx.xy;
        vec2 perp = vec2(-l.y, l.x);
        dr = light.z - dot(rel, l);
        c = (dot(rel, perp) / dirx.z * 0.5 + 0.5) * wf;
        cols_per_px = wf / (2.0 * dirx.z);
    }
    float limit = dr - misc.w;
    int taps = int(shape.w);
    float size = shape.y;
    float half_px = shape.z;
    if (size > 0.0) {
        float ang = tan(radians(size));
        float win = light.w < 0.5 ? 3.0 * size : ang * dr;
        float sum = 0.0;
        float cnt = 0.0;
        for (int i = -8; i <= 8; i++) {
            float dm = map_depth(c + win * (float(i) / 8.0) * cols_per_px);
            if (dm < limit) { sum += dm; cnt += 1.0; }
        }
        if (cnt < 0.5) return 1.0;
        float db = sum / cnt;
        half_px += light.w < 0.5 ? size * (dr - db) / max(db, 1.0) : ang * (dr - db);
        // Every tap of the search is blocked and the penumbra fits in the window: inside the shadow.
        if (cnt > 16.5 && half_px < win * 0.9) return 0.0;
    }
    if (taps < 2) return map_depth(c) < limit ? 0.0 : 1.0;
    half_px = max(half_px, 0.75 / cols_per_px);
    // At least one tap per map column across the penumbra, so a wide one has no visible steps.
    int n = clamp(int(2.0 * half_px * cols_per_px) + 1, taps, 64);
    float acc = 0.0;
    for (int i = 0; i < 64; i++) {
        if (i >= n) break;
        float off = (float(i) / float(n - 1) * 2.0 - 1.0) * half_px;
        acc += map_depth(c + off * cols_per_px) < limit ? 0.0 : 1.0;
    }
    return acc / float(n);
}

void main() {
    vec2 uv = ndc * 0.5 + 0.5;
    if (misc.y < 0.5) uv.y = 1.0 - uv.y;
    float atten = 1.0;
    vec3 lv;
    if (light.w < 0.5) {
        vec2 to_l = light.xy - wpos;
        float x = clamp(1.0 - length(to_l) / light.z, 0.0, 1.0);
        if (x <= 0.0) discard;
        atten = shape.x == 1.0 ? x : pow(x, shape.x);
        lv = vec3(to_l, color.a);
    } else {
        lv = vec3(dirx.xy, color.a);
    }
    vec4 lt = texture(sampler2D(lit_tex, smp), uv);
    float mask = lt.r > 0.002 ? floor(lt.g / lt.r * 255.0 + 0.5) : 255.0;
    if ((int(mask) & int(misc.x)) == 0) discard;
    vec4 nt = texture(sampler2D(normal_tex, smp), uv);
    vec3 n = normalize(vec3(nt.r * 2.0 - 1.0, -(nt.g * 2.0 - 1.0), nt.b * 2.0 - 1.0));
    float facing = mix(1.0, max(dot(n, normalize(lv)), 0.0), nt.a);
    vec3 mul = vec3(1.0);
    if (dirx.w >= 0.0) mul = mix(vec3(1.0), shadow.rgb, (1.0 - visibility()) * shadow.a);
    frag_color = vec4(color.rgb * (atten * facing) * mul, 1.0);
}
@end

@program light2d_shadow vs_shadow fs_shadow
@program light2d vs fs
