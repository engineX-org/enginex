// Skin cache: one thread per vertex of a skinned mesh, for each of up to 128 poses of it (the y of the dispatch). The output vertex is the source vertex (the mesh's
// own, or the morph blend's output) blended by the bone palette of the frame: position, normal and tangent in the
// mesh's space, 40 bytes. The texture coordinates stay in the mesh's own vertex buffer. Every pass that draws the mesh (depth, shadows, colour, velocity,
// reflections) reads the output as its vertex buffer and applies the entity's matrix. For the velocity pass the thread
// also writes the position the vertex had in the last frame, with the last frame's palette and morph blend.
//
// The palettes are one list of 3x4 matrices, three rows (vec4) to a joint. Slots 0 to 255 hold identity matrices;
// the palettes of the entities follow (`render.zig`). A vertex has up to 8 influences: `joints0`/`weights0` and the
// second set `joints1`/`weights1`, each four bytes of a joint index and four of a weight (0 to 255, divided by 255).
@cs cs_skin
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
layout(binding=0) uniform sk_params {
    ivec4 info;     // vertices of the mesh, 8 when it has a second set of influences, poses, 0
    ivec4 pose[256];    // per pose, two: first output vertex, first source vertex of this frame, of the last frame, last frame's position (0 no, 1 blend it, 2 same as this frame's) | slot of joint 0 this frame, last frame, 0, 0
};
struct Vtx { vec4 a; vec4 b; vec4 c; };     // px py pz nx | ny nz tx ty | tz tw u v
struct PalRow { vec4 v; };
struct Inf { uint j; uint w; };
struct Pos { float x; float y; float z; };
struct Out { float px; float py; float pz; float nx; float ny; float nz; float tx; float ty; float tz; float tw; };
layout(std430, binding=0) readonly buffer sk_src_t { Vtx src[]; };
layout(std430, binding=1) readonly buffer sk_src_prev_t { Vtx src_prev[]; };
layout(std430, binding=2) readonly buffer sk_pal_t { PalRow pal_rows[]; };
layout(std430, binding=3) readonly buffer sk_inf0_t { Inf inf0[]; };
layout(std430, binding=4) readonly buffer sk_inf1_t { Inf inf1[]; };
layout(std430, binding=5) writeonly buffer sk_out_t { Out outv[]; };
layout(std430, binding=6) writeonly buffer sk_out_prev_t { Pos outp[]; };

void blend4(int base, Inf f, out vec4 r0, out vec4 r1, out vec4 r2) {
    r0 = vec4(0.0);
    r1 = vec4(0.0);
    r2 = vec4(0.0);
    for (uint k = 0u; k < 4u; k++) {
        int slot = base + int((f.j >> (8u * k)) & 255u);
        float w = float((f.w >> (8u * k)) & 255u) / 255.0;
        if (w == 0.0) continue;
        r0 += w * pal_rows[slot * 3].v;
        r1 += w * pal_rows[slot * 3 + 1].v;
        r2 += w * pal_rows[slot * 3 + 2].v;
    }
}

void blend(int base, uint i, out vec4 r0, out vec4 r1, out vec4 r2) {
    blend4(base, inf0[i], r0, r1, r2);
    if (info.y == 8) {
        vec4 b0, b1, b2;
        blend4(base, inf1[i], b0, b1, b2);
        r0 += b0;
        r1 += b1;
        r2 += b2;
    }
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    uint k = gl_GlobalInvocationID.y;
    if (i >= uint(info.x) || k >= uint(info.z)) return;
    ivec4 a = pose[2u * k];
    ivec4 b = pose[2u * k + 1u];
    uint o = uint(a.x) + i;
    Vtx v = src[uint(a.y) + i];
    vec3 pos = v.a.xyz;
    vec3 nor = vec3(v.a.w, v.b.x, v.b.y);
    vec3 tng = vec3(v.b.z, v.b.w, v.c.x);
    vec4 r0, r1, r2;
    blend(b.x, i, r0, r1, r2);
    vec4 p = vec4(pos, 1.0);
    vec3 q = vec3(dot(r0, p), dot(r1, p), dot(r2, p));
    vec3 n = vec3(dot(r0.xyz, nor), dot(r1.xyz, nor), dot(r2.xyz, nor));
    vec3 t = vec3(dot(r0.xyz, tng), dot(r1.xyz, tng), dot(r2.xyz, tng));
    Out r;
    r.px = q.x;
    r.py = q.y;
    r.pz = q.z;
    r.nx = n.x;
    r.ny = n.y;
    r.nz = n.z;
    r.tx = t.x;
    r.ty = t.y;
    r.tz = t.z;
    r.tw = v.c.y;
    outv[o] = r;
    if (a.w == 0) return;
    vec3 qp = q;
    if (a.w == 1) {
        vec4 pp = vec4(src_prev[uint(a.z) + i].a.xyz, 1.0);
        vec4 s0, s1, s2;
        blend(b.y, i, s0, s1, s2);
        qp = vec3(dot(s0, pp), dot(s1, pp), dot(s2, pp));
    }
    outp[o].x = qp.x;
    outp[o].y = qp.y;
    outp[o].z = qp.z;
}
@end

@program skin cs_skin
