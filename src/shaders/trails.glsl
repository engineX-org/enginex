// Draws trails as camera facing ribbons: a strip of quads that follows a path, `look.x` metres wide (times a
// curve over the length), coloured by a ramp over the length, with a texture whose x runs from the head
// to the tail and whose y runs across the strip.
//
// `u` is how far along the trail a point is: 0 at the head, 1 at the tail, which is the age of the point in
// trail lifetimes. The width curve, the colour ramp and the texture all follow it, so a trail that stops
// shrinks and fades as one.
//
// Two ways to make the path. `vs_ribbon` takes a strip of vertices that the CPU built (the `Trail3D`
// component: its history is a short list of positions). `vs_part` makes the strip of one particle from the
// ring of positions in `hist` (see particles_trail.glsl): one instance per particle, two vertices per point.
// The `_vel` shaders draw the same strips into the velocity target for temporal antialiasing: a point of the
// path stays where it is in the world, so only the head moves.
@block look
layout(binding=0) uniform tl_vs {
    mat4 view_proj;
    vec4 cam_pos;       // xyz: the camera's place, w: 1 for an orthographic camera
    vec4 cam_right;     // xyz: the camera's right axis
    vec4 cam_fwd;       // xyz: the axis the camera looks along
    vec4 look;          // width in metres, energy, repeats of the texture over the length
    vec4 curve;         // width over the length at 0, 1/3, 2/3 and 1
    vec4 ramp[4];       // linear colour over the length at 0, 1/3, 2/3 and 1
};

float widthAt(float u) {
    float x = clamp(u, 0.0, 1.0) * 3.0;
    return dot(curve, max(vec4(0.0), vec4(1.0) - abs(vec4(x) - vec4(0.0, 1.0, 2.0, 3.0))));
}

vec4 colorAt(float u) {
    float x = clamp(u, 0.0, 1.0) * 3.0;
    int k = min(int(x), 2);
    vec4 c = mix(ramp[k], ramp[k + 1], x - float(k));
    return vec4(c.rgb * look.y, c.a);
}

// The side the strip is wide along at `p`, where the path runs along `t`.
vec3 sideOf(vec3 p, vec3 t) {
    vec3 to_cam = cam_pos.w > 0.5 ? -cam_fwd.xyz : normalize(cam_pos.xyz - p);
    vec3 s = cross(t, to_cam);
    float l = length(s);
    return l > 1e-6 ? s / l : cam_right.xyz;
}
@end

@block shade
// The colour at `uv` of a strip, before the fade at surfaces.
vec4 shaded(vec2 uv, vec4 col) {
    if (shape.x > 0.5) {
        col *= texture(sampler2D(tex, tex_smp), uv);
    } else {
        float d = abs(uv.y * 2.0 - 1.0);
        col.a *= 1.0 - smoothstep(1.0 - max(shape.y, 1e-3), 1.0, d);
    }
    return col;
}
@end

// ---------------------------------------------------------------------------------------- strips from the CPU

@vs vs_ribbon
@glsl_options fixup_clipspace
@include_block look
layout(location=0) in vec4 a_pos;       // xyz: the point of the path, w: u
layout(location=1) in vec4 a_dir;       // xyz: the way the path runs there, w: -1 or 1, the side of the strip
layout(location=2) in vec4 a_move;      // xyz: how far the point moved since the last frame
out vec2 v_uv;
out vec4 v_color;
out float v_depth;

void main() {
    vec3 p = a_pos.xyz + sideOf(a_pos.xyz, a_dir.xyz) * (a_dir.w * 0.5 * look.x * widthAt(a_pos.w));
    gl_Position = view_proj * vec4(p, 1.0);
    v_uv = vec2(a_pos.w * look.z, a_dir.w * 0.5 + 0.5);
    v_color = colorAt(a_pos.w);
    v_depth = dot(p - cam_pos.xyz, cam_fwd.xyz);
}
@end

@vs vs_ribbon_vel
@glsl_options fixup_clipspace
@include_block look
layout(binding=2) uniform tl_vel {
    mat4 cur_vp;        // the projections without the jitter
    mat4 prev_vp;
};
layout(location=0) in vec4 a_pos;
layout(location=1) in vec4 a_dir;
layout(location=2) in vec4 a_move;
out vec2 v_uv;
out vec4 v_color;
out vec3 v_cur;
out vec3 v_prev;

void main() {
    vec3 p = a_pos.xyz + sideOf(a_pos.xyz, a_dir.xyz) * (a_dir.w * 0.5 * look.x * widthAt(a_pos.w));
    gl_Position = view_proj * vec4(p, 1.0);
    vec4 c = cur_vp * vec4(p, 1.0);
    vec4 q = prev_vp * vec4(p - a_move.xyz, 1.0);
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
    v_uv = vec2(a_pos.w * look.z, a_dir.w * 0.5 + 0.5);
    v_color = colorAt(a_pos.w);
}
@end

// ---------------------------------------------------------------------------------------- strips of particles

@block part
layout(binding=3) uniform tp_vs {
    vec4 state;     // width of the state images, number of particles, points per particle, slot of the newest point
    vec4 clock;     // time of the frame on the emitter's clock, the clock after the last step, trail lifetime, width of the history image
    vec4 xf0;       // the emitter's matrix, three rows: local coordinates move the trail with it, else identity
    vec4 xf1;
    vec4 xf2;
    vec4 scale;     // minimum and maximum scale of a particle, seconds to move the head back (smooth motion between ticks)
    vec4 scale_curve;   // size over the life at 0, 1/3, 2/3 and 1
    vec4 pramp[4];  // the particle's colour over its life
};
layout(binding=0) uniform texture2D st_a;
layout(binding=1) uniform texture2D st_b;
layout(binding=2) uniform texture2D st_c;
layout(binding=3) uniform texture2D hist;
layout(binding=0) uniform sampler st_smp;
@image_sample_type st_a unfilterable_float
@image_sample_type st_b unfilterable_float
@image_sample_type st_c unfilterable_float
@image_sample_type hist unfilterable_float
@sampler_type st_smp nonfiltering

vec4 g_head;        // xyz: the head in the space of the particles, w: its age at the time of the frame
vec3 g_vel;         // its velocity in the space of the particles
float g_life;
float g_rand;
float g_cut;        // the time before which the strip does not reach
float g_span;       // length of the strip in time
int g_first;        // the first point (counted from the head) that is cut off
bool g_birth_cut;   // the cut is the birth of the particle, not the end of the trail's lifetime

// Point `s` of the path: 0 is the head, then the points of the ring, newest first. xyz in the space of the
// particles, w the time.
vec4 pointAt(int s, int i) {
    if (s == 0) return vec4(g_head.xyz, clock.x);
    int k = int(state.z + 0.5);
    int slot = int(state.w + 0.5) - (s - 1);
    slot += slot < 0 ? k : 0;
    int idx = i * k + slot;
    int hw = int(clock.w + 0.5);
    return texelFetch(sampler2D(hist, st_smp), ivec2(idx % hw, idx / hw), 0);
}

// The point of the path at `s`, with everything the cut takes off pulled onto the cut.
vec4 effAt(int s, int i) {
    if (s < g_first) return pointAt(s, i);
    vec4 a = pointAt(g_first - 1, i);
    vec4 b = pointAt(g_first, i);
    float f = g_birth_cut ? 0.0 : clamp((a.w - g_cut) / max(a.w - b.w, 1e-6), 0.0, 1.0);
    return vec4(mix(a.xyz, b.xyz, f), g_cut);
}

// Sets up the particle of this instance: false when it is dead.
bool strip(int i) {
    int w = int(state.x + 0.5);
    ivec2 at = ivec2(i % w, i / w);
    vec4 a = texelFetch(sampler2D(st_a, st_smp), at, 0);
    vec4 c = texelFetch(sampler2D(st_c, st_smp), at, 0);
    float life = c.x;
    if (float(i) >= state.y || a.w < 0.0 || a.w >= life) return false;
    vec4 b = texelFetch(sampler2D(st_b, st_smp), at, 0);
    float age = a.w;
    float back = scale.w;
    g_head = vec4(a.xyz - b.xyz * min(back, age), age - back);
    g_vel = b.xyz;
    g_life = life;
    g_rand = c.y;
    float len = max(clock.z, 1e-4);
    float birth = clock.y - age;
    g_birth_cut = birth > clock.x - len;
    g_cut = max(birth, clock.x - len);
    g_span = max(clock.x - g_cut, 1e-4);
    int k = int(state.z + 0.5);
    int lo = 1;
    int hi = k + 1;
    for (int n = 0; n < 7; n++) {
        if (lo >= hi) break;
        int mid = (lo + hi) / 2;
        if (pointAt(mid, i).w < g_cut) hi = mid; else lo = mid + 1;
    }
    g_first = lo;
    return true;
}

// The vertex of the strip: `p` the world place, `wmove` the world velocity of the head (0 elsewhere), `u`, and
// the colour. False for a dead particle.
bool stripVertex(out vec3 p, out vec3 wmove, out float u, out vec4 col) {
    p = vec3(0.0);
    wmove = vec3(0.0);
    u = 0.0;
    col = vec4(0.0);
    int i = gl_InstanceIndex;
    if (!strip(i)) return false;
    int k = int(state.z + 0.5);
    int s = gl_VertexIndex / 2;
    float side = (gl_VertexIndex % 2 == 0) ? -1.0 : 1.0;
    int smax = g_first <= k ? g_first : k;
    int sv = min(s, smax);
    vec4 e = effAt(sv, i);
    vec3 lt = effAt(max(sv - 1, 0), i).xyz - effAt(min(sv + 1, smax), i).xyz;
    vec3 wp = vec3(dot(xf0.xyz, e.xyz) + xf0.w, dot(xf1.xyz, e.xyz) + xf1.w, dot(xf2.xyz, e.xyz) + xf2.w);
    vec3 wt = vec3(dot(xf0.xyz, lt), dot(xf1.xyz, lt), dot(xf2.xyz, lt));
    u = clamp((clock.x - e.w) / g_span, 0.0, 1.0);

    float t = clamp(g_head.w / g_life, 0.0, 1.0);
    float x = t * 3.0;
    int kk = min(int(x), 2);
    vec4 pc = mix(pramp[kk], pramp[kk + 1], x - float(kk));
    float sc = dot(scale_curve, max(vec4(0.0), vec4(1.0) - abs(vec4(x) - vec4(0.0, 1.0, 2.0, 3.0))));
    float sz = mix(scale.x, scale.y, g_rand) * sc;
    float dissolve = clamp((g_life - g_head.w) / max(clock.z, 1e-4), 0.0, 1.0);
    col = colorAt(u) * pc;
    col.a *= dissolve;

    float wd = look.x * widthAt(u) * sz;
    p = wp + sideOf(wp, wt) * (side * 0.5 * wd);
    if (s == 0) wmove = vec3(dot(xf0.xyz, g_vel), dot(xf1.xyz, g_vel), dot(xf2.xyz, g_vel));
    return true;
}
@end

@vs vs_part
@glsl_options fixup_clipspace
@include_block look
@include_block part
out vec2 v_uv;
out vec4 v_color;
out float v_depth;

void main() {
    vec3 p;
    vec3 wmove;
    float u;
    vec4 col;
    if (!stripVertex(p, wmove, u, col)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        v_depth = 0.0;
        return;
    }
    gl_Position = view_proj * vec4(p, 1.0);
    v_uv = vec2(u * look.z, float(gl_VertexIndex % 2));
    v_color = col;
    v_depth = dot(p - cam_pos.xyz, cam_fwd.xyz);
}
@end

@vs vs_part_vel
@glsl_options fixup_clipspace
@include_block look
@include_block part
layout(binding=2) uniform tl_vel {
    mat4 cur_vp;
    mat4 prev_vp;
};
layout(binding=4) uniform tp_move {
    vec4 move;      // x: seconds the head moved since the last frame
};
out vec2 v_uv;
out vec4 v_color;
out vec3 v_cur;
out vec3 v_prev;

void main() {
    vec3 p;
    vec3 wmove;
    float u;
    vec4 col;
    if (!stripVertex(p, wmove, u, col)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        v_cur = vec3(0.0, 0.0, 1.0);
        v_prev = vec3(0.0, 0.0, 1.0);
        return;
    }
    gl_Position = view_proj * vec4(p, 1.0);
    vec4 c = cur_vp * vec4(p, 1.0);
    vec4 q = prev_vp * vec4(p - wmove * move.x, 1.0);
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
    v_uv = vec2(u * look.z, float(gl_VertexIndex % 2));
    v_color = col;
}
@end

// ---------------------------------------------------------------------------------------- fragments

@fs fs_ribbon
layout(binding=1) uniform tl_fs {
    vec4 shape;     // 1 when the texture is used, softness of the edges across the strip
    vec4 soft;      // distance over which the strip fades out towards a surface (0 or less: no fade), near, far, 1 when the scene depth is bound
    vec4 depth_px;  // size of the depth image over the size of the target
};
layout(binding=4) uniform texture2D tex;
layout(binding=1) uniform sampler tex_smp;
layout(binding=5) uniform texture2D scene_depth;
layout(binding=2) uniform sampler depth_smp;
@image_sample_type scene_depth unfilterable_float
@sampler_type depth_smp nonfiltering
@include_block shade
in vec2 v_uv;
in vec4 v_color;
in float v_depth;
out vec4 frag_color;

void main() {
    vec4 col = shaded(v_uv, v_color);
    if (soft.x > 0.0 && soft.w > 0.5) {
        float d = texelFetch(sampler2D(scene_depth, depth_smp), ivec2(gl_FragCoord.xy * depth_px.xy), 0).r;
        float z = soft.y * soft.z / (soft.z - d * (soft.z - soft.y));
        col.a *= clamp((z - v_depth) / soft.x, 0.0, 1.0);
    }
    if (col.a <= 0.0) discard;
    frag_color = col;
}
@end

@fs fs_ribbon_vel
layout(binding=1) uniform tl_fs {
    vec4 shape;
    vec4 soft;
    vec4 depth_px;
};
layout(binding=4) uniform texture2D tex;
layout(binding=1) uniform sampler tex_smp;
@include_block shade
in vec2 v_uv;
in vec4 v_color;
in vec3 v_cur;
in vec3 v_prev;
out vec4 frag_color;

void main() {
    vec4 col = shaded(v_uv, v_color);
    if (col.a <= 0.0) discard;
    vec2 a = v_cur.xy / v_cur.z;
    vec2 b = v_prev.z > 1e-5 ? v_prev.xy / v_prev.z : a;
    frag_color = vec4((a - b) * 0.5, 0.0, min(col.a, 1.0));
}
@end

@program trail_ribbon vs_ribbon fs_ribbon
@program trail_ribbon_velocity vs_ribbon_vel fs_ribbon_vel
@program trail_particles vs_part fs_ribbon
@program trail_particles_velocity vs_part_vel fs_ribbon_vel
