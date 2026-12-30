// Light binning for clustered forward shading: one thread per cluster of the view frustum grid
// that src/render3d/cluster.zig describes. The cluster's view-space box is tested against the
// bounding sphere of every light, lights in ascending order, at most 64 per cluster; decals and reflection
// probes by their box. The layout of the R32UI image is in src/render3d/cluster.zig.
@cs cs_bin
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
layout(binding=0) uniform cs_params {
    mat4 view;
    vec4 proj;      // half_x, half_y, 1 for an orthographic camera, number of lights
    vec4 zp;        // near, far, far / near, 0
    vec4 dec;       // number of decals, texels per decal, decals per row, 0
    vec4 prb;       // number of reflection probes, texels per probe, their row of the light texture, 0
};
layout(binding=0) uniform texture2D light_tex;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1, r32ui) uniform writeonly uimage2D out_list;
@image_sample_type light_tex unfilterable_float
@sampler_type fetch_smp nonfiltering

const int GX = 16;
const int GY = 9;
const int GZ = 24;
const int MAX_PER = 64;
const int NC = GX * GY * GZ;

bool obb_hits(vec3 c, vec3 a0, vec3 a1, vec3 a2, vec3 bmin, vec3 bmax) {
    vec3 bc = 0.5 * (bmin + bmax);
    vec3 hb = 0.5 * (bmax - bmin);
    vec3 d = c - bc;
    vec3 e = abs(a0) + abs(a1) + abs(a2);
    if (abs(d.x) > hb.x + e.x || abs(d.y) > hb.y + e.y || abs(d.z) > hb.z + e.z) return false;
    vec3 ax[3] = vec3[3](a0, a1, a2);
    for (int i = 0; i < 3; i++) {
        float l = length(ax[i]);
        if (l < 1e-6) continue;
        vec3 u = ax[i] / l;
        float rb = dot(hb, abs(u));
        if (abs(dot(u, d)) > l + rb) return false;
    }
    vec3 un[3] = vec3[3](vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, 1.0));
    for (int j = 0; j < 3; j++) {
        for (int i = 0; i < 3; i++) {
            vec3 n = cross(un[j], ax[i]);
            float nl = length(n);
            if (nl < 1e-6) continue;
            vec3 nn = n / nl;
            float ro = abs(dot(nn, a0)) + abs(dot(nn, a1)) + abs(dot(nn, a2));
            float rb = dot(hb, abs(nn));
            if (abs(dot(nn, d)) > ro + rb) return false;
        }
    }
    return true;
}

vec4 fetch_decal(int d, int k) {
    int per_row = int(dec.z + 0.5);
    int stride = int(dec.y + 0.5);
    return texelFetch(sampler2D(light_tex, fetch_smp), ivec2((d % per_row) * stride + k, 1 + d / per_row), 0);
}

vec4 fetch_probe(int p, int k) {
    return texelFetch(sampler2D(light_tex, fetch_smp), ivec2(p * int(prb.y + 0.5) + k, int(prb.z + 0.5)), 0);
}

vec3 corner(float nx, float ny, float z) {
    if (proj.z > 0.5) return vec3(nx * proj.x, ny * proj.y, -z);
    return vec3(nx * proj.x * z, ny * proj.y * z, -z);
}

void main() {
    int ci = int(gl_GlobalInvocationID.x);
    if (ci >= GX * GY * GZ) return;
    int iz = ci / (GX * GY);
    int iy = (ci / GX) % GY;
    int ix = ci % GX;
    float xs[2] = float[2](float(ix) / float(GX) * 2.0 - 1.0, float(ix + 1) / float(GX) * 2.0 - 1.0);
    float ys[2] = float[2](float(iy) / float(GY) * 2.0 - 1.0, float(iy + 1) / float(GY) * 2.0 - 1.0);
    float zs[2] = float[2](zp.x * pow(zp.z, float(iz) / float(GZ)), zp.x * pow(zp.z, float(iz + 1) / float(GZ)));
    vec3 bmin = vec3(1e30);
    vec3 bmax = vec3(-1e30);
    for (int a = 0; a < 2; a++) {
        for (int b = 0; b < 2; b++) {
            for (int c = 0; c < 2; c++) {
                vec3 p = corner(xs[a], ys[b], zs[c]);
                bmin = min(bmin, p);
                bmax = max(bmax, p);
            }
        }
    }
    int n = 0;
    int count = int(proj.w + 0.5);
    for (int li = 0; li < count; li++) {
        vec4 t0 = texelFetch(sampler2D(light_tex, fetch_smp), ivec2(li * 4, 0), 0);
        vec4 t1 = texelFetch(sampler2D(light_tex, fetch_smp), ivec2(li * 4 + 1, 0), 0);
        vec3 c = t0.xyz;
        float r = t0.w;
        if (t1.w > 0.5) {
            vec4 t2 = texelFetch(sampler2D(light_tex, fetch_smp), ivec2(li * 4 + 2, 0), 0);
            float cos_o = t2.w;
            float sin_o = sqrt(max(0.0, 1.0 - cos_o * cos_o));
            if (cos_o <= 0.70710678) {
                c = t0.xyz + t2.xyz * (t0.w * cos_o);
                r = t0.w * sin_o;
            } else {
                r = t0.w / (2.0 * cos_o);
                c = t0.xyz + t2.xyz * r;
            }
        }
        vec3 vc = (view * vec4(c, 1.0)).xyz;
        vec3 d = clamp(vc, bmin, bmax) - vc;
        if (dot(d, d) <= r * r && n < MAX_PER) {
            imageStore(out_list, ivec2(n, ci), uvec4(uint(li)));
            n++;
        }
    }
    imageStore(out_list, ivec2(MAX_PER, ci), uvec4(uint(n)));
    int nd = 0;
    int decals = int(dec.x + 0.5);
    for (int di = 0; di < decals; di++) {
        vec4 t7 = fetch_decal(di, 7);
        vec3 vc = (view * vec4(t7.xyz, 1.0)).xyz;
        vec3 a0 = (view * vec4(fetch_decal(di, 8).xyz, 0.0)).xyz;
        vec3 a1 = (view * vec4(fetch_decal(di, 9).xyz, 0.0)).xyz;
        vec3 a2 = (view * vec4(fetch_decal(di, 10).xyz, 0.0)).xyz;
        vec3 dd = clamp(vc, bmin, bmax) - vc;
        if (dot(dd, dd) > t7.w * t7.w) continue;
        if (nd < MAX_PER && obb_hits(vc, a0, a1, a2, bmin, bmax)) {
            imageStore(out_list, ivec2(nd, NC + ci), uvec4(uint(di)));
            nd++;
        }
    }
    imageStore(out_list, ivec2(MAX_PER, NC + ci), uvec4(uint(nd)));
    int np = 0;
    int probes = int(prb.x + 0.5);
    for (int pi = 0; pi < probes; pi++) {
        vec4 t7 = fetch_probe(pi, 7);
        vec3 vc = (view * vec4(fetch_probe(pi, 4).xyz, 1.0)).xyz;
        vec3 a0 = (view * vec4(t7.xyz, 0.0)).xyz;
        vec3 a1 = (view * vec4(fetch_probe(pi, 8).xyz, 0.0)).xyz;
        vec3 a2 = (view * vec4(fetch_probe(pi, 9).xyz, 0.0)).xyz;
        vec3 dd = clamp(vc, bmin, bmax) - vc;
        if (dot(dd, dd) > t7.w * t7.w) continue;
        if (np < MAX_PER && obb_hits(vc, a0, a1, a2, bmin, bmax)) {
            imageStore(out_list, ivec2(np, 2 * NC + ci), uvec4(uint(pi)));
            np++;
        }
    }
    imageStore(out_list, ivec2(MAX_PER, 2 * NC + ci), uvec4(uint(np)));
}
@end

@program cluster_bin cs_bin
