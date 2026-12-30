@include enginex/mesh.glsl

@fs fs
@include_block enginex_fs
layout(binding=3) uniform depthresolve_water_fs {
    float fade;            // @range 0.01 4
};
out vec4 frag_color;
void main() {
    EnginexPixel px = enginex_pixel(v_pos);
    float a = 1.0;
    if (enginex_scene_depth_input() > 0.5) a = clamp((enginex_scene_depth(enginex_screen_uv()) - px.view_depth) / fade, 0.0, 1.0);
    frag_color = vec4(0.0, 0.0, 1.0, a);
}
@end

@program depthresolve_water enginex_vs_mesh fs
