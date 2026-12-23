// Exposure and auto exposure of a 3D scene (see `render3d/exposure.zig`), in three programs. Written for this engine.
//
// exp_reduce  One step of the brightness measure. The first step reads the HDR scene: every texel counts as its
//             largest colour channel, and a block of 4 x 4 texels becomes one texel of the level (the mean and the
//             number of texels it holds). The next steps merge 4 x 4 texels of the level above the same way, weighted
//             by their counts, until the level is one texel. The mean is exact to the pixel, so a small bright thing
//             that moves across the screen does not change it, and every level is its own image.
// exp_adapt   The one texel the chain ends in is the target brightness, kept between the camera's limits. The state
//             (a 1 x 1 image written anew every frame, the last one is read) moves toward it by a share of the way
//             that depends on the time of the frame, so the exposure follows at the same pace at any frame rate. The
//             share is taken in stops (the log of the brightness): a step of 16 x changes the picture by the same
//             amount each frame instead of by most of it in the first. A reset (the first frame, a cut) takes the
//             target at once.
// exp_apply   The scene times the exposure: the camera's multiplier, and with auto exposure the scale over the
//             state's brightness. With a multiplier of 1 and no auto exposure it copies the scene to the bit.

@vs vs_fs
layout(binding=0) uniform vs_params { float flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, flip > 0.5 ? p.y : 1.0 - p.y);
}
@end

@fs fs_reduce
layout(binding=1) uniform exp_reduce_params {
    vec4 src;       // xy: size of the source in texels; z: 1 for the HDR scene, 0 for a level; w: unused
};
layout(binding=0) uniform texture2D rd_src;
@image_sample_type rd_src unfilterable_float
layout(binding=0) uniform sampler rd_fetch;
@sampler_type rd_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

void main() {
    ivec2 size = ivec2(src.xy);
    ivec2 base = ivec2(gl_FragCoord.xy) * 4;
    float sum = 0.0;
    float count = 0.0;
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            ivec2 p = base + ivec2(i, j);
            if (p.x >= size.x || p.y >= size.y) continue;
            vec4 t = texelFetch(sampler2D(rd_src, rd_fetch), p, 0);
            if (src.z > 0.5) {
                float l = max(t.r, max(t.g, t.b));
                // A NaN or an infinity counts as nothing, a value beyond what a camera could measure as that.
                l = (l == l) ? clamp(l, 0.0, 65504.0) : 0.0;
                sum += l;
                count += 1.0;
            } else {
                sum += t.r * t.g;
                count += t.g;
            }
        }
    }
    frag_color = vec4(count > 0.0 ? sum / count : 0.0, count, 0.0, 1.0);
}
@end
@program exp_reduce vs_fs fs_reduce

@fs fs_adapt
layout(binding=1) uniform exp_adapt_params {
    vec4 limits;    // x: lowest brightness, y: highest, z: the share of the way to the target to move this frame, w: 1 to take the target at once
};
layout(binding=0) uniform texture2D ad_target;
@image_sample_type ad_target unfilterable_float
layout(binding=1) uniform texture2D ad_prev;
@image_sample_type ad_prev unfilterable_float
layout(binding=0) uniform sampler ad_fetch;
@sampler_type ad_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

void main() {
    float target = clamp(texelFetch(sampler2D(ad_target, ad_fetch), ivec2(0, 0), 0).r, limits.x, limits.y);
    float prev = texelFetch(sampler2D(ad_prev, ad_fetch), ivec2(0, 0), 0).r;
    // The move is a share of the way in stops (the log of the brightness), so a change of 16 x is as smooth as one of 2 x.
    float l = limits.w > 0.5 ? target : exp(mix(log(prev), log(target), clamp(limits.z, 0.0, 1.0)));
    frag_color = vec4(l, 0.0, 0.0, 1.0);
}
@end
@program exp_adapt vs_fs fs_adapt

@fs fs_apply
layout(binding=1) uniform exp_apply_params {
    vec4 k;         // x: the camera's multiplier; y: the auto exposure scale, 0 for no auto exposure
};
layout(binding=0) uniform texture2D ap_scene;
@image_sample_type ap_scene unfilterable_float
layout(binding=1) uniform texture2D ap_state;
@image_sample_type ap_state unfilterable_float
layout(binding=0) uniform sampler ap_fetch;
@sampler_type ap_fetch nonfiltering
in vec2 uv;
out vec4 frag_color;

void main() {
    vec3 c = texelFetch(sampler2D(ap_scene, ap_fetch), ivec2(gl_FragCoord.xy), 0).rgb;
    float e = k.x;
    if (k.y > 0.0) {
        float l = texelFetch(sampler2D(ap_state, ap_fetch), ivec2(0, 0), 0).r;
        e *= k.y / l;
    }
    frag_color = vec4(c * e, 1.0);
}
@end
@program exp_apply vs_fs fs_apply
