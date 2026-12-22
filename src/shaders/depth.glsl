// Depth-only draws of meshes: the depth prepass and every shadow map. A mesh is drawn with one
// 3x4 matrix per instance (rows in `inst0..2`). A skinned mesh blends its vertex by the bone
// palette, 3 rows of a 3x4 matrix per joint.
@include skin_palette.glsl

@vs vs_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
void main() {
    vec4 p = vec4(pos, 1.0);
    gl_Position = view_proj * vec4(dot(inst0, p), dot(inst1, p), dot(inst2, p), 1.0);
}
@end

@vs vs_skinned
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 joints;
layout(location=5) in vec4 weights;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 r0, r1, r2;
    skin_blend(sys_pal_base.x, joints, weights, r0, r1, r2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    gl_Position = view_proj * vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
}
@end

@vs vs_skinned8
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 joints;
layout(location=5) in vec4 weights;
layout(location=6) in vec4 joints1;
layout(location=7) in vec4 weights1;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 r0, r1, r2;
    skin_blend8(sys_pal_base.x, joints, weights, joints1, weights1, r0, r1, r2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    gl_Position = view_proj * vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
}
@end

@fs fs
void main() {
}
@end

// A mesh in the middle of a fade (`distance.zig`): the pixels the pixel shader of the colour pass draws.
@fs fs_fade
layout(binding=2) uniform sys_fs_fade {
    vec4 fade;             // x: the share of the mesh that is drawn
};
// The 8 x 8 ordered dither of a fade: a threshold in (0, 1) for the pixel at `p` (`distance.zig`).
float fade_threshold(vec2 p) {
    ivec2 i = ivec2(p) & 7;
    int x = i.x ^ i.y;
    int y = i.y;
    int b = ((y & 1) << 5) | ((x & 1) << 4) | ((y & 2) << 2) | ((x & 2) << 1) | ((y & 4) >> 1) | ((x & 4) >> 2);
    return (float(b) + 0.5) / 64.0;
}
void main() {
    if (fade.x <= fade_threshold(gl_FragCoord.xy)) discard;
}
@end

@program depth_static vs_static fs
@program depth_skinned vs_skinned fs
@program depth_static_fade vs_static fs_fade
@program depth_skinned_fade vs_skinned fs_fade
@program depth_skinned8 vs_skinned8 fs
@program depth_skinned8_fade vs_skinned8 fs_fade
