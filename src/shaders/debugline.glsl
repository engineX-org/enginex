// Debug lines (debug_pass.zig): one instance per segment, six vertices each, widened to a quad in
// pixels. The segment is clipped at the near plane and divided here, so every output is linear on
// the screen. A depth tested segment is compared with the depth image of the scene per pixel.
@vs vs
layout(binding=0) uniform vs_params {
    mat4 mvp;
    vec4 screen; // width and height of the viewport in pixels, line width in pixels, 1 when the depth image has its origin at the top
};
in vec3 a0;
in vec3 b0;
in vec4 color0;
in vec4 flags0;
out vec4 color;
out vec3 edge;  // distance from the line in pixels, half width, 1 for a depth tested line
out vec3 scene; // where the pixel is in the depth image, and the depth of the line there
void main() {
    int vi = gl_VertexIndex;
    int corner = vi < 3 ? vi : (vi == 3 ? 2 : (vi == 4 ? 1 : 3));
    float at_b = float(corner & 1);
    float side = float(corner >> 1) * 2.0 - 1.0;
    vec4 ca = mvp * vec4(a0, 1.0);
    vec4 cb = mvp * vec4(b0, 1.0);
    if (ca.z < 0.0 && cb.z < 0.0) {
        gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
        color = vec4(0.0);
        edge = vec3(0.0);
        scene = vec3(0.0);
        return;
    }
    if (ca.z < 0.0) ca = mix(ca, cb, ca.z / (ca.z - cb.z));
    else if (cb.z < 0.0) cb = mix(cb, ca, cb.z / (cb.z - ca.z));
    vec2 half_px = screen.xy * 0.5;
    vec2 pa = ca.xy / ca.w * half_px;
    vec2 pb = cb.xy / cb.w * half_px;
    vec2 along = pb - pa;
    float len = length(along);
    vec2 dir = len > 1e-5 ? along / len : vec2(1.0, 0.0);
    vec2 normal = vec2(-dir.y, dir.x);
    float half_w = screen.z * 0.5;
    float reach = half_w + 1.0;
    vec2 p = mix(pa, pb, at_b) + normal * side * reach + dir * (at_b * 2.0 - 1.0) * half_w;
    vec2 ndc = p / half_px;
    gl_Position = vec4(ndc, 0.0, 1.0);
    color = color0;
    edge = vec3(side * reach, half_w, flags0.x);
    vec2 uv = ndc * 0.5 + 0.5;
    if (screen.w > 0.5) uv.y = 1.0 - uv.y;
    scene = vec3(uv, mix(ca.z / ca.w, cb.z / cb.w, at_b));
}
@end

@fs fs
layout(binding=0) uniform texture2D dl_depth;
@image_sample_type dl_depth unfilterable_float
layout(binding=0) uniform sampler dl_smp;
@sampler_type dl_smp nonfiltering
in vec4 color;
in vec3 edge;
in vec3 scene;
out vec4 frag_color;
void main() {
    float cover = clamp(edge.y + 0.5 - abs(edge.x), 0.0, 1.0);
    if (edge.z > 0.5) {
        ivec2 size = textureSize(sampler2D(dl_depth, dl_smp), 0);
        ivec2 at = clamp(ivec2(scene.xy * vec2(size)), ivec2(0), size - ivec2(1));
        float behind = texelFetch(sampler2D(dl_depth, dl_smp), at, 0).r;
        float d = min(scene.z, 1.0);
        // The line is pulled 0.2% of its distance towards the camera, so it does not fight a surface it lies on.
        if (d - (1.0 - d) * 0.002 > behind) discard;
    }
    frag_color = vec4(color.rgb, color.a * cover);
}
@end
@program debugline vs fs
