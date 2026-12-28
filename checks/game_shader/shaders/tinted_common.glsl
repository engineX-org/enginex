@block tint_params
layout(binding=1) uniform fs_params {
    vec3 tint;      // @color
    float amount;   // @range 0 2
};
@end
