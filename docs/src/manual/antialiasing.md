# Antialiasing

The engine has four kinds of antialiasing. Each one is opt-in in the
[render graph](render-graph.md), and a graph without it renders without it.

| Kind | Projects | Smooths                                                    | Cost                                             |
| ---- | -------- | ---------------------------------------------------------- | ------------------------------------------------ |
| MSAA | 2D, 3D   | The edges of geometry                                      | Memory and fill rate for each sample             |
| FXAA | 2D, 3D   | Edges, shader edges and alpha cut-outs, and softens fine texture detail a little | One fullscreen pass                |
| SMAA | 2D, 3D   | Edges, and keeps thin lines and texture detail             | Three small passes, and a package fetch at build |
| TAA  | 3D       | Geometry, alpha cut-outs and shading                       | A velocity pass, a history image, some ghosting  |

A game or a settings menu switches between them at run time with
`ctx.gfx.setAntialiasing`, see [quality settings](quality-settings.md).

The `enginex init --3d` template has 4x MSAA and an FXAA pass that is off. The
2D template has FXAA on and no MSAA.

## MSAA

A target with `.samples = 4` is multisampled. `canvas` and `scene3d` passes
draw into it, and `fullscreen` and `lights` passes cannot:

```zig
{{#include ../../snippets/antialiasing.zon:msaa_targets}}
```

The graph has no resolve step. The engine resolves a multisampled colour
target into a single-sample image at the end of the last pass that draws into
it. Every pass that reads the target, through `inputs` or as a present pass,
sees that image. A pass that is switched off does not count as the last one.
The colour and depth of a mesh pass have the same sample count, and so do the
targets of one canvas pass.

A multisampled `depth` target is read through the resolve of a `scene3d`
pass that sets `depth_resolve`. After that pass, each pixel of a single-sample
image takes the nearest of its samples (`.min`) or the farthest (`.max`). The
passes after it that read the target read that image, until a pass writes the
depth again. A pass that only tests against the depth, such as `sky` or
`transparent_pass`, keeps the resolve. A graph that reads a multisampled depth
that no pass resolved does not load, and the message names the reader. On a
single-sample depth, such as the scene's after `setAntialiasing(.none)`, the
resolve is a copy, and the readers read the copy.

A pass can read the resolve of the depth it tests against, because the two
are separate images. A `particles` stage lists the depth in its `reads` for
its soft edges. The meshes of a `transparent_pass` get the resolve as the
scene depth: `enginex_scene_depth` reads it and `enginex_scene_depth_input()`
is 1, see [materials and shaders](materials-and-shaders.md).

The resolved depth and the resolved colour describe the same samples. At the
edge of a mesh, a pixel the mesh covers in part has the mesh's depth with
`.min` and the depth behind it with `.max`. A pass that compares a depth with
the colour beside it, such as a pass that marks where the background shows,
gets the same answer on every edge pixel. A single-sample depth drawn by a
second `depth_prepass` gives the mesh's depth on some edge pixels and the
background's on others, and leaves a fringe. Water that fades by the
distance to the scene depth behind it needs `.max`: at the edge of an object
in front of the water, the pixel then has the depth behind the water, and the
water keeps its colour around the object. Use `.min` for ambient occlusion and
depth of field, where the surface in front decides.

Shadow maps stay single-sample. The TAA and FSR2 passes read the
single-sample depth of the velocity stage.

The engine lowers the count to what the device supports, and a format the
device cannot multisample gets 1. The Targets list of the Render Graph panel
shows both numbers when they differ.

## FXAA

The `builtin:fxaa` effect is FXAA 3.11, quality variant. It works on the final LDR
image, so it comes after the tonemap and before the HUD. The tonemap is a
`fullscreen` pass into an LDR target, and `builtin:fxaa` is the effect of the `present` pass that
reads it and draws the HUD on top, which stays sharp:

```zig
{{#include ../../snippets/antialiasing.zon:fxaa_passes}}
```

| Field                | Range         | Default  |
| -------------------- | ------------- | -------- |
| `subpix`             | 0 to 1        | 0.75     |
| `edge_threshold`     | 0.063 to 0.333 | 0.166   |
| `edge_threshold_min` | 0.0312 to 0.0833 | 0.0833 |
| `search_steps`       | 1 to 12       | 12       |

`.enabled = false` on the pass switches FXAA off. The pass then copies its
input, so the window is never black. The Render Graph panel has a switch for
it.

## SMAA

SMAA 1x finds the edges from the shape of the aliased edges in the final
`rgba8` image, the same image FXAA reads. A game opts in with the `builtin:smaa`
effect as its `present` pass:

```zig
{{#include ../../snippets/antialiasing_smaa.zon:passes}}
```

A 2D graph points `src` at the target its canvas passes draw into:

```zig
{{#include ../../snippets/antialiasing_2d.zon:smaa}}
```

- `preset` is 0 low, 1 medium, 2 high (the default) or 3 ultra. It sets how
  far the pass searches along an edge, 4, 8, 16 or 32 pixels. High and ultra
  also search diagonals and round corners.
- `edge_threshold` is the contrast that makes an edge, 0 to 0.5. 0 takes the
  preset's: 0.15, 0.1, 0.1 or 0.05. A higher value finds fewer edges.
- `.enabled = false`, or the panel's switch, makes the pass copy its input.
- `src` is a single-sample `rgba8` target of the output's size. The effect
  runs only as the present pass.

### SMAA and the build

SMAA costs a package fetch of 1.4 MB and a 179 KB table in the binary, so a
game that does not use it builds none of it. With `GameOptions.smaa` left at
null, `addGame` reads the `.zon` files under the game's `project_dir` and
`assets` folders. It compiles SMAA when a render graph has a present pass of
the `builtin:smaa` effect. It skips folders that start with a dot, `zig-pkg`,
`zig-out` and `node_modules`. The files are parsed, so `builtin:smaa` in a comment or
a name does not count. The next `zig build` sees a pass that was added or
removed. `.smaa = true` and `.smaa = false` override the scan, for a graph
kept elsewhere.

A build without SMAA still knows the `builtin:smaa` effect, as a stand-in that copies
`src`. A graph with the pass loads, and the plan warns
"SMAA is not in this build: rebuild to use it" while the pass is on. Saving
the graph keeps the pass, so the next build compiles SMAA.

## Temporal antialiasing

TAA is for 3D projects. It blends each frame with the frames before it, drawn
with the projection moved by a fraction of a pixel. It has three parts, all in
the graph:

1. A `velocity` stage draws the motion of every pixel into an `rg16f` target,
   with its own single-sample depth. It covers camera motion and each mesh's
   own motion, skinned meshes and alpha cut-outs included.
2. While an enabled temporal pass exists, the renderer jitters the projection
   of the scene passes by a Halton (2, 3) position inside the pixel. Culling,
   shadows and the light clusters use the plain matrices.
3. The `taa` material is a fullscreen pass with the inputs `color`, the HDR
   scene, and `velocity` and `depth` from the velocity stage. It draws into
   its target and keeps its result for the next frame.

```zig
{{#include ../../snippets/antialiasing_taa.zon:targets}}
```

```zig
{{#include ../../snippets/antialiasing_taa.zon:passes}}
```

```zig
{{#include ../../snippets/materials/taa.material}}
```

The pass sits in linear HDR, after the passes that draw the scene and before
the tonemap.

| Parameter       | Range       | Meaning                                                                                     |
| --------------- | ----------- | ------------------------------------------------------------------------------------------- |
| `blend`         | 0.02 to 0.5 | The share of the new frame. The history gets less weight where it differs and in fast motion. |
| `variance_clip` | 0.5 to 2    | The width of the box the history is clipped to, in standard deviations of the 3 x 3 colours. |
| `sharpen`       | 0 to 1      | Undoes some of the softness, on the output only.                                            |
| `phases`        | 1 to 16     | The length of the jitter sequence, 8 or 16. 1 jitters nothing, to look at the pass alone.   |

A blended mesh writes its velocity where its alpha is above one half, and is
drawn into the velocity target only while the temporal pass is on. A shader of
the game's own that changes the alpha is not followed by the velocity stage.

Switching the pass off, in the panel or with `.enabled = false`, makes it copy
`color` and stops the jitter. The velocity stage keeps drawing its depth with
zero motion, so passes that read that depth do not change.

The history starts again, and the pass shows the current frame once, when:

- the graph, the render scale or the target size changes;
- the pass is switched on;
- the camera brain cuts (`CameraBrain3D.cuts`);
- the view moves more than 5 m or turns more than about 50 degrees in one
  frame;
- the game calls `ctx.gfx.r3d.resetHistory()`.

A lockstep run draws the same pictures every time: the jitter is the rendered
frame count modulo `phases`.

The plan checks that the target of the temporal pass is a single-sample float
colour target with the size and format of its `color` input. It checks that
`velocity` is an `rg16f` target a `velocity` stage wrote and that `depth` is a
single-sample depth target, all at the same `scale`.

## Mixing them

The plan accepts every mix and warns about the ones that cost without a gain,
in the log as `gfx: warning: ...` and in the Render Graph panel.

| Mix                                  | Advice                                                                         |
| ------------------------------------ | ------------------------------------------------------------------------------ |
| TAA alone                            | Recommended for 3D. It antialiases geometry, alpha cut-outs and shading.        |
| TAA and MSAA                         | Works, because the pass reads the resolved image, but both cost. Warned.       |
| TAA or FSR2, then FXAA or SMAA       | Warned. The filter blurs what the temporal pass resolved.                      |
| SMAA and FXAA                        | Warned. Both blur edges.                                                       |
| MSAA 4x alone                        | Sharp and without ghosting. Shader and alpha-test aliasing stay.               |
| MSAA and FXAA                        | Fine. MSAA smooths geometry, FXAA the rest.                                    |
| Render scale above 1                 | Supersampling without TAA. With TAA the jitter samples a finer grid.           |

The engine has no motion blur. Temporal upscaling is
[FSR2](resolution-and-upscaling.md#fsr2).
