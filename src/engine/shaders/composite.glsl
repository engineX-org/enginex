// World canvas = albedo * (canvas modulate + lit * sum of lights). Output stays premultiplied.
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
layout(binding=1) uniform fs_params { vec4 modulate; };
layout(binding=0) uniform texture2D albedo_tex;
layout(binding=1) uniform texture2D lit_tex;
layout(binding=2) uniform texture2D light_tex;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec4 a = texture(sampler2D(albedo_tex, smp), uv);
    float m = clamp(texture(sampler2D(lit_tex, smp), uv).r / max(a.a, 0.0001), 0.0, 1.0);
    vec3 l = texture(sampler2D(light_tex, smp), uv).rgb;
    frag_color = vec4(a.rgb * (modulate.rgb + m * l), a.a);
}
@end
@program composite vs fs
