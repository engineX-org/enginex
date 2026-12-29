@include enginex/mesh.glsl
@fs fs
@include_block enginex_fs
out vec4 frag_color;
void main() {
    frag_color = vec4(no_such_thing, 1.0);
}
@end
@program lit enginex_vs_mesh fs
