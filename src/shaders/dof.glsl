// Depth of field of a 3D scene (see `render3d/dof.zig`), in five programs. Written for this engine. The method is the
// usual one of a gather blur that carries its circle of confusion with the picture: the signed radius of the blur
// of a pixel in pixels (positive behind the focus, negative in front of it) rides in the alpha channel, a sample
// counts for a pixel only as far as the smaller of the two radii reaches (so a sharp pixel takes nothing from a
// blurred neighbour, and a blurred one does not take in what is sharp in front of it), and a half size result is
// mixed with the full size picture by the radius.
//
// dof_copy     The scene as it is: what the stage writes while it is off.
// dof_coc      The scene with the radius of each pixel, from the depth, in alpha.
// dof_line     One directional pass of the box and of the hexagon: the samples along a line, or along two lines for
//              the second pass of the hexagon, which keeps the smaller colour of the two. A half size pass reads
//              the picture at the middle of the four pixels it stands for. With a luminance cap every colour the
//              first pass reads is compressed by its luma (`c / (1 + luma / cap)`) so that a small, very bright
//              pixel does not flicker when the samples step over it; the last pass expands it again.
// dof_circle   The circle: samples along a golden angle spiral, in one pass at half size.
// dof_out      The result of a half size blur, mixed with the sharp picture, and expanded again. A pixel takes the
//              four texels around it by their bilinear weights, less those that belong to another surface.

@vs vs_fs
layout(binding=0) uniform vs_params { float flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@block luma
float luma_of(vec3 c) {
    return dot(c, vec3(0.299, 0.587, 0.114));
}
@end

@fs fs_copy
layout(binding=0) uniform texture2D cp_scene;
@image_sample_type cp_scene unfilterable_float
layout(binding=0) uniform sampler cp_fetch;
@sampler_type cp_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
void main() {
    frag_color = vec4(texelFetch(sampler2D(cp_scene, cp_fetch), ivec2(gl_FragCoord.xy), 0).rgb, 1.0);
}
@end
@program dof_copy vs_fs fs_copy

@fs fs_coc
layout(binding=1) uniform dof_coc_params {
    vec4 cam;       // near, far, 1 for an orthographic view, 0
    vec4 far_;      // begin, end (begin + transition), blur size in pixels (0: off), 1 for the physical blur (a negative transition)
    vec4 near_;
    vec4 misc;      // width, height of the depth image
};
layout(binding=0) uniform texture2D co_scene;
layout(binding=1) uniform texture2D co_depth;
@image_sample_type co_scene unfilterable_float
@image_sample_type co_depth unfilterable_float
layout(binding=0) uniform sampler co_fetch;
@sampler_type co_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

float view_z(float d) {
    if (cam.z > 0.5) return cam.x + d * (cam.y - cam.x);
    return cam.x * cam.y / (cam.y - d * (cam.y - cam.x));
}

float blur_radius(float z) {
    if (near_.z > 0.0 && z < near_.x) {
        if (near_.w > 0.5) {
            float d = near_.x - z;
            return -(d / max(near_.x - d, 1e-3)) * near_.z;
        }
        return -(1.0 - smoothstep(near_.y, near_.x, z)) * near_.z;
    }
    if (far_.z > 0.0 && z > far_.x) {
        if (far_.w > 0.5) {
            float d = z - far_.x;
            return (d / (far_.x + d)) * far_.z;
        }
        return smoothstep(far_.x, far_.y, z) * far_.z;
    }
    return 0.0;
}

void main() {
    vec3 c = texelFetch(sampler2D(co_scene, co_fetch), ivec2(gl_FragCoord.xy), 0).rgb;
    ivec2 dsz = ivec2(misc.xy + 0.5);
    ivec2 dp = clamp(ivec2(uv * misc.xy), ivec2(0), dsz - 1);
    float z = view_z(texelFetch(sampler2D(co_depth, co_fetch), dp, 0).r);
    frag_color = vec4(c, blur_radius(z));
}
@end
@program dof_coc vs_fs fs_coc

@fs fs_line
layout(binding=1) uniform dof_line_params {
    vec4 texel;     // xy: 1 / size of this pass; z: samples on each side of the centre; w: blur size in pixels of this pass
    vec4 dir;       // xy: the first line; zw: the second line (zero: one line only)
    vec4 mode;      // x: the radius in the picture over the radius in the pixels of this pass; y: 1 for the last pass
                    // of a full size blur (expand the colour, write alpha 1); z: the luminance cap (0: none);
                    // w: 1 when this pass reads the picture as the scene made it (compress what it reads)
};
layout(binding=0) uniform texture2D ln_src;
layout(binding=0) uniform sampler ln_smp;
in vec2 uv;
out vec4 frag_color;
@include_block luma

vec4 tap(vec2 p) {
    vec4 s = texture(sampler2D(ln_src, ln_smp), p);
    if (mode.w > 0.5 && mode.z > 0.0) s.rgb /= 1.0 + luma_of(s.rgb) / mode.z;
    return s;
}

vec4 line(vec2 d, vec2 p, vec4 c) {
    vec4 acc = c;
    float total = 1.0;
    float steps = texel.z;
    float spacing = texel.w / steps;
    vec2 o = d * texel.xy;
    for (int i = -int(steps); i <= int(steps); i++) {
        if (i == 0) continue;
        float r = float(i) * spacing;
        vec4 s = tap(p + o * r);
        // The sample counts as far as the smaller radius reaches when it is the one more in front (or less behind).
        float reach = abs(s.a < c.a ? s.a : c.a) * mode.x;
        float w = smoothstep(abs(r) - 0.5, abs(r) + 0.5, reach);
        acc += mix(c, s, w);
        total += 1.0;
    }
    return acc / total;
}

void main() {
    vec4 c = tap(uv);
    vec4 a = line(dir.xy, uv, c);
    if (dot(dir.zw, dir.zw) > 0.0) {
        vec4 b = line(dir.zw, uv, c);
        a = vec4(min(a.rgb, b.rgb), (a.a + b.a) * 0.5);
    }
    if (mode.y > 0.5) {
        if (mode.z > 0.0) a.rgb /= max(1.0 - luma_of(a.rgb) / mode.z, 1e-3);
        a.a = 1.0;
    }
    frag_color = a;
}
@end
@program dof_line vs_fs fs_line

@fs fs_circle
layout(binding=1) uniform dof_circle_params {
    vec4 texel;     // xy: 1 / size of the half size pass; z: blur size in pixels of the picture; w: the spacing of the quality
    vec4 mode;      // y: the luminance cap (0: none)
};
layout(binding=0) uniform texture2D ci_src;
layout(binding=0) uniform sampler ci_smp;
in vec2 uv;
out vec4 frag_color;
@include_block luma

vec4 tap(vec2 p) {
    vec4 s = texture(sampler2D(ci_src, ci_smp), p);
    if (mode.y > 0.0) s.rgb /= 1.0 + luma_of(s.rgb) / mode.y;
    return s;
}

void main() {
    vec4 c = tap(uv);
    float initial = c.a;
    vec4 acc = c;
    float total = 1.0;
    float r = texel.w;
    for (float ang = 0.0; r < texel.z; ang += 2.39996323) {
        // `r` is in pixels of the picture, the image is half its size.
        vec4 s = tap(uv + vec2(cos(ang), sin(ang)) * texel.xy * (r * 0.5));
        float size = abs(s.a);
        if (s.a > c.a) size = clamp(size, 0.0, abs(initial) * 2.0);
        float w = smoothstep(r - 0.5, r + 0.5, size);
        acc += mix(acc / total, s, w);
        total += 1.0;
        r += texel.w / r;
    }
    frag_color = acc / total;
}
@end
@program dof_circle vs_fs fs_circle

@fs fs_out
layout(binding=1) uniform dof_out_params {
    vec4 size;      // width, height of the picture, width, height of the half size image
    vec4 misc;      // x: the luminance cap the blur compressed the colours with (0: none)
};
layout(binding=0) uniform texture2D ou_base;
layout(binding=1) uniform texture2D ou_bokeh;
@image_sample_type ou_base unfilterable_float
@image_sample_type ou_bokeh unfilterable_float
layout(binding=0) uniform sampler ou_fetch;
@sampler_type ou_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;
@include_block luma

void main() {
    ivec2 p = ivec2(gl_FragCoord.xy);
    vec4 base = texelFetch(sampler2D(ou_base, ou_fetch), p, 0);
    ivec2 hsz = ivec2(size.zw + 0.5);
    vec2 h = (vec2(p) + 0.5) * size.zw / size.xy - 0.5;
    ivec2 i0 = ivec2(floor(h));
    vec2 f = h - vec2(i0);
    vec3 acc = vec3(0.0);
    float total = 0.0;
    for (int k = 0; k < 4; k++) {
        ivec2 o = ivec2(k & 1, k >> 1);
        vec4 t = texelFetch(sampler2D(ou_bokeh, ou_fetch), clamp(i0 + o, ivec2(0), hsz - 1), 0);
        if (misc.x > 0.0) t.rgb /= max(1.0 - luma_of(t.rgb) / misc.x, 1e-3);
        float w = (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y);
        float m;
        if (t.a < 0.0 && t.a < base.a) {
            // Blurred in front of the focus and in front of this pixel: it spreads over it.
            m = clamp(-t.a, 0.0, 1.0);
        } else {
            m = clamp(abs(base.a), 0.0, 1.0);
            // Another surface: a sharper one in front of this pixel does not spread over it, and one far from
            // its blur only counts a little.
            if (t.a < base.a - 0.5) w *= 0.02;
            else w /= 1.0 + 2.0 * abs(t.a - base.a);
        }
        acc += w * mix(base.rgb, t.rgb, m);
        total += w;
    }
    vec3 c = total > 1e-6 ? acc / total : base.rgb;
    frag_color = vec4(c, 1.0);
}
@end
@program dof_out vs_fs fs_out
