@vs vs
layout(binding=0) uniform vs_params { float sys_flip; };
out vec2 uv;
void main() {
    gl_Position = vec4(1.0);
    uv = vec2(0.0)
}
@end
@fs fs
in vec2 uv;
out vec4 frag_color;
void main() { frag_color = vec4(uv, 0.0, 1.0); }
@end
@program brokenfx vs fs
