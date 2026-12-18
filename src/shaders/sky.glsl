// The sky behind the meshes: a fullscreen triangle at the far plane, drawn after the opaque pass
// with the depth test on, so it fills only the pixels no mesh covers. It reads the baked equirect
// image of the environment (mip chain, see `r3d/environment.zig`) and adds the sun's disc.
@vs vs
layout(binding=0) uniform sky_vs {
    vec4 cam_right;    // xyz right axis of the camera, w = tan of half the horizontal field of view
    vec4 cam_up;       // xyz up axis, w = tan of half the vertical field of view
    vec4 cam_fwd;      // xyz forward axis
};
out vec3 v_dir;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    vec2 ndc = p * 2.0 - 1.0;
    gl_Position = vec4(ndc, 1.0, 1.0);
    v_dir = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_right.w) + cam_up.xyz * (ndc.y * cam_up.w);
}
@end

@fs fs
layout(binding=1) uniform sky_fs {
    vec4 sun_dir;      // xyz unit vector toward the sun, w = cos of the disc's angular radius (1 or more: no disc)
    vec4 sun_color;    // radiance of the disc
    vec4 params;       // sky energy, rotation in radians, mip level to read, cos of the disc's soft edge
};
layout(binding=0) uniform texture2D sky_tex;
layout(binding=0) uniform sampler sky_smp;
in vec3 v_dir;
out vec4 frag_color;

const float PI = 3.14159265;

void main() {
    vec3 d = normalize(v_dir);
    float lon = atan(d.x, -d.z) - params.y;
    vec2 uv = vec2(lon / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
    vec3 c = textureLod(sampler2D(sky_tex, sky_smp), uv, params.z).rgb * params.x;
    if (sun_dir.w < 1.0) {
        float disc = smoothstep(params.w, sun_dir.w, dot(d, sun_dir.xyz));
        c += sun_color.rgb * disc * smoothstep(-0.02, 0.02, d.y);
    }
    frag_color = vec4(c, 1.0);
}
@end

@program sky vs fs
