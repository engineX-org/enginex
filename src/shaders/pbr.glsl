// glTF metal-roughness shading, clustered forward. One sun with cascaded shadow maps, point and
// spot lights from the cluster lists, spot shadows from an atlas. Output is linear HDR. The lighting is
// `enginex/mesh.glsl`'s; this file reads the material.
//
// Members and resources named sys_* are filled by the engine every frame; the others are
// material parameters (`fs_material`, multiplied into what the glTF file gives) and the material's
// textures (base_tex is sRGB, the others are linear: normal_tex in OpenGL convention, orm_tex has
// occlusion in R, roughness in G, metalness in B), each with its sampler, which the model's file gives. The
// vertex colour multiplies the base colour.
@include enginex/mesh.glsl

@block pbr_material
layout(binding=3) uniform fs_material {
    vec4 base_color;       // @color
    vec3 emissive;         // @color
    float emissive_strength;   // @range 0 20
    float metallic;        // @range 0 2
    float roughness;       // @range 0 2
    float normal_scale;    // @range 0 2
    float occlusion;       // @range 0 1
};

layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D normal_tex;
layout(binding=2) uniform texture2D orm_tex;
layout(binding=3) uniform texture2D emissive_tex;
layout(binding=0) uniform sampler base_smp;
layout(binding=7) uniform sampler normal_smp;
layout(binding=8) uniform sampler orm_smp;
layout(binding=9) uniform sampler emissive_smp;

out vec4 frag_color;

void main() {
    enginex_fade();
    vec4 bc = texture(sampler2D(base_tex, base_smp), enginex_uv(0)) * base_color * v_color;
    if (draw.x >= 0.0 && bc.a < draw.x) discard;
    vec3 orm = texture(sampler2D(orm_tex, orm_smp), enginex_uv(2)).rgb;
    EnginexShade s;
    s.pos = v_pos;
    s.occlusion = mix(1.0, orm.r, occlusion);
    s.roughness = clamp(orm.g * roughness, 0.04, 1.0);
    s.metallic = clamp(orm.b * metallic, 0.0, 1.0);
    s.albedo = bc.rgb;

    vec3 N = normalize(v_nor);
    vec3 T = normalize(v_tan.xyz - N * dot(N, v_tan.xyz));
    vec3 B = cross(N, T) * v_tan.w;
    vec3 nt = texture(sampler2D(normal_tex, normal_smp), enginex_uv(1)).xyz * 2.0 - 1.0;
    nt.xy *= normal_scale;
    N = normalize(mat3(T, B, N) * nt);
    if (!gl_FrontFacing) N = -N;
    s.normal = N;
    s.geo_normal = gl_FrontFacing ? normalize(v_nor) : -normalize(v_nor);
    EnginexPixel px = enginex_pixel(v_pos);

    vec3 decal_em = vec3(0.0);
    enginex_decals(s, px, decal_em);
#ifdef ROUGHNESS_LIMITER
    {
        // Specular antialiasing: the more the normal changes across a pixel, the wider the highlight the pixel must
        // show. Adds the variance of the normal to the squared roughness (Tokuyoshi and Kaplanyan 2019).
        // Fine: dFdx is coarse on RADV, which holds the widening constant over each 2 x 2 quad.
        vec3 dndx = dFdxFine(s.normal);
        vec3 dndy = dFdyFine(s.normal);
        float variance = rough_limit.y * (dot(dndx, dndx) + dot(dndy, dndy));
        float widen = min(2.0 * variance, rough_limit.z);
        s.roughness = sqrt(min(1.0, s.roughness * s.roughness + widen));
    }
#endif
    EnginexLit lit = enginex_light(s, px);
    vec3 color = lit.color;

    vec3 em = texture(sampler2D(emissive_tex, emissive_smp), enginex_uv(3)).rgb * emissive * emissive_strength;
    color += em + decal_em;
    color = enginex_fog(color, v_pos, px);
    frag_color = vec4(enginex_finish(color, s, px, lit), bc.a);
}
@end

@fs fs
@include_block enginex_fs
@include_block pbr_material
@end

@fs fs_limiter
#define ROUGHNESS_LIMITER 1
@include_block enginex_fs
@include_block pbr_material
@end

@program pbr enginex_vs_mesh fs
@program pbr_limiter enginex_vs_mesh fs_limiter
