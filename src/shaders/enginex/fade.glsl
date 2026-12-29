// The fade of a mesh crossing its draw distance (`distance.zig`). `@include`d by mesh.glsl, depth.glsl,
// velocity.glsl and ssr.glsl.

@block enginex_dither
// The 8 x 8 ordered dither of a fade: a threshold in (0, 1) for the pixel at `p`.
float fade_threshold(vec2 p) {
    ivec2 i = ivec2(p) & 7;
    int x = i.x ^ i.y;
    int y = i.y;
    int b = ((y & 1) << 5) | ((x & 1) << 4) | ((y & 2) << 2) | ((x & 2) << 1) | ((y & 4) >> 1) | ((x & 4) >> 2);
    return (float(b) + 0.5) / 64.0;
}
@end

// The share of the mesh that is drawn, for a fragment stage that has no other block of the draw's.
@block enginex_fs_fade
layout(binding=3) uniform sys_fs_fade {
    vec4 fade;             // x: the share of the mesh that is drawn (1: all of it)
};
@include_block enginex_dither
@end
