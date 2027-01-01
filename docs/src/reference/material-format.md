# Material format

A material is a ZON file with the extension `.material`. It names a shader
program and gives the values of its parameters. The
[materials and shaders](../manual/materials-and-shaders.md) page explains how a
graph and a mesh use one. The engine checks the file against the shader's
reflection, and every mistake comes with `file:line:col`.

```zig
{{#include ../../snippets/materials/post.material}}
```

## Fields

| Field      | Type                | Default        | Meaning                                                                                                    |
| ---------- | ------------------- | -------------- | ---------------------------------------------------------------------------------------------------------- |
| `shader`   | string              |                | The name of a program. A name that starts with `builtin:` is the engine's, such as `builtin:post`. Any other is the game's: an `@program` of a shader in `app.Options.shaders`, or one shader hot reload registered. |
| `layout`   | enum                | `.fullscreen`  | The vertex layout, see below.                                                                              |
| `blend`    | enum                | `.none`        | `none`, `alpha`, `add` or `premul`.                                                                        |
| `cull`     | enum                | `.back`        | Mesh layouts: `back`, `front` or `none`, the faces that are not drawn. A double sided glTF material turns it off. |
| `textures` | list                | empty          | `.{ .slot = "<texture>", ... }`: an image for a texture slot and the sampler it is read with, see [textures](#textures). |
| `params`   | list                | empty          | `.{ .name = "<member>", .value = .{ ... } }` for every parameter of the shader.                            |
| `depth_shader` | string          | `""`           | `static_mesh`: the program that draws the mesh into the depth prepass and the shadow maps. Required when the shader has its own vertex stage. |
| `velocity_shader` | string       | `""`           | `static_mesh`: the program that draws the mesh's motion into the velocity target. Required with `depth_shader`. |
| `note`     | string              | `""`           | Documentation.                                                                                             |

A texture slot without a `path` in `textures` takes a pass input, a render
target, or on a mesh the model's image.

## Layouts

| Layout        | Profile | What it draws                                                                                                     |
| ------------- | ------- | ----------------------------------------------------------------------------------------------------------------- |
| `fullscreen`  | any     | One triangle over the target. The shader has no vertex inputs.                                                    |
| `quad`        | 2D      | A quad over a canvas, drawn with `Canvas.effect`. The shader has the vertex inputs `pos` and `uv0`. A material no pass names loads with `Gfx.ensureMaterial`. |
| `static_mesh` | 3D      | The meshes of the 3D renderer, skinned ones too. The shader has `pos`, `normal`, `tangent`, `uv0`, `uv1`, `color`, `inst0` to `inst2`, and the entity's `inst_tint` and `inst_params`. |

A `static_mesh` material on a game's program is checked against the engine's
bindings in `enginex/mesh.glsl`. Each of these is an error:

- One of its own uniform blocks, textures or samplers is on a binding the
  engine holds.
- A texture has no image. Images come from `textures`, or the texture is named
  `base_tex`, `normal_tex`, `orm_tex` or `emissive_tex` to take the model's,
  or `detail_tex` or `detail_normal_tex`, which may have none (see
  [detail textures](../manual/materials-and-shaders.md#detail-textures)).
- Its vertex stage is not `enginex_vs_mesh` and `depth_shader` or
  `velocity_shader` is missing.

A `blend` other than `none` puts the mesh in the transparent pass. The
[mesh shaders](../manual/materials-and-shaders.md#mesh-shaders) section
explains the include.

## Textures

An entry of `textures` names a texture of the shader in `slot` and takes these
fields. Fullscreen, `quad` and mesh materials bind them alike, and
`sys_texel_<texture>` gives the size of an image file and of the sky as it does
of a pass input:

| Field     | Type   | Default | Meaning                                                                                              |
| --------- | ------ | ------- | ---------------------------------------------------------------------------------------------------- |
| `path`    | string | `""`    | An image file relative to the asset folder, or `builtin:sky`. Empty keeps the pass input or the model's image. |
| `sampler` | struct | null    | The sampler the shader reads this texture with, see below. Null takes the layout's.                  |
| `srgb`    | bool   | false   | The image is colour stored as sRGB. The GPU turns it linear as the shader reads it.                  |
| `mips`    | bool   | false   | Makes the mip chain of the image when it loads.                                                      |

A PNG or JPEG loads as 8-bit RGBA, or as sRGB with `srgb`. A Radiance `.hdr`
loads as half floats, so its values may pass 1, and takes no `srgb`. The mip
chain halves the image down to one texel and averages linear values, so an
sRGB image keeps its brightness from level to level. The first level is the
file's pixels.

### Samplers

The engine pairs a texture with a sampler where the shader's code says
`sampler2D(<texture>, <sampler>)`, or another combined type such as
`samplerCube` or `usampler2D`, with the names of the declarations. The
`sampler` of an entry sets the shader's sampler that reads that texture:

| Field        | Values                                                                                 | Default    |
| ------------ | -------------------------------------------------------------------------------------- | ---------- |
| `filter`     | `nearest`, `linear`                                                                    | `linear`   |
| `mip_filter` | `nearest`, `linear`: between the levels of the mip chain                               | `nearest`  |
| `wrap`       | `clamp`, `repeat`, `mirror`                                                            | `clamp`    |
| `compare`    | `none`, `less`, `less_equal`, `equal`, `greater_equal`, `greater`, `not_equal`, `always` | `none`   |

This material reads a depth input with a nearest sampler and an image with a
linear one, so the shader needs two samplers:

```glsl
float d = texelFetch(sampler2D(depth, near_smp), p, 0).r;
vec3 c = texture(sampler2D(colour, lin_smp), uv).rgb;
```

```zig
.textures = .{
    .{ .slot = "depth", .sampler = .{ .filter = .nearest } },
    .{ .slot = "colour", .path = "art/colour.png", .srgb = true, .sampler = .{ .wrap = .repeat } },
},
```

Textures that the code reads with one sampler share its settings, so the
entries that give one must agree. A shader's sampler that no entry sets takes
the layout's: linear and clamping in a fullscreen material. In a mesh
material, a sampler that reads one of the model's textures (`base_tex`,
`normal_tex`, `orm_tex` or `emissive_tex`) and no other texture takes the
sampler that the model's file gives that texture. Any other one takes the
sampler of the model's textures, linear between texels and mip levels,
repeating and anisotropic, which is also what a file without samplers gets.
Samplers of the same settings are made once
and shared. The engine also checks a sampler against its `@sampler_type`:

- A `nonfiltering` sampler, which a depth or other unfilterable texture needs,
  takes `nearest` filters. Without a setting it gets them.
- A `comparison` sampler needs a `compare` other than `none`, and any other
  sampler takes `none`.

Each sampler of the shader binds at its own binding. A mesh material's
bindings are checked as the [layouts](#layouts) say.

### The sky

`.path = "builtin:sky"` binds the sky the scene's `Environment` baked, the
image the sky stage draws: an equirectangular `texture2D` of linear radiance
with its mip chain. The member `sys_sky` gives its energy, its rotation and its
number of mip levels. A shader reads the sky in the direction `d` as the sky
stage does:

```glsl
float lon = atan(d.x, -d.z) - sys_sky.y;
vec2 uv = vec2(lon / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
vec3 sky_color = textureLod(sampler2D(sky, smp), uv, 0.0).rgb * sys_sky.x;
```

The sky is there while the graph has a sky stage and the scene an enabled
`Environment`. Otherwise the slot holds a white texel and `sys_sky` is zeros.
It needs the 3D profile and takes no `srgb` or `mips`.

## Parameters

A parameter is a `float`, `vec2`, `vec3`, `vec4` or `mat4` member of a uniform
block of the shader, or an array of `vec4` or `mat4`, such as `vec4 waves[6]`;
sokol-shdc takes no other arrays in a uniform block. The file gives every
parameter once, with as many numbers as the member has: a `mat4` takes 16,
column by column, and an array its elements one after the other. An `int` member is an error unless the engine fills it.

The GPU backend bounds the uniform blocks, and a material past the bound is
refused with the figure and where it comes from:

| Backend     | Bound                                                                                                                                                                                       |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| OpenGL      | The blocks of a stage, the engine's `sys_*` ones included, share its uniform components: the vertex stage has what the device reports, the fragment stage the 4096 bytes OpenGL 4.1 guarantees (3584 on OpenGL ES), as sokol reports no figure of the device for it. |
| Vulkan      | A block holds the device's `maxUniformBufferRange`, at most 65536 bytes, the most sokol writes at once.                                                                                     |
| Direct3D 11 | A block holds 65536 bytes, a constant buffer.                                                                                                                                               |
| Metal       | A block holds sokol's uniform buffer of a frame, 4 MB.                                                                                                                                      |

A headless run has no device and checks none.

Two hints in the GLSL change how the editor shows a parameter. They are a
comment at the end of the member's line: `// @color` on a `vec3` or `vec4`
draws a colour picker, and `// @range 0 2` draws a slider. Without a hint a
float is a drag box.

## Members the engine fills

A member whose name starts with `sys_` is not a parameter. The engine fills it,
in a fullscreen material and in a mesh material:

| Member                  | Type    | Value                                                                                       |
| ----------------------- | ------- | ------------------------------------------------------------------------------------------- |
| `sys_time`              | `float` | Seconds of the run.                                                                         |
| `sys_flip`              | `float` | 1 when a sampled target is stored bottom-up.                                                |
| `sys_enabled`           | `float` | 1 while the pass is on. A shader with it copies its input when the pass is off.             |
| `sys_eye`               | `vec2`  | The world point at the middle of the output.                                                |
| `sys_xform`             | `vec4`  | Canvas to clip space scale and offset, for the `quad` layout.                               |
| `sys_camera`            | `vec4`  | The 3D camera: tan of the half field of view in x and y, near and far.                      |
| `sys_tonemap`           | `vec4`  | The curve number and the white point of the scene's `Environment`, zeros without one.      |
| `sys_texel_<texture>`   | `vec2`  | One over the size of that texture in pixels.                                                |
| `sys_history_valid`     | `float` | 0 on the first frame after the pass lost its history, else 1.                               |
| `sys_debug`             | `float` | The number of the renderer's debug view, 0 for none.                                        |
| `sys_view`              | `mat4`  | The view matrix of the 3D camera: world to view space. The identity without a 3D frame.     |
| `sys_inv_view_proj`     | `mat4`  | The inverse of the view projection the scene was drawn with, the jitter of temporal antialiasing included: clip space to world. The identity without a 3D frame. |
| `sys_camera_pos`        | `vec3`  | The position of the 3D camera in the world. Zeros without a 3D frame.                       |
| `sys_sun_dir`           | `vec4`  | The unit vector toward the sun in xyz, w = 1 when the scene has a sun. Zeros without one.   |
| `sys_sky`               | `vec4`  | The sky of `builtin:sky`: its energy, its rotation in radians, its mip levels, and 1 while the environment lights the frame. Zeros without one. |

A texture called `sys_history`, in a `fullscreen` material, holds what the pass
wrote last frame. The pass then draws into its target and into a second image
the engine owns. The `builtin:taa` program uses it.
