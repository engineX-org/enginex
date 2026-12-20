// HDR to display: exposure, an ACES-style filmic curve (Narkowicz's fit), and the sRGB transfer
// function, because the window is not an sRGB surface. Lighting before this is linear.
// `sys_debug` is the renderer's debug view; the occlusion view bypasses all of it.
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
    vec3 c = texture(sampler2D(hdr, smp), uv).rgb * exposure;
    float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
    c = mix(vec3(l), c, saturation);
    vec2 d = uv - 0.5;
    c *= mix(1.0, smoothstep(0.9, 0.25, length(d)), vignette);
    frag_color = vec4(srgb(aces(c)), 1.0);
}
@end
@program tonemap vs fs
