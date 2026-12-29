// Fullscreen programs of the game shader tests: `lens` has the engine's camera fields and parameters that are a mat4
// and arrays, `wide` a block of 4160 bytes, past what OpenGL guarantees a fragment stage.
@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(p.x, sys_flip > 0.5 ? p.y : 1.0 - p.y);
}
@end
@fs fs
layout(binding=1) uniform lens_params {
    mat4 sys_view;
    mat4 sys_inv_view_proj;
    vec3 sys_camera_pos;
    vec4 sys_sun_dir;
    mat4 warp;
    vec4 rings[3];
    vec4 weights[2];
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec3 c = texture(sampler2D(src, smp), (warp * vec4(uv, 0.0, 1.0)).xy).rgb;
    for (int i = 0; i < 3; i++) c += rings[i].rgb * weights[i % 2].x;
    vec4 eye = sys_view * sys_inv_view_proj * vec4(sys_camera_pos, 1.0);
    frag_color = vec4(c + eye.xyz * sys_sun_dir.w * 0.0, 1.0);
}
@end
@program lens vs fs
@fs fs_wide
layout(binding=1) uniform wide_params {
    vec4 taps[260];
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
in vec2 uv;
out vec4 frag_color;
void main() {
    vec3 c = vec3(0.0);
    for (int i = 0; i < 260; i++) c += texture(sampler2D(src, smp), uv + taps[i].xy).rgb * taps[i].z;
    frag_color = vec4(c, 1.0);
}
@end
@program wide vs fs_wide
