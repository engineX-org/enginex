// Screen space motion of the meshes for temporal antialiasing. A mesh is drawn with the
// jittered projection (so its edges fall where the colour pass drew them) and writes the clip space
// position of the pixel this frame minus where the same point was last frame, from the unjittered
// matrices, halved. The previous position comes from the instance's last world matrix and, for a
// skinned mesh, from the skin cache's positions of the last frame. A masked mesh and a blended one go through the `_cut` shaders,
// which sample the base colour and drop the pixels the colour pass drops (blended: those under half
// opaque). The sky gets the motion of the camera turning alone.
// Instances: rows of the 3x4 world matrix, as in depth.glsl, this frame in 1 to 3 and last frame in 4 to 6.

@include enginex/fade.glsl
@include enginex/uv.glsl

@vs vs_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
precise gl_Position;
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=7) in vec3 ppos;
out vec3 v_cur;
out vec3 v_prev;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 wc = vec4(dot(inst0, p), dot(inst1, p), dot(inst2, p), 1.0);
    vec4 wp = vec4(dot(prev0, pp), dot(prev1, pp), dot(prev2, pp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 q = prev_vp * wp;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
}
@end

@fs fs
in vec3 v_cur;
in vec3 v_prev;
out vec4 frag_color;
void main() {
    vec2 a = v_cur.xy / v_cur.z;
    vec2 b = v_prev.z > 1e-5 ? v_prev.xy / v_prev.z : a;
    frag_color = vec4((a - b) * 0.5, 0.0, 1.0);
}
@end

@fs fs_fade
@include_block enginex_fs_fade
in vec3 v_cur;
in vec3 v_prev;
out vec4 frag_color;
void main() {
    if (fade.x <= fade_threshold(gl_FragCoord.xy)) discard;
    vec2 a = v_cur.xy / v_cur.z;
    vec2 b = v_prev.z > 1e-5 ? v_prev.xy / v_prev.z : a;
    frag_color = vec4((a - b) * 0.5, 0.0, 1.0);
}
@end

@vs vs_static_cut
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
precise gl_Position;
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=7) in vec2 uv0;
layout(location=8) in vec2 uv1;
layout(location=9) in vec4 color;
layout(location=10) in vec3 ppos;
layout(location=11) in vec4 inst_tint;
out vec3 v_cur;
out vec3 v_prev;
out vec2 v_uv;
out vec2 v_uv1;
out float v_alpha;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 wc = vec4(dot(inst0, p), dot(inst1, p), dot(inst2, p), 1.0);
    vec4 wp = vec4(dot(prev0, pp), dot(prev1, pp), dot(prev2, pp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 q = prev_vp * wp;
    v_uv = uv0;
    v_uv1 = uv1;
    v_alpha = color.a * inst_tint.a;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
}
@end

@fs fs_cut
layout(binding=3) uniform sys_fs_cut {
    vec4 cut;              // alpha cutoff, the share of the mesh that is drawn (1: all of it), alpha factor of the material, 0
    vec4 uv_map[2];        // the base colour texture's rows of enginex/mesh.glsl's uv_map
};
layout(binding=0) uniform texture2D base_tex;
layout(binding=0) uniform sampler smp;
@include_block enginex_dither
in vec3 v_cur;
in vec3 v_prev;
in vec2 v_uv;
in vec2 v_uv1;
in float v_alpha;
out vec4 frag_color;
@include_block enginex_uv
void main() {
    if (cut.y < 1.0 && cut.y <= fade_threshold(gl_FragCoord.xy)) discard;
    if (texture(sampler2D(base_tex, smp), enginex_map_uv(uv_map[0], uv_map[1], v_uv, v_uv1)).a * v_alpha * cut.z < cut.x) discard;
    vec2 a = v_cur.xy / v_cur.z;
    vec2 b = v_prev.z > 1e-5 ? v_prev.xy / v_prev.z : a;
    frag_color = vec4((a - b) * 0.5, 0.0, 1.0);
}
@end

@vs vs_sky
layout(location=0) in vec2 pos;
out vec2 v_ndc;
void main() {
    gl_Position = vec4(pos, 1.0, 1.0);
    v_ndc = pos;
}
@end

@fs fs_sky
layout(binding=0) uniform sky_motion {
    mat4 turn;     // last frame's view rotation times the inverse of this frame's
    vec4 tans;     // tan of the half field of view: this frame x, y, last frame x, y
};
in vec2 v_ndc;
out vec4 frag_color;
void main() {
    vec3 d = vec3(v_ndc.x * tans.x, v_ndc.y * tans.y, -1.0);
    vec3 e = (turn * vec4(d, 0.0)).xyz;
    vec2 b = e.z < -1e-4 ? vec2(e.x / (-e.z) / tans.z, e.y / (-e.z) / tans.w) : v_ndc;
    frag_color = vec4((v_ndc - b) * 0.5, 0.0, 1.0);
}
@end

@program velocity_static vs_static fs
@program velocity_static_fade vs_static fs_fade
@program velocity_sky vs_sky fs_sky
@program velocity_static_cut vs_static_cut fs_cut
