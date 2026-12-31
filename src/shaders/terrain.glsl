// The terrain of `render3d/terrain.zig`: a chunk of the height grid, drawn at a level of detail, with the layers its
// splat map blends and the engine's lighting (`enginex/mesh.glsl`). Its own program, at the bindings mesh.glsl leaves to a
// mesh program: blocks 1 (terrain_vs) and 3 (terrain_fs), textures 0 (splat map), 1 (normal map), 19 to 22 (layer
// colours) and 23 to 26 (layer normals), samplers 0 (layers, repeating) and 7 (splat and normal map, clamped).
// `terrain_ssr` draws the same surface into the images of the `ssr` stage (`ssr_gbuf.glsl`).
//
// Geomorphing (`terrain_draw.zig` has the CPU side): `uv1.y` is the level a vertex first drops out at and `uv1.x` how far it
// moves along the terrain's +y to lie on the coarser level's triangles. It moves there as its distance to `lod.xyz` goes from 3/4 of that
// level's end to the end, where the chunk changes level: a chunk never pops, and a vertex its coarser neighbour lacks is
// on the neighbour's edge. The depth, shadow, velocity and `ssr` programs move the vertices the same way, and the
// velocity program moves last frame's position by last frame's eye (`lod_prev`).
@include enginex/mesh.glsl
@include ssr_gbuf.glsl

@block terrain_proto
vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time);
vec3 enginex_displace_prev(vec3 world_pos, vec3 world_normal, float time);
@end

@block terrain_morph
layout(binding=1) uniform terrain_vs {
    vec4 lod;              // xyz: the eye the levels of detail follow, w: where level 0 ends, in metres (below 0: no sliding)
    vec4 lod_prev;         // the same in the last frame
};

vec3 terrain_slide(vec3 world_pos, vec4 at) {
    float end_m = abs(at.w) * exp2(uv1.y);
    float k = at.w > 0.0 ? clamp((distance(world_pos, at.xyz) - 0.75 * end_m) / (0.25 * end_m), 0.0, 1.0) : 0.0;
    // The instance's matrix takes the terrain's +y, which the heights are along, to the world.
    return world_pos + vec3(inst0.y, inst1.y, inst2.y) * (uv1.x * k);
}

vec3 enginex_displace(vec3 world_pos, vec3 world_normal, float time) {
    return terrain_slide(world_pos, lod);
}

vec3 enginex_displace_prev(vec3 world_pos, vec3 world_normal, float time) {
    return terrain_slide(world_pos, lod_prev);
}
@end

@vs vs
@glsl_options fixup_clipspace
@include_block terrain_proto
@include_block enginex_vs
@include_block terrain_morph
void main() {
    vec3 n = enginex_world_normal();
    enginex_emit(enginex_displace(enginex_world_pos(), n, time.x), n, vec4(1.0, 0.0, 0.0, 1.0));
}
@end

@vs vs_depth
@glsl_options fixup_clipspace
#define ENGINEX_DEPTH 1
@include_block terrain_proto
@include_block enginex_vs
@include_block terrain_morph
@end

@vs vs_velocity
@glsl_options fixup_clipspace
#define ENGINEX_VELOCITY 1
#define ENGINEX_DISPLACE_PREV 1
@include_block terrain_proto
@include_block enginex_vs
@include_block terrain_morph
@end

@block terrain_surface
layout(binding=3) uniform terrain_fs {
    vec4 tile;             // metres one repeat of each layer's textures covers
    vec4 roughness;        // of each layer
    vec4 normal_on;        // 1 when the layer has a normal texture
    vec4 layer_on;         // 1 when the terrain has the layer
    vec4 tint[4];          // linear colour of each layer, multiplied into its texture
    vec4 grid;             // size along x and along z in metres, samples a side, 0
    vec4 normal_rows[3];   // the rows of the matrix that takes a normal of the terrain's space to the world
    vec4 tangent;          // the world direction of the terrain's +x
};
layout(binding=0) uniform texture2D splat_tex;
layout(binding=1) uniform texture2D normal_map;
layout(binding=19) uniform texture2D albedo0;
layout(binding=20) uniform texture2D albedo1;
layout(binding=21) uniform texture2D albedo2;
layout(binding=22) uniform texture2D albedo3;
layout(binding=23) uniform texture2D normal0;
layout(binding=24) uniform texture2D normal1;
layout(binding=25) uniform texture2D normal2;
layout(binding=26) uniform texture2D normal3;
layout(binding=0) uniform sampler layer_smp;
layout(binding=7) uniform sampler grid_smp;

vec3 layer_normal(texture2D t, vec2 at, float on) {
    return on > 0.5 ? texture(sampler2D(t, layer_smp), at).xyz * 2.0 - 1.0 : vec3(0.0, 0.0, 1.0);
}

struct TerrainSurface {
    vec3 albedo;
    vec3 normal;
    vec3 geo_normal;
    float roughness;
};

TerrainSurface terrain_surface() {
    // The normal map has a texel per sample: its texel centres are the samples.
    vec2 at_grid = (v_uv * (grid.z - 1.0) + 0.5) / grid.z;
    vec3 nl = texture(sampler2D(normal_map, grid_smp), at_grid).xyz * 2.0 - 1.0;
    vec3 n = normalize(vec3(dot(normal_rows[0].xyz, nl), dot(normal_rows[1].xyz, nl), dot(normal_rows[2].xyz, nl)));
    vec4 w = max(texture(sampler2D(splat_tex, grid_smp), v_uv), vec4(0.0)) * layer_on;
    float sum = dot(w, vec4(1.0));
    w = sum > 1e-4 ? w / sum : vec4(layer_on.x, 0.0, 0.0, 0.0);

    vec2 metres = v_uv * grid.xy;
    vec2 at0 = metres / tile.x;
    vec2 at1 = metres / tile.y;
    vec2 at2 = metres / tile.z;
    vec2 at3 = metres / tile.w;
    vec3 albedo = w.x * texture(sampler2D(albedo0, layer_smp), at0).rgb * tint[0].rgb
        + w.y * texture(sampler2D(albedo1, layer_smp), at1).rgb * tint[1].rgb
        + w.z * texture(sampler2D(albedo2, layer_smp), at2).rgb * tint[2].rgb
        + w.w * texture(sampler2D(albedo3, layer_smp), at3).rgb * tint[3].rgb;
    vec3 nt = w.x * layer_normal(normal0, at0, normal_on.x) + w.y * layer_normal(normal1, at1, normal_on.y)
        + w.z * layer_normal(normal2, at2, normal_on.z) + w.w * layer_normal(normal3, at3, normal_on.w);
    nt = dot(nt, nt) > 1e-8 ? normalize(nt) : vec3(0.0, 0.0, 1.0);

    // The textures' u runs along the terrain's +x; their v along its +z, which is down in the image, so their green
    // points to -z.
    vec3 T = normalize(tangent.xyz - n * dot(n, tangent.xyz));
    vec3 B = cross(n, T);
    TerrainSurface s;
    s.albedo = layer_on.x < 0.5 ? vec3(0.6) : albedo;
    s.normal = normalize(mat3(T, B, n) * nt);
    s.geo_normal = n;
    s.roughness = layer_on.x < 0.5 ? 0.9 : clamp(dot(w, roughness), 0.04, 1.0);
    return s;
}
@end

@fs fs
@include_block enginex_fs
@include_block terrain_surface

out vec4 frag_color;

void main() {
    enginex_fade();
    TerrainSurface t = terrain_surface();
    EnginexShade s;
    s.pos = v_pos;
    s.normal = t.normal;
    s.geo_normal = t.geo_normal;
    s.albedo = t.albedo;
    s.metallic = 0.0;
    s.roughness = t.roughness;
    s.occlusion = 1.0;
    EnginexPixel px = enginex_pixel(v_pos);
    vec3 decal_em = vec3(0.0);
    enginex_decals(s, px, decal_em);
    EnginexLit lit = enginex_light(s, px);
    vec3 color = enginex_fog(lit.color + decal_em, v_pos, px);
    frag_color = vec4(enginex_finish(color, s, px, lit), 1.0);
}
@end

@fs fs_ssr
in vec3 v_pos;
in vec3 v_nor;
in vec4 v_tan;
in vec2 v_uv;
in vec2 v_uv1;
in vec4 v_color;
@include_block ssr_gbuf
@include_block terrain_surface

void main() {
    TerrainSurface t = terrain_surface();
    ssr_g_write(v_pos, t.normal, t.roughness, vec3(0.04), 1.0);
}
@end

@program terrain vs fs
@program terrain_depth vs_depth enginex_fs_depth
@program terrain_velocity vs_velocity enginex_fs_velocity
@program terrain_ssr vs fs_ssr
