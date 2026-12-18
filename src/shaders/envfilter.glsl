// Prefilters the sky for specular reflections. The target is an equirect image whose mip level k
// holds the sky blurred by a GGX lobe of roughness k / (levels - 1): level 0 is the sky itself, the
// rest are importance sampled from the source's mip chain (filtered importance sampling, so a few
// samples are enough). One fullscreen draw per level.
@vs vs
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
@end

@fs fs
layout(binding=0) uniform fs_params {
    vec4 p0;           // roughness, source rotation in radians, source width, source height
    vec4 p1;           // target width, target height, source mip count, 0
};
layout(binding=0) uniform texture2D src;
layout(binding=0) uniform sampler smp;
out vec4 frag_color;

const float PI = 3.14159265;
const int SAMPLES = 128;

vec3 dir_of(vec2 uv) {
    float lon = (uv.x - 0.5) * 2.0 * PI;
    float th = uv.y * PI;
    return vec3(sin(th) * sin(lon), cos(th), -sin(th) * cos(lon));
}

vec2 src_uv(vec3 d) {
    float lon = atan(d.x, -d.z) - p0.y;
    return vec2(lon / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}

float radical_inverse(uint i) {
    return float(bitfieldReverse(i)) * 2.3283064365386963e-10;
}

float d_ggx(float nh, float a) {
    float a2 = a * a;
    float d = nh * nh * (a2 - 1.0) + 1.0;
    return a2 / (PI * d * d);
}

void main() {
    // The target is sampled with v = 0 on its first row, which is gl_FragCoord.y = 0 on every
    // backend for a render target.
    vec2 uv = gl_FragCoord.xy / p1.xy;
    vec3 n = dir_of(uv);
    float rough = p0.x;
    float max_lod = p1.z - 1.0;
    if (rough < 0.001) {
        float lod = clamp(log2(p0.z / p1.x), 0.0, max_lod);
        frag_color = vec4(textureLod(sampler2D(src, smp), src_uv(n), lod).rgb, 1.0);
        return;
    }
    float a = rough * rough;
    vec3 up = abs(n.y) < 0.999 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 t = normalize(cross(up, n));
    vec3 b = cross(n, t);
    float texel_sa = 4.0 * PI / (p0.z * p0.w);
    vec3 sum = vec3(0.0);
    float wsum = 0.0;
    for (int i = 0; i < SAMPLES; i++) {
        vec2 xi = vec2(float(i) / float(SAMPLES), radical_inverse(uint(i)));
        float phi = 2.0 * PI * xi.x;
        float ct = sqrt((1.0 - xi.y) / (1.0 + (a * a - 1.0) * xi.y));
        float st = sqrt(max(1.0 - ct * ct, 0.0));
        vec3 h = normalize(t * (st * cos(phi)) + b * (st * sin(phi)) + n * ct);
        vec3 l = 2.0 * dot(n, h) * h - n;
        float nl = dot(n, l);
        if (nl <= 0.0) continue;
        // View equals normal, so the density of l is D / 4.
        float pdf = d_ggx(ct, a) * 0.25;
        float sample_sa = 1.0 / (float(SAMPLES) * pdf + 1e-4);
        float lod = clamp(0.5 * log2(sample_sa / texel_sa) + 1.0, 0.0, max_lod);
        sum += min(textureLod(sampler2D(src, smp), src_uv(l), lod).rgb, vec3(1000.0)) * nl;
        wsum += nl;
    }
    frag_color = vec4(sum / max(wsum, 1e-4), 1.0);
}
@end

@program env_filter vs fs
