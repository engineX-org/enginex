// One shader for every 2D draw: textured quads, flat shapes and SDF text.
// params.x = mode (0 texture, 1 SDF text, 2 normal map turned by the matrix in color, 3 specular map:
// rgb * color.rgb, alpha = color.a, texels with alpha below one half discarded; 4 constant color, texels
// whose alpha times params.y is below one half discarded), params.y = SDF edge or that coverage,
// params.z = SDF softness,
// params.w = lit flag (world pass only: 1 when scene lights may touch this pixel; above 1.5 the
// light mask of the pixel is params.w - 1, bits 0 to 7, which soft lights read from the lit target).
@vs vs
layout(binding=0) uniform vs_params {
    vec4 xform;
};
in vec2 pos;
in vec2 uv0;
in vec4 color0;
in vec4 params0;
out vec2 uv;
out vec4 color;
out vec4 params;
void main() {
    gl_Position = vec4(pos * xform.xy + xform.zw, 0.0, 1.0);
    uv = uv0;
    color = color0;
    params = params0;
}
@end

@block shade
layout(binding=0) uniform texture2D tex;
layout(binding=0) uniform sampler smp;
vec4 shade(vec2 uv, vec4 color, vec4 params) {
    vec4 t = texture(sampler2D(tex, smp), uv);
    if (params.x > 3.5) {
        if (t.a * params.y < 0.5) discard;
        return color;
    }
    if (params.x > 2.5) {
        if (t.a < 0.5) discard;
        return vec4(t.rgb * color.rgb, color.a);
    }
    if (params.x > 1.5) {
        vec3 n = vec3(t.r * 2.0 - 1.0, -(t.g * 2.0 - 1.0), t.b * 2.0 - 1.0);
        vec2 xy = vec2(color.r * n.x + color.g * n.y, color.b * n.x + color.a * n.y);
        return vec4(xy.x * 0.5 + 0.5, -xy.y * 0.5 + 0.5, n.z * 0.5 + 0.5, t.a);
    }
    if (params.x > 0.5) {
        float a = smoothstep(params.y - params.z, params.y + params.z, t.r);
        return vec4(color.rgb, color.a * a);
    }
    return t * color;
}
@end

@fs fs
@include_block shade
in vec2 uv;
in vec4 color;
in vec4 params;
out vec4 frag_color;
void main() {
    frag_color = shade(uv, color, params);
}
@end

@fs fs_mrt
@include_block shade
in vec2 uv;
in vec4 color;
in vec4 params;
layout(location=0) out vec4 frag_color;
layout(location=1) out vec4 frag_lit;
void main() {
    vec4 c = shade(uv, color, params);
    frag_color = c;
    // Blending uses this attachment's own alpha, so alpha carries coverage, rgb the lit flag.
    float flag = min(params.w, 1.0);
    float mask = params.w > 1.5 ? (params.w - 1.0) / 255.0 : 1.0;
    frag_lit = vec4(flag * c.a, flag * mask * c.a, flag * c.a, c.a);
}
@end

@program sprite vs fs
@program sprite_mrt vs fs_mrt
