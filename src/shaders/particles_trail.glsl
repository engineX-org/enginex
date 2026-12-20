// The position history of particle trails: a ring of `points` positions per particle in one RGBA32F image,
// texel (i * points + slot) for particle i. `cs_record` copies the position of every particle after a step
// into the slot, with the emitter's clock in w; a particle that is dead gets a time that no trail accepts.
// The draw (trails.glsl) reads the ring newest first from the slot `head`.
@cs cs_record
layout(local_size_x=64, local_size_y=1, local_size_z=1) in;
layout(binding=0) uniform pt_params {
    vec4 p0;        // number of particles, the slot to write, the emitter's clock after the step, points per particle
    ivec4 ip;       // width of the state images, width of the history image
};
layout(binding=0) uniform texture2D in_a;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1, rgba32f) uniform writeonly image2D out_h;
@image_sample_type in_a unfilterable_float
@sampler_type fetch_smp nonfiltering

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (float(i) >= p0.x) return;
    int w = ip.x;
    vec4 a = texelFetch(sampler2D(in_a, fetch_smp), ivec2(int(i) % w, int(i) / w), 0);
    int idx = int(i) * int(p0.w + 0.5) + int(p0.y + 0.5);
    int hw = ip.y;
    imageStore(out_h, ivec2(idx % hw, idx / hw), vec4(a.xyz, a.w < 0.0 ? -1.0e9 : p0.z));
}
@end

// Every texel of the history is a point that no trail accepts.
@cs cs_clear_h
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform pt_clear_params {
    vec4 size;      // width and height of the image
};
layout(binding=0, rgba32f) uniform writeonly image2D clear_h;

void main() {
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    if (float(id.x) >= size.x || float(id.y) >= size.y) return;
    imageStore(clear_h, id, vec4(0.0, 0.0, 0.0, -1.0e9));
}
@end

@program particles_trail_record cs_record
@program particles_trail_clear cs_clear_h
