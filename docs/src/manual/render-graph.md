# Render graph

A game describes its frame in a render graph, a `.zon` file. The file lists
the layers the game draws into, the render targets and the passes that fill
them. The engine compiles the file into a list of steps and runs it every
frame. The full schema is on the
[render graph format](../reference/render-graph-format.md) page.

This graph draws a background and the world into one target, runs the `builtin:post`
effect over it, adds a half size glow and puts the result on the window with
the HUD on top:

```zig
{{#include ../../snippets/render_graph.zon:graph}}
```

Courier's graph, `examples/courier/render.zon` in the engine repository, has the
background, the lit world in two targets, the lights, the composite, the
foreground, the post effect, a four level glow chain, and then the window and
the HUD. A game made by `enginex init` starts with the graph of its template.

## Layers, targets and passes

A layer is a name the game draws into: `ctx.gfx.layer("world")` returns its
canvas. The position of a layer in the list is its bit in `Camera2D.mask`.

A target is an image. It has a format, a size relative to the output or a
fixed size, and an optional clear colour.

A pass draws into targets. There are five kinds:

| Kind         | What it does                                                                                     |
| ------------ | ------------------------------------------------------------------------------------------------ |
| `canvas`     | Draws one layer into one target, or into two for the lit 2D world (colour and lit mask).        |
| `lights`     | Draws the 2D lights and occluders into a target.                                                 |
| `scene3d`    | Draws the meshes of the 3D scene in one stage: shadows, a depth prepass, opaque meshes and more. |
| `fullscreen` | Runs an effect or a material over a target, reading other targets as textures.                 |
| `present`    | The last pass. Runs an effect onto the window, then draws its layers in screen space.            |

## Mistakes in the file

The engine checks the file when it loads it. A parse error names the file,
the line and the column. The compiler then checks the rest and names the pass
and the field in its message:

- every name a pass uses exists: layers, targets, effects, texture slots and
  uniform fields;
- every texture slot of an effect is bound;
- a pass does not read the target it draws into;
- a target is written before a pass reads it;
- the first pass that writes a target and does not cover every pixel (a
  canvas, a lights pass or a blending pass) has a `clear` colour on that
  target.

`enginex.rendergraph` is the parser and the compiler the runner uses. A test
of the game runs them on its graph without a window, and the message of a
mistake is in the `Diag`:

```zig
{{#include ../../snippets/render_graph.zig:check}}
```

`.viewports` lists one rect per output, in fractions of the window.

## Loading and hot reload

The runner loads the graph named by `app.Options.graph`, which is
`render.zon` by default. The file is one of the project files that `addGame`
compiles into the game, so a game needs no code to load it. A game picks
another graph at start with a `graphName` function, and `--graph=<file>`
loads a file from the command line.

A build that is not a shipping build reads the file from the project folder
first and falls back to the compiled copy. A shipping build uses only the
compiled copy. A Debug build also looks at the file once a second and loads it
again when its content changed. A file that fails to parse or to check is
logged, and the old graph keeps running. `--lockstep` turns the reload off.

A headless run loads and checks the graph too, so a game's headless test fails
on a broken `render.zon`.

## Setting uniforms

A game sets the uniform fields of fullscreen and present passes through a
handle. `ctx.gfx.uniform("<pass name>.<field>")` looks the name up once, and
`ctx.gfx.setUniform` takes the handle and the value. A name of the form
`"<material path>.<parameter>"`, such as
`"materials/water.material.float_pos"`, is a parameter of a `.material` file
instead, for every mesh and pass that draws with it
([mesh materials](materials-and-shaders.md#mesh-materials)):

```zig
{{#include ../../snippets/render_graph.zig:uniform}}
```

The value is a float, a `Vec2`, `Vec3`, `Vec4`, `Color` or `Mat4`, an array of
one of these, or a slice of floats, with the field's size: a `mat4` takes 16
numbers column by column, and an array field takes its elements one after the
other. It keeps until the game sets it again. A handle stays valid when the
graph or a material reloads. An unknown name is `error.UnknownUniform`, from
`uniform`, or from `setUniform` once a reloaded graph no longer has the field.
A wrong size is `error.WrongSize`. The engine fills some fields itself, such as
the time, the texel size and the camera, and a game cannot set those. A pass's
`set` list in the file gives the first values.

The engine's effects and programs have names that start with `builtin:`. Any
other name is the game's: a material's path, or a program of
`app.Options.shaders`. The built-in effects and the fields a game can set:

| Effect                | Fields                                                           |
| --------------------- | ---------------------------------------------------------------- |
| `builtin:composite`   | `modulate`, the tint of the lit canvas                           |
| `builtin:post`        | `vignette`, `grain`, `danger`, `darkness`, `hero_uv`, `fringe`   |
| `builtin:bloom_down`  | `texel`, `bright_pass`                                           |
| `builtin:bloom_blur`  | `dir`, a direction divided by the input size                     |
| `builtin:bloom_final` | `intensity`, the glow strength                                   |
| `builtin:fxaa`        | `subpix`, `edge_threshold`, `edge_threshold_min`, `search_steps` |
| `builtin:smaa`        | `preset`, `edge_threshold`                                       |
| `builtin:fsr2`        | `quality`, `sharpness` (3D projects)                             |
| `builtin:fog`         | none: it runs inside a canvas, see below                         |

The 3D renderer's programs, such as `builtin:tonemap`, `builtin:taa`,
`builtin:resample` and `builtin:ssao`, are used through
[materials](materials-and-shaders.md). The
[antialiasing](antialiasing.md) and
[resolution and upscaling](resolution-and-upscaling.md) pages describe the
fields of `builtin:fxaa`, `builtin:smaa` and `builtin:fsr2`.

`Canvas.effect(id, params)` runs an inline effect over the canvas at that
point of its draw order, so the effect can sit between two sprites.
`Canvas.fog(.{...})` does this for fog bands between background plates.

## Outputs

The passes run once for each output of the camera brain (`CameraBrain2D`),
with that output's view and viewport. The targets are sized from the output's
pixels. A layer with `per_output = true` has a canvas for each output. Any
other layer is recorded once and every output draws it. `View2D.mask` hides
the canvas passes of the layers whose bit is off. `zig build split-demo` opens
a window with two outputs.

## Cost

The graph compiles when it loads and again when the outputs change. Nothing is
allocated per frame. Targets with the same size and format share an image when
their lifetimes do not overlap. Steps that draw into the same targets without
clearing share one GPU pass. Each pass has a profiler zone named
`gfx.<pass name>`.

## Uniform buffer

The draws of a frame write their uniforms into one buffer of
`app.Options.uniform_buffer_size` bytes, 4 MB by default. In the editor the
Scene and the Game view share it. On Metal and Vulkan each block takes at least
256 bytes. OpenGL and Direct3D 11 have no such buffer and skip nothing.

The draws whose number grows with the content may fill seven eighths of the
buffer. The fixed passes, such as the post effects, and the editor's interface
use the rest. The chunks of one terrain share one set of blocks, so a large
terrain costs no more than a small one.

When the counted draws of a frame need more than their share, every counted
draw and dispatch after the first block that does not fit is skipped for that
frame, in the order the passes run. The first frame of an overflow logs one
error with the bytes the draws needed and the size of the buffer. A frame that
fits again shows everything.

| Counted draw                        | What a skipped one leaves                                                               |
| ----------------------------------- | --------------------------------------------------------------------------------------- |
| 3D mesh and terrain chunk           | Missing from the stage: its shadow, its depth, its colour, its motion or its reflection |
| Skinning and morph dispatch         | The mesh keeps the pose it had when the dispatch last ran                               |
| 3D and 2D particle simulation step  | The particles stand still for the frame                                                 |
| 3D and 2D particle draw             | The emitter's particles are missing from the frame                                      |
| Particle trail record and draw      | The trail misses a point, or is missing from the frame                                  |
| `Trail3D` ribbon                    | The ribbon is missing from the frame                                                    |
| Sprite batch, 2D mesh and 2D effect | Missing from the canvas                                                                 |
| 2D light                            | The light adds nothing to the frame                                                     |

A custom draw (`gfx.Custom`) applies its uniforms with
`env.gfx.uniforms.apply` and skips its draw when `env.gfx.uniforms.drawable()`
is false.
