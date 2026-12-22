// The sky behind the meshes: a fullscreen triangle at the far plane, drawn after the opaque pass
// with the depth test on, so it fills only the pixels no mesh covers. It reads the baked equirect
// image of the environment (mip chain, see `r3d/environment.zig`) and adds the sun's disc, darker towards its limb.
@vs vs
layout(binding=0) uniform sky_vs {
    vec4 cam_right;    // xyz right axis of the camera, w = tan of half the horizontal field of view
    vec4 cam_up;       // xyz up axis, w = tan of half the vertical field of view
    vec4 cam_fwd;      // xyz forward axis
    vec4 jitter;       // xy: the sub-pixel offset of the projection in clip space (temporal antialiasing), else 0
};
out vec3 v_dir;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    vec2 ndc = p * 2.0 - 1.0;
    gl_Position = vec4(ndc, 1.0, 1.0);
    v_dir = cam_fwd.xyz + cam_right.xyz * ((ndc.x - jitter.x) * cam_right.w) + cam_up.xyz * ((ndc.y - jitter.y) * cam_up.w);
}
@end

@fs fs
layout(binding=1) uniform sky_fs {
    vec4 sun_dir;      // xyz unit vector toward the sun, w = cos of the disc's angular radius (1 or more: no disc)
    vec4 sun_color;    // mean radiance of the disc
    vec4 params;       // sky energy, rotation in radians, unused, cos of the disc's soft edge
    vec4 fog_a;        // as in pbr.glsl: density (0: no fog), start, reference height, height falloff
    vec4 fog_b;        // fog colour, sun scatter
    vec4 fog_c;        // unit vector toward the sun, 1 when there is a sun
    vec4 fog_d;        // sun tint, w = how much of the fog the sky takes
    vec4 fog_cam;      // camera position, far plane (the sky lies there)
    vec4 vf_a;         // volumetric fog (see pbr.glsl): 1 when its volume is bound, length, 1 / spread, number of depth slices
    vec4 vf_b;         // how much of the fog the sky takes, 1 when render targets have their origin top left, width, height of the target
    vec4 vf_c;         // size of a slice in texels, slices across and down the volume image
};
layout(binding=0) uniform texture2D sky_tex;
layout(binding=1) uniform texture2D vf_tex;
layout(binding=0) uniform sampler sky_smp;
layout(binding=1) uniform sampler vf_smp;
in vec3 v_dir;
out vec4 frag_color;

const float PI = 3.14159265;

float fog_amount(float cam_y, float dir_y, float dist) {
    float d = max(dist - fog_a.y, 0.0);
    float k = fog_a.w;
    float dens = fog_a.x * exp(clamp(-k * (cam_y - fog_a.z), -20.0, 20.0));
    float x = clamp(k * dir_y * d, -30.0, 30.0);
    float integral = abs(x) < 1e-3 ? d * (1.0 - 0.5 * x) : d * (1.0 - exp(-x)) / x;
    return 1.0 - exp(-dens * integral);
}

vec3 fog_colour(vec3 dir) {
    float lobe = pow(max(dot(dir, fog_c.xyz), 0.0), 8.0) * fog_c.w * fog_b.w;
    return mix(fog_b.rgb, fog_b.rgb * fog_d.rgb * 2.0 + fog_d.rgb * 0.1, lobe);
}

// The last slice of the fog volume at pixel `uv` (0..1, y up). The volume is a 2D image of its depth
// slices side by side, `vf_c.z` across (see volfog.glsl).
vec4 vf_end(vec2 uv) {
    float z = vf_a.w - 1.0;
    vec2 tile = vec2(mod(z, vf_c.z), floor(z / vf_c.z));
    vec2 px = clamp(uv * vf_c.xy, vec2(0.5), vf_c.xy - 0.5);
    return textureLod(sampler2D(vf_tex, vf_smp), (tile * vf_c.xy + px) / (vf_c.xy * vf_c.zw), 0.0);
}

void main() {
    vec3 d = normalize(v_dir);
    float lon = atan(d.x, -d.z) - params.y;
    vec2 uv = vec2(lon / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
    // The footprint of the pixel in the equirect image, from its direction derivatives: near the poles a pixel spans
    // many texels along u, and the anisotropic sampler averages them instead of aliasing.
    float rxz = max(d.x * d.x + d.z * d.z, 1e-12);
    float sin_t = max(sqrt(max(1.0 - d.y * d.y, 0.0)), 1e-6);
    vec3 ddx = (dFdx(v_dir) - d * dot(d, dFdx(v_dir))) / length(v_dir);
    vec3 ddy = (dFdy(v_dir) - d * dot(d, dFdy(v_dir))) / length(v_dir);
    vec2 gx = vec2((-d.z * ddx.x + d.x * ddx.z) / (2.0 * PI * rxz), -ddx.y / (PI * sin_t));
    vec2 gy = vec2((-d.z * ddy.x + d.x * ddy.z) / (2.0 * PI * rxz), -ddy.y / (PI * sin_t));
    vec3 c = textureGrad(sampler2D(sky_tex, sky_smp), uv, gx, gy).rgb * params.x;
    if (sun_dir.w < 1.0) {
        float cos_t = dot(d, sun_dir.xyz);
        float disc = smoothstep(params.w, sun_dir.w, cos_t);
        // Limb darkening, I(mu) = I0 (1 - u (1 - mu)), with I0 scaled so the disc's mean radiance is sun_color.
        const float limb_u = 0.6;
        float r2 = (1.0 - cos_t * cos_t) / max(1.0 - sun_dir.w * sun_dir.w, 1e-9);
        float mu = sqrt(max(1.0 - r2, 0.0));
        float limb = (1.0 - limb_u * (1.0 - mu)) / (1.0 - limb_u / 3.0);
        c += sun_color.rgb * limb * disc * smoothstep(-0.02, 0.02, d.y);
    }
    if (vf_a.x > 0.5) {
        // The sky lies beyond the grid: it gets the fog of the grid's end.
        vec2 uv_px = gl_FragCoord.xy / vec2(vf_b.z, vf_b.w);
        if (vf_b.y > 0.5) uv_px.y = 1.0 - uv_px.y;
        vec4 vf = vf_end(uv_px);
        c = mix(c, c * vf.a + vf.rgb, vf_b.x);
    } else if (fog_a.x > 0.0 && fog_d.w > 0.0) c = mix(c, fog_colour(d), fog_amount(fog_cam.y, d.y, fog_cam.w) * fog_d.w);
    frag_color = vec4(c, 1.0);
}
@end

@program sky vs fs
