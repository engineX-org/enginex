// Screen space motion of the meshes for temporal antialiasing. A mesh is drawn with the
// jittered projection (so its edges fall where the colour pass drew them) and writes the clip space
// position of the pixel this frame minus where the same point was last frame, from the unjittered
// matrices, halved. The previous position comes from the instance's last world matrix and, for a
// skinned mesh, from its last bone palette. A masked mesh and a blended one go through the `_cut` shaders,
// which sample the base colour and drop the pixels the colour pass drops (blended: those under half
// opaque). The sky gets the motion of the camera turning alone.
// Instances: rows of the 3x4 world matrix, as in depth.glsl, this frame in 1 to 3 and last frame in 4 to 6.
@include skin_palette.glsl

@vs vs_static
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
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

@vs vs_skinned
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=9) in vec3 ppos;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
out vec3 v_cur;
out vec3 v_prev;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 r0, r1, r2, s0, s1, s2;
    skin_blend(sys_pal_base.x, joints, weights, r0, r1, r2);
    skin_blend(sys_pal_base.y, joints, weights, s0, s1, s2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec4 qp = vec4(dot(s0, pp), dot(s1, pp), dot(s2, pp), 1.0);
    vec4 wc = vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
    vec4 wp = vec4(dot(prev0, qp), dot(prev1, qp), dot(prev2, qp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 pc = prev_vp * wp;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(pc.xy, pc.w);
}
@end

@vs vs_skinned8
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=9) in vec3 ppos;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
layout(location=10) in vec4 joints1;
layout(location=11) in vec4 weights1;
out vec3 v_cur;
out vec3 v_prev;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 r0, r1, r2, s0, s1, s2;
    skin_blend8(sys_pal_base.x, joints, weights, joints1, weights1, r0, r1, r2);
    skin_blend8(sys_pal_base.y, joints, weights, joints1, weights1, s0, s1, s2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec4 qp = vec4(dot(s0, pp), dot(s1, pp), dot(s2, pp), 1.0);
    vec4 wc = vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
    vec4 wp = vec4(dot(prev0, qp), dot(prev1, qp), dot(prev2, qp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 pc = prev_vp * wp;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(pc.xy, pc.w);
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

@block fade_dither
// The 8 x 8 ordered dither of a fade: a threshold in (0, 1) for the pixel at `p` (`distance.zig`).
float fade_threshold(vec2 p) {
    ivec2 i = ivec2(p) & 7;
    int x = i.x ^ i.y;
    int y = i.y;
    int b = ((y & 1) << 5) | ((x & 1) << 4) | ((y & 2) << 2) | ((x & 2) << 1) | ((y & 4) >> 1) | ((x & 4) >> 2);
    return (float(b) + 0.5) / 64.0;
}
@end

@fs fs_fade
layout(binding=3) uniform sys_fs_fade {
    vec4 fade;             // x: the share of the mesh that is drawn
};
in vec3 v_cur;
in vec3 v_prev;
out vec4 frag_color;
@include_block fade_dither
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
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=8) in vec3 ppos;
layout(location=7) in vec2 uv0;
out vec3 v_cur;
out vec3 v_prev;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 wc = vec4(dot(inst0, p), dot(inst1, p), dot(inst2, p), 1.0);
    vec4 wp = vec4(dot(prev0, pp), dot(prev1, pp), dot(prev2, pp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 q = prev_vp * wp;
    v_uv = uv0;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
}
@end

@vs vs_skinned_cut
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=10) in vec3 ppos;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
layout(location=9) in vec2 uv0;
out vec3 v_cur;
out vec3 v_prev;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 r0, r1, r2, s0, s1, s2;
    skin_blend(sys_pal_base.x, joints, weights, r0, r1, r2);
    skin_blend(sys_pal_base.y, joints, weights, s0, s1, s2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec4 qp = vec4(dot(s0, pp), dot(s1, pp), dot(s2, pp), 1.0);
    vec4 wc = vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
    vec4 wp = vec4(dot(prev0, qp), dot(prev1, qp), dot(prev2, qp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 pc = prev_vp * wp;
    v_uv = uv0;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(pc.xy, pc.w);
}
@end

@vs vs_skinned8_cut
@glsl_options fixup_clipspace
layout(binding=0) uniform sys_vs_frame { mat4 view_proj; mat4 cur_vp; mat4 prev_vp; };
@include_block skin
layout(location=0) in vec3 pos;
layout(location=1) in vec4 inst0;
layout(location=2) in vec4 inst1;
layout(location=3) in vec4 inst2;
layout(location=4) in vec4 prev0;
layout(location=5) in vec4 prev1;
layout(location=6) in vec4 prev2;
layout(location=10) in vec3 ppos;
layout(location=7) in vec4 joints;
layout(location=8) in vec4 weights;
layout(location=11) in vec4 joints1;
layout(location=12) in vec4 weights1;
layout(location=9) in vec2 uv0;
out vec3 v_cur;
out vec3 v_prev;
out vec2 v_uv;
void main() {
    vec4 p = vec4(pos, 1.0);
    vec4 pp = vec4(ppos, 1.0);
    vec4 r0, r1, r2, s0, s1, s2;
    skin_blend8(sys_pal_base.x, joints, weights, joints1, weights1, r0, r1, r2);
    skin_blend8(sys_pal_base.y, joints, weights, joints1, weights1, s0, s1, s2);
    vec4 q = vec4(dot(r0, p), dot(r1, p), dot(r2, p), 1.0);
    vec4 qp = vec4(dot(s0, pp), dot(s1, pp), dot(s2, pp), 1.0);
    vec4 wc = vec4(dot(inst0, q), dot(inst1, q), dot(inst2, q), 1.0);
    vec4 wp = vec4(dot(prev0, qp), dot(prev1, qp), dot(prev2, qp), 1.0);
    gl_Position = view_proj * wc;
    vec4 c = cur_vp * wc;
    vec4 pc = prev_vp * wp;
    v_uv = uv0;
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(pc.xy, pc.w);
}
@end

@fs fs_cut
layout(binding=3) uniform sys_fs_cut {
    vec4 cut;              // alpha cutoff, the share of the mesh that is drawn (1: all of it), alpha factor of the material, 0
};
layout(binding=0) uniform texture2D base_tex;
layout(binding=0) uniform sampler smp;
@include_block fade_dither
in vec3 v_cur;
in vec3 v_prev;
in vec2 v_uv;
out vec4 frag_color;
void main() {
    if (cut.y < 1.0 && cut.y <= fade_threshold(gl_FragCoord.xy)) discard;
    if (texture(sampler2D(base_tex, smp), v_uv).a * cut.z < cut.x) discard;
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
@program velocity_skinned vs_skinned fs
@program velocity_static_fade vs_static fs_fade
@program velocity_skinned_fade vs_skinned fs_fade
@program velocity_sky vs_sky fs_sky
@program velocity_static_cut vs_static_cut fs_cut
@program velocity_skinned_cut vs_skinned_cut fs_cut
@program velocity_skinned8 vs_skinned8 fs
@program velocity_skinned8_fade vs_skinned8 fs_fade
@program velocity_skinned8_cut vs_skinned8_cut fs_cut
