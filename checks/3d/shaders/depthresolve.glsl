@vs vs
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
@end

@fs fs
layout(binding=1) uniform depthresolve_fs {
    float mode;
};
layout(binding=0) uniform texture2D color;
layout(binding=1) uniform texture2D depth;
layout(binding=0) uniform sampler smp;
@image_sample_type color unfilterable_float
@image_sample_type depth unfilterable_float
@sampler_type smp nonfiltering
out vec4 frag_color;

void main() {
    ivec2 p = ivec2(gl_FragCoord.xy);
    vec3 c = texelFetch(sampler2D(color, smp), p, 0).rgb;
    float d = texelFetch(sampler2D(depth, smp), p, 0).r;
    frag_color = mode > 0.5 ? vec4(clamp(c, 0.0, 1.0), 1.0) : vec4(clamp(c.r, 0.0, 1.0), 0.0, d < 1.0 ? 1.0 : 0.0, 1.0);
}
@end

@program depthresolve vs fs
