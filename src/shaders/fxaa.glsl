// FXAA on an image that is already tonemapped and sRGB encoded. The algorithm is FXAA 3.11 by
// Timothy Lottes (quality variant: edge detection, sub-pixel blend, and a search along the edge for
// its end points), written from the published description. No code of the reference
// implementation is copied.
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
@fs fs
layout(binding=1) uniform fs_params {
    float subpix;               // @range 0 1
    float edge_threshold;       // @range 0.063 0.333
    float edge_threshold_min;   // @range 0.0312 0.0833
    float search_steps;         // @range 1 12
    vec2 sys_texel_src;
    float sys_enabled;
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;

vec3 fetch(vec2 p) {
    return textureLod(sampler2D(src, smp), p, 0.0).rgb;
}

float luma(vec3 c) {
    return dot(c, vec3(0.299, 0.587, 0.114));
}

float step_len(int i) {
    // Distance of the i-th probe along the edge, in texels: wider steps further out.
    if (i < 5) return 1.0;
    if (i == 5) return 1.5;
    if (i < 10) return 2.0;
    if (i == 10) return 4.0;
    return 8.0;
}

void main() {
    vec2 rcp = sys_texel_src;
    vec3 rgb_m = fetch(uv);
    if (sys_enabled < 0.5) {
        frag_color = vec4(rgb_m, 1.0);
        return;
    }
    float l_m = luma(rgb_m);
    float l_n = luma(fetch(uv + vec2(0.0, -rcp.y)));
    float l_s = luma(fetch(uv + vec2(0.0, rcp.y)));
    float l_w = luma(fetch(uv + vec2(-rcp.x, 0.0)));
    float l_e = luma(fetch(uv + vec2(rcp.x, 0.0)));

    float l_max = max(max(l_n, l_s), max(max(l_w, l_e), l_m));
    float l_min = min(min(l_n, l_s), min(min(l_w, l_e), l_m));
    float range = l_max - l_min;
    if (range < max(edge_threshold_min, l_max * edge_threshold)) {
        frag_color = vec4(rgb_m, 1.0);
        return;
    }

    float l_nw = luma(fetch(uv + vec2(-rcp.x, -rcp.y)));
    float l_ne = luma(fetch(uv + vec2(rcp.x, -rcp.y)));
    float l_sw = luma(fetch(uv + vec2(-rcp.x, rcp.y)));
    float l_se = luma(fetch(uv + vec2(rcp.x, rcp.y)));

    float l_ns = l_n + l_s;
    float l_we = l_w + l_e;
    float l_nwsw = l_nw + l_sw;
    float l_nese = l_ne + l_se;
    float l_nwne = l_nw + l_ne;
    float l_swse = l_sw + l_se;

    // Is the local edge horizontal or vertical? Second derivatives over a 3 x 3 neighbourhood.
    float edge_h = abs(-2.0 * l_w + l_nwsw) + abs(-2.0 * l_m + l_ns) * 2.0 + abs(-2.0 * l_e + l_nese);
    float edge_v = abs(-2.0 * l_s + l_swse) + abs(-2.0 * l_m + l_we) * 2.0 + abs(-2.0 * l_n + l_nwne);
    bool horz = edge_h >= edge_v;

    // The two pixels across the edge, and the step to the edge between them (half a texel).
    float l_neg = horz ? l_n : l_w;
    float l_pos = horz ? l_s : l_e;
    float len = horz ? rcp.y : rcp.x;
    float grad_neg = l_neg - l_m;
    float grad_pos = l_pos - l_m;
    float l_neg2 = l_neg + l_m;
    float l_pos2 = l_pos + l_m;
    bool neg_steeper = abs(grad_neg) >= abs(grad_pos);
    float gradient = max(abs(grad_neg), abs(grad_pos));
    if (neg_steeper) len = -len;

    // Sub-pixel aliasing: how far the centre is from the mean of its 3 x 3 neighbourhood.
    float blend_a = (l_ns + l_we) * 2.0 + l_nwsw + l_nese;
    float blend_b = blend_a * (1.0 / 12.0) - l_m;
    float sub_c = clamp(abs(blend_b) / range, 0.0, 1.0);
    float sub_f = (-2.0 * sub_c + 3.0) * sub_c * sub_c;
    float sub_h = sub_f * sub_f * subpix;

    vec2 pos_b = uv;
    vec2 off = horz ? vec2(rcp.x, 0.0) : vec2(0.0, rcp.y);
    if (horz) pos_b.y += len * 0.5; else pos_b.x += len * 0.5;

    float l_edge = neg_steeper ? l_neg2 : l_pos2;
    float grad_scaled = gradient * 0.25;
    float l_mm = l_m - l_edge * 0.5;
    bool m_below = l_mm < 0.0;

    // Walk both ways along the edge until the contrast across it changes.
    vec2 pos_n = pos_b - off;
    vec2 pos_p = pos_b + off;
    float end_n = luma(fetch(pos_n)) - l_edge * 0.5;
    float end_p = luma(fetch(pos_p)) - l_edge * 0.5;
    bool done_n = abs(end_n) >= grad_scaled;
    bool done_p = abs(end_p) >= grad_scaled;
    int steps = int(clamp(search_steps, 1.0, 12.0));
    for (int i = 1; i < 12; i++) {
        if (i >= steps || (done_n && done_p)) break;
        float s = step_len(i);
        if (!done_n) pos_n -= off * s;
        if (!done_p) pos_p += off * s;
        if (!done_n) end_n = luma(fetch(pos_n)) - l_edge * 0.5;
        if (!done_p) end_p = luma(fetch(pos_p)) - l_edge * 0.5;
        done_n = abs(end_n) >= grad_scaled;
        done_p = abs(end_p) >= grad_scaled;
    }

    float dst_n = horz ? uv.x - pos_n.x : uv.y - pos_n.y;
    float dst_p = horz ? pos_p.x - uv.x : pos_p.y - uv.y;
    bool toward_n = dst_n < dst_p;
    float dst = min(dst_n, dst_p);
    // The end point only counts when the pixel there lies on the other side of the edge average.
    bool good_n = (end_n < 0.0) != m_below;
    bool good_p = (end_p < 0.0) != m_below;
    bool good = toward_n ? good_n : good_p;
    float offset = good ? 0.5 - dst / (dst_p + dst_n) : 0.0;
    offset = max(offset, sub_h);

    vec2 pos = uv;
    if (horz) pos.y += offset * len; else pos.x += offset * len;
    frag_color = vec4(fetch(pos), 1.0);
}
@end
@program fxaa vs fs
