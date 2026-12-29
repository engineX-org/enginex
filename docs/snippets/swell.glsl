@include enginex/mesh.glsl

@block swell_wave
layout(binding=1) uniform swell_vs {
    float height;          // @range 0 1
};
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return world_pos + vec3(0.0, height * sin(world_pos.x + time), 0.0);
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block swell_wave
@include_block enginex_vs
void main() {
    vec3 wp = enginex_world_pos();
    float slope = height * cos(wp.x + time.x);
    vec3 n = normalize(vec3(-slope, 1.0, 0.0));
    enginex_emit(enginex_displace(wp, n, time.x), n, enginex_world_tangent());
}
@end

@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block swell_wave
@include_block enginex_vs
@end

@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
@include_block swell_wave
@include_block enginex_vs
@end

@fs fs
@include_block enginex_fs
layout(binding=3) uniform swell_fs {
    vec3 deep;             // @color
};
out vec4 frag_color;
void main() {
    EnginexShade s;
    s.pos = v_pos;
    s.normal = normalize(v_nor);
    s.geo_normal = s.normal;
    s.albedo = deep;
    s.metallic = 0.0;
    s.roughness = 0.2;
    s.occlusion = 1.0;
    EnginexPixel px = enginex_pixel(v_pos);
    EnginexLit lit = enginex_light(s, px);
    vec3 behind = deep;
    if (enginex_scene_inputs() > 0.5) {
        vec2 uv = enginex_screen_uv() + s.normal.xz * 0.02;
        float water = max(enginex_scene_depth(uv) - px.view_depth, 0.0);
        behind = mix(deep, enginex_scene_color(uv), exp(-water));
    }
    vec3 color = enginex_fog(behind + lit.color, v_pos, px);
    frag_color = vec4(enginex_finish(color, s, px, lit), 1.0);
}
@end

@program swell vs fs
@program swell_depth vs_depth enginex_fs_depth
@program swell_velocity vs_velocity enginex_fs_velocity
