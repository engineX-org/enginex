// Depth-only draws of meshes: the depth prepass and every shadow map. A mesh is drawn with one
// 3x4 matrix per instance (rows in `inst0..2`). A skinned mesh is drawn from its
// vertices in the skin cache (`skin.glsl`), like any other mesh.

@include enginex/fade.glsl

@vs vs_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; };
precise gl_Position;
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
void main() {
    vec4 p = vec4(pos, 1.0);
    gl_Position = view_proj * vec4(dot(inst0, p), dot(inst1, p), dot(inst2, p), 1.0);
}
@end

@fs fs
void main() {
}
@end

// A mesh in the middle of a fade (`distance.zig`): the pixels the pixel shader of the colour pass draws.
@fs fs_fade
@include_block enginex_fs_fade
void main() {
    if (fade.x <= fade_threshold(gl_FragCoord.xy)) discard;
}
@end

@program depth_static vs_static fs
@program depth_static_fade vs_static fs_fade
