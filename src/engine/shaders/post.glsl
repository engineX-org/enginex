// Final look (port of post.gdshader): hero-centred darkness, split tint, fringe, vignette, grain.
// Members called sys_* are filled by the engine; the others are material parameters.
@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
out vec2 suv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, sys_flip > 0.5 ? p.y : 1.0 - p.y);
    suv = vec2(p.x, 1.0 - p.y);
}
@end
@fs fs
layout(binding=1) uniform fs_params {
    float vignette;   // @range 0 1
    float grain;      // @range 0 0.2
    float danger;     // @range 0 1
    float darkness;   // @range 0 1
    vec2 hero_uv;
    float fringe;     // @range 0 0.01
    float sys_time;
    float sys_flip;   // 1 when the sampled texture is stored bottom-up
};
layout(binding=0) uniform texture2D screen;
layout(binding=0) uniform sampler smp;
in vec2 uv;
in vec2 suv;
out vec4 frag_color;
float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
vec3 sample_screen(vec2 s) {
    vec2 t = vec2(s.x, sys_flip > 0.5 ? 1.0 - s.y : s.y);
    return texture(sampler2D(screen, smp), t).rgb;
}
void main() {
    float time = sys_time;
    vec3 shadow_tint = vec3(0.86, 0.92, 1.08);
    vec3 high_tint = vec3(1.05, 1.0, 0.94);
    vec2 d = suv - 0.5;
    float r2 = dot(d, d);
    vec2 off = d * fringe * r2 * 8.0;
    vec3 c;
    c.r = sample_screen(suv + off).r;
    c.g = sample_screen(suv).g;
    c.b = sample_screen(suv - off).b;
    float l = dot(c, vec3(0.299, 0.587, 0.114));
    c *= mix(shadow_tint, high_tint, smoothstep(0.15, 0.75, l));
    c = mix(vec3(l), c, 0.92);
    c = (c - 0.5) * 1.08 + 0.5;
    vec2 hd = suv - hero_uv;
    hd.x *= 1.6;
    float near = smoothstep(0.75, 0.12, length(hd));
    c *= mix(1.0 - darkness, 1.0, near);
    vec2 dv = d; dv.x *= 1.25;
    float v = smoothstep(0.85, 0.2, length(dv));
    c *= mix(1.0 - vignette, 1.0, v);
    c = mix(c, c * vec3(1.25, 0.6, 0.55), danger * (1.0 - v) * 0.8);
    c += (hash(suv * 1000.0 + time) - 0.5) * grain;
    frag_color = vec4(clamp(c, 0.0, 1.0), 1.0);
}
@end
@program post vs fs
