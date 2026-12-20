// Draws the particles of one 2D emitter into a canvas: one instance per particle, six vertices each, the state read
// from the three images of the simulation (see particles_sim.glsl). A dead particle collapses to a point outside the
// screen, so nothing it covers is shaded. Positions are in the canvas's coordinates, y down, like the sprites'.
@block common
layout(binding=0) uniform pq_vs {
    vec4 xform;         // canvas coordinates to clip space: scale x y, offset x y (the sprites' transform)
    vec4 cxf0;          // the canvas transform at the draw: x' = dot(xy, p) + z; w: unused
    vec4 cxf1;
    vec4 exf0;          // the emitter's matrix for local coordinates (identity otherwise), two rows laid out like cxf
    vec4 exf1;
    vec4 dims;          // width of the state images in texels, number of particles, seconds to move a particle back
    vec4 size;          // quad size, minimum and maximum scale
    vec4 scale_curve;   // size over the life at 0, 1/3, 2/3 and 1
    vec4 ramp[4];       // colour over the life at 0, 1/3, 2/3 and 1
    vec4 spin;          // angle at birth min and max, angular velocity min and max, in radians
    vec4 sheet;         // frames across, frames down, animation speed (cycles per life), animation offset spread
    vec4 flags;         // 1 when the texture is used, energy, 1 to turn the quad along its velocity
    vec4 modulate;      // the canvas's colour factor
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

// The particle of this instance: false when it is dead. `p` is the corner of the quad this vertex is in canvas
// coordinates, `uv` and `col` what the fragment shader takes.
bool particle(out vec2 p, out vec2 uv, out vec4 col) {
    p = vec2(0.0);
    uv = vec2(0.0);
    col = vec4(0.0);
    int i = gl_InstanceIndex;
    int w = int(dims.x);
    ivec2 at = ivec2(i % w, i / w);
    vec4 a = texelFetch(sampler2D(st_a, st_smp), at, 0);
    vec4 c = texelFetch(sampler2D(st_c, st_smp), at, 0);
    float life = c.x;
    if (float(i) >= dims.y || a.w < 0.0 || a.w >= life) return false;
    vec4 b = texelFetch(sampler2D(st_b, st_smp), at, 0);
    float age = a.w;
    vec2 lpos = a.xy - b.xy * min(dims.z, age);
    vec2 wpos = vec2(dot(exf0.xy, lpos) + exf0.z, dot(exf1.xy, lpos) + exf1.z);
    vec2 wvel = vec2(dot(exf0.xy, b.xy), dot(exf1.xy, b.xy));
    float t = clamp(age / life, 0.0, 1.0);

    float x = t * 3.0;
    int k = min(int(x), 2);
    float f = x - float(k);
    col = mix(ramp[k], ramp[k + 1], f);
    float sc = dot(scale_curve, max(vec4(0.0), vec4(1.0) - abs(vec4(x) - vec4(0.0, 1.0, 2.0, 3.0))));
    float sz = mix(size.z, size.w, c.y) * sc;

    float ang = mix(spin.x, spin.y, c.z) + mix(spin.z, spin.w, c.w) * age;
    if (flags.z > 0.5 && dot(wvel, wvel) > 1e-8) ang += atan(wvel.y, wvel.x);
    float cs = cos(ang);
    float sn = sin(ang);
    vec2 corner = corners[gl_VertexIndex % 6];
    vec2 q = corner * size.xy * 0.5 * sz;
    vec2 r = vec2(q.x * cs - q.y * sn, q.x * sn + q.y * cs);
    vec2 cp = wpos + r;
    p = vec2(dot(cxf0.xy, cp) + cxf0.z, dot(cxf1.xy, cp) + cxf1.z);

    uv = corner * 0.5 + 0.5;
    float nf = sheet.x * sheet.y;
    if (flags.x > 0.5 && nf > 1.0) {
        float fr = floor(fract(t * sheet.z + c.w * sheet.w) * nf);
        float fx = mod(fr, sheet.x);
        float fy = floor(fr / sheet.x);
        uv = (vec2(fx, fy) + uv) / sheet.xy;
    }
    col = vec4(col.rgb * flags.y, col.a) * modulate;
    return true;
}
@end

@block shape
layout(binding=1) uniform pq_fs {
    vec4 shape;     // 0 soft disc, 1 square, 2 texture; softness of the disc's edge; lit: 0 unlit, 1 lit, above 1.5 the light mask + 1
};
layout(binding=3) uniform texture2D tex;
layout(binding=1) uniform sampler tex_smp;

// The colour of the particle at `uv`.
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
@include_block common
out vec2 v_uv;
out vec4 v_color;

void main() {
    vec2 p;
    vec2 uv;
    vec4 col;
    if (!particle(p, uv, col)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        v_uv = vec2(0.0);
        v_color = vec4(0.0);
        return;
    }
    gl_Position = vec4(p * xform.xy + xform.zw, 0.0, 1.0);
    v_uv = uv;
    v_color = col;
}
@end

@fs fs
@include_block shape
in vec2 v_uv;
in vec4 v_color;
out vec4 frag_color;

void main() {
    vec4 col = shaded(v_uv, v_color);
    if (col.a <= 0.0) discard;
    frag_color = col;
}
@end

@fs fs_mrt
@include_block shape
in vec2 v_uv;
in vec4 v_color;
layout(location=0) out vec4 frag_color;
layout(location=1) out vec4 frag_lit;

void main() {
    vec4 col = shaded(v_uv, v_color);
    if (col.a <= 0.0) discard;
    frag_color = col;
    // As the sprites do: alpha carries coverage, rgb the lit flag and the mask of the lights that count.
    float flag = min(shape.z, 1.0);
    float mask = shape.z > 1.5 ? (shape.z - 1.0) / 255.0 : 1.0;
    frag_lit = vec4(flag * col.a, flag * mask * col.a, flag * col.a, col.a);
}
@end

@program particles2d vs fs
@program particles2d_mrt vs fs_mrt
