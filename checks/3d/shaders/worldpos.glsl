// A fullscreen program of the worldpos check (`lighting/worldpos.zig`): the world position of each pixel, rebuilt
// from the scene's depth with the engine's camera fields, written as a colour the check reads back.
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
    mat4 sys_inv_view_proj;
    mat4 sys_view;
    vec3 sys_camera_pos;
    vec4 sys_sun_dir;
    vec2 sys_texel_depth;
    float sys_flip;
    float mode;            // 0: the world position, 1: the distance and view depth of the point and the sun's height
    vec4 scales[2];        // metres to colour of the position (xyz); of the distance and view depth (xy), and the scale of the sun's height (z)
    mat4 shift;            // moves the world position before mode 0 writes it
};
layout(binding=0) uniform texture2D depth;
layout(binding=0) uniform sampler smp;
@image_sample_type depth unfilterable_float
@sampler_type smp nonfiltering
in vec2 uv;
out vec4 frag_color;

void main() {
    ivec2 size = ivec2(1.0 / sys_texel_depth + 0.5);
    ivec2 p = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    float d = texelFetch(sampler2D(depth, smp), p, 0).r;
    vec2 q = (vec2(p) + 0.5) / vec2(size);
    vec2 ndc = vec2(q.x * 2.0 - 1.0, sys_flip > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0);
    vec4 w = sys_inv_view_proj * vec4(ndc, d, 1.0);
    vec3 world = w.xyz / w.w;
    if (mode < 0.5) {
        vec3 s = (shift * vec4(world, 1.0)).xyz;
        frag_color = vec4(s * scales[0].xyz + 0.5, 1.0);
    } else {
        float dist = length(world - sys_camera_pos);
        float view_depth = -(sys_view * vec4(world, 1.0)).z;
        frag_color = vec4(dist * scales[1].x, view_depth * scales[1].y, sys_sun_dir.y * scales[1].z + 0.5, 1.0);
    }
}
@end

@program worldpos vs fs
