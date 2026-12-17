// Light binning for clustered forward shading: one thread per cluster of the view frustum grid.
// The same arithmetic as src/engine/r3d/cluster.zig (`binReference`): the cluster's view-space
// box against the bounding sphere of every light, lights in ascending order, at most 64 per
// cluster. Results go to two R32UI images that the pbr shader reads as textures.
@cs cs_bin
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
layout(binding=0) uniform cs_params {
    mat4 view;
    vec4 proj;      // half_x, half_y, 1 for an orthographic camera, number of lights
    vec4 zp;        // near, far, far / near, 0
};
layout(binding=0) uniform texture2D light_tex;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1, r32ui) uniform writeonly uimage2D out_count;
layout(binding=2, r32ui) uniform writeonly uimage2D out_list;
@image_sample_type light_tex unfilterable_float
@sampler_type fetch_smp nonfiltering

const int GX = 16;
const int GY = 9;
const int GZ = 24;
const int MAX_PER = 64;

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
    imageStore(out_count, ivec2(ci, 0), uvec4(uint(n)));
}
@end

@program cluster_bin cs_bin
