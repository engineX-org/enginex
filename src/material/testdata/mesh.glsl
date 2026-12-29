@include enginex/mesh.glsl
@block lift
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return world_pos + world_normal * sin(time);
}
@end
@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block lift
@include_block enginex_vs
@end
@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
@include_block lift
@include_block enginex_vs
@end
@fs fs
@include_block enginex_fs
layout(binding=3) uniform look { vec3 tint; };
out vec4 frag_color;
void main() {
    vec2 uv = enginex_screen_uv();
    frag_color = vec4(tint * enginex_scene_color(uv) * enginex_scene_depth(uv), 1.0);
}
@end
@program lit enginex_vs_mesh fs
@program lit_depth vs_depth enginex_fs_depth
@program lit_velocity vs_velocity enginex_fs_velocity
