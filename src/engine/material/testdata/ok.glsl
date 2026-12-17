// A fullscreen tint, the fixture of the shader hot reload tests.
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
    vec3 tint;       // @color
    float strength;  // @range 0 1
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec3 c = texture(sampler2D(src, smp), uv).rgb;
    frag_color = vec4(mix(c, c * tint, strength), 1.0);
}
@end
@program okfx vs fs
