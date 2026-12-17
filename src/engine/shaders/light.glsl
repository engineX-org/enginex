// One additive quad per Light2D: linear radial falloff, optional hard shadows from up to 48 rects.
@vs vs
layout(binding=0) uniform vs_params { vec4 xform; };
in vec2 pos;
out vec2 wpos;
void main() {
    gl_Position = vec4(pos * xform.xy + xform.zw, 0.0, 1.0);
    wpos = pos;
}
@end
@fs fs
layout(binding=1) uniform fs_params {
    vec4 light;        // world xy, radius, shadow amount (0 = no shadows)
    vec4 color;        // rgb * energy
    vec4 count;        // x = occluder count
    vec4 occ[48];      // min xy, max xy (world)
};
in vec2 wpos;
out vec4 frag_color;
bool hits(vec2 a, vec2 b, vec4 r) {
    vec2 d = b - a;
    vec2 inv = 1.0 / (d + vec2(1e-6));
    vec2 t0 = (r.xy - a) * inv;
    vec2 t1 = (r.zw - a) * inv;
    vec2 tmin = min(t0, t1);
    vec2 tmax = max(t0, t1);
    float enter = max(tmin.x, tmin.y);
    float exit_ = min(tmax.x, tmax.y);
    return exit_ >= max(enter, 0.0) && enter <= 1.0;
}
void main() {
    float d = length(wpos - light.xy) / light.z;
    float fall = clamp(1.0 - d, 0.0, 1.0);
    if (fall <= 0.0) discard;
    if (light.w > 0.0) {
        int n = int(count.x);
        for (int i = 0; i < 48; i++) {
            if (i >= n) break;
            if (hits(light.xy, wpos, occ[i])) { fall *= 1.0 - light.w; break; }
        }
    }
    frag_color = vec4(color.rgb * fall, 1.0);
}
@end
@program light vs fs
