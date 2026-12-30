// The texture coordinates a material texture reads (rows from model.TexMap.shaderRows).

@block enginex_uv
// Coordinates for a texture whose map is the rows `r0` and `r1`: the set `r0.w` picks (0: `uv0`, 1: `uv1`), moved
// by the 2x3 matrix of the rows' xyz (`KHR_texture_transform`).
vec2 enginex_map_uv(vec4 r0, vec4 r1, vec2 uv0, vec2 uv1) {
    vec3 p = vec3(r0.w > 0.5 ? uv1 : uv0, 1.0);
    return vec2(dot(r0.xyz, p), dot(r1.xyz, p));
}
@end
