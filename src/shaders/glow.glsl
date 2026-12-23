// Glow (bloom) of a 3D scene (see `render3d/glow.zig`), in three programs. Written for this engine; the structure
// (a chain of levels, each half the size of the last and blurred with a 9 tap gaussian, the brightest pixels
// compressed before the first blur so a small bright pixel does not flicker, a threshold after it, and the
// levels added with weights) follows what an HDR glow of this kind is, and the 13 tap downsample is the
// published one of Jimenez, "Next Generation Post Processing in Call of Duty: Advanced Warfare" (SIGGRAPH 2014).
//
// glow_down   One level down: 13 taps over 6 x 6 texels of the level above. On the first level every tap first
//             takes the threshold (a tap glows by `smoothstep(threshold, threshold + scale, its largest
//             channel)`, at least `bloom`, and at most `cap`), then is compressed by its luma,
//             `c / (1 + luma / cap)`, so that the blur averages values that no pixel dominates. The threshold is
//             taken per tap, before the blur, so that the energy a bright pixel gives does not depend on where
//             it falls on the pixel grid of the level.
// glow_blur   The 9 tap gaussian of one level, along one axis. The vertical pass of the first level undoes the
//             compression. Every level scales by `strength`.
// glow_apply  The scene plus the levels, by the blend mode (additive, screen, soft light, replace, mix), with
//             the optional glow map. With `mode` below 0 it copies the scene.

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
layout(binding=1) uniform glow_down_params {
    vec4 texel;     // xy: 1 / size of the source; z: 1 on the first level (threshold and compress the taps); w: the luminance cap
    vec4 knee;      // x: threshold, y: threshold scale, z: bloom
};
layout(binding=0) uniform texture2D dn_src;
layout(binding=0) uniform sampler dn_smp;
in vec2 uv;
out vec4 frag_color;

vec3 tap(vec2 o) {
    vec3 c = texture(sampler2D(dn_src, dn_smp), uv + o * texel.xy).rgb;
    if (texel.z > 0.5) {
        float m = max(c.r, max(c.g, c.b));
        c = min(c * max(smoothstep(knee.x, knee.x + knee.y, m), knee.z), vec3(texel.w));
        c /= 1.0 + dot(c, vec3(0.299, 0.587, 0.114)) / max(texel.w, 6.0);
    }
    return c;
}

void main() {
    vec3 a = tap(vec2(-2.0, -2.0));
    vec3 b = tap(vec2(0.0, -2.0));
    vec3 c = tap(vec2(2.0, -2.0));
    vec3 d = tap(vec2(-1.0, -1.0));
    vec3 e = tap(vec2(1.0, -1.0));
    vec3 f = tap(vec2(-2.0, 0.0));
    vec3 g = tap(vec2(0.0, 0.0));
    vec3 h = tap(vec2(2.0, 0.0));
    vec3 i = tap(vec2(-1.0, 1.0));
    vec3 j = tap(vec2(1.0, 1.0));
    vec3 k = tap(vec2(-2.0, 2.0));
    vec3 l = tap(vec2(0.0, 2.0));
    vec3 m = tap(vec2(2.0, 2.0));
    vec3 r = (d + e + i + j) * 0.125 + (a + b + f + g) * 0.03125 + (b + c + g + h) * 0.03125
           + (g + h + l + m) * 0.03125 + (f + g + k + l) * 0.03125;
    frag_color = vec4(r, 1.0);
}
@end
@program glow_down vs_fs fs_down

@fs fs_blur
layout(binding=1) uniform glow_blur_params {
    vec4 dir;       // xy: one texel along the axis; z: 1 for the vertical pass of the first level; w: strength
    vec4 first;     // w: luminance cap
};
layout(binding=0) uniform texture2D bl_src;
layout(binding=0) uniform sampler bl_smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    // The 9 taps of the kernel (0.2024, 0.1790, 0.1240, 0.0672, 0.0285) as 5 linear fetches.
    vec2 s = dir.xy;
    vec3 c = texture(sampler2D(bl_src, bl_smp), uv).rgb * 0.2024;
    c += texture(sampler2D(bl_src, bl_smp), uv + s * 1.4092).rgb * 0.3030;
    c += texture(sampler2D(bl_src, bl_smp), uv - s * 1.4092).rgb * 0.3030;
    c += texture(sampler2D(bl_src, bl_smp), uv + s * 3.2978).rgb * 0.0957;
    c += texture(sampler2D(bl_src, bl_smp), uv - s * 3.2978).rgb * 0.0957;
    if (dir.z > 0.5) {
        // Undo the compression of the taps.
        c /= max(1.0 - dot(c, vec3(0.299, 0.587, 0.114)) / max(first.w, 6.0), 1e-3);
    }
    c *= dir.w;
    frag_color = vec4(c, 1.0);
}
@end
@program glow_blur vs_fs fs_blur

@fs fs_apply
layout(binding=1) uniform glow_apply_params {
    vec4 w0;        // the weights of levels 1 to 4, times the intensity (the mix share in the mix mode)
    vec4 w1;        // levels 5 to 7 in xyz; w: the blend mode, -1 copies the scene (0 additive, 1 screen,
                    // 2 soft light, 3 replace, 4 mix)
    vec4 misc;      // x: the glow map's strength (0 for no map), y: 1 when the image is stored bottom up, z: the mix share
};
layout(binding=0) uniform texture2D ap_scene;
@image_sample_type ap_scene unfilterable_float
layout(binding=1) uniform texture2D ap_g1;
layout(binding=2) uniform texture2D ap_g2;
layout(binding=3) uniform texture2D ap_g3;
layout(binding=4) uniform texture2D ap_g4;
layout(binding=5) uniform texture2D ap_g5;
layout(binding=6) uniform texture2D ap_g6;
layout(binding=7) uniform texture2D ap_g7;
layout(binding=8) uniform texture2D ap_map;
layout(binding=0) uniform sampler ap_smp;
layout(binding=1) uniform sampler ap_fetch;
@sampler_type ap_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

vec3 lvl(texture2D t, float w) {
    return w > 0.0001 ? texture(sampler2D(t, ap_smp), uv).rgb * w : vec3(0.0);
}

float soft(float c, float g) {
    return c > 1.0 ? c : c + g * ((c <= 0.25 ? ((16.0 * c - 12.0) * c + 4.0) * c : sqrt(c)) - c);
}

void main() {
    vec3 c = texelFetch(sampler2D(ap_scene, ap_fetch), ivec2(gl_FragCoord.xy), 0).rgb;
    float mode = w1.w;
    if (mode < -0.5) {
        frag_color = vec4(c, 1.0);
        return;
    }
    vec3 g = lvl(ap_g1, w0.x) + lvl(ap_g2, w0.y) + lvl(ap_g3, w0.z) + lvl(ap_g4, w0.w)
           + lvl(ap_g5, w1.x) + lvl(ap_g6, w1.y) + lvl(ap_g7, w1.z);
    if (misc.x > 0.001) {
        vec2 muv = vec2(uv.x, misc.y > 0.5 ? 1.0 - uv.y : uv.y);
        g = mix(g, texture(sampler2D(ap_map, ap_smp), muv).rgb * g, misc.x);
    }
    if (mode < 0.5) {
        c += g;
    } else if (mode < 1.5) {
        // Screen below white. Above it the colour is left alone: the usual formula would take light away from
        // a pixel brighter than 1 where the glow is strong.
        g = clamp(g, 0.0, 1.0);
        c = c + g * (1.0 - min(c, vec3(1.0)));
    } else if (mode < 2.5) {
        g = clamp(g, 0.0, 1.0);
        c = vec3(soft(c.r, g.r), soft(c.g, g.g), soft(c.b, g.b));
    } else if (mode < 3.5) {
        c = g;
    } else {
        c = c * (1.0 - misc.z) + g;
    }
    frag_color = vec4(c, 1.0);
}
@end
@program glow_apply vs_fs fs_apply
