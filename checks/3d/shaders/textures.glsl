@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, sys_flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@fs fs
layout(binding=1) uniform fs_params {
    vec4 sys_sky;
    vec2 sys_texel_ramp;
    vec2 sys_texel_radiance;
    vec2 sys_texel_sky;
};
layout(binding=0) uniform texture2D depth;
layout(binding=1) uniform texture2D ramp;
layout(binding=2) uniform texture2D ramp_nearest;
layout(binding=3) uniform texture2D grey_srgb;
layout(binding=4) uniform texture2D grey;
layout(binding=5) uniform texture2D radiance;
layout(binding=6) uniform texture2D checker;
layout(binding=7) uniform texture2D sky;
layout(binding=0) uniform sampler near_smp;
layout(binding=1) uniform sampler lin_smp;
@image_sample_type depth unfilterable_float
@sampler_type near_smp nonfiltering
in vec2 uv;
out vec4 frag_color;

const float PI = 3.14159265;

void main() {
    int band = int(uv.x * 10.0);
    vec3 c = vec3(0.0);
    if (band == 0) {
        c = vec3(texture(sampler2D(depth, near_smp), uv).r);
    } else if (band == 1) {
        c = texture(sampler2D(ramp, lin_smp), vec2(0.4, 0.5)).rgb;
    } else if (band == 2) {
        c = texture(sampler2D(ramp_nearest, near_smp), vec2(0.4, 0.5)).rgb;
    } else if (band == 3) {
        c = texture(sampler2D(grey_srgb, lin_smp), vec2(0.5)).rgb;
    } else if (band == 4) {
        c = texture(sampler2D(grey, lin_smp), vec2(0.5)).rgb;
    } else if (band == 5) {
        c = texture(sampler2D(radiance, lin_smp), vec2(0.5)).rgb / 8.0;
    } else if (band == 6) {
        c = textureLod(sampler2D(checker, lin_smp), vec2(0.125), 2.0).rgb;
    } else if (band == 7) {
        vec3 d = normalize(vec3(0.3, 0.8, -0.5));
        float lon = atan(d.x, -d.z) - sys_sky.y;
        vec2 q = vec2(lon / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
        c = textureLod(sampler2D(sky, lin_smp), q, 0.0).rgb * sys_sky.x / 8.0;
    } else if (band == 8) {
        c = vec3(sys_sky.w, sys_sky.z / 16.0, sys_sky.x / 4.0);
    } else {
        c = vec3(sys_texel_ramp.x, sys_texel_radiance.y, sys_texel_sky.x);
    }
    frag_color = vec4(c, 1.0);
}
@end

@vs vs_quad
layout(binding=0) uniform quad_vs { vec4 sys_xform; };
in vec2 pos;
in vec2 uv0;
out vec2 uv;
void main() {
    gl_Position = vec4(pos * sys_xform.xy + sys_xform.zw, 0.0, 1.0);
    uv = uv0;
}
@end

@fs fs_quad
layout(binding=1) uniform quad_fs {
    vec4 sys_sky;
    vec2 sys_texel_quad_ramp;
    vec2 sys_texel_quad_sky;
};
layout(binding=0) uniform texture2D quad_ramp;
layout(binding=1) uniform texture2D quad_sky;
layout(binding=0) uniform sampler quad_near_smp;
layout(binding=1) uniform sampler quad_lin_smp;
@sampler_type quad_near_smp nonfiltering
in vec2 uv;
out vec4 frag_color;

void main() {
    if (abs(uv.y - 0.5) > 0.05) discard;
    int band = int(uv.x * 4.0);
    vec3 c;
    if (band == 0) {
        c = texture(sampler2D(quad_ramp, quad_near_smp), vec2(0.6, 0.5)).rgb;
    } else if (band == 1) {
        c = texture(sampler2D(quad_ramp, quad_lin_smp), vec2(0.4, 0.5)).rgb;
    } else if (band == 2) {
        c = textureLod(sampler2D(quad_sky, quad_lin_smp), vec2(0.5, 0.25), 0.0).rgb * sys_sky.x / 8.0;
    } else {
        c = vec3(sys_texel_quad_ramp.x, sys_texel_quad_ramp.y, sys_texel_quad_sky.y);
    }
    frag_color = vec4(c, 1.0);
}
@end

@program textures vs fs
@program textures_quad vs_quad fs_quad
