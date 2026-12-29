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
| `sampler`  | struct              | linear, clamp  | `.{ .filter = .linear or .nearest, .wrap = .clamp or .repeat }`.                                           |
| `textures` | list                | empty          | `.{ .slot = "<texture>", .path = "<asset path>" }`: an image file bound to a texture slot.                 |
| `params`   | list                | empty          | `.{ .name = "<member>", .value = .{ ... } }` for every parameter of the shader.                            |
| `depth_shader` | string          | `""`           | `static_mesh`: the program that draws the mesh into the depth prepass and the shadow maps. Required when the shader has its own vertex stage. |
| `velocity_shader` | string       | `""`           | `static_mesh`: the program that draws the mesh's motion into the velocity target. Required with `depth_shader`. |
| `note`     | string              | `""`           | Documentation.                                                                                             |

A texture slot without an entry in `textures` takes a pass input, a render
target. Its path is relative to the asset folder.

## Layouts

| Layout        | Profile | What it draws                                                                                                     |
| ------------- | ------- | ----------------------------------------------------------------------------------------------------------------- |
| `fullscreen`  | any     | One triangle over the target. The shader has no vertex inputs.                                                    |
| `quad`        | 2D      | A quad over a canvas. The shader has the vertex inputs `pos` and `uv0`.                                           |
| `static_mesh` | 3D      | The meshes of the 3D renderer, skinned ones too. The shader has `pos`, `normal`, `tangent`, `uv0` and `inst0` to `inst2`. |

A `static_mesh` material on a game's program is checked against the engine's
bindings in `enginex/mesh.glsl`. Each of these is an error:

- One of its own uniform blocks, textures or samplers is on a binding the
  engine holds.
- A texture has no image. Images come from `textures`, or the texture is named
  `base_tex`, `normal_tex`, `orm_tex` or `emissive_tex` to take the model's.
- It has more than one sampler of its own. A sampler for each texture slot,
  which lifts this limit, is
  [issue 337](https://github.com/engineX-org/enginex/issues/337).
- Its vertex stage is not `enginex_vs_mesh` and `depth_shader` or
  `velocity_shader` is missing.

A `blend` other than `none` puts the mesh in the transparent pass. The
[mesh shaders](../manual/materials-and-shaders.md#mesh-shaders) section
explains the include.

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

A texture called `sys_history`, in a `fullscreen` material, holds what the pass
wrote last frame. The pass then draws into its target and into a second image
the engine owns. The `builtin:taa` program uses it.
