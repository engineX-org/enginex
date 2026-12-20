// Draws the particles of one emitter as camera facing quads: one instance per particle, six vertices each,
// the state read from the three images of the simulation (see particles_sim.glsl). A dead particle collapses
// to a point outside the screen, so nothing it covers is shaded. The same quads are drawn into the velocity
// target (`vs_vel`, `fs_vel`) with their alpha as the weight, so temporal antialiasing reprojects the particles
// along their own motion and not along the motion of what lies behind them.
@block common
layout(binding=0) uniform pd_vs {
    mat4 view_proj;
    vec4 cam_right;     // xyz: the camera's right axis, w: width of the state images in texels
    vec4 cam_up;        // xyz: the camera's up axis, w: number of particles
    vec4 cam_pos;       // xyz: the camera's place, w: seconds to move a particle back (smooth motion between ticks)
    vec4 xf0;           // the emitter's matrix, three rows: local coordinates move the particles with it, else identity
    vec4 xf1;
    vec4 xf2;
    vec4 size;          // quad size, minimum and maximum scale
    vec4 scale_curve;   // size over the life at 0, 1/3, 2/3 and 1
    vec4 ramp[4];       // linear colour over the life at 0, 1/3, 2/3 and 1
    vec4 spin;          // angle at birth min and max, angular velocity min and max, in radians
    vec4 mode;          // 0 camera facing, 1 around the world's y axis, 2 stretched along the velocity; stretch per m/s; frames across, down
    vec4 anim;          // animation speed (cycles per life), animation offset spread, energy, 1 when the texture is used
};
layout(binding=0) uniform texture2D st_a;
layout(binding=1) uniform texture2D st_b;
layout(binding=2) uniform texture2D st_c;
layout(binding=0) uniform sampler st_smp;
@image_sample_type st_a unfilterable_float
@image_sample_type st_b unfilterable_float
@image_sample_type st_c unfilterable_float
@sampler_type st_smp nonfiltering

const vec2 corners[6] = vec2[6](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0));

// The particle of this instance: false when it is dead. `p` is the corner of the quad this vertex is, `wvel` the
// velocity in the world, `uv` and `col` what the fragment shader takes.
bool particle(out vec3 p, out vec3 wvel, out vec2 uv, out vec4 col) {
    p = vec3(0.0);
    wvel = vec3(0.0);
    uv = vec2(0.0);
    col = vec4(0.0);
    int i = gl_InstanceIndex;
    int w = int(cam_right.w);
    ivec2 at = ivec2(i % w, i / w);
    vec4 a = texelFetch(sampler2D(st_a, st_smp), at, 0);
    vec4 c = texelFetch(sampler2D(st_c, st_smp), at, 0);
    float life = c.x;
    if (float(i) >= cam_up.w || a.w < 0.0 || a.w >= life) return false;
    vec4 b = texelFetch(sampler2D(st_b, st_smp), at, 0);
    float age = a.w;
    vec3 lpos = a.xyz - b.xyz * min(cam_pos.w, age);
    vec3 wpos = vec3(dot(xf0.xyz, lpos) + xf0.w, dot(xf1.xyz, lpos) + xf1.w, dot(xf2.xyz, lpos) + xf2.w);
    wvel = vec3(dot(xf0.xyz, b.xyz), dot(xf1.xyz, b.xyz), dot(xf2.xyz, b.xyz));
    float t = clamp(age / life, 0.0, 1.0);

    float x = t * 3.0;
    int k = min(int(x), 2);
    float f = x - float(k);
    col = mix(ramp[k], ramp[k + 1], f);
    float sc = dot(scale_curve, max(vec4(0.0), vec4(1.0) - abs(vec4(x) - vec4(0.0, 1.0, 2.0, 3.0))));
    float sz = mix(size.z, size.w, c.y) * sc;

    vec2 corner = corners[gl_VertexIndex % 6];
    float ang = mix(spin.x, spin.y, c.z) + mix(spin.z, spin.w, c.w) * age;
    vec3 right;
    vec3 up;
    vec3 to_cam = normalize(cam_pos.xyz - wpos);
    int m = int(mode.x + 0.5);
    vec2 half_size = size.xy * 0.5 * sz;
    if (m == 2) {
        float speed = length(wvel);
        vec3 axis = speed > 1e-4 ? wvel / speed : cam_up.xyz;
        right = axis;
        up = normalize(cross(axis, to_cam));
        half_size.x += speed * mode.y * 0.5;
    } else {
        if (m == 1) {
            up = vec3(0.0, 1.0, 0.0);
            right = normalize(cross(up, to_cam));
        } else {
            right = cam_right.xyz;
            up = cam_up.xyz;
        }
        float cs = cos(ang);
        float sn = sin(ang);
        vec3 r2 = right * cs + up * sn;
        up = up * cs - right * sn;
        right = r2;
    }
    p = wpos + right * (corner.x * half_size.x) + up * (corner.y * half_size.y);

    uv = corner * 0.5 + 0.5;
    float nf = mode.z * mode.w;
    if (anim.w > 0.5) {
        uv.y = 1.0 - uv.y;
        if (nf > 1.0) {
            float fr = floor(fract(t * anim.x + c.w * anim.y) * nf);
            float fx = mod(fr, mode.z);
            float fy = floor(fr / mode.z);
            uv = (vec2(fx, fy) + uv) / vec2(mode.z, mode.w);
        }
    }
    col = vec4(col.rgb * anim.z, col.a);
    return true;
}
@end

@block shape
layout(binding=1) uniform pd_fs {
    vec4 shape;     // 0 soft disc, 1 square, 2 texture; softness of the disc's edge
    vec4 soft;      // distance over which the particle fades out towards a surface (0 or less: no fade), near, far, 1 when the scene depth is bound
    vec4 depth_px;  // size of the depth image over the size of the target, and the size of the target
};
layout(binding=3) uniform texture2D tex;
layout(binding=1) uniform sampler tex_smp;

// The coverage of the particle at `uv`, before the fade.
vec4 shaded(vec2 uv, vec4 col) {
    if (shape.x > 1.5) {
        col *= texture(sampler2D(tex, tex_smp), uv);
    } else if (shape.x < 0.5) {
        float d = length(uv * 2.0 - 1.0);
        col.a *= 1.0 - smoothstep(1.0 - max(shape.y, 1e-3), 1.0, d);
    }
    return col;
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block common
out vec2 v_uv;
out vec4 v_color;
out float v_depth;

void main() {
    vec3 p;
    vec3 wvel;
    vec2 uv;
    vec4 col;
    if (!particle(p, wvel, uv, col)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        v_depth = 0.0;
        return;
    }
    gl_Position = view_proj * vec4(p, 1.0);
    v_uv = uv;
    v_color = col;
    v_depth = dot(p - cam_pos.xyz, cross(cam_up.xyz, cam_right.xyz));
}
@end

@fs fs
@include_block shape
layout(binding=4) uniform texture2D scene_depth;
layout(binding=2) uniform sampler depth_smp;
@image_sample_type scene_depth unfilterable_float
@sampler_type depth_smp nonfiltering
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

@vs vs_vel
@glsl_options fixup_clipspace
@include_block common
layout(binding=2) uniform pd_vel {
    mat4 cur_vp;        // the projections without the jitter
    mat4 prev_vp;
    vec4 move;          // x: seconds the particle moved since the last frame
};
out vec2 v_uv;
out vec4 v_color;
out vec3 v_cur;
out vec3 v_prev;

void main() {
    vec3 p;
    vec3 wvel;
    vec2 uv;
    vec4 col;
    if (!particle(p, wvel, uv, col)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        v_cur = vec3(0.0, 0.0, 1.0);
        v_prev = vec3(0.0, 0.0, 1.0);
        return;
    }
    gl_Position = view_proj * vec4(p, 1.0);
    vec4 c = cur_vp * vec4(p, 1.0);
    vec4 q = prev_vp * vec4(p - wvel * move.x, 1.0);
    v_cur = vec3(c.xy, c.w);
    v_prev = vec3(q.xy, q.w);
    v_uv = uv;
    v_color = col;
}
@end

@fs fs_vel
@include_block shape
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

@program particles_draw vs fs
@program particles_velocity vs_vel fs_vel
