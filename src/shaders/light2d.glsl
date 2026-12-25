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
    vec4 info;       // y = rows in use
    vec4 rows[96];   // per row, three vec4: (origin xy, range or max distance, kind), (dir xy, count, extent), (columns)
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
    vec4 a = rows[row * 3];
    vec4 b = rows[row * 3 + 1];
    float cols = rows[row * 3 + 2].x;
    if (float(col) >= cols) { frag_color = vec4(far); return; }
    float f = (float(col) + 0.5) / cols;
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

@fs fs_levels
layout(binding=0) uniform level_params {
    vec4 info;       // y = lights in use, z = levels per light
    vec4 rows[96];   // as in the shadow pass; only the columns of each row are read
};
layout(binding=0) uniform texture2D map_tex;
layout(binding=0) uniform sampler map_smp;
@image_sample_type map_tex unfilterable_float
@sampler_type map_smp nonfiltering
out vec4 frag_color;
void main() {
    int col = int(gl_FragCoord.x);
    int y = int(gl_FragCoord.y);
    int nl = int(info.z);
    int row = y / nl;
    int k = y - row * nl;
    int w = int(rows[row * 3 + 2].x);
    if (col >= w) { frag_color = vec4(1.0e9, 1.0e9, 0.0, 0.0); return; }
    float lo = 1.0e9;
    float hi = -1.0e9;
    if (float(row) >= info.y) { frag_color = vec4(1.0e9, 1.0e9, 0.0, 0.0); return; }
    int n = 1 << k;
    for (int i = 0; i < 32; i++) {
        if (i >= n) break;
        float d = texelFetch(sampler2D(map_tex, map_smp), ivec2((col + i) % w, row), 0).r;
        lo = min(lo, d);
        hi = max(hi, d);
    }
    frag_color = vec4(lo, hi, 0.0, 0.0);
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
layout(binding=3) uniform texture2D levels_tex;
layout(binding=4) uniform texture2D specular_tex;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1) uniform sampler smp;
@image_sample_type shadow_tex unfilterable_float
@image_sample_type levels_tex unfilterable_float
@sampler_type fetch_smp nonfiltering
in vec2 wpos;
in vec2 ndc;
out vec4 frag_color;

// atan(y, x) to about 1e-5 rad, a few instructions instead of the library call.
float fast_atan2(float y, float x) {
    float ax = abs(x);
    float ay = abs(y);
    float a = min(ax, ay) / max(max(ax, ay), 1.0e-20);
    float t = a * a;
    float r = ((-0.0464964749 * t + 0.15931422) * t - 0.327622764) * t * a + a;
    if (ay > ax) r = 1.57079637 - r;
    if (x < 0.0) r = 3.14159274 - r;
    return y < 0.0 ? -r : r;
}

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

// Smallest and largest depth of the columns a to b of this light's row. Level k of the levels image holds
// the min and max of the 2^k columns that start at a texel, so a window costs a few fetches.
vec2 range_minmax(int a, int b) {
    int w = int(misc.z);
    if (light.w > 0.5) {
        a = max(a, 0);
        b = min(b, w - 1);
        if (b < a) return vec2(1.0e9);
    }
    int len = b - a + 1;
    int k = min(int(log2(float(len)) + 1.0e-4), 5);
    int span = 1 << k;
    int base = int(dirx.w) * 6 + k;
    vec2 r = vec2(1.0e9, -1.0e9);
    int j = a;
    for (int t = 0; t < 12; t++) {
        int at = max(min(j, b - span + 1), a);
        int col = at % w;
        if (col < 0) col += w;
        vec2 m = texelFetch(sampler2D(levels_tex, fetch_smp), ivec2(col, base), 0).rg;
        r = vec2(min(r.x, m.x), max(r.y, m.y));
        j += span;
        if (j > b) break;
    }
    return r;
}

// The levels' answer for the 2^k columns from j: 1 all lit, 0 all blocked, else a mix of both (2).
int block_state(int j, int k, float limit) {
    int w = int(misc.z);
    int col = j % w;
    if (col < 0) col += w;
    vec2 m = texelFetch(sampler2D(levels_tex, fetch_smp), ivec2(col, int(dirx.w) * 6 + k), 0).rg;
    return m.x >= limit ? 1 : (m.y >= limit ? 2 : 0);
}

// The fraction of the columns a to b of this light's row that are not blocked, that is, deeper than
// limit. The window is split into blocks of 2^k columns (two to four of them, up to 16 for a very wide one) and the levels say whether
// each is all lit, all blocked or mixed. A mixed block is followed down its levels to the column where the
// depth crosses the limit, two fetches a level: one edge in a window costs about a dozen fetches however
// wide the window is, and is counted exactly. A second mixed block (a second edge in the window) is
// counted as half lit.
float lit_fraction(int a, int b, float limit) {
    int w = int(misc.z);
    if (light.w > 0.5) {
        a = max(a, 0);
        b = min(b, w - 1);
        if (b < a) return 1.0;
    }
    int n = clamp(b - a + 1, 1, 512);
    int k = clamp(int(log2(float(n)) + 1.0e-4) - 2, 0, 5);
    int bs = 1 << k;
    int nb = min(n / bs, 16);
    float lit = 0.0;
    int mj = 0;
    int mk = -1;
    for (int t = 0; t < 16; t++) {
        if (t >= nb) break;
        int j = a + t * bs;
        int st = block_state(j, k, limit);
        if (st == 1) {
            lit += float(bs);
        } else if (st == 2) {
            if (mk < 0) {
                mj = j;
                mk = k;
            } else {
                lit += 0.5 * float(bs);
            }
        }
    }
    // The columns past the whole blocks, counted by the block that ends at b.
    int tail = n - nb * bs;
    if (tail > 0) {
        int st = block_state(b - bs + 1, k, limit);
        lit += (st == 1 ? 1.0 : (st == 2 ? 0.5 : 0.0)) * float(tail);
    }
    for (int d = 0; d < 5; d++) {
        if (mk <= 0) break;
        int h = 1 << (mk - 1);
        int s0 = block_state(mj, mk - 1, limit);
        int s1 = block_state(mj + h, mk - 1, limit);
        float add = 0.0;
        int next = -1;
        if (s0 == 1) add += float(h);
        if (s1 == 1) add += float(h);
        if (s0 == 2 && s1 == 2) {
            add += 0.5 * float(h);
            next = 0;
        } else if (s0 == 2) {
            next = 0;
        } else if (s1 == 2) {
            next = 1;
        }
        lit += add;
        if (next < 0) break;
        mj += next * h;
        mk -= 1;
    }
    return lit / float(n);
}

float visibility() {
    float wf = misc.z;
    float dr;
    float c;
    float cols_per_px;
    if (light.w < 0.5) {
        vec2 d = wpos - light.xy;
        dr = length(d);
        float th = fast_atan2(d.y, d.x);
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
    float smooth_px = shape.z;
    float ang = tan(radians(size));
    // The window that can hold a blocker: the blocker search's, or the filter's without one. No blocker
    // in it is full light.
    float reach = size > 0.0 ? (light.w < 0.5 ? 3.0 * size : ang * dr) : max(smooth_px, 0.75 / cols_per_px);
    vec2 mm = range_minmax(int(floor(c - reach * cols_per_px)), int(floor(c + reach * cols_per_px)));
    if (mm.x >= limit) return 1.0;
    if (taps < 2) return map_depth(c) < limit ? 0.0 : 1.0;
    // The penumbra half width at this pixel, from the nearest blocker in the window.
    float half_px = smooth_px;
    if (size > 0.0) half_px += light.w < 0.5 ? size * (dr - mm.x) / max(mm.x, 1.0) : ang * (dr - mm.x);
    // Every column of the window blocks, and the penumbra fits in it: inside the shadow.
    if (mm.y < limit && half_px < reach * 0.9) return 0.0;
    half_px = max(half_px, 0.75 / cols_per_px);
    // The window of the penumbra itself is much narrower than the search's: most pixels near an edge are
    // outside it, wholly lit or wholly blocked.
    int a = int(floor(c - half_px * cols_per_px));
    int b = int(floor(c + half_px * cols_per_px));
    vec2 m2 = range_minmax(a, b);
    if (m2.x >= limit) return 1.0;
    if (m2.y < limit) return 0.0;
    return lit_fraction(a, b, limit);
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
    vec3 mul = vec3(1.0);
    if (dirx.w >= 0.0) {
        mul = mix(vec3(1.0), shadow.rgb, (1.0 - visibility()) * shadow.a);
        if (mul.r + mul.g + mul.b <= 0.0) { frag_color = vec4(0.0, 0.0, 0.0, 1.0); return; }
    }
    vec4 lt = texture(sampler2D(lit_tex, smp), uv);
    float mask = lt.r > 0.002 ? floor(lt.g / lt.r * 255.0 + 0.5) : 255.0;
    if ((int(mask) & int(misc.x)) == 0) discard;
    vec4 nt = texture(sampler2D(normal_tex, smp), uv);
    vec3 n = normalize(vec3(nt.r * 2.0 - 1.0, -(nt.g * 2.0 - 1.0), nt.b * 2.0 - 1.0));
    vec3 l = normalize(lv);
    float facing = mix(1.0, max(dot(n, l), 0.0), nt.a);
    // The highlight: the specular map's rgb is its colour and its alpha the exponent over 255; the viewer is on +z.
    vec4 st = texture(sampler2D(specular_tex, smp), uv);
    vec3 shine = st.rgb * pow(max(dot(n, normalize(l + vec3(0.0, 0.0, 1.0))), 0.0), max(st.a * 255.0, 1.0));
    frag_color = vec4((color.rgb * (atten * facing) + color.rgb * (atten * shine)) * mul, 1.0);
}
@end

@program light2d_shadow vs_shadow fs_shadow
@program light2d_levels vs_shadow fs_levels
@program light2d vs fs
