// HDR to display: exposure, a tonemap curve (`sys_tonemap.x`, the `Environment`'s tonemap: Narkowicz's ACES fit by default, or linear, extended Reinhard,
// filmic, the ACES reference fit, AgX) with a white point, and the sRGB transfer function, because the window is
// not an sRGB surface. Lighting before this is linear.
// `sys_debug` is the renderer's debug view; the occlusion view and the unlit view bypass the exposure and the curve.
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
    float exposure;     // @range 0 8
    float saturation;   // @range 0 2
    float vignette;     // @range 0 1
    vec4 sys_tonemap;   // x: the curve (Environment.tonemap), y: the white point
    float sys_flip;
    float sys_debug;
};
layout(binding=0) uniform texture2D hdr;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;

vec3 aces(vec3 x) {
    return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

// Tonemap curves 1 to 5. The scene value is linear and may exceed 1; the result is a display value (clamped
// after). `white` is the scene value that maps to 1 for the curves that have one (0 asks for the default).

// 1: no curve.
vec3 curve_linear(vec3 c) {
    return c;
}

// 2: Reinhard's extended formula (Reinhard et al. 2002, equation 4), white at least 1.
vec3 curve_reinhard(vec3 c, float w) {
    return c * (1.0 + c / (w * w)) / (1.0 + c);
}

// 3: the filmic curve of Hable (Uncharted 2), with the input scaled by 2, divided by its value at `w`.
vec3 hable(vec3 x) {
    const float A = 0.22 * 4.0;
    const float B = 0.30 * 2.0;
    const float C = 0.10;
    const float D = 0.20;
    const float E = 0.01;
    const float F = 0.30;
    return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
}
vec3 curve_filmic(vec3 c, float w) {
    return hable(c) / hable(vec3(w)).x;
}

// 4: the ACES reference rendering and output transform in Stephen Hill's fit (BakingLab), input scaled by 1.8.
vec3 rrt_odt(vec3 v) {
    const float A = 0.0245786;
    const float B = 0.000090537;
    const float C = 0.983729;
    const float D = 0.432951;
    const float E = 0.238081;
    return (v * (v + A) - B) / (v * (C * v + D) + E);
}
vec3 curve_aces(vec3 c, float w) {
    const float bias = 1.8;
    const mat3 to_rrt = mat3(
        vec3(0.59719, 0.35458, 0.04823),
        vec3(0.07600, 0.90834, 0.01566),
        vec3(0.02840, 0.13383, 0.83777));
    const mat3 from_odt = mat3(
        vec3(1.60475, -0.53108, -0.07367),
        vec3(-0.10208, 1.10813, -0.00605),
        vec3(-0.00327, -0.07276, 1.07602));
    vec3 v = rrt_odt((c * bias) * to_rrt);
    return (v * from_odt) / rrt_odt(vec3(w * bias)).x;
}

// 5: AgX: Blender's inset and outset matrices around a toe and shoulder curve (the one of allenwp,
// https://allenwp.com/blog/2025/05/29/allenwp-tonemapping-curve/) that follows AgX's base contrast.
vec3 awp_curve(vec3 x, float contrast, float white) {
    const float cross = 0.18;
    float shoulder_max = 1.0 - cross;
    float toe_a = (1.0 / cross - 1.0) * pow(cross, contrast);
    float denom = pow(cross, contrast) + toe_a;
    float slope = contrast * pow(cross, contrast - 1.0) * toe_a / (denom * denom);
    float awp_w = ((white - cross) * (white - cross) / shoulder_max) * slope;
    vec3 s = x - cross;
    vec3 ss = slope * s;
    s = ss * (1.0 + s / awp_w) / (1.0 + ss / shoulder_max) + cross;
    vec3 t = pow(max(x, vec3(0.0)), vec3(contrast));
    t = t / (t + toe_a);
    return mix(s, t, lessThan(x, vec3(cross)));
}
vec3 curve_agx(vec3 c, float w) {
    const mat3 inset = mat3(
        0.544814746488245, 0.140416948464053, 0.0888104196149096,
        0.373787398372697, 0.754137554567394, 0.178871756420858,
        0.0813978551390581, 0.105445496968552, 0.732317823964232);
    const mat3 outset = mat3(
        1.96488741169489, -0.299313364904742, -0.164352742528393,
        -0.855988495690215, 1.32639796461980, -0.238183969428088,
        -0.108898916004672, -0.0270845997150571, 1.40253671195648);
    vec3 v = awp_curve(inset * c, 1.25, w);
    return outset * min(v, vec3(1.0));
}

vec3 tonemap_curve(vec3 c) {
    int k = int(sys_tonemap.x + 0.5);
    if (k <= 0) return aces(c);
    c = max(c, vec3(0.0));
    if (k == 1) return curve_linear(c);
    if (k == 2) return curve_reinhard(c, max(sys_tonemap.y, 1.0));
    if (k == 3) return curve_filmic(c, max(sys_tonemap.y, 1.0));
    if (k == 4) return curve_aces(c, max(sys_tonemap.y, 1.0));
    return curve_agx(c, sys_tonemap.y > 0.0 ? max(sys_tonemap.y, 2.0) : 16.29);
}

vec3 srgb(vec3 c) {
    vec3 lo = c * 12.92;
    vec3 hi = 1.055 * pow(max(c, vec3(0.0031308)), vec3(1.0 / 2.4)) - 0.055;
    return mix(lo, hi, step(vec3(0.0031308), c));
}

void main() {
    // The renderer's occlusion view (debug 6) holds the map itself: shown as it is, so 1 is white.
    if (sys_debug > 5.5 && sys_debug < 6.5) {
        frag_color = vec4(clamp(texture(sampler2D(hdr, smp), uv).rgb, 0.0, 1.0), 1.0);
        return;
    }
    // The unlit view (debug 9) holds base colours: shown without exposure or a curve, so a texture keeps its colours.
    if (sys_debug > 8.5 && sys_debug < 9.5) {
        frag_color = vec4(srgb(clamp(texture(sampler2D(hdr, smp), uv).rgb, 0.0, 1.0)), 1.0);
        return;
    }
    vec3 c = texture(sampler2D(hdr, smp), uv).rgb * exposure;
    float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
    c = mix(vec3(l), c, saturation);
    vec2 d = uv - 0.5;
    c *= mix(1.0, smoothstep(0.9, 0.25, length(d)), vignette);
    frag_color = vec4(srgb(clamp(tonemap_curve(c), 0.0, 1.0)), 1.0);
}
@end
@program tonemap vs fs
