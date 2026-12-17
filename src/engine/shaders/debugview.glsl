// The render graph panel's target viewer: one channel set of a target, scaled by an exposure.
@vs vs
layout(binding=0) uniform vs_params { vec4 flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip.x > 0.5 ? p.y : 1.0 - p.y);
}
@end
@fs fs
layout(binding=1) uniform fs_params {
    vec4 mode; // x: 0 rgb, 1 r, 2 g, 3 b, 4 a; y: exposure multiplier
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec4 t = texture(sampler2D(src, smp), uv);
    vec3 c = t.rgb;
    int m = int(mode.x + 0.5);
    if (m == 1) c = vec3(t.r);
    else if (m == 2) c = vec3(t.g);
    else if (m == 3) c = vec3(t.b);
    else if (m == 4) c = vec3(t.a);
    frag_color = vec4(clamp(c * mode.y, 0.0, 1.0), 1.0);
}
@end
@program debugview vs fs
