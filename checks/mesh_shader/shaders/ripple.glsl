// Mesh programs of a game for the mesh shader tests: `ripple` moves its vertices and has depth and velocity
// programs and reads the engine's camera fields, `flat` draws with the engine's vertex stage, `clash` puts a texture
// on a binding the engine holds.
@include enginex/mesh.glsl

@block ripple_wave
layout(binding=1) uniform ripple_vs {
    float height;          // @range 0 1
};
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return world_pos + world_normal * height * sin(time + world_pos.x);
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block ripple_wave
@include_block enginex_vs
void main() {
    vec3 n = enginex_world_normal();
    enginex_emit(enginex_displace(enginex_world_pos(), n, time.x), n, enginex_world_tangent());
}
@end

@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block ripple_wave
@include_block enginex_vs
@end

@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
@include_block ripple_wave
@include_block enginex_vs
@end

@fs fs
@include_block enginex_fs
layout(binding=3) uniform ripple_fs {
    vec3 tint;             // @color
    vec3 sys_camera_pos;
    vec4 sys_sun_dir;
    mat4 sys_view;
    mat4 sys_inv_view_proj;
};
layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D foam;
layout(binding=0) uniform sampler smp;
out vec4 frag_color;
void main() {
    EnginexShade s;
    s.pos = v_pos;
    s.normal = normalize(v_nor);
    s.geo_normal = s.normal;
    vec4 eye = sys_view * sys_inv_view_proj * vec4(sys_camera_pos, 1.0);
    s.albedo = texture(sampler2D(base_tex, smp), v_uv).rgb * tint + texture(sampler2D(foam, smp), v_uv).rgb + eye.xyz * sys_sun_dir.w * 0.0;
    s.metallic = 0.0;
    s.roughness = 0.5;
    s.occlusion = 1.0;
    EnginexPixel px = enginex_pixel(v_pos);
    EnginexLit lit = enginex_light(s, px);
    frag_color = vec4(enginex_finish(enginex_fog(lit.color, v_pos, px), s, px, lit), 1.0);
}
@end

@fs fs_clash
layout(binding=5) uniform texture2D speckle;
layout(binding=0) uniform sampler smp;
in vec3 v_pos;
in vec3 v_nor;
in vec4 v_tan;
in vec2 v_uv;
out vec4 frag_color;
void main() {
    frag_color = texture(sampler2D(speckle, smp), v_uv);
}
@end

@program ripple vs fs
@program ripple_depth vs_depth enginex_fs_depth
@program ripple_velocity vs_velocity enginex_fs_velocity
@program flat enginex_vs_mesh fs
@program clash enginex_vs_mesh fs_clash
