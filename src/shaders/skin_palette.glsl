// Bone palette of a skinned mesh, `@include`d by depth.glsl, pbr.glsl, ssr.glsl and velocity.glsl. The build lists this
// file as an input of their shdc runs (`build_game.zig`).
//
// The frame's palettes are one list of 3x4 matrices, three rows (vec4) to a joint. Slots 0 to 255 hold identity
// matrices; the palettes of the entities follow (`render.zig`). `sys_pal_base.x` is the slot of joint 0 of the mesh's
// palette, `.y` its slot in the frame before. The list is a storage buffer, and a build for OpenGL (`SKIN_TEXTURE`),
// which has no storage buffer in the vertex stage of 4.1, reads it from an RGBA32F texture of 1024 joints to a
// line, three texels to a joint, so that a joint never straddles two lines.
@block skin
#ifdef SKIN_TEXTURE
layout(binding=16) uniform texture2D sys_pal;
layout(binding=7) uniform sampler sys_pal_smp;
@image_sample_type sys_pal unfilterable_float
@sampler_type sys_pal_smp nonfiltering
vec4 pal_row(int slot, int k) {
    return texelFetch(sampler2D(sys_pal, sys_pal_smp), ivec2((slot & 1023) * 3 + k, slot >> 10), 0);
}
#else
struct PalRow { vec4 v; };
layout(std430, binding=16) readonly buffer sys_pal { PalRow pal_rows[]; };
vec4 pal_row(int slot, int k) {
    return pal_rows[slot * 3 + k].v;
}
#endif
layout(binding=1) uniform sys_vs_skin { ivec4 sys_pal_base; };

void skin_blend(int base, vec4 joints, vec4 weights, out vec4 r0, out vec4 r1, out vec4 r2) {
    r0 = vec4(0.0);
    r1 = vec4(0.0);
    r2 = vec4(0.0);
    for (int k = 0; k < 4; k++) {
        int slot = base + int(joints[k] * 255.0 + 0.5);
        float w = weights[k];
        if (w == 0.0) continue;
        r0 += w * pal_row(slot, 0);
        r1 += w * pal_row(slot, 1);
        r2 += w * pal_row(slot, 2);
    }
}
@end
