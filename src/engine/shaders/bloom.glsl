// Godot-style glow: bright-pass, blurred mip chain, soft-light blend onto the image.
@vs vs
layout(binding=0) uniform vs_params { vec4 flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip.x > 0.5 ? p.y : 1.0 - p.y);
}
@end
@fs fs_down
layout(binding=1) uniform down_params { vec4 texel_mode; }; // texel size xy, z = 1 for bright-pass
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec2 t = texel_mode.xy;
    vec3 c = (texture(sampler2D(src, smp), uv + vec2(-t.x, -t.y)).rgb + texture(sampler2D(src, smp), uv + vec2(t.x, -t.y)).rgb
            + texture(sampler2D(src, smp), uv + vec2(-t.x, t.y)).rgb + texture(sampler2D(src, smp), uv + vec2(t.x, t.y)).rgb) * 0.25;
    if (texel_mode.z > 0.5) {
        float lum = max(c.r, max(c.g, c.b));
        float feedback = max(smoothstep(0.74, 2.74, lum), 0.04);
        c = min(c * feedback, vec3(12.0));
    }
    frag_color = vec4(c, 1.0);
}
@end
@fs fs_blur
layout(binding=1) uniform blur_params { vec4 dir; }; // texel step xy
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec2 s = dir.xy;
    vec3 c = texture(sampler2D(src, smp), uv).rgb * 0.227027;
    c += texture(sampler2D(src, smp), uv + s * 1.384615).rgb * 0.316216;
    c += texture(sampler2D(src, smp), uv - s * 1.384615).rgb * 0.316216;
    c += texture(sampler2D(src, smp), uv + s * 3.230769).rgb * 0.070270;
    c += texture(sampler2D(src, smp), uv - s * 3.230769).rgb * 0.070270;
    frag_color = vec4(c, 1.0);
}
@end
@fs fs_final
layout(binding=1) uniform final_params { vec4 glow; }; // x = intensity
layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D g1;
layout(binding=2) uniform texture2D g2;
layout(binding=3) uniform texture2D g3;
layout(binding=4) uniform texture2D g4;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
float softlight(float c, float g) {
    return (g <= 0.5) ? (c - (1.0 - 2.0 * g) * c * (1.0 - c))
        : (((g > 0.5) && (c <= 0.25)) ? (c + (2.0 * g - 1.0) * (4.0 * c * (4.0 * c + 1.0) * (c - 1.0) + 7.0 * c))
        : (c + (2.0 * g - 1.0) * (sqrt(c) - c)));
}
void main() {
    vec3 c = texture(sampler2D(base_tex, smp), uv).rgb;
    vec3 g = texture(sampler2D(g1, smp), uv).rgb + texture(sampler2D(g2, smp), uv).rgb
           + texture(sampler2D(g3, smp), uv).rgb + texture(sampler2D(g4, smp), uv).rgb;
    g = clamp(g * glow.x, 0.0, 1.0) * 0.5 + 0.5;
    frag_color = vec4(softlight(c.r, g.r), softlight(c.g, g.g), softlight(c.b, g.b), 1.0);
}
@end
@program bloom_down vs fs_down
@program bloom_blur vs fs_blur
@program bloom_final vs fs_final
