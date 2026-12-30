@vs vs
layout(location=0) in vec2 pos;
void main() {
    gl_Position = vec4(pos, 0.0, 1.0);
}
@end

@fs fs
layout(binding=0) uniform depth_resolve_params {
    vec4 p;    // samples per pixel, 1 to keep the farthest sample (0: the nearest), 0, 0
};
layout(binding=0) uniform texture2DMS depth_ms;
layout(binding=0) uniform sampler fetch_smp;
@image_sample_type depth_ms unfilterable_float
@sampler_type fetch_smp nonfiltering
void main() {
    ivec2 c = ivec2(gl_FragCoord.xy);
    int n = int(p.x + 0.5);
    float d = texelFetch(sampler2DMS(depth_ms, fetch_smp), c, 0).r;
    for (int i = 1; i < n; i++) {
        float s = texelFetch(sampler2DMS(depth_ms, fetch_smp), c, i).r;
        d = p.y > 0.5 ? max(d, s) : min(d, s);
    }
    gl_FragDepth = d;
}
@end

@fs fs_copy
layout(binding=0) uniform texture2D depth_tex;
layout(binding=0) uniform sampler copy_smp;
@image_sample_type depth_tex unfilterable_float
@sampler_type copy_smp nonfiltering
void main() {
    gl_FragDepth = texelFetch(sampler2D(depth_tex, copy_smp), ivec2(gl_FragCoord.xy), 0).r;
}
@end

@program depth_resolve vs fs
@program depth_copy vs fs_copy
