// Volumetric fog on a froxel grid: a 3D grid of cells aligned to the camera frustum, x and y across
// the screen and z along the view depth. `cs_inject` fills each froxel with the light the fog
// scatters towards the camera and its extinction, `cs_integrate` sums each column front to back
// into the light and the transmittance up to each depth, and the lit passes and the sky read that
// volume (`vf_lookup` in pbr.glsl and sky.glsl). `cs_clear` writes a constant into a volume.
//
// A volume is a 2D image holding the depth slices side by side, `atlas.x` across and `atlas.y`
// down, slice z at tile (z % across, z / across): sokol's Vulkan backend makes 2D views of 3D
// storage images, which Vulkan rejects. A lookup blends the two nearest slices by hand.
//
// Depth along the grid: the planar view depth of z coordinate t in 0..1 is `length * t^spread`.
// Texel i holds the froxel centred on t = (i + 0.5) / depth.
//
// Light: a light of colour c (the same units as the lit passes: a white surface facing it has
// radiance c / pi) scatters `sigma_s * phase * c` per metre towards the camera, with the Henyey
// Greenstein phase function normalised over the sphere.
@cs cs_inject
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform vf_params {
    mat4 view_inv;         // view space to world
    mat4 prev_view;        // world to the view of the last frame
    mat4 cascade_vp[4];
    mat4 spot_vp[4];
    vec4 grid;             // width, height, depth of the grid, sample offset along z for this frame (0..1)
    vec4 geom;             // tan of half the field of view in x and y, length, spread
    vec4 prev_geom;        // the same for the last frame
    vec4 temporal;         // x: share of the history kept (0: none), y: 1 when render targets have their origin top left
    vec4 cam_pos;          // xyz eye
    vec4 fog_a;            // density at the reference height, height falloff, reference height, anisotropy
    vec4 fog_albedo;       // rgb
    vec4 fog_emit;         // rgb, light the fog gives off per metre at density 1
    vec4 ambient;          // rgb: ambient light scattered by the fog (already scaled)
    vec4 sun_dir;          // unit vector toward the sun, w = 1 when there is one
    vec4 sun_color;        // linear colour times the light's fog energy, w = number of cascades (0: no shadow map)
    vec4 cascade_far;
    vec4 cascade_texel;
    vec4 sun_params;       // depth bias in metres along the light, 0, atlas size in texels, 0
    vec4 spot_params;      // atlas size in texels
    vec4 spot_bias;
    vec4 point_params;     // tile size, atlas width, atlas height, tan of the half angle of a tile (0 tile: no map)
    vec4 cluster;          // near, far, ln(far / near), lights in the texture
    vec4 counts;           // fog volumes, 0, 0, 0
    vec4 atlas;            // slices across and down the volume image, 0, 0
    vec4 vol_row0[32];     // inverse of the volume's world matrix with its size folded in, rows 0 to 2
    vec4 vol_row1[32];
    vec4 vol_row2[32];
    vec4 vol_a[32];        // density, shape (0 box, 1 ellipsoid), edge fade, 0
    vec4 vol_albedo[32];
    vec4 vol_emit[32];
};
layout(binding=0) uniform texture2D light_tex;
layout(binding=1) uniform utexture2D cl_tex;
layout(binding=3) uniform texture2D sun_shadow_tex;
layout(binding=4) uniform texture2D spot_shadow_tex;
layout(binding=5) uniform texture2D point_shadow_tex;
layout(binding=6) uniform texture2D history_tex;
layout(binding=0) uniform sampler fetch_smp;
layout(binding=1) uniform sampler shadow_smp;
layout(binding=2) uniform sampler history_smp;
layout(binding=7, rgba16f) uniform writeonly image2D out_scatter;
@image_sample_type light_tex unfilterable_float
@sampler_type fetch_smp nonfiltering

const float PI = 3.14159265;
const int MAX_PER = 64;
const int GX = 16;
const int GY = 9;
const int GZ = 24;

vec4 fetch_light(int i, int k) {
    return texelFetch(sampler2D(light_tex, fetch_smp), ivec2(i * 4 + k, 0), 0);
}

float shadow_tap(texture2D tex, vec2 uv, float ref) {
    return texture(sampler2DShadow(tex, shadow_smp), vec3(uv, ref));
}

float shadow_pcf(texture2D tex, int tile, vec2 uv, float ref, float atlas) {
    float texel = 2.0 / atlas;
    uv = clamp(uv, vec2(2.0 * texel), vec2(1.0 - 2.0 * texel));
    vec2 base = (vec2(float(tile & 1), float(tile >> 1)) + uv) * 0.5;
    float s = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            s += shadow_tap(tex, base + vec2(float(x), float(y)) / atlas, ref);
        }
    }
    return s / 9.0;
}

float pick(vec4 v, int i) {
    return i == 0 ? v.x : (i == 1 ? v.y : (i == 2 ? v.z : v.w));
}

vec2 to_shadow_uv(vec3 ndc) {
    vec2 uv = ndc.xy * 0.5 + 0.5;
    if (temporal.y > 0.5) uv.y = 1.0 - uv.y;
    return uv;
}

float sun_shadow(vec3 wpos, float view_depth) {
    int count = int(sun_color.w + 0.5);
    if (count == 0) return 1.0;
    int cascade = count;
    for (int c = 0; c < 4; c++) {
        if (c < count && view_depth < pick(cascade_far, c)) { cascade = c; break; }
    }
    if (cascade >= count) return 1.0;
    mat4 vp = cascade_vp[cascade];
    vec4 clip = vp * vec4(wpos, 1.0);
    vec3 ndc = clip.xyz / clip.w;
    float ndc_per_metre = length(vec3(vp[0][2], vp[1][2], vp[2][2]));
    return shadow_pcf(sun_shadow_tex, cascade, to_shadow_uv(ndc), ndc.z - sun_params.x * ndc_per_metre, sun_params.z);
}

float spot_shadow(int slot, vec3 wpos) {
    mat4 vp = spot_vp[slot];
    vec4 clip = vp * vec4(wpos, 1.0);
    vec3 ndc = clip.xyz / clip.w;
    if (clip.w <= 0.0 || abs(ndc.x) > 1.0 || abs(ndc.y) > 1.0) return 1.0;
    vec3 axis = vec3(vp[0][3], vp[1][3], vp[2][3]);
    vec4 nearer = vp * vec4(wpos - axis * pick(spot_bias, slot), 1.0);
    float ref = nearer.w > 1e-4 ? nearer.z / nearer.w : 0.0;
    return shadow_pcf(spot_shadow_tex, slot, to_shadow_uv(ndc), ref, spot_params.x);
}

// As `point_shadow` of pbr.glsl, without the normal offset.
float point_shadow(int slot, vec4 light, float bias, vec3 wpos) {
    float tile = point_params.x;
    if (tile < 1.0) return 1.0;
    float th = point_params.w;
    float range = light.w;
    float near = max(0.05, range * 0.01);
    vec3 d = wpos - light.xyz;
    vec3 a = abs(d);
    vec3 fwd_t[6] = vec3[6](vec3(1.0, 0.0, 0.0), vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 0.0, -1.0));
    vec3 up_t[6] = vec3[6](vec3(0.0, 1.0, 0.0), vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, -1.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0), vec3(0.0, 1.0, 0.0));
    int face;
    if (a.x >= a.y && a.x >= a.z) face = d.x >= 0.0 ? 0 : 1;
    else if (a.y >= a.z) face = d.y >= 0.0 ? 2 : 3;
    else face = d.z >= 0.0 ? 4 : 5;
    vec3 fwd = fwd_t[face];
    vec3 up = up_t[face];
    vec3 right = cross(fwd, up);
    float depth = dot(d, fwd);
    if (depth <= near) return 1.0;
    vec2 ndc = vec2(dot(d, right), dot(d, up)) / (depth * th);
    vec2 uv = to_shadow_uv(vec3(ndc, 0.0));
    float dd = max(depth - bias, near);
    float ref = range * (dd - near) / ((range - near) * dd);
    vec2 atlas = point_params.yz;
    vec2 base = (vec2(float(face), float(slot)) + uv) * tile / atlas;
    float s = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            s += shadow_tap(point_shadow_tex, base + vec2(float(x), float(y)) / atlas, ref);
        }
    }
    return s / 9.0;
}

// The last frame's volume at x, y and z coordinates `uvw` (0 to 1, texel centres at (i + 0.5) / n), the
// two nearest slices blended.
vec4 history_tap(float z, vec2 px) {
    vec2 tile = vec2(mod(z, atlas.x), floor(z / atlas.x));
    return textureLod(sampler2D(history_tex, history_smp), (tile * grid.xy + px) / (grid.xy * atlas.xy), 0.0);
}

vec4 history_volume(vec3 uvw) {
    float zf = clamp(uvw.z * grid.z - 0.5, 0.0, grid.z - 1.0);
    float z0 = floor(zf);
    float z1 = min(z0 + 1.0, grid.z - 1.0);
    vec2 px = clamp(uvw.xy * grid.xy, vec2(0.5), grid.xy - 0.5);
    return mix(history_tap(z0, px), history_tap(z1, px), zf - z0);
}

// Henyey Greenstein phase function, integrating to 1 over the sphere. `cos_t` is 1 when the light
// travels straight at the eye.
float phase(float cos_t) {
    float g = clamp(fog_a.w, -0.95, 0.95);
    float k = 1.0 + g * g - 2.0 * g * cos_t;
    return (1.0 - g * g) / (4.0 * PI * k * sqrt(k));
}

void main() {
    ivec3 id = ivec3(gl_GlobalInvocationID);
    int W = int(grid.x + 0.5);
    int H = int(grid.y + 0.5);
    int D = int(grid.z + 0.5);
    if (id.x >= W || id.y >= H || id.z >= D) return;

    // A spatial pattern for the offset along z, shifted every frame.
    float ign = fract(52.9829189 * fract(dot(vec2(id.xy), vec2(0.06711056, 0.00583715))));
    float jz = fract(ign + grid.w) - 0.5;
    float nx = (float(id.x) + 0.5) / float(W) * 2.0 - 1.0;
    float ny = (float(id.y) + 0.5) / float(H) * 2.0 - 1.0;
    float t = (float(id.z) + 0.5 + jz) / float(D);
    float dist = geom.z * pow(max(t, 0.0), geom.w);
    vec3 vpos = vec3(nx * geom.x, ny * geom.y, -1.0) * dist;
    vec3 wpos = (view_inv * vec4(vpos, 1.0)).xyz;

    // Density and what the fog is made of at this point.
    float dens = fog_a.x * exp(clamp(-fog_a.y * (wpos.y - fog_a.z), -20.0, 20.0));
    vec3 scat = fog_albedo.rgb * dens;
    vec3 emit = fog_emit.rgb * dens;
    float total = dens;
    int nvol = int(counts.x + 0.5);
    for (int i = 0; i < 32; i++) {
        if (i >= nvol) break;
        vec4 p = vec4(wpos, 1.0);
        vec3 u = vec3(dot(vol_row0[i], p), dot(vol_row1[i], p), dot(vol_row2[i], p));
        float m = vol_a[i].y < 0.5 ? max(abs(u.x), max(abs(u.y), abs(u.z))) * 2.0 : length(u) * 2.0;
        if (m >= 1.0) continue;
        float edge = max(vol_a[i].z, 1e-3);
        float w = smoothstep(1.0, 1.0 - edge, m);
        float dv = vol_a[i].x * w;
        total += dv;
        if (dv > 0.0) {
            scat += vol_albedo[i].rgb * dv;
            emit += vol_emit[i].rgb * dv;
        }
    }
    total = max(total, 0.0);

    vec4 result = vec4(0.0);
    if (total > 0.0) {
        float albedo_w = max(dens, 0.0) + 1e-6;
        // Scattering coefficient: the albedo weighted share of the extinction.
        vec3 sigma_s = min(scat, vec3(total));
        vec3 to_cam = cam_pos.xyz - wpos;
        vec3 view_dir = to_cam / max(length(to_cam), 1e-3);
        vec3 lum = ambient.rgb;
        if (sun_dir.w > 0.5) {
            float vis = sun_shadow(wpos, dist);
            lum += sun_color.rgb * (phase(-dot(sun_dir.xyz, view_dir)) * vis);
        }
        vec2 ndc = vec2(nx, ny);
        ivec2 tile = ivec2(clamp(floor((ndc * 0.5 + 0.5) * vec2(float(GX), float(GY))), vec2(0.0), vec2(float(GX - 1), float(GY - 1))));
        int slice = int(clamp(floor(log(max(dist, cluster.x) / cluster.x) / cluster.z * float(GZ)), 0.0, float(GZ - 1)));
        int ci = (slice * GY + tile.y) * GX + tile.x;
        int count = int(texelFetch(usampler2D(cl_tex, fetch_smp), ivec2(MAX_PER, ci), 0).r);
        for (int i = 0; i < count; i++) {
            int li = int(texelFetch(usampler2D(cl_tex, fetch_smp), ivec2(i, ci), 0).r);
            vec4 t0 = fetch_light(li, 0);
            vec4 t1 = fetch_light(li, 1);
            vec4 t3 = fetch_light(li, 3);
            if (t3.w <= 0.0) continue;
            vec3 to_l = t0.xyz - wpos;
            float d2 = dot(to_l, to_l);
            float range = t0.w;
            if (d2 >= range * range) continue;
            float d = sqrt(d2);
            vec3 L = to_l / max(d, 1e-4);
            float win = clamp(1.0 - (d2 / (range * range)) * (d2 / (range * range)), 0.0, 1.0);
            float att = win * win / max(d2, 0.01);
            vec3 radiance = t1.rgb * (att * t3.w);
            if (t1.w > 0.5) {
                vec4 t2 = fetch_light(li, 2);
                float cd = dot(-L, t2.xyz);
                float spot = smoothstep(t2.w, max(t3.x, t2.w + 1e-3), cd);
                if (spot <= 0.0) continue;
                radiance *= spot;
                int slot = int(t3.y + 0.5);
                if (t3.y > -0.5 && slot < 4) radiance *= spot_shadow(slot, wpos);
            } else {
                int slot = int(t3.y + 0.5);
                if (t3.y > -0.5 && slot < 4) radiance *= point_shadow(slot, t0, t3.z, wpos);
            }
            lum += radiance * phase(-dot(L, view_dir));
        }
        vec3 s = sigma_s * lum + emit;
        result = vec4(min(s, vec3(60000.0)), min(total, 60000.0));
    }

    if (any(isnan(result)) || any(isinf(result))) result = vec4(0.0);

    // Keep the share of the last frame's value at the same place in the world.
    if (temporal.x > 0.0) {
        float tc = (float(id.z) + 0.5) / float(D);
        vec3 cpos = (view_inv * vec4(vec3(nx * geom.x, ny * geom.y, -1.0) * (geom.z * pow(tc, geom.w)), 1.0)).xyz;
        vec4 pv = prev_view * vec4(cpos, 1.0);
        float pd = -pv.z;
        if (pd > 1e-3) {
            vec2 puv = vec2(pv.x / (pd * prev_geom.x), pv.y / (pd * prev_geom.y)) * 0.5 + 0.5;
            float pt = pow(pd / prev_geom.z, 1.0 / prev_geom.w);
            if (all(greaterThanEqual(puv, vec2(0.0))) && all(lessThanEqual(puv, vec2(1.0))) && pt >= 0.0 && pt <= 1.0) {
                vec4 h = history_volume(vec3(puv, pt));
                if (any(isnan(h)) || any(isinf(h))) h = result;
                result = mix(result, h, temporal.x);
            }
        }
    }
    imageStore(out_scatter, ivec2(id.x + (id.z % int(atlas.x + 0.5)) * W, id.y + (id.z / int(atlas.x + 0.5)) * H), result);
}
@end

// One thread per column: the light and the transmittance from the eye to the centre of each froxel.
@cs cs_integrate
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform vf_int_params {
    vec4 grid;             // width, height, depth
    vec4 geom;             // tan x, tan y, length, spread
    vec4 atlas;            // slices across and down the volume image, 0, 0
};
layout(binding=0) uniform texture2D scatter_tex;
layout(binding=0) uniform sampler int_fetch_smp;
layout(binding=1, rgba16f) uniform writeonly image2D out_volume;
@image_sample_type scatter_tex unfilterable_float
@sampler_type int_fetch_smp nonfiltering

void main() {
    ivec2 id = ivec2(gl_GlobalInvocationID.xy);
    int W = int(grid.x + 0.5);
    int H = int(grid.y + 0.5);
    int D = int(grid.z + 0.5);
    if (id.x >= W || id.y >= H) return;
    float nx = (float(id.x) + 0.5) / float(W) * 2.0 - 1.0;
    float ny = (float(id.y) + 0.5) / float(H) * 2.0 - 1.0;
    float ray_len = length(vec3(nx * geom.x, ny * geom.y, -1.0));
    vec3 light = vec3(0.0);
    float trans = 1.0;
    float prev_d = 0.0;
    for (int z = 0; z < D; z++) {
        float t = (float(z) + 0.5) / float(D);
        float d = geom.z * pow(t, geom.w);
        float ds = (d - prev_d) * ray_len;
        prev_d = d;
        ivec2 at = ivec2(id.x + (z % int(atlas.x + 0.5)) * W, id.y + (z / int(atlas.x + 0.5)) * H);
        vec4 s = texelFetch(sampler2D(scatter_tex, int_fetch_smp), at, 0);
        float seg = exp(-s.a * ds);
        vec3 gain = s.a > 1e-5 ? s.rgb * ((1.0 - seg) / s.a) : s.rgb * ds;
        light += trans * gain;
        trans *= seg;
        imageStore(out_volume, at, vec4(light, trans));
    }
}
@end

// Writes `value` to every texel of a volume image.
@cs cs_clear
layout(local_size_x=8, local_size_y=8, local_size_z=1) in;
layout(binding=0) uniform vf_clear_params {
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

@program volfog_inject cs_inject
@program volfog_integrate cs_integrate
@program volfog_clear cs_clear
