// GPU particle simulation: one thread per particle. The same arithmetic as src/particles/cpu.zig, which
// is both the fallback on a device without compute shaders and the reference the check compares with.
//
// A particle's state lives in three RGBA32F images that the step reads (as textures) and writes (as storage
// images), swapped every step:
//   a: position (world, or the emitter's space with local coordinates), age in seconds or -1 when dead
//   b: velocity, the number of the emission cycle the particle was last spawned in (-1 before the first)
//   c: lifetime of this life, three random numbers the draw shader uses for size, angle and animation
//
// Particle i has a delay (i / amount of the cycle, squeezed by `explosiveness`) and respawns every
// `lifetime` seconds after it. Everything a particle does at a spawn is a hash of (seed, i, cycle), so a run
// depends on nothing but the seed and the sequence of steps.
@block params
layout(binding=0) uniform ps_params {
    vec4 p0;        // amount, time at the start of the step, time at its end, step length in seconds
    vec4 p1;        // lifetime, explosiveness, lifetime randomness, emission randomness
    vec4 p2;        // emitting (1 or 0), one shot, local coordinates, collision mode (0 off, 1 rigid, 2 hide on contact)
    vec4 p3;        // emission shape (0 point, 1 sphere, 2 sphere surface, 3 box, 4 ring), ring inner radius, bounce, friction
    vec4 ext;       // extents of the shape, radius of a particle for collisions
    vec4 off;       // offset of the shape, number of colliders
    vec4 prev[3];   // the emitter's world matrix at the start of the step, three rows
    vec4 cur[3];    // and at its end
    vec4 dir;       // unit direction of the cone, its half angle in radians
    vec4 vel;       // flatness, minimum and maximum initial speed, 1 for a 2D emitter (everything stays in the x y plane)
    vec4 grav;      // gravity in the space of the particles
    vec4 acc0;      // linear acceleration min and max, radial acceleration min and max
    vec4 acc1;      // tangential acceleration min and max, damping min and max
    vec4 turb;      // turbulence strength, scale in 1 / metres, speed in noise units per second, influence
    vec4 origin;    // the point radial acceleration pushes away from
    ivec4 ip;       // seed, width of the state images in texels
};
layout(binding=1) uniform ps_colliders {
    vec4 col0[8];   // colliders: the rows of the matrix that takes a point into the collider's space
    vec4 col1[8];
    vec4 col2[8];
    vec4 colp[8];   // kind (0 plane, 1 sphere, 2 box), half extents or radius
};
@end

@block rng
uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}

// A number in [0, 1) for particle `i` in its cycle `c`, channel `ch`.
float rnd(uint seed, uint i, uint c, uint ch) {
    uint h = pcg(seed ^ pcg(i + 0x9e3779b9u * (ch + 1u)));
    h = pcg(h + c * 0x85ebca6bu);
    return float(h >> 8u) * (1.0 / 16777216.0);
}

float lattice(ivec3 p, uint seed) {
    uint h = pcg((uint(p.x) * 73856093u) ^ (uint(p.y) * 19349663u) ^ (uint(p.z) * 83492791u) ^ seed);
    return float(h >> 8u) * (2.0 / 16777216.0) - 1.0;
}

// Smooth value noise in [-1, 1].
float noise3(vec3 p, uint seed) {
    vec3 f = floor(p);
    ivec3 i = ivec3(f);
    vec3 t = p - f;
    vec3 u = t * t * (3.0 - 2.0 * t);
    float c000 = lattice(i, seed);
    float c100 = lattice(i + ivec3(1, 0, 0), seed);
    float c010 = lattice(i + ivec3(0, 1, 0), seed);
    float c110 = lattice(i + ivec3(1, 1, 0), seed);
    float c001 = lattice(i + ivec3(0, 0, 1), seed);
    float c101 = lattice(i + ivec3(1, 0, 1), seed);
    float c011 = lattice(i + ivec3(0, 1, 1), seed);
    float c111 = lattice(i + ivec3(1, 1, 1), seed);
    float x00 = mix(c000, c100, u.x);
    float x10 = mix(c010, c110, u.x);
    float x01 = mix(c001, c101, u.x);
    float x11 = mix(c011, c111, u.x);
    return mix(mix(x00, x10, u.y), mix(x01, x11, u.y), u.z);
}
@end

@cs cs_step
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
@include_block params
@include_block rng
layout(binding=0) uniform texture2D in_a;
layout(binding=1) uniform texture2D in_b;
layout(binding=2) uniform texture2D in_c;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=3, rgba32f) uniform writeonly image2D out_a;
layout(binding=4, rgba32f) uniform writeonly image2D out_b;
layout(binding=5, rgba32f) uniform writeonly image2D out_c;
@image_sample_type in_a unfilterable_float
@image_sample_type in_b unfilterable_float
@image_sample_type in_c unfilterable_float
@sampler_type fetch_smp nonfiltering

vec3 xf_point(vec4 r0, vec4 r1, vec4 r2, vec3 p) {
    return vec3(dot(r0.xyz, p) + r0.w, dot(r1.xyz, p) + r1.w, dot(r2.xyz, p) + r2.w);
}

vec3 xf_dir(vec4 r0, vec4 r1, vec4 r2, vec3 d) {
    return vec3(dot(r0.xyz, d), dot(r1.xyz, d), dot(r2.xyz, d));
}

vec3 sample_shape(float r0, float r1, float r2) {
    int kind = int(p3.x + 0.5);
    vec3 e = ext.xyz;
    if (vel.w > 0.5) {
        if (kind == 1 || kind == 2) {
            float ang = 6.2831853 * r0;
            float rad = e.x * (kind == 1 ? sqrt(r2) : 1.0);
            return vec3(cos(ang) * rad, sin(ang) * rad, 0.0);
        }
        if (kind == 3) return vec3(r0 * 2.0 - 1.0, r1 * 2.0 - 1.0, 0.0) * vec3(e.xy, 0.0);
        if (kind == 4) {
            float ang = 6.2831853 * r0;
            float inner = min(p3.y, e.x);
            float rad = sqrt(mix(inner * inner, e.x * e.x, r1));
            return vec3(cos(ang) * rad, sin(ang) * rad, 0.0);
        }
        return vec3(0.0);
    }
    if (kind == 1 || kind == 2) {
        float z = 2.0 * r0 - 1.0;
        float phi = 6.2831853 * r1;
        float s = sqrt(max(0.0, 1.0 - z * z));
        float rad = e.x * (kind == 1 ? pow(r2, 1.0 / 3.0) : 1.0);
        return vec3(s * cos(phi), z, s * sin(phi)) * rad;
    }
    if (kind == 3) return vec3(r0 * 2.0 - 1.0, r1 * 2.0 - 1.0, r2 * 2.0 - 1.0) * e;
    if (kind == 4) {
        float ang = 6.2831853 * r0;
        float inner = min(p3.y, e.x);
        float rad = sqrt(mix(inner * inner, e.x * e.x, r1));
        return vec3(cos(ang) * rad, (r2 * 2.0 - 1.0) * e.y, sin(ang) * rad);
    }
    return vec3(0.0);
}

vec3 sample_cone(vec3 d, float spread, float flatness, float r1, float r2) {
    if (vel.w > 0.5) {
        float ang = atan(d.y, d.x) + (r1 * 2.0 - 1.0) * spread;
        return vec3(cos(ang), sin(ang), 0.0);
    }
    float cs = 1.0 - r1 * (1.0 - cos(spread));
    float sn = sqrt(max(0.0, 1.0 - cs * cs));
    float phi = 6.2831853 * r2;
    vec3 up = abs(d.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 t1 = normalize(cross(up, d));
    vec3 t2 = cross(d, t1);
    return normalize(d * cs + t1 * (sn * cos(phi)) + t2 * (sn * sin(phi) * (1.0 - flatness)));
}

// Moves a particle by `h` seconds: forces, damping, then the colliders. Returns false when a collider hid it.
bool integrate(inout vec3 pos, inout vec3 vlc, float h, uint seed, uint i, uint c, float time) {
    float lin = mix(acc0.x, acc0.y, rnd(seed, i, c, 7u));
    float rad = mix(acc0.z, acc0.w, rnd(seed, i, c, 8u));
    float tan_a = mix(acc1.x, acc1.y, rnd(seed, i, c, 9u));
    float damp = mix(acc1.z, acc1.w, rnd(seed, i, c, 10u));
    vec3 force = grav.xyz;
    float speed = length(vlc);
    if (lin != 0.0 && speed > 1e-6) force += vlc / speed * lin;
    vec3 away = pos - origin.xyz;
    float dist = length(away);
    if (dist > 1e-6) {
        vec3 r = away / dist;
        force += r * rad;
        vec3 t = vel.w > 0.5 ? cross(vec3(0.0, 0.0, 1.0), r) : cross(r, vec3(0.0, 1.0, 0.0));
        float tl = length(t);
        if (tl > 1e-6) force += t / tl * tan_a;
    }
    if (turb.x != 0.0) {
        vec3 q = pos * turb.y + vec3(time * turb.z);
        vec3 n = vec3(noise3(q, seed), noise3(q + vec3(31.4, 17.3, 47.9), seed), noise3(q + vec3(-23.1, 61.7, 5.3), seed));
        if (vel.w > 0.5) n.z = 0.0;
        force += n * (turb.x * turb.w);
    }
    vlc += force * h;
    if (damp > 0.0) {
        float s = length(vlc);
        if (s > 1e-6) vlc *= max(s - damp * h, 0.0) / s;
    }
    pos += vlc * h;
    int mode = int(p2.w + 0.5);
    if (mode != 0 && p2.z < 0.5) {
        int n = int(off.w + 0.5);
        float radius = ext.w;
        for (int k = 0; k < n; k++) {
            vec3 lp = xf_point(col0[k], col1[k], col2[k], pos);
            int kind = int(colp[k].x + 0.5);
            float sd;
            vec3 nl;
            if (kind == 0) {
                sd = lp.y;
                nl = vec3(0.0, 1.0, 0.0);
            } else if (kind == 1) {
                float l = length(lp);
                sd = l - colp[k].y;
                nl = l > 1e-6 ? lp / l : vec3(0.0, 1.0, 0.0);
            } else {
                vec3 hx = colp[k].yzw;
                vec3 q = abs(lp) - hx;
                if (max(q.x, max(q.y, q.z)) < 0.0) {
                    sd = max(q.x, max(q.y, q.z));
                    vec3 s = vec3(lp.x < 0.0 ? -1.0 : 1.0, lp.y < 0.0 ? -1.0 : 1.0, lp.z < 0.0 ? -1.0 : 1.0);
                    if (q.x >= q.y && q.x >= q.z) nl = vec3(s.x, 0.0, 0.0);
                    else if (q.y >= q.z) nl = vec3(0.0, s.y, 0.0);
                    else nl = vec3(0.0, 0.0, s.z);
                } else {
                    vec3 o = max(q, vec3(0.0));
                    sd = length(o);
                    vec3 s = vec3(lp.x < 0.0 ? -1.0 : 1.0, lp.y < 0.0 ? -1.0 : 1.0, lp.z < 0.0 ? -1.0 : 1.0);
                    nl = sd > 1e-6 ? o * s / sd : vec3(0.0, 1.0, 0.0);
                }
            }
            if (sd < radius) {
                if (mode == 2) return false;
                vec3 nw = nl.x * col0[k].xyz + nl.y * col1[k].xyz + nl.z * col2[k].xyz;
                pos += nw * (radius - sd);
                float vn = dot(vlc, nw);
                if (vn < 0.0) {
                    vlc -= (1.0 + p3.z) * vn * nw;
                    vec3 vt = vlc - nw * dot(vlc, nw);
                    vlc -= vt * p3.w;
                }
            }
        }
    }
    return true;
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    float amount = p0.x;
    if (float(i) >= amount) return;
    uint seed = uint(ip.x);
    int w = ip.y;
    ivec2 at = ivec2(int(i) % w, int(i) / w);
    vec4 a = texelFetch(sampler2D(in_a, fetch_smp), at, 0);
    vec4 b = texelFetch(sampler2D(in_b, fetch_smp), at, 0);
    vec4 cc = texelFetch(sampler2D(in_c, fetch_smp), at, 0);

    float t0 = p0.y;
    float t1 = p0.z;
    float dt = p0.w;
    float life_time = p1.x;
    float explosiveness = p1.y;
    float phase = mix(float(i) / amount, rnd(seed, i, 0u, 15u), p1.w);
    float delay = (1.0 - explosiveness) * life_time * phase;
    float cyc = t1 >= delay ? floor((t1 - delay) / life_time) : -1.0;
    vec3 pos = a.xyz;
    float age = a.w;
    vec3 vlc = b.xyz;
    float stored = b.w;
    float life = cc.x;
    vec3 rands = cc.yzw;
    bool emitting = p2.x > 0.5;
    bool one_shot = p2.y > 0.5;
    bool local = p2.z > 0.5;

    if (cyc > stored) {
        stored = cyc;
        age = -1.0;
        if (emitting && (!one_shot || cyc < 0.5)) {
            uint c = uint(cyc);
            float elapsed = clamp(t1 - (delay + cyc * life_time), 0.0, dt);
            float s = dt > 0.0 ? 1.0 - elapsed / dt : 1.0;
            vec4 r0 = mix(prev[0], cur[0], s);
            vec4 r1 = mix(prev[1], cur[1], s);
            vec4 r2 = mix(prev[2], cur[2], s);
            vec3 lp = sample_shape(rnd(seed, i, c, 1u), rnd(seed, i, c, 2u), rnd(seed, i, c, 3u)) + off.xyz;
            vec3 d = sample_cone(dir.xyz, dir.w, vel.x, rnd(seed, i, c, 4u), rnd(seed, i, c, 5u));
            vec3 v = d * mix(vel.y, vel.z, rnd(seed, i, c, 6u));
            if (local) {
                pos = lp;
                vlc = v;
            } else {
                pos = xf_point(r0, r1, r2, lp);
                vlc = xf_dir(r0, r1, r2, v);
            }
            life = life_time * (1.0 - p1.z * rnd(seed, i, c, 0u));
            rands = vec3(rnd(seed, i, c, 11u), rnd(seed, i, c, 12u), rnd(seed, i, c, 13u));
            age = 0.0;
            if (elapsed > 0.0) {
                if (integrate(pos, vlc, elapsed, seed, i, c, t1)) age = elapsed;
                else age = -1.0;
            }
        }
    } else if (age >= 0.0) {
        uint c = uint(max(stored, 0.0));
        if (integrate(pos, vlc, dt, seed, i, c, t1)) age += dt;
        else age = life;
    }
    if (age >= life) age = -1.0;

    imageStore(out_a, at, vec4(pos, age));
    imageStore(out_b, at, vec4(vlc, stored));
    imageStore(out_c, at, vec4(life, rands));
}
@end

// Writes a dead particle into every texel of the three images: no age, no cycle.
@cs cs_clear
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform ps_clear_params {
    vec4 size;      // width and height of the images
};
layout(binding=0, rgba32f) uniform writeonly image2D clear_a;
layout(binding=1, rgba32f) uniform writeonly image2D clear_b;
layout(binding=2, rgba32f) uniform writeonly image2D clear_c;

void main() {
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (float(id.x) >= size.x || float(id.y) >= size.y) return;
    imageStore(clear_a, id, vec4(0.0, 0.0, 0.0, -1.0));
    imageStore(clear_b, id, vec4(0.0, 0.0, 0.0, -1.0));
    imageStore(clear_c, id, vec4(1.0, 0.0, 0.0, 0.0));
}
@end

@program particles_step cs_step
@program particles_clear cs_clear
