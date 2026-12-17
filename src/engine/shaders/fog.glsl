// Drifting fog band: vertical gradient times soft moving noise (port of fog.gdshader).
@vs vs
layout(binding=0) uniform vs_params { vec4 xform; };
in vec2 pos;
in vec2 uv0;
out vec2 uv;
void main() {
    gl_Position = vec4(pos * xform.xy + xform.zw, 0.0, 1.0);
    uv = uv0;
}
@end
@fs fs
layout(binding=1) uniform fs_params {
    vec4 color;        // fog colour, a = gradient end alpha
    vec4 cam_depth;    // cam xy, depth, speed
    vec4 misc;         // time, density, region alpha
};
in vec2 uv;
out vec4 frag_color;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
    vec2 i = floor(p); vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
float fbm(vec2 p) {
    float v = 0.0; float a = 0.5;
    for (int i = 0; i < 4; i++) { v += a * noise(p); p *= 2.03; a *= 0.5; }
    return v;
}
void main() {
    vec4 base = mix(vec4(color.rgb, color.a * 0.4), color, uv.y);
    base.a *= misc.z;
    float t = misc.x;
    float speed = cam_depth.w;
    float depth = cam_depth.z;
    vec2 p = uv * vec2(3.0, 1.6) + vec2(cam_depth.x * depth / 1280.0 + t * speed, cam_depth.y * depth / 720.0);
    float n = fbm(p) * 0.75 + fbm(p * 2.7 + vec2(t * speed * 1.7, 0.0)) * 0.45;
    frag_color = vec4(base.rgb, base.a * clamp(n * 1.5 - 0.15, 0.0, 1.0) * misc.y);
}
@end
@program fog vs fs
