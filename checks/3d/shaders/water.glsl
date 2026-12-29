// A water surface for the `water` check: waves that move the vertices, the engine's lighting on the surface,
// and the scene behind it refracted and darkened by the depth of water it crosses.
@include enginex/mesh.glsl

@block water_wave
layout(binding=1) uniform water_vs {
    float wave_height;     // @range 0 1
    float wave_length;     // @range 0.5 20
    float wave_speed;      // @range 0 4
};

// The height of the surface above its rest point, and its slope along x and z.
vec3 water_wave(vec2 xz, float t) {
    float k = 6.2831853 / wave_length;
    float a = k * (xz.x + 0.6 * xz.y) - wave_speed * t;
    float b = k * 1.7 * (0.8 * xz.x - xz.y) - 1.3 * wave_speed * t;
    float h = wave_height * (sin(a) + 0.5 * sin(b));
    float dx = wave_height * k * (cos(a) + 0.5 * 1.7 * 0.8 * cos(b));
    float dz = wave_height * k * (0.6 * cos(a) - 0.5 * 1.7 * cos(b));
    return vec3(h, dx, dz);
}

vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return world_pos + vec3(0.0, water_wave(world_pos.xz, time).x, 0.0);
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block water_wave
@include_block enginex_vs
void main() {
    vec3 wp = enginex_world_pos();
    vec3 w = water_wave(wp.xz, time.x);
    vec3 n = normalize(vec3(-w.y, 1.0, -w.z));
    enginex_emit(enginex_displace(wp, n, time.x), n, vec4(1.0, 0.0, 0.0, 1.0));
}
@end

@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block water_wave
@include_block enginex_vs
@end

@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
@include_block water_wave
@include_block enginex_vs
@end

@fs fs
@include_block enginex_fs
layout(binding=3) uniform water_fs {
    vec3 deep_color;       // @color
    float absorb;          // @range 0 4
    float refract_strength;   // @range 0 0.2
    float roughness;       // @range 0 1
};
out vec4 frag_color;
void main() {
    enginex_fade();
    EnginexShade s;
    s.pos = v_pos;
    s.normal = normalize(gl_FrontFacing ? v_nor : -v_nor);
    s.geo_normal = s.normal;
    s.albedo = deep_color;
    s.metallic = 0.0;
    s.roughness = roughness;
    s.occlusion = 1.0;
    EnginexPixel px = enginex_pixel(v_pos);
    EnginexLit lit = enginex_light(s, px);

    // The scene behind the surface, moved by the slope of the waves, seen through `thickness` metres of water.
    vec3 behind = deep_color;
    if (enginex_scene_inputs() > 0.5) {
        vec2 uv = enginex_screen_uv() + s.normal.xz * refract_strength;
        float thickness = max(enginex_scene_depth(uv) - px.view_depth, 0.0);
        behind = mix(deep_color, enginex_scene_color(uv), exp(-absorb * thickness));
    }
    vec3 color = behind * 0.6 + lit.color;
    color = enginex_fog(color, v_pos, px);
    frag_color = vec4(enginex_finish(color, s, px, lit), 1.0);
}
@end

@program water vs fs
@program water_depth vs_depth enginex_fs_depth
@program water_velocity vs_velocity enginex_fs_velocity
