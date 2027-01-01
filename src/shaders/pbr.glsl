// glTF metal-roughness shading, clustered forward. One sun with cascaded shadow maps, point and
// spot lights from the cluster lists, spot shadows from an atlas. Output is linear HDR. The lighting is
// `enginex/mesh.glsl`'s; this file reads the material.
//
// Members and resources named sys_* are filled by the engine every frame; the others are
// material parameters (`fs_material`, multiplied into what the glTF file gives) and the material's
// textures (base_tex is sRGB, the others are linear: normal_tex in OpenGL convention, orm_tex has
// occlusion in R, roughness in G, metalness in B), each with its sampler, which the model's file gives. The
// vertex colour and the entity's tint (`v_tint`) multiply the base colour.
//
// The detail textures are the material file's: detail_tex (linear, 0.5 grey changes nothing) and detail_normal_tex
// (OpenGL convention), tiled `detail_scale` times per unit of the coordinates `detail_uv` picks (0 uv0, 1 uv1),
// without the base's transform. They fade out from `detail_fade.x` to `detail_fade.y` metres from the camera. The
// base colour is multiplied by twice the detail colour; the detail normal is added to the base's in tangent space
// (whiteout blend). A material without them, `draw_b.y` and `draw_b.z` 0, draws as if they were not there.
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
    float detail_scale;    // @range 0 256
    float detail_uv;       // @range 0 1
    vec2 detail_fade;
};

layout(binding=0) uniform texture2D base_tex;
layout(binding=1) uniform texture2D normal_tex;
layout(binding=2) uniform texture2D orm_tex;
layout(binding=3) uniform texture2D emissive_tex;
layout(binding=19) uniform texture2D detail_tex;
layout(binding=20) uniform texture2D detail_normal_tex;
layout(binding=0) uniform sampler base_smp;
layout(binding=7) uniform sampler normal_smp;
layout(binding=8) uniform sampler orm_smp;
layout(binding=9) uniform sampler emissive_smp;
layout(binding=10) uniform sampler detail_smp;

out vec4 frag_color;

void main() {
    enginex_fade();
    vec4 bc = texture(sampler2D(base_tex, base_smp), enginex_uv(0)) * base_color * v_color * v_tint;
    if (draw.x >= 0.0 && bc.a < draw.x) discard;
    vec2 detail_at = vec2(0.0);
    float detail_w = 0.0;
    if (draw_b.y > 0.5 || draw_b.z > 0.5) {
        detail_at = (detail_uv > 0.5 ? v_uv1 : v_uv) * detail_scale;
        float span = max(detail_fade.y - detail_fade.x, 1e-4);
        float t = clamp((detail_fade.y - length(v_pos - cam_pos.xyz)) / span, 0.0, 1.0);
        detail_w = t * t * (3.0 - 2.0 * t);
    }
    if (draw_b.y > 0.5) bc.rgb *= mix(vec3(1.0), 2.0 * texture(sampler2D(detail_tex, detail_smp), detail_at).rgb, detail_w);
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
    if (draw_b.z > 0.5) {
        vec3 dn = mix(vec3(0.0, 0.0, 1.0), texture(sampler2D(detail_normal_tex, detail_smp), detail_at).xyz * 2.0 - 1.0, detail_w);
        nt = vec3(nt.xy + dn.xy, nt.z * dn.z);
    }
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
