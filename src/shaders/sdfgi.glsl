// Signed distance field global illumination (see `render3d/sdfgi.zig`), in compute programs.
//
// Every volume is a 2D image: a cascade's cells are stored as `dims.z` slices of `dims.x` x `dims.y`
// texels side by side, `atlas.x` across, and the cascades are stacked, `atlas.z` rows each. sokol's
// Vulkan backend makes a 2D view of a 3D storage image, which Vulkan rejects. A cascade is a grid that
// follows the camera: the cell with lattice coordinates L (whole cells of the cascade's own size,
// centred at (L + 0.5) * cell size) lives at L mod dims, so a grid that moves keeps the cells it still
// covers where they are.
//
// Units: a light of colour c lights a white diffuse surface facing it with radiance c / pi, as in
// pbr.glsl. Voxel light is the radiance a surface leaves. A probe's irradiance texel is
// (1 / pi) * the integral of the radiance over the cosine lobe, so `albedo * irradiance` is the radiance
// a diffuse surface leaves, and a uniform sky gives its own radiance.
@block params
layout(binding=0) uniform gi_params {
    vec4 dims;             // cells of a cascade in x, y and z, number of cascades
    vec4 atlas;            // slices across and down a cascade, rows of texels per cascade, 0
    vec4 probes;           // probes per cascade in x, y and z, spacing in cells
    vec4 patlas;           // probe tiles per row, tile rows per cascade, radiance tile size, irradiance tile size
    vec4 pdim;             // width of the probe image, rows of the tiles, first row of its irradiance tiles, rows with the visibility of the cells
    vec4 cas[8];           // xyz: first cell of the cascade (lattice), w: metres per cell
    vec4 casp[8];          // xyz: lattice of its first probe, w: 1 when its voxels are lit again this frame
    vec4 casq[8];          // x: 1 when its probes are traced again, y: cells share a slice of the direct light and the bounce (1: all of them), z: 1 to fill every history slot of a probe that is new, w: the slice of this frame (in the rounds of a warm-up: 1 to trace the new probes only)
    vec4 box_lo[8];        // boxes of cells to clear and fill (lattice, inclusive)
    vec4 box_hi[8];        // (exclusive)
    vec4 job;              // x: cascade, y: triangles, z: first triangle, w: boxes
    vec4 sun_dir;          // unit vector toward the sun, w = 1 when there is one
    vec4 sun_col;          // radiance of the sun
    vec4 lights_n;         // lights in the texture, 0, longest shadow ray in metres, normal offset in cells
    vec4 env_a;            // sky: 0 two colours, 1 image, 2 flat colour, 3 none; scale; top mip; mip read
    vec4 env_col;          // flat colour
    vec4 amb_sky;
    vec4 amb_gnd;
    vec4 cfg;              // bounce feedback, slabs of cells of a cascade in a pass over the cells, share of the new light a probe shows, 1 to read the sky
    vec4 step_a;           // distance in cells of the jump of a flood step, 1 in the second voxel dispatch, 0, 1 to test probes against surfaces
    vec4 ring;             // rays traced per probe in this dispatch, 1 in the rounds of a warm-up, the slot to write, history slots
};
@end

@block util
const float PI = 3.14159265;

// What the triangles leave in a cell: what the emissive ones cover of each of its faces (+x, -x, +y, ...), seen along the
// face's axis (the sum over the triangles of their area in the cell times the cosine to the axis, over the area of the
// face, in 1024ths, two faces to a word), the largest emission (shared exponent, 9 bits a colour), and the triangle whose
// albedo and normal the cell takes: the one with the largest area in the cell (12 bits) and of those the last (20 bits).
struct Acc {
    uint f01;
    uint f23;
    uint f45;
    uint e;
    uint owner;
};

uint pack_e(vec3 c) {
    c = clamp(c, vec3(0.0), vec3(65408.0));
    float mx = max(c.r, max(c.g, c.b));
    if (mx < 1e-6) return 0u;
    int ex = clamp(int(floor(log2(mx))) + 1, -15, 16);
    float sc = exp2(float(9 - ex));
    uvec3 q = uvec3(min(c * sc + 0.5, vec3(511.0)));
    return q.r | (q.g << 9u) | (q.b << 18u) | (uint(ex + 15) << 27u);
}

vec3 unpack_e(uint v) {
    if (v == 0u) return vec3(0.0);
    float sc = exp2(float(int(v >> 27u) - 15 - 9));
    return vec3(float(v & 511u), float((v >> 9u) & 511u), float((v >> 18u) & 511u)) * sc;
}

int pmod(int a, int n) {
    return ((a % n) + n) % n;
}

ivec3 pmod3(ivec3 a, ivec3 n) {
    return ivec3(pmod(a.x, n.x), pmod(a.y, n.y), pmod(a.z, n.z));
}

// Texel of the cell at `a` (0 to dims - 1) of cascade `c`.
ivec2 vox_px(int c, ivec3 a) {
    int cols = int(atlas.x + 0.5);
    int dx = int(dims.x + 0.5);
    int dy = int(dims.y + 0.5);
    return ivec2(a.x + (a.z % cols) * dx, a.y + (a.z / cols) * dy + c * int(atlas.z + 0.5));
}

// Index of the cell at `a` of cascade `c` in a buffer with an entry per texel of the volumes.
int vox_idx(int c, ivec3 a) {
    ivec2 px = vox_px(c, a);
    return px.y * (int(atlas.x + 0.5) * int(dims.x + 0.5)) + px.x;
}

// Direction of the octahedral map at `o` in 0..1; a point just outside the square continues across the
// edge. `w` is the solid angle of a unit of the square, up to a constant.
vec3 oct_decode(vec2 o, out float w) {
    vec2 p = o * 2.0 - 1.0;
    if (abs(p.x) > 1.0) {
        p.x = sign(p.x) * (2.0 - abs(p.x));
        p.y = -p.y;
    }
    if (abs(p.y) > 1.0) {
        p.y = sign(p.y) * (2.0 - abs(p.y));
        p.x = -p.x;
    }
    vec3 v = vec3(p.x, p.y, 1.0 - abs(p.x) - abs(p.y));
    if (v.z < 0.0) v.xy = (1.0 - abs(v.yx)) * vec2(v.x >= 0.0 ? 1.0 : -1.0, v.y >= 0.0 ? 1.0 : -1.0);
    float l = length(v);
    w = 1.0 / (l * l * l);
    return v / l;
}

float hash21(vec2 p) {
    vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

// Position in 0..1 of the octahedral map of the direction `d` (unit length).
vec2 oct_encode(vec3 d) {
    vec3 m = d / (abs(d.x) + abs(d.y) + abs(d.z));
    vec2 e = m.xy;
    if (m.z < 0.0) e = (1.0 - abs(m.yx)) * vec2(m.x >= 0.0 ? 1.0 : -1.0, m.y >= 0.0 ? 1.0 : -1.0);
    return e * 0.5 + 0.5;
}

// The slab of cells that thread z of a pass over the cells of every cascade handles. A cascade that takes a share of the
// slabs (`casq.y` of them: the direct light and the bounce are computed for the slabs whose z leaves `casq.w`) is
// `casq.y` times narrower in z, and `cfg.y` slabs of each cascade are in the dispatch.
int slice_z(int tz, int c) {
    int per = int(cfg.y + 0.5);
    int slices = int(casq[c].y + 0.5);
    int zi = tz % per;
    return slices > 1 ? zi * slices + int(casq[c].w + 0.5) : zi;
}

bool in_boxes(ivec3 l) {
    vec3 f = vec3(l);
    for (int i = 0; i < 8; i++) {
        if (float(i) >= job.w) break;
        if (all(greaterThanEqual(f, box_lo[i].xyz)) && all(lessThan(f, box_hi[i].xyz))) return true;
    }
    return false;
}
@end

// The march through the distance fields. Needs `sdf_tex` (rgba16f: distance in cells to the nearest solid
// cell centre, and the offset to it) and `gi_fetch`.
@block trace
vec4 sdf_fetch(int c, ivec3 l) {
    ivec3 d = ivec3(dims.xyz + 0.5);
    return texelFetch(sampler2D(sdf_tex, gi_fetch), vox_px(c, pmod3(l, d)), 0);
}

// The field at `p`, filtered as a trilinear fetch would. With `surf` a solid cell counts as 0 and a free one as one more
// than its distance, so that less one the value is about the distance to the surface of the voxels.
float sdf_lerp(int c, vec3 p, bool surf) {
    float cs = cas[c].w;
    vec3 q = p / cs - 0.5;
    vec3 fl = floor(q);
    vec3 f = q - fl;
    ivec3 i0 = ivec3(fl);
    ivec3 dd = ivec3(dims.xyz + 0.5);
    ivec3 m0 = pmod3(i0, dd);
    vec4 w = vec4((1.0 - f.x) * f.y, f.x * f.y, f.x * (1.0 - f.y), (1.0 - f.x) * (1.0 - f.y));
    if (m0.x + 1 < dd.x && m0.y + 1 < dd.y) {
        // The 2 x 2 cells of a slice are neighbours in the image: one gather gives them. A cell at the far edge of the grid
        // has its neighbour at the other end, which the gather would not find.
        ivec3 m1 = pmod3(i0 + ivec3(0, 0, 1), dd);
        vec2 inv = 1.0 / vec2(textureSize(sampler2D(sdf_tex, gi_fetch), 0));
        vec4 a = textureGather(sampler2D(sdf_tex, gi_fetch), (vec2(vox_px(c, m0)) + 1.0) * inv, 0);
        vec4 b = textureGather(sampler2D(sdf_tex, gi_fetch), (vec2(vox_px(c, m1)) + 1.0) * inv, 0);
        if (surf) {
            a = mix(vec4(0.0), a + 1.0, greaterThan(a, vec4(0.5)));
            b = mix(vec4(0.0), b + 1.0, greaterThan(b, vec4(0.5)));
        }
        // The order of a gather: (x, y + 1), (x + 1, y + 1), (x + 1, y), (x, y).
        return dot(a, w) * (1.0 - f.z) + dot(b, w) * f.z;
    }
    float d = 0.0;
    for (int i = 0; i < 8; i++) {
        ivec3 o = ivec3(i & 1, (i >> 1) & 1, i >> 2);
        vec3 w3 = mix(vec3(1.0) - f, f, vec3(o));
        float v = sdf_fetch(c, i0 + o).r;
        if (surf) v = v > 0.5 ? v + 1.0 : 0.0;
        d += w3.x * w3.y * w3.z * v;
    }
    return d;
}

float sdf_dist(int c, vec3 p) {
    return sdf_lerp(c, p, false);
}

// The finest cascade from `first` that has the point with a margin for the filter, or -1.
int pick_cascade(vec3 p, int first) {
    int n = int(dims.w + 0.5);
    for (int c = first; c < 8; c++) {
        if (c >= n) break;
        vec3 q = p / cas[c].w;
        vec3 lo = cas[c].xyz + 1.5;
        vec3 hi = cas[c].xyz + dims.xyz - 1.5;
        if (all(greaterThanEqual(q, lo)) && all(lessThan(q, hi))) return c;
    }
    return -1;
}

struct Hit {
    float t;
    int c;
    ivec3 cell;
    vec3 n;
    float vis;
};

// Marches from `ro` along `rd` for at most `tmax` metres, starting in cascade `first` and moving to coarser
// ones. Returns true at the surface of the voxels, with the solid cell nearest the point in `h.cell` and the surface's
// normal in `h.n`; `h.vis` is how open
// the ray was, 1 when nothing came close (for soft shadows with the factor `k`). Returns false with `h.c` -1 where the ray
// left the cascades, and -2 where it used up its `steps` close to a surface.
bool sdf_march(vec3 ro, vec3 rd, float tmax, int first, float k, int steps, out Hit h) {
    h.t = tmax;
    h.c = -1;
    h.cell = ivec3(0);
    h.n = vec3(0.0);
    h.vis = 1.0;
    float t = 0.0;
    float vis = 1.0;
    int i = 0;
    for (; i < steps; i++) {
        vec3 p = ro + rd * t;
        int c = pick_cascade(p, first);
        if (c < 0) break;
        float cs = cas[c].w;
        // Far from every surface the distance at the cell is enough: the point is within 0.87 cells of its centre, and a hit
        // needs a solid cell among the 8 around the point, within 1.74 cells, so a step of d0 - 0.87 - 1.74 skips nothing.
        float d0 = sdf_fetch(c, ivec3(floor(p / cs))).r;
        if (d0 > 4.0) {
            if (t > 0.0 && k > 0.0) vis = min(vis, k * (d0 - 0.87) * cs / t);
            t += (d0 - 2.61) * cs;
            if (t >= tmax) break;
            continue;
        }
        // Sphere tracing on the distance to the surface of the voxels, which reaches 0 about half a cell from a solid cell's
        // centre, where its face is.
        float s = sdf_lerp(c, p, true) - 1.0;
        if (s < 0.05) {
            // The solid cell nearest the point among the 8 around it, and the surface's normal: the gradient of the field.
            vec3 q = p / cs - 0.5;
            vec3 fl = floor(q);
            vec3 f = q - fl;
            ivec3 i0 = ivec3(fl);
            float best = 1e9;
            vec3 g = vec3(0.0);
            for (int j = 0; j < 8; j++) {
                ivec3 o = ivec3(j & 1, (j >> 1) & 1, j >> 2);
                ivec3 cj = i0 + o;
                float v = sdf_fetch(c, cj).r;
                vec3 w3 = mix(vec3(1.0) - f, f, vec3(o));
                vec3 sg = mix(vec3(-1.0), vec3(1.0), vec3(o));
                v = v > 0.5 ? v + 1.0 : 0.0;
                g += sg * vec3(w3.y * w3.z, w3.x * w3.z, w3.x * w3.y) * v;
                if (v > 0.5) continue;
                vec3 dj = f - vec3(o);
                float dd = dot(dj, dj);
                if (dd < best) {
                    best = dd;
                    h.cell = cj;
                }
            }
            h.n = length(g) > 1e-4 ? normalize(g) : -rd;
            h.t = t;
            h.c = c;
            h.vis = 0.0;
            return true;
        }
        if (t > 0.0 && k > 0.0) vis = min(vis, k * sdf_dist(c, p) * cs / t);
        t += s * cs;
        if (t >= tmax) break;
    }
    // A ray that creeps along a surface until its steps run out has not left: `h.c` says so (-2).
    if (i >= steps) h.c = -2;
    h.vis = clamp(vis, 0.0, 1.0);
    return false;
}

@end

// The sky the probes see where a ray leaves every cascade. Needs `env_tex` and `env_smp`.
@block sky
vec3 sky_radiance(vec3 d) {
    if (cfg.w < 0.5) return vec3(0.0);
    int mode = int(env_a.x + 0.5);
    if (mode == 0) return mix(amb_gnd.rgb, amb_sky.rgb, clamp(d.y * 0.5 + 0.5, 0.0, 1.0));
    if (mode == 2) return env_col.rgb;
    if (mode == 3) return vec3(0.0);
    vec2 uv = vec2(atan(d.x, -d.z) / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
    return textureLod(sampler2D(env_tex, env_smp), uv, env_a.w).rgb * env_a.y;
}
@end

// Clears the cells of the boxes of cascade `job.x`.
@cs cs_voxel_clear
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0, rgba16f) uniform writeonly image2D vc_albedo;
layout(binding=1, rgba16f) uniform writeonly image2D vc_normal;
layout(binding=2, rgba16f) uniform writeonly image2D vc_emit;
@include_block util
layout(std430, binding=3) buffer vc_acc_t { Acc vc_acc[]; };

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int c = int(job.x + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    ivec3 l = o + pmod3(id - o, d);
    if (!in_boxes(l)) return;
    ivec2 px = vox_px(c, id);
    imageStore(vc_albedo, px, vec4(0.0));
    imageStore(vc_normal, px, vec4(0.0));
    imageStore(vc_emit, px, vec4(0.0));
    vc_acc[vox_idx(0, id)] = Acc(0u, 0u, 0u, 0u, 0u);
}
@end

// One thread per triangle, in two dispatches. The first (`step_a.y` 0) adds to every cell of the boxes that the triangle
// touches what it covers of each of the cell's faces and its emission (see `Acc`), and claims the cell; the second writes
// the albedo and normal of the triangle that claimed it, so that a cell that several triangles touch looks the same in
// every run. A cell gives off its emission over the covered share of a face, so that a surface gives off the same light
// whatever its size and place against the cells. The triangles are 4 texels each: three corners with one channel of the
// albedo in w, and the emission.
@cs cs_voxel
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D tri_tex;
layout(binding=0) uniform sampler vx_fetch;
layout(binding=1, rgba16f) uniform writeonly image2D vx_albedo;
layout(binding=2, rgba16f) uniform writeonly image2D vx_normal;
@image_sample_type tri_tex unfilterable_float
@sampler_type vx_fetch nonfiltering
@include_block util
layout(std430, binding=3) buffer vx_acc_t { Acc vx_acc[]; };

// Area of the part of the triangle inside the box with centre `c` and half sizes `h`.
float clip_area(vec3 c, vec3 h, vec3 a, vec3 b, vec3 d) {
    vec3 poly[12];
    vec3 tmp[12];
    poly[0] = a - c;
    poly[1] = b - c;
    poly[2] = d - c;
    int n = 3;
    for (int k = 0; k < 6; k++) {
        int ax = k >> 1;
        float sg = (k & 1) == 0 ? 1.0 : -1.0;
        int m = 0;
        for (int i = 0; i < n; i++) {
            vec3 p = poly[i];
            vec3 q = poly[i + 1 < n ? i + 1 : 0];
            float dp = h[ax] - sg * p[ax];
            float dq = h[ax] - sg * q[ax];
            if (dp >= 0.0) tmp[m++] = p;
            if ((dp >= 0.0) != (dq >= 0.0)) tmp[m++] = mix(p, q, dp / (dp - dq));
        }
        n = m;
        if (n < 3) return 0.0;
        for (int i = 0; i < n; i++) poly[i] = tmp[i];
    }
    vec3 sum = vec3(0.0);
    for (int i = 1; i + 1 < n; i++) sum += cross(poly[i] - poly[0], poly[i + 1] - poly[0]);
    return 0.5 * length(sum);
}

bool axis_test(vec3 axis, vec3 v0, vec3 v1, vec3 v2, float h) {
    float p0 = dot(v0, axis);
    float p1 = dot(v1, axis);
    float p2 = dot(v2, axis);
    float r = h * (abs(axis.x) + abs(axis.y) + abs(axis.z));
    return !(min(p0, min(p1, p2)) > r || max(p0, max(p1, p2)) < -r);
}

// Triangle and box overlap by the separating axis test: the box has its centre at `c` and half size `h`.
bool tri_box(vec3 c, float h, vec3 a, vec3 b, vec3 d) {
    vec3 v0 = a - c;
    vec3 v1 = b - c;
    vec3 v2 = d - c;
    if (min(v0.x, min(v1.x, v2.x)) > h || max(v0.x, max(v1.x, v2.x)) < -h) return false;
    if (min(v0.y, min(v1.y, v2.y)) > h || max(v0.y, max(v1.y, v2.y)) < -h) return false;
    if (min(v0.z, min(v1.z, v2.z)) > h || max(v0.z, max(v1.z, v2.z)) < -h) return false;
    vec3 e0 = v1 - v0;
    vec3 e1 = v2 - v1;
    vec3 e2 = v0 - v2;
    vec3 n = cross(e0, e1);
    if (!axis_test(n, v0, v1, v2, h)) return false;
    if (!axis_test(vec3(0.0, -e0.z, e0.y), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(e0.z, 0.0, -e0.x), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(-e0.y, e0.x, 0.0), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(0.0, -e1.z, e1.y), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(e1.z, 0.0, -e1.x), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(-e1.y, e1.x, 0.0), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(0.0, -e2.z, e2.y), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(e2.z, 0.0, -e2.x), v0, v1, v2, h)) return false;
    if (!axis_test(vec3(-e2.y, e2.x, 0.0), v0, v1, v2, h)) return false;
    return true;
}

void main() {
    uint idx = gl_GlobalInvocationID.x + gl_GlobalInvocationID.y * 262144u;
    if (float(idx) >= job.y) return;
    uint tri = idx + uint(job.z + 0.5);
    ivec2 tp = ivec2(int((tri * 4u) % 4096u), int((tri * 4u) / 4096u));
    vec4 t0 = texelFetch(sampler2D(tri_tex, vx_fetch), tp, 0);
    vec4 t1 = texelFetch(sampler2D(tri_tex, vx_fetch), tp + ivec2(1, 0), 0);
    vec4 t2 = texelFetch(sampler2D(tri_tex, vx_fetch), tp + ivec2(2, 0), 0);
    vec4 t3 = texelFetch(sampler2D(tri_tex, vx_fetch), tp + ivec2(3, 0), 0);
    vec3 v0 = t0.xyz;
    vec3 v1 = t1.xyz;
    vec3 v2 = t2.xyz;
    vec3 albedo = vec3(t0.w, t1.w, t2.w);
    vec3 nrm = cross(v1 - v0, v2 - v0);
    float nl = length(nrm);
    if (nl < 1e-12) return;
    nrm /= nl;
    // A surface that lies on the border of two cells is in the one behind it: the triangle moves a millimetre into its mesh,
    // and a cell it only touches does not count.
    v0 -= nrm * 1e-3;
    v1 -= nrm * 1e-3;
    v2 -= nrm * 1e-3;
    int c = int(job.x + 0.5);
    float cs = cas[c].w;
    ivec3 d = ivec3(dims.xyz + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    vec3 lo = min(v0, min(v1, v2)) / cs;
    vec3 hi = max(v0, max(v1, v2)) / cs;
    ivec3 cmin = max(ivec3(floor(lo)), o);
    ivec3 cmax = min(ivec3(floor(hi)), o + d - 1);
    if (any(greaterThan(cmin, cmax))) return;
    bool emits = any(greaterThan(t3.rgb, vec3(0.0)));
    bool claim = step_a.y < 0.5;
    uint e = pack_e(t3.rgb);
    int budget = 262144;
    for (int z = cmin.z; z <= cmax.z; z++) {
        for (int y = cmin.y; y <= cmax.y; y++) {
            for (int x = cmin.x; x <= cmax.x; x++) {
                if (--budget < 0) return;
                ivec3 l = ivec3(x, y, z);
                if (!in_boxes(l)) continue;
                vec3 centre = (vec3(l) + 0.5) * cs;
                if (!tri_box(centre, 0.5 * cs - 1e-4, v0, v1, v2)) continue;
                int k = vox_idx(0, pmod3(l, d));
                if (!claim) {
                    if ((vx_acc[k].owner & 1048575u) != tri) continue;
                    ivec2 px = vox_px(c, pmod3(l, d));
                    imageStore(vx_albedo, px, vec4(albedo, 1.0));
                    imageStore(vx_normal, px, vec4(nrm, 1.0));
                    continue;
                }
                float cover = min(clip_area(centre, vec3(0.5 * cs), v0, v1, v2) / (cs * cs), 1.0);
                atomicMax(vx_acc[k].owner, (uint(cover * 4095.0 + 0.5) << 20u) | tri);
                if (!emits) continue;
                atomicMax(vx_acc[k].e, e);
                vec3 proj = abs(nrm) * (cover * 1024.0);
                atomicAdd(vx_acc[k].f01, uint(proj.x + 0.5) << (nrm.x < 0.0 ? 16u : 0u));
                atomicAdd(vx_acc[k].f23, uint(proj.y + 0.5) << (nrm.y < 0.0 ? 16u : 0u));
                atomicAdd(vx_acc[k].f45, uint(proj.z + 0.5) << (nrm.z < 0.0 ? 16u : 0u));
            }
        }
    }
}
@end

// Turns what the emissive triangles left in the cells of the boxes of cascade `job.x` into images: the emission, and the
// covered shares of the faces, 5 bits a face in 31sts, face f at bit 5 f.
@cs cs_voxel_emit
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0, r32ui) uniform writeonly uimage2D ve_faces;
layout(binding=2, rgba16f) uniform writeonly image2D ve_emit;
@include_block util
layout(std430, binding=1) readonly buffer ve_acc_t { Acc ve_acc[]; };

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int c = int(job.x + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    ivec3 l = o + pmod3(id - o, d);
    if (!in_boxes(l)) return;
    Acc a = ve_acc[vox_idx(0, id)];
    uint q = 0u;
    for (int f = 0; f < 6; f++) {
        uint word = f < 2 ? a.f01 : (f < 4 ? a.f23 : a.f45);
        float share = min(float((word >> uint(16 * (f & 1))) & 65535u) / 1024.0, 1.0);
        q |= uint(share * 31.0 + 0.5) << uint(5 * f);
    }
    imageStore(ve_faces, vox_px(c, id), uvec4(q, 0u, 0u, 0u));
    imageStore(ve_emit, vox_px(c, id), vec4(unpack_e(a.e), 0.0));
}
@end

// Jump flooding: the nearest solid cell of every cell of cascade `job.x`, in the cascade's own frame
// (cell `id` is lattice cell `origin + id`).
@cs cs_jfa_init
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D ji_vox;
layout(binding=0) uniform sampler ji_fetch;
layout(binding=1, rgba16f) uniform writeonly image2D ji_seed;
@image_sample_type ji_vox unfilterable_float
@sampler_type ji_fetch nonfiltering
@include_block util

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int c = int(job.x + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    float solid = texelFetch(sampler2D(ji_vox, ji_fetch), vox_px(c, pmod3(o + id, d)), 0).a;
    imageStore(ji_seed, vox_px(0, id), solid > 0.5 ? vec4(vec3(id), 1.0) : vec4(-1.0, -1.0, -1.0, 0.0));
}
@end

@cs cs_jfa_step
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D js_in;
layout(binding=0) uniform sampler js_fetch;
layout(binding=1, rgba16f) uniform writeonly image2D js_out;
@image_sample_type js_in unfilterable_float
@sampler_type js_fetch nonfiltering
@include_block util

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int stp = int(step_a.x + 0.5);
    vec4 best = texelFetch(sampler2D(js_in, js_fetch), vox_px(0, id), 0);
    vec3 fid = vec3(id);
    vec3 bd3 = best.xyz - fid;
    float bd = best.w > 0.5 ? dot(bd3, bd3) : 1e20;
    for (int dz = -1; dz <= 1; dz++) {
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0 && dz == 0) continue;
                ivec3 n = id + ivec3(dx, dy, dz) * stp;
                if (n.x < 0 || n.y < 0 || n.z < 0 || n.x >= d.x || n.y >= d.y || n.z >= d.z) continue;
                vec4 s = texelFetch(sampler2D(js_in, js_fetch), vox_px(0, n), 0);
                if (s.w < 0.5) continue;
                vec3 sd = s.xyz - fid;
                float dd = dot(sd, sd);
                if (dd < bd) {
                    bd = dd;
                    best = s;
                }
            }
        }
    }
    imageStore(js_out, vox_px(0, id), best);
}
@end

// Writes the distance field of cascade `job.x`: distance in cells to the nearest solid cell centre, and the
// offset to that cell.
@cs cs_jfa_final
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D jf_in;
layout(binding=0) uniform sampler jf_fetch;
layout(binding=1, rgba16f) uniform writeonly image2D jf_sdf;
@image_sample_type jf_in unfilterable_float
@sampler_type jf_fetch nonfiltering
@include_block util

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int c = int(job.x + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    vec4 s = texelFetch(sampler2D(jf_in, jf_fetch), vox_px(0, id), 0);
    vec4 r = vec4(127.0, 0.0, 0.0, 0.0);
    if (s.w > 0.5) {
        vec3 off = s.xyz - vec3(id);
        r = vec4(min(length(off), 127.0), off);
    }
    imageStore(jf_sdf, vox_px(c, pmod3(o + id, d)), r);
}
@end

// The light the sun and the lights leave from each solid cell (albedo / pi times the light that reaches it,
// plus its emission), with shadows from the distance fields. One thread per cell of every cascade whose
// `casp.w` is set; the z of the dispatch runs over the cells of all cascades.
@cs cs_direct
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D d_albedo;
layout(binding=1) uniform texture2D d_normal;
layout(binding=2) uniform texture2D d_sdf;
layout(binding=3) uniform texture2D d_lights;
layout(binding=0) uniform sampler d_fetch;
layout(binding=4, rgba16f) uniform writeonly image2D d_out;
@image_sample_type d_albedo unfilterable_float
@image_sample_type d_normal unfilterable_float
@image_sample_type d_sdf unfilterable_float
@image_sample_type d_lights unfilterable_float
@sampler_type d_fetch nonfiltering
#define sdf_tex d_sdf
#define gi_fetch d_fetch
@include_block util
@include_block trace

vec4 fetch_light(int i, int k) {
    return texelFetch(sampler2D(d_lights, d_fetch), ivec2(i * 4 + k, 0), 0);
}

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    int c = id.z / int(cfg.y + 0.5);
    if (id.x >= d.x || id.y >= d.y || c >= int(dims.w + 0.5)) return;
    if (casp[c].w < 0.5) return;
    ivec3 a = ivec3(id.xy, slice_z(id.z, c));
    if (a.z >= d.z) return;
    ivec2 px = vox_px(c, a);
    vec4 alb = texelFetch(sampler2D(d_albedo, d_fetch), px, 0);
    if (alb.a < 0.5) {
        imageStore(d_out, px, vec4(0.0));
        return;
    }
    vec3 n = texelFetch(sampler2D(d_normal, d_fetch), px, 0).xyz;
    n = length(n) > 0.1 ? normalize(n) : vec3(0.0, 1.0, 0.0);
    ivec3 o = ivec3(cas[c].xyz);
    ivec3 l = o + pmod3(a - o, d);
    float cs = cas[c].w;
    vec3 pos = (vec3(l) + 0.5) * cs;
    vec3 start = pos + n * (lights_n.w * cs);
    vec3 e = vec3(0.0);
    Hit h;
    if (sun_dir.w > 0.5) {
        float ndl = dot(n, sun_dir.xyz);
        if (ndl > 0.0) {
            sdf_march(start, sun_dir.xyz, lights_n.z, c, 0.0, 112, h);
            e += sun_col.rgb * (ndl * h.vis);
        }
    }
    int nl = int(lights_n.x + 0.5);
    for (int i = 0; i < nl; i++) {
        vec4 t0 = fetch_light(i, 0);
        vec4 t1 = fetch_light(i, 1);
        vec3 to_l = t0.xyz - start;
        float d2 = dot(to_l, to_l);
        float range = t0.w;
        if (d2 >= range * range) continue;
        float dist = sqrt(d2);
        vec3 L = to_l / max(dist, 1e-4);
        float ndl = dot(n, L);
        if (ndl <= 0.0) continue;
        float win = clamp(1.0 - (d2 / (range * range)) * (d2 / (range * range)), 0.0, 1.0);
        float att = win * win / max(d2, 0.01);
        vec3 radiance = t1.rgb * att;
        if (t1.w > 0.5) {
            vec4 t2 = fetch_light(i, 2);
            vec4 t3 = fetch_light(i, 3);
            float cd = dot(-L, t2.xyz);
            float spot = smoothstep(t2.w, max(t3.x, t2.w + 1e-3), cd);
            if (spot <= 0.0) continue;
            radiance *= spot;
        }
        sdf_march(start, L, max(dist - 0.5 * cs, 0.0), c, 8.0, 112, h);
        e += radiance * (ndl * h.vis);
    }
    imageStore(d_out, px, vec4(alb.rgb * e / PI, 1.0));
}
@end

// Adds the light that the probes bring to each solid cell, as bounce: `light = direct + albedo *
// feedback * irradiance(normal)`.
@cs cs_combine
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D c_albedo;
layout(binding=1) uniform texture2D c_normal;
layout(binding=2) uniform texture2D c_direct;
layout(binding=3) uniform texture2D c_probe;
layout(binding=0) uniform sampler c_fetch;
layout(binding=1) uniform sampler c_lin;
layout(binding=4, rgba16f) uniform writeonly image2D c_out;
@image_sample_type c_albedo unfilterable_float
@image_sample_type c_normal unfilterable_float
@image_sample_type c_direct unfilterable_float
@sampler_type c_fetch nonfiltering
@include_block util

// How much each of the 8 probes around the point `pb` sees it: the visibility the cells around it store (see
// `cs_occlusion`), blended the way a trilinear fetch would, from the cells that have any. `k0` is the lattice of the
// probe at the low corner.
float pick_vis(vec4 a, vec4 b, int ch) {
    int k = ch & 3;
    return ch < 4 ? a[k] : b[k];
}

void cell_visibility(int c, vec3 pb, ivec3 k0, out float vis[8]) {
    float cs = cas[c].w;
    int S = int(probes.w + 0.5);
    ivec3 d = ivec3(dims.xyz + 0.5);
    int occ_row = int(pdim.y + 0.5) + c * int(atlas.z + 0.5);
    vec3 qc = pb / cs - 0.5;
    ivec3 c0 = ivec3(floor(qc));
    vec3 fc = qc - vec3(c0);
    ivec3 h0 = c0 - S / 2;
    ivec3 m0 = pmod3(h0, ivec3(S));
    ivec3 nxt = ivec3(m0.x + 1 == S ? 1 : 0, m0.y + 1 == S ? 1 : 0, m0.z + 1 == S ? 1 : 0);
    float acc[8];
    float wacc[8];
    for (int i = 0; i < 8; i++) {
        acc[i] = 0.0;
        wacc[i] = 0.0;
    }
    for (int j = 0; j < 8; j++) {
        ivec3 oj = ivec3(j & 1, (j >> 1) & 1, j >> 2);
        vec3 w3 = mix(vec3(1.0) - fc, fc, vec3(oj));
        float cw = w3.x * w3.y * w3.z;
        ivec3 aj = pmod3(c0 + oj, d);
        vec4 t = texelFetch(sampler2D(c_probe, c_fetch), ivec2(aj.x + (aj.z % int(atlas.x + 0.5)) * d.x, occ_row + aj.y + (aj.z / int(atlas.x + 0.5)) * d.y), 0);
        vec4 oa = vec4(floor(t.x / 32.0), t.x - 32.0 * floor(t.x / 32.0), floor(t.y / 32.0), t.y - 32.0 * floor(t.y / 32.0)) / 31.0;
        vec4 ob = vec4(floor(t.z / 32.0), t.z - 32.0 * floor(t.z / 32.0), floor(t.w / 32.0), t.w - 32.0 * floor(t.w / 32.0)) / 31.0;
        if (dot(oa, vec4(1.0)) + dot(ob, vec4(1.0)) < 0.01) continue;
        int m = (oj.x * nxt.x) | ((oj.y * nxt.y) << 1) | ((oj.z * nxt.z) << 2);
        for (int i = 0; i < 8; i++) {
            if ((i & m) != m) continue;
            acc[i] += cw * pick_vis(oa, ob, i & ~m);
            wacc[i] += cw;
        }
    }
    for (int i = 0; i < 8; i++) vis[i] = wacc[i] > 1e-4 ? acc[i] / wacc[i] : 0.0;
}

// The irradiance the probes of cascade `c` give a point `p` that faces `n`, or w = 0 where they have none.
vec4 probe_irradiance(int c, vec3 p, vec3 n) {
    float cs = cas[c].w;
    float spacing = cs * probes.w;
    vec3 pb = p + n * (1.1 * cs);
    vec3 q = (pb / cs - 0.5 - 0.5 * probes.w) / probes.w - casp[c].xyz;
    vec3 pmax = probes.xyz - 1.0;
    if (any(lessThan(q, vec3(0.0))) || any(greaterThan(q, pmax))) return vec4(0.0);
    ivec3 base = ivec3(floor(min(q, pmax - 0.001)));
    vec3 f = q - vec3(base);
    ivec3 pn = ivec3(probes.xyz + 0.5);
    ivec3 kp = ivec3(casp[c].xyz);
    int per_row = int(patlas.x + 0.5);
    float ti = patlas.w;
    float vis[8];
    for (int i = 0; i < 8; i++) vis[i] = 1.0;
    if (step_a.w > 0.5) cell_visibility(c, pb, kp + base, vis);
    vec3 sum = vec3(0.0);
    float wsum = 0.0;
    vec2 o = oct_encode(n);
    int rows_c = int(patlas.y + 0.5);
    for (int i = 0; i < 8; i++) {
        ivec3 off = ivec3(i & 1, (i >> 1) & 1, i >> 2);
        vec3 w3 = mix(vec3(1.0) - f, f, vec3(off));
        float w = w3.x * w3.y * w3.z * vis[i];
        if (w <= 1e-5) continue;
        ivec3 ti3 = pmod3(base + off + kp, pn);
        int pid = ti3.x + pn.x * (ti3.y + pn.y * ti3.z);
        int tx = pid % per_row;
        int ty = pid / per_row;
        float y0 = pdim.z + float(c) * patlas.y * ti;
        vec2 px = vec2(float(tx) * ti, y0 + float(ty) * ti) + 1.0 + o * (ti - 2.0);
        vec4 pi = textureLod(sampler2D(c_probe, c_lin), px / vec2(pdim.x, pdim.w), 0.0);
        if (pi.a < 0.5) continue;
        sum += pi.rgb * w;
        wsum += w;
    }
    if (wsum < 1e-4) return vec4(0.0);
    return vec4(sum / wsum, 1.0);
}

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    int c = id.z / int(cfg.y + 0.5);
    if (id.x >= d.x || id.y >= d.y || c >= int(dims.w + 0.5)) return;
    if (casq[c].x < 0.5) return;
    ivec3 a = ivec3(id.xy, slice_z(id.z, c));
    if (a.z >= d.z) return;
    ivec2 px = vox_px(c, a);
    vec4 alb = texelFetch(sampler2D(c_albedo, c_fetch), px, 0);
    if (alb.a < 0.5) {
        imageStore(c_out, px, vec4(0.0));
        return;
    }
    vec4 dl = texelFetch(sampler2D(c_direct, c_fetch), px, 0);
    vec3 outv = dl.rgb;
    if (cfg.x > 0.0) {
        vec3 n = texelFetch(sampler2D(c_normal, c_fetch), px, 0).xyz;
        n = length(n) > 0.1 ? normalize(n) : vec3(0.0, 1.0, 0.0);
        ivec3 o = ivec3(cas[c].xyz);
        ivec3 l = o + pmod3(a - o, d);
        vec3 pos = (vec3(l) + 0.5) * cas[c].w;
        vec4 irr = vec4(0.0);
        for (int k = c; k < 8; k++) {
            if (k >= int(dims.w + 0.5)) break;
            irr = probe_irradiance(k, pos, n);
            if (irr.w > 0.5) break;
        }
        outv += alb.rgb * irr.rgb * cfg.x;
    }
    imageStore(c_out, px, vec4(outv, 1.0));
}
@end

// Where the probes of cascade `job.x` go: a probe at a surface or in a solid is pushed out of it along the gradient of
// the field, by at most 0.45 of the spacing, and is left out (w = 0) when that is not enough. One texel for each probe,
// at the place of its tile.
@cs cs_place
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D pl_sdf;
layout(binding=0) uniform sampler pl_fetch;
layout(binding=1, rgba16f) uniform writeonly image2D pl_out;
@image_sample_type pl_sdf unfilterable_float
@sampler_type pl_fetch nonfiltering
#define sdf_tex pl_sdf
#define gi_fetch pl_fetch
@include_block util
@include_block trace

void main() {
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    int per_row = int(patlas.x + 0.5);
    int rows_c = int(patlas.y + 0.5);
    if (id.x >= per_row || id.y >= rows_c) return;
    int c = int(job.x + 0.5);
    ivec3 pn = ivec3(probes.xyz + 0.5);
    int pid = id.y * per_row + id.x;
    ivec2 out_px = ivec2(id.x, c * rows_c + id.y);
    if (pid >= pn.x * pn.y * pn.z) {
        imageStore(pl_out, out_px, vec4(0.0));
        return;
    }
    ivec3 ti = ivec3(pid % pn.x, (pid / pn.x) % pn.y, pid / (pn.x * pn.y));
    ivec3 kp = ivec3(casp[c].xyz);
    ivec3 k = kp + pmod3(ti - kp, pn);
    float cs = cas[c].w;
    vec3 pos = (vec3(k) * probes.w + 0.5 * probes.w + 0.5) * cs;
    if (pick_cascade(pos, c) != c) {
        imageStore(pl_out, out_px, vec4(0.0, 0.0, 0.0, 1.0));
        return;
    }
    vec3 p = pos;
    for (int i = 0; i < 4; i++) {
        float d = sdf_dist(c, p);
        if (d >= 1.5) break;
        float hh = 0.5 * cs;
        vec3 g = vec3(
            sdf_dist(c, p + vec3(hh, 0.0, 0.0)) - sdf_dist(c, p - vec3(hh, 0.0, 0.0)),
            sdf_dist(c, p + vec3(0.0, hh, 0.0)) - sdf_dist(c, p - vec3(0.0, hh, 0.0)),
            sdf_dist(c, p + vec3(0.0, 0.0, hh)) - sdf_dist(c, p - vec3(0.0, 0.0, hh)));
        float gl = length(g);
        if (gl < 1e-3) break;
        p += g / gl * ((1.8 - d) * cs);
    }
    // Inside a solid the field has no gradient: look along the six axes for the nearest free place.
    if (sdf_dist(c, p) < 1.2) {
        vec3 dirs[6] = vec3[](vec3(1.0, 0.0, 0.0), vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 0.0, -1.0));
        float best = 99.0;
        vec3 found = p;
        for (int a = 0; a < 6; a++) {
            for (int t = 1; t <= 4; t++) {
                vec3 q = pos + dirs[a] * (float(t) * cs);
                if (pick_cascade(q, c) != c) break;
                if (sdf_dist(c, q) >= 1.5) {
                    if (float(t) < best) {
                        best = float(t);
                        found = q;
                    }
                    break;
                }
            }
        }
        p = found;
    }
    vec3 off = p - pos;
    bool ok = pick_cascade(p, c) == c && sdf_dist(c, p) >= 1.2 && length(off) <= 0.5 * probes.w * cs;
    imageStore(pl_out, out_px, vec4(ok ? off : vec3(0.0), ok ? 1.0 : 0.0));
}
@end

// For every free cell of cascade `job.x`, how much each of the 8 probes of the probe cube around its centre sees it:
// the least distance to a solid cell along the way, in cells, turned into 0 (a solid cell in the way) to 1 (clear by a
// cell). Probe i is at the corner (i & 1, (i >> 1) & 1, i >> 2) of the cube; probes 0 to 3 go to the red to alpha
// channels of the first band of the image, 4 to 7 to the second band, below the first. A solid cell, which no point
// that is lit stands in, stores zeros.
@cs cs_occlusion
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D o_sdf;
layout(binding=1) uniform texture2D o_place;
layout(binding=2) uniform texture2D o_emit;
layout(binding=0) uniform sampler o_fetch;
layout(binding=3, rgba16f) uniform writeonly image2D o_out;
@image_sample_type o_sdf unfilterable_float
@image_sample_type o_place unfilterable_float
@image_sample_type o_emit unfilterable_float
@sampler_type o_fetch nonfiltering
#define sdf_tex o_sdf
#define gi_fetch o_fetch
@include_block util
@include_block trace

float pack_vis(float hi, float lo) {
    return floor(hi * 31.0 + 0.5) * 32.0 + floor(lo * 31.0 + 0.5);
}

float probe_view(int c, vec3 from, vec3 to, ivec3 o, ivec3 d) {
    vec3 dir = to - from;
    float len = length(dir);
    if (len < 1e-3) return 1.0;
    dir /= len;
    float dmin = 4.0;
    float t = 0.0;
    for (int i = 0; i < 48; i++) {
        ivec3 cell = ivec3(floor(from + dir * t));
        if (any(lessThan(cell, o)) || any(greaterThanEqual(cell, o + d))) break;
        vec4 sd = sdf_fetch(c, cell);
        float dd = sd.r;
        // A cell that gives off light does not hide a probe: a lamp lights what is around it. Whether a solid cell is the
        // nearest to a point beside a lamp that stands on a floor can go either way, so the cells beside the point count too.
        if (dd < 1.5) {
            bool lamp = false;
            for (int n = 0; n < 7 && !lamp; n++) {
                ivec3 nc = cell;
                if (n > 0) nc[(n - 1) >> 1] += ((n - 1) & 1) == 0 ? 1 : -1;
                lamp = any(greaterThan(texelFetch(sampler2D(o_emit, o_fetch), vox_px(c, pmod3(nc, d)), 0).rgb, vec3(0.0)));
            }
            if (lamp) dd = max(dd, 1.0);
        }
        dmin = min(dmin, dd);
        if (dd < 0.5 || t >= len) break;
        t = min(t + max(dd - 0.87, 0.5), len);
    }
    return clamp((dmin - 0.5) * 2.0, 0.0, 1.0);
}

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    ivec3 d = ivec3(dims.xyz + 0.5);
    if (id.x >= d.x || id.y >= d.y || id.z >= d.z) return;
    int c = int(job.x + 0.5);
    ivec3 o = ivec3(cas[c].xyz);
    ivec3 l = o + pmod3(id - o, d);
    ivec2 px = vox_px(c, id);
    float v[8];
    for (int i = 0; i < 8; i++) v[i] = 0.0;
    int S = int(probes.w + 0.5);
    // A free cell sees the probes from its centre. A solid cell, which a point at a joint of two surfaces can end up
    // in, takes the best of the free cells around it (a wall two cells thick has only its own side's).
    bool solid = sdf_fetch(c, l).r < 0.5;
    for (int n = 0; n < 27; n++) {
        ivec3 lc = l;
        if (n > 0) {
            if (!solid) break;
            // The 26 cells around it; a wall of two cells only has its own side within reach.
            int k = n < 14 ? n - 1 : n;
            lc += ivec3(k % 3 - 1, (k / 3) % 3 - 1, k / 9 - 1);
            if (any(lessThan(lc, o)) || any(greaterThanEqual(lc, o + d))) continue;
            if (sdf_fetch(c, lc).r < 0.5) continue;
        } else if (solid) {
            continue;
        }
        ivec3 hl = l - S / 2;
        ivec3 base = (hl - pmod3(hl, ivec3(S))) / S;
        vec3 from = vec3(lc) + 0.5;
        ivec3 pn = ivec3(probes.xyz + 0.5);
        int per_row = int(patlas.x + 0.5);
        int rows_c = int(patlas.y + 0.5);
        for (int i = 0; i < 8; i++) {
            ivec3 off = ivec3(i & 1, (i >> 1) & 1, i >> 2);
            ivec3 k = base + off;
            ivec3 t3 = pmod3(k, pn);
            int pid = t3.x + pn.x * (t3.y + pn.y * t3.z);
            vec4 pl = texelFetch(sampler2D(o_place, o_fetch), ivec2(pid % per_row, c * rows_c + pid / per_row), 0);
            if (pl.a < 0.5) continue;
            v[i] = max(v[i], probe_view(c, from, vec3(k * S) + 0.5 * float(S) + 0.5 + pl.xyz / cas[c].w, o, d));
        }
    }
    // Two values of 5 bits in each channel, as the number hi * 32 + lo (exact in a half).
    vec4 t = vec4(pack_vis(v[0], v[1]), pack_vis(v[2], v[3]), pack_vis(v[4], v[5]), pack_vis(v[6], v[7]));
    ivec2 at = ivec2(px.x, int(pdim.y + 0.5) + px.y);
    imageStore(o_out, at, t);
}
@end

// Spherical harmonics of order 2 (9 coefficients): the radiance a probe sees is kept as `c_k = 4 pi / n * sum L Y_k`
// over the rays, the irradiance (divided by pi) in the direction `n` is `sum l_k c_k Y_k(n)` with `l` = 1, 2/3 and 1/4
// for the bands 0, 1 and 2, and the radiance in the direction `d` is `sum c_k Y_k(d)`.
@block sh
// The irradiance maps hold `PROBE_IRRADIANCE_SCALE` times that irradiance: the cosine-weighted integral of the radiance
// divided by 4 instead of by pi. The scale reaches the surfaces the probes light and every bounce, so a room's light
// grows by more than 4 / pi. It matches a common convention for probe irradiance on purpose and is not fitted to a scene.
const float PROBE_IRRADIANCE_SCALE = 1.2732395;
float sh_y(int k, vec3 d) {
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

// The `j`-th of `total` directions of a spiral that covers the sphere evenly, turned by `rot` about the y axis.
vec3 sphere_dir(int j, int total, float rot) {
    float z = 1.0 - 2.0 * (float(j) + 0.5) / float(total);
    float r = sqrt(max(1.0 - z * z, 0.0));
    float a = float(j) * 2.39996323 + rot;
    return vec3(r * cos(a), z, r * sin(a));
}
@end

// Traces rays for the probes of cascade `lights_n.y`. A probe keeps `ring.w` slots of spherical harmonics of the light its
// rays found, and in every frame `ring.x` rays go into one slot: slot `s` has the rays `s`, `s + slots`, `s + 2 slots` ... of a
// spiral of `ring.x * slots` directions that starts at an angle of its own for each probe. What a probe shows is the
// average of its slots (`cs_irradiance`), so a changed light moves it in small steps, and when nothing changes the
// same rays give the same slots: the picture does not move at all. A probe that is new fills every slot.
@cs cs_trace
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D t_sdf;
layout(binding=1) uniform texture2D t_light;
layout(binding=2) uniform texture2D t_ctl;
layout(binding=3) uniform texture2D t_env;
layout(binding=4) uniform texture2D t_normal;
layout(binding=5) uniform texture2D t_place;
layout(binding=7) uniform texture2D t_emit;
layout(binding=8) uniform utexture2D t_faces;
layout(binding=0) uniform sampler t_fetch;
layout(binding=1) uniform sampler t_env_smp;
layout(binding=6, rgba16f) uniform writeonly image2D t_out;
@image_sample_type t_sdf unfilterable_float
@image_sample_type t_light unfilterable_float
@image_sample_type t_ctl unfilterable_float
@image_sample_type t_normal unfilterable_float
@image_sample_type t_place unfilterable_float
@image_sample_type t_emit unfilterable_float
@image_sample_type t_faces uint
@sampler_type t_fetch nonfiltering
#define sdf_tex t_sdf
#define gi_fetch t_fetch
#define env_tex t_env
#define env_smp t_env_smp
@include_block util
@include_block trace
@include_block sky
@include_block sh

shared vec4 s_rad[64];
shared vec3 s_dir[64];

void main() {
    int per_row = int(patlas.x + 0.5);
    int rows_c = int(patlas.y + 0.5);
    int ncas = int(dims.w + 0.5);
    ivec3 pn = ivec3(probes.xyz + 0.5);
    int np = pn.x * pn.y * pn.z;
    int rays = int(ring.x + 0.5);
    int slots = int(ring.w + 0.5);
    int slot = int(ring.z + 0.5) % slots;
    int u = int(gl_LocalInvocationID.x);
    int per_wg = 64 / rays;
    int per_cas = per_row * rows_c;
    int c = int(lights_n.y + 0.5);
    int first = int(gl_WorkGroupID.x) * per_wg;
    int k = u % rays;
    int pslot = first + u / rays;
    vec4 res = vec4(0.0);
    vec3 rd = vec3(0.0, 1.0, 0.0);
    if (u < per_wg * rays && pslot < per_cas) {
        int pid = pslot;
        ivec2 cpos = ivec2(pid % per_row, c * rows_c + pid / per_row);
        vec4 pl = texelFetch(sampler2D(t_place, t_fetch), cpos, 0);
        bool skip = casq[c].w > 0.5 && texelFetch(sampler2D(t_ctl, t_fetch), cpos, 0).g < 0.5;
        if (pid < np && casq[c].x > 0.5 && pl.a >= 0.5 && !skip) {
            ivec3 ti = ivec3(pid % pn.x, (pid / pn.x) % pn.y, pid / (pn.x * pn.y));
            ivec3 kp = ivec3(casp[c].xyz);
            ivec3 kk = kp + pmod3(ti - kp, pn);
            float cs = cas[c].w;
            vec3 pos = (vec3(kk) * probes.w + 0.5 * probes.w + 0.5) * cs + pl.xyz;
            rd = sphere_dir(slot + k * slots, rays * slots, 6.2831853 * hash21(vec2(float(pid), float(c) + 7.0)));
            Hit h;
            vec3 rad;
            if (sdf_march(pos, rd, lights_n.z, c, 0.0, 40, h)) {
                ivec3 dd = ivec3(dims.xyz + 0.5);
                ivec2 vp = vox_px(h.c, pmod3(h.cell, dd));
                vec3 nn = texelFetch(sampler2D(t_normal, t_fetch), vp, 0).xyz;
                // The back of a surface gives no light. A cell gives off its emission over the share of its faces that its
                // emitters cover, for the faces that the surface where the ray ends faces.
                vec3 lit = dot(nn, rd) > 0.1 ? vec3(0.0) : texelFetch(sampler2D(t_light, t_fetch), vp, 0).rgb;
                uint q = texelFetch(usampler2D(t_faces, t_fetch), vp, 0).r;
                float num = 0.0;
                for (int f = 0; f < 6; f++) {
                    float share = float((q >> uint(5 * f)) & 31u) / 31.0;
                    num += share * max(0.0, (f & 1) == 0 ? h.n[f >> 1] : -h.n[f >> 1]);
                }
                float den = abs(h.n.x) + abs(h.n.y) + abs(h.n.z);
                rad = lit + texelFetch(sampler2D(t_emit, t_fetch), vp, 0).rgb * (den > 1e-3 ? num / den : 0.0);
            } else if (h.c == -2) {
                // Grazing a surface for good: not the sky.
                rad = vec3(0.0);
            } else {
                rad = sky_radiance(rd);
            }
            res = vec4(min(rad, vec3(200.0)), 1.0);
        }
    }
    s_rad[u] = res;
    s_dir[u] = rd;
    barrier();
    for (int t = u; t < per_wg * 9; t += 64) {
        int pid = first + t / 9;
        int coef = t % 9;
        if (pid >= per_cas || pid >= np || casq[c].x < 0.5) continue;
        int base = (t / 9) * rays;
        vec3 acc = vec3(0.0);
        float placed = 0.0;
        for (int i = 0; i < rays; i++) {
            vec4 r = s_rad[base + i];
            acc += r.rgb * sh_y(coef, s_dir[base + i]);
            placed = max(placed, r.a);
        }
        vec4 v = vec4(acc * (12.5663706 / float(rays)), placed);
        int x = (pid % per_row) * 9 + coef;
        int y0 = pid / per_row;
        ivec2 cpos = ivec2(pid % per_row, c * rows_c + y0);
        bool fresh = texelFetch(sampler2D(t_ctl, t_fetch), cpos, 0).g > 0.5;
        // A cascade that only has new probes to fill leaves the others as they are.
        if (casq[c].w > 0.5 && !fresh) continue;
        bool fill = fresh && casq[c].z > 0.5;
        if (fill) {
            for (int s = 0; s < slots; s++) imageStore(t_out, ivec2(x, (s * ncas + c) * rows_c + y0), v);
        } else {
            imageStore(t_out, ivec2(x, (slot * ncas + c) * rows_c + y0), v);
        }
    }
}
@end

// Writes what the probes show: for each probe the radiance map (8 x 8 directions with a border of one texel that
// continues across the edge) and the irradiance map, both from the spherical harmonics of the probe. In a frame of
// traces (`ring.y` is 0) those are the average of the history slots, blended into what the probe showed (`cfg.z` of
// the new one, all of it for a probe that is new), so that a light that changes everywhere at once fades in
// steps that shrink; in the rounds of a warm-up (`ring.y` is 1) they are the average itself. One workgroup of 64
// threads is one probe and one thread a texel of the 8 x 8 maps.
@cs cs_irradiance
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
@include_block params
layout(binding=0) uniform texture2D r_ring;
layout(binding=1) uniform texture2D r_prev;
layout(binding=2) uniform texture2D r_ctl;
layout(binding=0) uniform sampler r_fetch;
layout(binding=3, rgba16f) uniform writeonly image2D r_out;
layout(binding=4, rgba16f) uniform writeonly image2D r_shown;
@image_sample_type r_ring unfilterable_float
@image_sample_type r_prev unfilterable_float
@image_sample_type r_ctl unfilterable_float
@sampler_type r_fetch nonfiltering
@include_block util
@include_block sh

shared vec3 s_sh[9];
shared float s_placed;

void main() {
    int u = int(gl_LocalInvocationID.x);
    int per_row = int(patlas.x + 0.5);
    int rows_c = int(patlas.y + 0.5);
    int ncas = int(dims.w + 0.5);
    int tr = int(patlas.z + 0.5);
    int ti = int(patlas.w + 0.5);
    int c = int(gl_WorkGroupID.y) / rows_c;
    int y0 = int(gl_WorkGroupID.y) % rows_c;
    int pid = y0 * per_row + int(gl_WorkGroupID.x);
    ivec3 pn = ivec3(probes.xyz + 0.5);
    int np = pn.x * pn.y * pn.z;
    if (c >= ncas || pid >= np || casq[c].x < 0.5) return;
    int slots = int(ring.w + 0.5);
    ivec2 cpos = ivec2(pid % per_row, c * rows_c + y0);
    if (u < 9) {
        vec4 acc = vec4(0.0);
        int x = (pid % per_row) * 9 + u;
        bool fresh = texelFetch(sampler2D(r_ctl, r_fetch), cpos, 0).g > 0.5;
        // In the rounds of a warm-up the rounds so far are the slots that hold the new light: the others hold the old.
        int used = (ring.y > 0.5 && !fresh) ? min(int(ring.z + 0.5) + 1, slots) : slots;
        for (int s = 0; s < used; s++) acc += texelFetch(sampler2D(r_ring, r_fetch), ivec2(x, (s * ncas + c) * rows_c + y0), 0);
        acc /= float(used);
        vec4 sh = acc;
        if (ring.y < 0.5) {
            vec4 prev = texelFetch(sampler2D(r_prev, r_fetch), ivec2(x, c * rows_c + y0), 0);
            sh = fresh ? acc : mix(prev, acc, cfg.z);
            imageStore(r_shown, ivec2(x, c * rows_c + y0), sh);
        }
        s_sh[u] = sh.rgb;
        if (u == 0) s_placed = sh.a > 0.5 ? 1.0 : 0.0;
    }
    barrier();
    float placed = s_placed;
    int tx = u % 8;
    int ty = u / 8;
    ivec2 tile = ivec2((pid % per_row) * tr, c * rows_c * tr + y0 * tr);
    float w;
    vec3 d = oct_decode((vec2(float(tx), float(ty)) + 0.5) / 8.0, w);
    vec3 rad = vec3(0.0);
    for (int k = 0; k < 9; k++) rad += s_sh[k] * sh_y(k, d);
    imageStore(r_out, tile + ivec2(tx + 1, ty + 1), vec4(placed > 0.5 ? max(rad, vec3(0.0)) : vec3(0.0), placed));
    if (u < 36) {
        // The border of the radiance map: the directions beyond the edge continue on the other side of the fold.
        int bx;
        int by;
        if (u < 10) {
            bx = u;
            by = 0;
        } else if (u < 20) {
            bx = u - 10;
            by = 9;
        } else if (u < 28) {
            bx = 0;
            by = u - 19;
        } else {
            bx = 9;
            by = u - 27;
        }
        vec3 db = oct_decode((vec2(float(bx), float(by)) - 0.5) / 8.0, w);
        vec3 rb = vec3(0.0);
        for (int k = 0; k < 9; k++) rb += s_sh[k] * sh_y(k, db);
        imageStore(r_out, tile + ivec2(bx, by), vec4(placed > 0.5 ? max(rb, vec3(0.0)) : vec3(0.0), placed));
    }
    vec3 n = oct_decode((vec2(float(tx), float(ty)) - 0.5) / float(ti - 2), w);
    vec3 irr = vec3(0.0);
    for (int k = 0; k < 9; k++) irr += s_sh[k] * (sh_y(k, n) * (k == 0 ? 1.0 : (k < 4 ? 0.6666667 : 0.25)));
    irr *= PROBE_IRRADIANCE_SCALE;
    int first_irr = int(pdim.z + 0.5);
    ivec2 at = ivec2((pid % per_row) * ti + tx, first_irr + (c * rows_c + y0) * ti + ty);
    imageStore(r_out, at, vec4(placed > 0.5 ? max(irr, vec3(0.0)) : vec3(0.0), placed));
}
@end

// Writes `value` into every texel of an image.
@cs cs_clear
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform gi_clear_params {
    vec4 size;             // width and height of the image
    vec4 value;
};
layout(binding=0, rgba16f) uniform writeonly image2D out_clear;

void main() {
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (float(id.x) >= size.x || float(id.y) >= size.y) return;
    imageStore(out_clear, id, value);
}
@end

@program sdfgi_voxel_clear cs_voxel_clear
@program sdfgi_voxel cs_voxel
@program sdfgi_voxel_emit cs_voxel_emit
@program sdfgi_jfa_init cs_jfa_init
@program sdfgi_jfa_step cs_jfa_step
@program sdfgi_jfa_final cs_jfa_final
@program sdfgi_direct cs_direct
@program sdfgi_combine cs_combine
@program sdfgi_place cs_place
@program sdfgi_occlusion cs_occlusion
@program sdfgi_trace cs_trace
@program sdfgi_irradiance cs_irradiance
@program sdfgi_clear cs_clear
