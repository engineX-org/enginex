// A mesh shader for the `meshlook` check that reads the entity's own values: the top of the mesh leans along x by
// `inst_params.x` metres per metre of its height, it glows green by `v_params.y`, `v_tint` is its colour, and
// the material's `rim` is added to every mesh that draws with it.
@include enginex/mesh.glsl

@block bend_lean
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return world_pos + vec3(inst_params.x * pos.y, 0.0, 0.0);
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block enginex_vs
@include_block bend_lean
void main() {
    vec3 n = enginex_world_normal();
    enginex_emit(enginex_displace(enginex_world_pos(), n, time.x), n, enginex_world_tangent());
}
@end

@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block enginex_vs
@include_block bend_lean
@end

@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
@include_block enginex_vs
@include_block bend_lean
@end

@fs fs
@include_block enginex_fs
layout(binding=3) uniform bend_fs {
    vec3 rim;              // @color
};
out vec4 frag_color;
void main() {
    enginex_fade();
    EnginexShade s;
    s.pos = v_pos;
    s.normal = normalize(gl_FrontFacing ? v_nor : -v_nor);
    s.geo_normal = s.normal;
    s.albedo = v_tint.rgb;
    s.metallic = 0.0;
    s.roughness = 0.8;
    s.occlusion = 1.0;
    EnginexPixel px = enginex_pixel(v_pos);
    EnginexLit lit = enginex_light(s, px);
    vec3 color = lit.color + vec3(0.0, 0.05 * v_params.y, 0.0) + rim;
    color = enginex_fog(color, v_pos, px);
    frag_color = vec4(enginex_finish(color, s, px, lit), 1.0);
}
@end

@program bend vs fs
@program bend_depth vs_depth enginex_fs_depth
@program bend_velocity vs_velocity enginex_fs_velocity
