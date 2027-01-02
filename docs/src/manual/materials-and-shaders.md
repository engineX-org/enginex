# Materials and shaders

A pass of the [render graph](render-graph.md) draws with an effect: a shader
and the description of its textures and uniforms. A material file is the
effect a game writes. It names a shader program and gives the values of its
parameters. The program is one of the engine's or one the game compiled. The
engine's programs and effects have names that start with `builtin:`, such as
`builtin:post` and `builtin:pbr`. Any other name is the game's, so a game can
call its own program `post` too.

## Materials

A material is a `.material` file in ZON. A pass names it with `.material`
instead of `.effect`, with a path relative to the folder of the graph file:

```zig
{{#include ../../snippets/materials_and_shaders.zon:pass}}
```

This material draws with the engine's `builtin:post` program and gives all its
parameters:

```zig
{{#include ../../snippets/materials/post.material}}
```

The engine reads the uniform blocks of the shader from its GLSL source and
checks the file against them. Every parameter is a `float`, `vec2`, `vec3`,
`vec4` or `mat4` member of a block, or an array of `vec4` or `mat4`. The file
gives all of
them, with the right number of values, and no unknown names. A mistake comes
with `file:line:col`, for
example
`post.material:2:15: error: parameter 'grain' of shader 'builtin:post' is
missing`.
The [material format](../reference/material-format.md) page lists every field.

A `textures` entry binds an image file to a texture of the shader and sets the
sampler that reads it. An image is a PNG or JPEG, read as sRGB with
`srgb = true`, or a Radiance `.hdr` of values past 1, and `mips = true` makes
its mip chain. `builtin:sky` binds the sky the scene's `Environment` baked, so
a shader samples the sky the engine draws. Each texture can have its own
sampler: a depth input read nearest and a colour image read linear take two
samplers in the shader and an entry each. The
[textures](../reference/material-format.md#textures) section of the format
explains how the engine pairs them.

A material becomes an effect under its path. A pass that draws with it has the
material's parameters as uniforms, so the handle of
`ctx.gfx.uniform("post.danger")`, the pass's `set` list and its inputs work as
they do for a built-in effect.

Materials load with the graph and reload with it. A material that fails its
check is rejected, and the old one keeps running. A shipping build uses the
copies `addGame` compiled into the game.

### Mesh materials

A 3D mesh takes its material from `Mesh3D.material`, or for one surface of its
model from `Mesh3D.materials` ([materials per
surface](3d/models.md#materials-per-surface)), a `.material` file with
the `static_mesh` layout, of the `builtin:pbr` program or of a game's own (see
[mesh shaders](#mesh-shaders)). Without one, the mesh uses the material of the
graph's `opaque_pass` or `transparent_pass`. A material whose `blend` is not
`none` draws the mesh in the `transparent_pass`. This one is on `builtin:pbr`:

```zig
{{#include ../../snippets/materials/brass.material}}
```

`base_color`, `metallic`, `roughness` and `normal_scale` multiply the factors
of the mesh's own glTF material. `emissive` is added to the file's. The glTF
file's textures stay. The engine's
[built-in meshes](3d/models.md#built-in-meshes), such as `builtin:cube` and
`builtin:ground`, have the neutral factors of glTF, so a material on one of
them means what it says: `metallic` 1 is metal, and `emissive` glows without a
texture. Without a material, `builtin:ground` draws as a stone floor and the
others draw grey.

A game changes a parameter of a material while it runs with
`ctx.gfx.uniform("<material path>.<parameter>")` and `ctx.gfx.setUniform`, as
for a pass ([render graph](render-graph.md#setting-uniforms)). Every mesh and
every pass that draws with the material takes the value, without a new
pipeline:

```zig
{{#include ../../snippets/materials_and_shaders.zig:live}}
```

The value holds until the game sets it again or the material loads again. It
does not change the file. In the editor, Stop puts every material back to the
values of its file, and a Save writes the file's value.
`Mesh3D.tint` and `Mesh3D.params` give a value to one entity instead
([models](3d/models.md#tint-and-parameters)).

#### Detail textures

A large surface, such as a shore under one texture over hundreds of metres,
looks soft up close. A `builtin:pbr` material can tile a detail colour and a
detail normal over it. They show near the camera and fade out with distance:

```zig
{{#include ../../snippets/materials/shore.material}}
```

- `detail_tex` is read as linear values, so leave out `srgb`. The base colour
  is multiplied by twice the detail colour: a detail texel of 0.5 grey changes
  nothing, a brighter one brightens the base and a darker one darkens it, and
  the base keeps its hue.
- `detail_normal_tex` is a tangent space normal map in the OpenGL convention,
  like `normal_tex`. It is added to the base's normal with a whiteout blend:
  their slopes add up.
- `detail_scale` is how many times the detail tiles in one unit of the texture
  coordinates, without the base texture's transform. A plane whose
  coordinates run from 0 to 1 over 240 m tiles a detail of 2 m with 120. The
  detail follows the mesh's own coordinates, so it moves with a moving mesh
  and lies on a slope as the base texture does.
- `detail_uv` picks the coordinates: 0 reads `uv0` and 1 reads `uv1`. A model
  without a second set reads `uv0` with either.
- `detail_fade` is where the detail fades out, in metres from the camera: all
  of it up to the first value, none past the second, and a smooth step in
  between, so no line shows where it ends.
- `mips = true` keeps the tiling from shimmering before it has faded.

A material can give either texture or both. Without them, the parameters do
nothing and the mesh draws as it did without detail.

## Your own shader

A shader is a sokol-shdc GLSL file with `@vs`, `@fs` and `@program`. This one
greys the image by `strength`:

```glsl
{{#include ../../snippets/mine.glsl}}
```

Put it in the project, for example `src/shaders/mine.glsl`, and compile it in
`build.zig` with
`game.addShader(.{ .name = "mine", .source = "src/shaders/mine.glsl" })`. The
game imports the generated module as `const shd = @import("shd_mine");`. The
module also holds the text of the file. `e.gfx.Program.of(shd, "mine")`
reflects the program `mine` from that text at compile time, as the engine does
for its own shaders. List it in `shaders` of `app.Options`:

```zig
{{#include ../../snippets/materials_and_shaders.zig:program}}
```

A material then names the program by its `@program` name:

```zig
{{#include ../../snippets/materials/mine.material}}
```

A pass draws with the material:

```zig
{{#include ../../snippets/materials_and_shaders_mine.zon:pass}}
```

`strength` is a parameter of the material and a uniform of the pass, so
`ctx.gfx.setUniform(strength, 0.8)` sets it, with
`const strength = try ctx.gfx.uniform("grade.strength");` looked up once. The
engine fills the
members named `sys_*`, such as `sys_flip` in the vertex shader above, which
tells the shader that a sampled target is stored bottom-up. The
[material format](../reference/material-format.md) page lists them. A program
of the game whose name starts with `builtin:` is refused at start with
`ReservedName`, and two programs of one name with `DuplicateName`.

A material's shader also takes the camera of the 3D frame, in fullscreen and
mesh materials alike: `sys_view`, `sys_inv_view_proj`, `sys_camera_pos` and
`sys_sun_dir`. A fullscreen pass that has the scene's depth as an input turns a
depth texel back into a world position with the inverse view projection:

```glsl
vec2 ndc = vec2(q.x * 2.0 - 1.0, sys_flip > 0.5 ? q.y * 2.0 - 1.0 : 1.0 - q.y * 2.0);
vec4 w = sys_inv_view_proj * vec4(ndc, texelFetch(sampler2D(depth, smp), p, 0).r, 1.0);
vec3 world = w.xyz / w.w;
```

`p` is the texel and `q` its centre from 0 to 1. A `mat4` parameter or an array
parameter, such as `vec4 waves[6]`, takes all its numbers in the material file
and from `setUniform`.

A vertex shader that draws a mesh with the engine's `view_proj` writes depth
in the range 0 to 1. Add `@glsl_options fixup_clipspace` to it, so that OpenGL,
whose clip space is -1 to 1, stores the same depth as Metal and Vulkan. The
shadow maps, the ambient occlusion and the screen space effects read that
depth.

### Mesh shaders

A game's program draws meshes when it takes the engine's include,
`@include enginex/mesh.glsl`. The include holds what the 3D renderer binds: the
vertex inputs, the camera, the lights, the shadow maps and the sky, at bindings
named `sys_*`. It also holds the lighting of `builtin:pbr` as functions:

| Function | What it does |
| -------- | ------------ |
| `enginex_emit(pos, normal, tangent)` | Writes the vertex outputs from a world position, normal and tangent, and passes on the vertex's texture coordinates and colour. |
| `enginex_uv(k)` | The texture coordinates of the model's texture `k` (0 base colour, 1 normal, 2 occlusion-roughness-metalness, 3 emissive): its set of coordinates and its `KHR_texture_transform`. |
| `enginex_pixel(pos)` | The view depth, the cluster and the ambient occlusion of the fragment. |
| `enginex_light(shade, pixel)` | The sun with its cascaded shadow, the point and spot lights of the cluster with their shadows, and the ambient light with the reflection probes. |
| `enginex_decals(shade, pixel, emission)` | The decals over the point, before it is lit. |
| `enginex_fog(color, pos, pixel)` | The volumetric fog when its stage runs, else the height fog. |
| `enginex_finish(color, shade, pixel, lit)` | The debug views, the editor's Unlit view and the dimming of the editor's context view. |
| `enginex_scene_color(uv)`, `enginex_scene_depth(uv)` | The scene behind a transparent mesh, for refraction. |
| `enginex_scene_inputs()`, `enginex_scene_depth_input()` | 1 when the copies of `scene_copy` are bound; 1 when a scene depth is bound, the copy or the resolve of the pass's depth. |

`brdf` is the GGX BRDF they use. A fragment stage takes them with
`@include_block enginex_fs`. Its own uniform blocks, textures and samplers use
the bindings the engine leaves free: blocks 1, 3, 5, 6 and 7, textures 0 to 3
and 19 to 31, samplers 0 and 7 to 13. Each of its own samplers binds at its
binding, with the settings its `textures` entries give. A texture named
`base_tex`, `normal_tex`, `orm_tex` or `emissive_tex` takes the model's image,
and a sampler without settings that reads only that texture takes the
model's sampler for it. A texture named `detail_tex` or
`detail_normal_tex` needs no image. Without one it reads a white or a flat
normal texel, and `draw_b.y` or `draw_b.z` of the block `sys_fs_draw` is 0;
with one it is 1.
The fragment stage reads the vertex's texture coordinates in `v_uv` and `v_uv1`
and its colour in `v_color`, white for a model without one; `builtin:pbr`
multiplies the base colour by it. It reads the entity's `Mesh3D.tint` in
`v_tint`, in linear values, and its `Mesh3D.params` in `v_params`;
`builtin:pbr` multiplies the base colour by the tint too. The vertex stage has
them as `inst_tint` and `inst_params`. They come with each instance, so
entities with different values still draw in one instanced draw. A fragment
stage that declares its inputs itself, without `enginex_fs`, declares
`flat in vec4 v_tint` and `flat in vec4 v_params` after `v_color`.
`time.x` of the vertex block `sys_vs_frame` is `Gfx.time`, which the game sets
every frame, and `time.y` is its value at the last frame.

A program that draws a mesh where its vertices are uses the include's vertex
stage, `@program mine enginex_vs_mesh fs`. A program that moves its vertices,
for waves or wind, writes the motion once as `enginex_displace` in a block of
its own. Its own vertex stage calls it, and two more vertex stages take it with
`ENGINEX_DEPTH` and `ENGINEX_VELOCITY` defined:

```glsl
{{#include ../../snippets/swell.glsl}}
```

The block of `enginex_displace` may come before `@include_block enginex_vs`
or after it. After it, the function can read the vertex inputs, such as
`inst_params` for a motion each entity sets.

The velocity stage moves the vertex's last position with the same function
and `time.y`. A motion that depends on more of the last frame than its time
also defines `ENGINEX_DISPLACE_PREV` in the velocity stage and
`vec3 enginex_displace_prev(vec3 world_pos, vec3 world_normal, float time)` in
its block, which then moves the last position.

The material names the two extra programs, so the depth prepass, the shadow
maps and the velocity of temporal antialiasing see the moved vertices. A
material on a program with its own vertex stage and without them is refused:

```zig
{{#include ../../snippets/materials/swell.material}}
```

List the three programs in `shaders` of `app.Options`:

```zig
{{#include ../../snippets/materials_and_shaders.zig:mesh}}
```

A skinned mesh draws with the same programs: the skin cache holds its skinned
vertices in the same layout. A transparent mesh sees the scene behind it when
its pass has `scene_copy` in the render graph. The pass then copies its colour
and depth before the meshes draw, and `enginex_scene_inputs()` is 1. Both
targets must have one sample. Without the copies, a mesh still sees the depth
behind it when a pass before its own resolves the depth it tests against
(`depth_resolve`, see [antialiasing](antialiasing.md#msaa)), with MSAA or
without: `enginex_scene_depth_input()` is then 1 and `enginex_scene_depth`
reads the resolve. The screen space reflections, the voxels of
SDFGI and the editor's picking take a game's mesh as the glTF file describes
it, unmoved.

## Shader hot reload

An editor build, `-Deditor=true` and the Debug default, compiles a changed
shader while the game runs. It watches the engine's shader folder and the
`shaders` folder of the game's `project_dir`, such as `src/shaders` in a
project made by `enginex init`, with no setting. A game without that folder
gets no message. It also watches the folders in `render_graph.shader_dirs` of
`app.Config`, which a game sets in its `configure` function for shaders kept
elsewhere. It compares the content of each `.glsl` file twice a second, and
`--lockstep` turns the watching off.

A changed file goes through sokol-shdc for the language of the running backend
only. The materials are checked again against the new shader, and the
pipelines are rebuilt. On any error nothing changes: the message
`file:line:col: error: ...` goes to the Console and a toast, and the old
shader keeps running. A compile blocks the frame for about 0.2 s. A program
that is new in the file is registered, so a material can name it.

A change to a file without programs, such as `enginex/mesh.glsl` or a file of
the game's that others include, recompiles every watched shader that includes
it.

sokol-shdc has no include path: it reads an `@include` against the folder of
the file it compiles. So the build and hot reload compile a shader from a copy
of it, next to copies of the files it includes and of the engine's `enginex/`
files.

`ENGINEX_SHDC=<path>` picks the sokol-shdc binary. Without it, the engine uses
the one the build fetched for the machine that built the game. A shipping
build compiles none of this and keeps the shaders compiled by the build.
