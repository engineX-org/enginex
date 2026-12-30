// A target is written with v = 0 on its first row: gl_FragCoord.y = 0 is the first row of a render target on
// GL, Metal, Vulkan and D3D11.
@vs vs
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
@end

@block dirs
const float PI = 3.14159265;

vec3 dir_of(vec2 uv) {
    float lon = (uv.x - 0.5) * 2.0 * PI;
    float th = uv.y * PI;
    return vec3(sin(th) * sin(lon), cos(th), -sin(th) * cos(lon));
}
@end

@fs fs_equirect
layout(binding=0) uniform probe_equirect_params {
    vec4 p0;   // target width, target height, directions along each side of a texel, 1 when render targets have their origin top left
};
layout(binding=0) uniform texture2D face0;
layout(binding=1) uniform texture2D face1;
layout(binding=2) uniform texture2D face2;
layout(binding=3) uniform texture2D face3;
layout(binding=4) uniform texture2D face4;
layout(binding=5) uniform texture2D face5;
layout(binding=0) uniform sampler face_smp;
out vec4 frag_color;

@include_block dirs

vec3 face_tap(vec3 d) {
    vec3 a = abs(d);
    vec3 fwd;
    vec3 up;
    int face;
    if (a.x >= a.y && a.x >= a.z) {
        face = d.x >= 0.0 ? 0 : 1;
        fwd = vec3(d.x >= 0.0 ? 1.0 : -1.0, 0.0, 0.0);
        up = vec3(0.0, 1.0, 0.0);
    } else if (a.y >= a.z) {
        face = d.y >= 0.0 ? 2 : 3;
        fwd = vec3(0.0, d.y >= 0.0 ? 1.0 : -1.0, 0.0);
        up = vec3(0.0, 0.0, d.y >= 0.0 ? -1.0 : 1.0);
    } else {
        face = d.z >= 0.0 ? 4 : 5;
        fwd = vec3(0.0, 0.0, d.z >= 0.0 ? 1.0 : -1.0);
        up = vec3(0.0, 1.0, 0.0);
    }
    vec3 right = cross(fwd, up);
    float depth = dot(d, fwd);
    vec2 uv = vec2(dot(d, right), dot(d, up)) / depth * 0.5 + 0.5;
    if (p0.w > 0.5) uv.y = 1.0 - uv.y;
    if (face == 0) return textureLod(sampler2D(face0, face_smp), uv, 0.0).rgb;
    if (face == 1) return textureLod(sampler2D(face1, face_smp), uv, 0.0).rgb;
    if (face == 2) return textureLod(sampler2D(face2, face_smp), uv, 0.0).rgb;
    if (face == 3) return textureLod(sampler2D(face3, face_smp), uv, 0.0).rgb;
    if (face == 4) return textureLod(sampler2D(face4, face_smp), uv, 0.0).rgb;
    return textureLod(sampler2D(face5, face_smp), uv, 0.0).rgb;
}

void main() {
    vec2 texel = floor(gl_FragCoord.xy);
    int n = int(p0.z + 0.5);
    vec3 sum = vec3(0.0);
    float wsum = 0.0;
    for (int j = 0; j < n; j++) {
        for (int i = 0; i < n; i++) {
            vec2 uv = (texel + (vec2(float(i), float(j)) + 0.5) / float(n)) / p0.xy;
            float w = sin(uv.y * PI);
            sum += min(face_tap(dir_of(uv)), vec3(1000.0)) * w;
            wsum += w;
        }
    }
    frag_color = vec4(sum / max(wsum, 1e-6), 1.0);
}
@end

@fs fs_sh
layout(binding=0) uniform probe_sh_params {
    vec4 p0;   // width and height of the level of the equirect image read, that level, row of the target (the probe's layer)
};
layout(binding=0) uniform texture2D sh_src;
layout(binding=0) uniform sampler sh_smp;
out vec4 frag_color;

@include_block dirs

float basis(int k, vec3 d) {
    if (k == 0) return 0.282095;
    if (k == 1) return 0.488603 * d.y;
    if (k == 2) return 0.488603 * d.z;
    if (k == 3) return 0.488603 * d.x;
    if (k == 4) return 1.092548 * d.x * d.y;
    if (k == 5) return 1.092548 * d.y * d.z;
    if (k == 6) return 0.315392 * (3.0 * d.z * d.z - 1.0);
    if (k == 7) return 1.092548 * d.x * d.z;
    return 0.546274 * (d.x * d.x - d.y * d.y);
}

void main() {
    ivec2 px = ivec2(gl_FragCoord.xy);
    if (px.y != int(p0.w + 0.5) || px.x > 8) discard;
    int k = px.x;
    int w = int(p0.x + 0.5);
    int h = int(p0.y + 0.5);
    vec3 acc = vec3(0.0);
    float weight = 0.0;
    for (int j = 0; j < h; j++) {
        float v = (float(j) + 0.5) / float(h);
        float dw = sin(v * PI);
        for (int i = 0; i < w; i++) {
            vec2 uv = vec2((float(i) + 0.5) / float(w), v);
            vec3 c = min(textureLod(sampler2D(sh_src, sh_smp), uv, p0.z).rgb, vec3(1000.0));
            acc += c * basis(k, dir_of(uv)) * dw;
            weight += dw;
        }
    }
    float lobe = k == 0 ? 1.0 : (k < 4 ? 2.0 / 3.0 : 0.25);
    frag_color = vec4(acc * (4.0 * PI / max(weight, 1e-6)) * lobe, 1.0);
}
@end

@program probe_equirect vs fs_equirect
@program probe_sh vs fs_sh
