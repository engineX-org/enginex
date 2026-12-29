// `@include`d by mesh.glsl, sky.glsl and ssr.glsl; each declares `vec4 fog_a` before it takes the block.
@block fog
float fog_amount(float cam_y, float dir_y, float dist) {
    float d = max(dist - fog_a.y, 0.0);
    float k = fog_a.w;
    float start_y = cam_y + dir_y * fog_a.y;
    float dens = fog_a.x * exp(clamp(-k * (start_y - fog_a.z), -20.0, 20.0));
    float x = clamp(k * dir_y * d, -30.0, 30.0);
    float integral = abs(x) < 1e-3 ? d * (1.0 - 0.5 * x) : d * (1.0 - exp(-x)) / x;
    return 1.0 - exp(-dens * integral);
}
@end
