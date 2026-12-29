// The copies a transparent pass with `scene_copy` takes before its meshes draw: the lit scene colour and the depth
// as an r32f image, texel for texel, which mesh shaders read as `sys_scene_color` and `sys_scene_depth`.
@vs vs
layout(location=0) in vec2 pos;
void main() {
    gl_Position = vec4(pos, 0.0, 1.0);
}
@end

@fs fs
layout(binding=0) uniform texture2D color_tex;
layout(binding=1) uniform texture2D depth_tex;
layout(binding=0) uniform sampler fetch_smp;
@image_sample_type color_tex unfilterable_float
@image_sample_type depth_tex unfilterable_float
@sampler_type fetch_smp nonfiltering
layout(location=0) out vec4 out_color;
layout(location=1) out vec4 out_depth;
void main() {
    ivec2 p = ivec2(gl_FragCoord.xy);
    out_color = texelFetch(sampler2D(color_tex, fetch_smp), p, 0);
    out_depth = vec4(texelFetch(sampler2D(depth_tex, fetch_smp), p, 0).r, 0.0, 0.0, 1.0);
}
@end

@program scene_copy vs fs
