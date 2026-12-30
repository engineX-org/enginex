// Morph target blend: one thread per vertex of a mesh, for one entity. The output vertex is
// position + sum(weight * position delta) and normalize(normal + sum(weight * normal delta)), over the
// targets that move the vertex (`morph.zig` is the CPU version of the same arithmetic). A vertex is 64 bytes
// (position, normal, tangent, texture coordinates, second texture coordinates, colour) in four vec4s; the output
// goes to the frame's morph buffer, which the mesh draws then read as their vertex buffer. The deltas are listed per
// vertex (`model.Morph`): `offs[v]` to `offs[v + 1]` index `ents`, and the target number sits in the bits of
// `ents[i].dp.w`.
@cs cs_morph
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
layout(binding=0) uniform mp_params {
    ivec4 info;     // vertices, first vertex of the output, 1 to leave the normal deltas out, 0
    vec4 wt[16];    // the weights, four to a vec4
};
struct Vtx { vec4 a; vec4 b; vec4 c; vec4 d; };     // px py pz nx | ny nz tx ty | tz tw u v | u1 v1 colour (four 16-bit values)
struct Ent { vec4 dp; vec4 dn; };
struct Off { uint o; };
layout(std430, binding=0) readonly buffer mp_base_t { Vtx base[]; };
layout(std430, binding=1) readonly buffer mp_offs_t { Off offs[]; };
layout(std430, binding=2) readonly buffer mp_ents_t { Ent ents[]; };
layout(std430, binding=3) writeonly buffer mp_out_t { Vtx outv[]; };

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= uint(info.x)) return;
    Vtx v = base[i];
    vec3 p = v.a.xyz;
    vec3 n = vec3(v.a.w, v.b.x, v.b.y);
    bool moved = false;
    uint end = offs[i + 1u].o;
    for (uint k = offs[i].o; k < end; k++) {
        uint t = floatBitsToUint(ents[k].dp.w);
        if (t >= 64u) continue;
        float w = wt[t >> 2u][t & 3u];
        if (w == 0.0) continue;
        p += w * ents[k].dp.xyz;
        if (info.z == 0) n += w * ents[k].dn.xyz;
        moved = true;
    }
    if (moved) {
        float len = length(n);
        if (len > 1e-12) n /= len;
    }
    Vtx o;
    o.a = vec4(p, n.x);
    o.b = vec4(n.y, n.z, v.b.z, v.b.w);
    o.c = v.c;
    o.d = v.d;
    outv[uint(info.y) + i] = o;
}
@end

@program morph cs_morph
