// Draws the particles of one emitter as camera facing quads: one instance per particle, six vertices each,
// the state read from the three images of the simulation (see particles_sim.glsl). A dead particle collapses
// to a point outside the screen, so nothing it covers is shaded.
@vs vs
@glsl_options fixup_clipspace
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
out vec2 v_uv;
out vec4 v_color;

const vec2 corners[6] = vec2[6](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0));

void main() {
    int i = gl_InstanceIndex;
    int w = int(cam_right.w);
    ivec2 at = ivec2(i % w, i / w);
    vec4 a = texelFetch(sampler2D(st_a, st_smp), at, 0);
    vec4 c = texelFetch(sampler2D(st_c, st_smp), at, 0);
    float life = c.x;
    if (float(i) >= cam_up.w || a.w < 0.0 || a.w >= life) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        return;
    }
    vec4 b = texelFetch(sampler2D(st_b, st_smp), at, 0);
    float age = a.w;
    vec3 lpos = a.xyz - b.xyz * min(cam_pos.w, age);
    vec3 wpos = vec3(dot(xf0.xyz, lpos) + xf0.w, dot(xf1.xyz, lpos) + xf1.w, dot(xf2.xyz, lpos) + xf2.w);
    vec3 wvel = vec3(dot(xf0.xyz, b.xyz), dot(xf1.xyz, b.xyz), dot(xf2.xyz, b.xyz));
    float t = clamp(age / life, 0.0, 1.0);

    float x = t * 3.0;
    int k = min(int(x), 2);
    float f = x - float(k);
    vec4 col = mix(ramp[k], ramp[k + 1], f);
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
    vec3 p = wpos + right * (corner.x * half_size.x) + up * (corner.y * half_size.y);
    gl_Position = view_proj * vec4(p, 1.0);

    vec2 uv = corner * 0.5 + 0.5;
    float nf = mode.z * mode.w;
    if (anim.w > 0.5) {
        if (nf > 1.0) {
            float fr = floor(fract(t * anim.x + c.w * anim.y) * nf);
            float fx = mod(fr, mode.z);
            float fy = floor(fr / mode.z);
            uv = (vec2(fx, fy) + vec2(uv.x, 1.0 - uv.y)) / vec2(mode.z, mode.w);
        } else {
            uv.y = 1.0 - uv.y;
        }
    }
    v_uv = corner * 0.5 + vec2(0.5);
    v_color = vec4(col.rgb * anim.z, col.a);
    if (anim.w > 0.5) v_uv = uv;
}
@end

@fs fs
layout(binding=1) uniform pd_fs {
    vec4 shape;     // 0 soft disc, 1 square, 2 texture; softness of the disc's edge
};
layout(binding=3) uniform texture2D tex;
layout(binding=1) uniform sampler tex_smp;
in vec2 v_uv;
in vec4 v_color;
out vec4 frag_color;

void main() {
    vec4 col = v_color;
    if (shape.x > 1.5) {
        col *= texture(sampler2D(tex, tex_smp), v_uv);
    } else if (shape.x < 0.5) {
        float d = length(v_uv * 2.0 - 1.0);
        col.a *= 1.0 - smoothstep(1.0 - max(shape.y, 1e-3), 1.0, d);
    }
    if (col.a <= 0.0) discard;
    frag_color = col;
}
@end

@program particles_draw vs fs
