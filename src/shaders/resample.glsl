// Changes the size of an LDR image: the last step of a scene drawn at another `render_scale` than the
// output. A source larger than the output (supersampling) is filtered down with a Lanczos 2 kernel
// stretched by the size ratio, so every source texel counts. A source that is smaller or equal is
// read bilinearly and can be sharpened with a contrast adaptive sharpen (the algorithm described in
// AMD's FidelityFX CAS documentation, written for this engine). A pass that is switched off copies the
// input bilinearly.
// Members called sys_* are filled by the engine; the others are material parameters.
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
    float sharpen;      // @range 0 1
    vec2 sys_texel_src;
    float sys_enabled;
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;

const float PI = 3.14159265;

float lanczos2(float x) {
    x = abs(x);
    if (x >= 2.0) return 0.0;
    if (x < 1e-4) return 1.0;
    float px = PI * x;
    return 2.0 * sin(px) * sin(px * 0.5) / (px * px);
}

vec3 linear_at(vec2 p) {
    return textureLod(sampler2D(src, smp), p, 0.0).rgb;
}

void main() {
    if (sys_enabled < 0.5) {
        frag_color = vec4(linear_at(uv), 1.0);
        return;
    }
    vec2 src_size = 1.0 / sys_texel_src;
    vec2 step_uv = fwidth(uv);
    // Source texels per output pixel, per axis.
    vec2 ratio = step_uv * src_size;
    if (ratio.x > 1.01 || ratio.y > 1.01) {
        vec2 r = clamp(ratio, vec2(1.0), vec2(3.0));
        vec2 centre = uv * src_size - 0.5;
        vec2 base = floor(centre);
        ivec2 n = ivec2(ceil(2.0 * r));
        ivec2 size = ivec2(src_size + 0.5);
        vec3 sum = vec3(0.0);
        float wsum = 0.0;
        for (int y = -5; y <= 6; y++) {
            if (y < 1 - n.y || y > n.y) continue;
            float wy = lanczos2((base.y + float(y) - centre.y) / r.y);
            for (int x = -5; x <= 6; x++) {
                if (x < 1 - n.x || x > n.x) continue;
                float w = wy * lanczos2((base.x + float(x) - centre.x) / r.x);
                ivec2 q = clamp(ivec2(base) + ivec2(x, y), ivec2(0), size - 1);
                sum += texelFetch(sampler2D(src, smp), q, 0).rgb * w;
                wsum += w;
            }
        }
        frag_color = vec4(clamp(sum / max(wsum, 1e-4), 0.0, 1.0), 1.0);
        return;
    }
    vec3 e = linear_at(uv);
    if (sharpen <= 0.0) {
        frag_color = vec4(e, 1.0);
        return;
    }
    vec3 b = linear_at(uv + vec2(0.0, -step_uv.y));
    vec3 d = linear_at(uv + vec2(-step_uv.x, 0.0));
    vec3 f = linear_at(uv + vec2(step_uv.x, 0.0));
    vec3 h = linear_at(uv + vec2(0.0, step_uv.y));
    vec3 mn = min(min(min(d, e), min(f, b)), h);
    vec3 mx = max(max(max(d, e), max(f, b)), h);
    vec3 amp = sqrt(clamp(min(mn, 1.0 - mx) / max(mx, vec3(1e-4)), 0.0, 1.0));
    float peak = -1.0 / mix(8.0, 5.0, sharpen);
    vec3 w = amp * peak;
    vec3 rcp_w = 1.0 / (1.0 + 4.0 * w);
    frag_color = vec4(clamp((b * w + d * w + f * w + h * w + e) * rcp_w, 0.0, 1.0), 1.0);
}
@end

@program resample vs fs
