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
    float pixel_size;   // @range 1 32
    vec2 sys_texel_src;
    float sys_enabled;
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec2 cell = max(pixel_size, 1.0) * sys_texel_src;
    vec2 center = (floor(uv / cell) + 0.5) * cell;
    vec2 at = sys_enabled > 0.5 ? center : uv;
    frag_color = vec4(texture(sampler2D(src, smp), at).rgb, 1.0);
}
@end
@program pixelate vs fs
