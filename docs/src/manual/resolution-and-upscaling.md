# Resolution and upscaling

A 3D game can draw its scene at another resolution than the window's. Above
the window's size the scene is supersampled. Below it, the game draws fewer
pixels and a pass scales the image up. The HUD and every 2D layer stay at the
window's resolution. Both ways are in the [render graph](render-graph.md), and
[quality settings](quality-settings.md) switch them at run time.

## Render scale

`render_scale` on the graph and `.scaled = true` on a target make the target
`scale` times `render_scale` times the size of the output. The scene targets
set `scaled`: colour, depth, velocity, occlusion and the tonemapped image. The
targets that hold the final image and the HUD do not. The range is 0.25 to 4,
and a graph at 1 is unchanged.

```zig
{{#include ../../snippets/resolution_and_upscaling.zon:targets}}
```

The `resample` material is a `fullscreen` pass after the tonemap that brings
the scene back to the window's size:

```zig
{{#include ../../snippets/resolution_and_upscaling.zon:passes}}
```

- A source larger than the output gets a Lanczos 2 filter stretched by the
  size ratio, up to 3, so every source texel counts.
- A source of the output's size or smaller gets a bilinear read and a
  contrast adaptive sharpen, `sharpen` from 0 to 1. It sharpens flat areas
  more than strong edges and does not overshoot.
- Switched off, the pass copies its input bilinearly, so the window is never
  black.

The tonemap runs before the filter, so the filter averages display values and
not HDR ones. Shadow maps and light clusters keep their sizes. The Render
Graph panel has a slider for the render scale in its Quality section, from
0.25 to 2 in steps of 0.05. Each step makes the scene targets again.

## FSR2

AMD FidelityFX Super Resolution 2.2.1 renders the 3D scene at a lower
resolution and builds the output's size from several jittered frames. It works
on the HDR scene, before the tonemap, and ends with RCAS sharpening. A game
opts in with an `fsr2` pass. It needs a velocity stage, as
[TAA](antialiasing.md#temporal-antialiasing) does, and a perspective camera.

```zig
{{#include ../../snippets/resolution_and_upscaling_fsr2.zon:graph}}
```

- `quality` picks the size of the scene targets with FSR2's names: 1 Quality
  draws 1.5 times fewer pixels on each axis, 2 Balanced 1.7, 3 Performance 2
  and 4 Ultra Performance 3. It replaces the graph's `render_scale`, and the
  Render Graph panel shows that. 0, the default, leaves the size to
  `render_scale`.
- `sharpness` is 0 to 1, default 0.5. At 0 the image still goes through RCAS
  unchanged.
- The pass writes an `rgba16f` target at the size of the output, or larger
  than its `color` input; it only upscales. `color`, `velocity` and `depth`
  have the same size. `depth` is the single-sample depth of the velocity
  stage.
- The plan rejects a colour that is not a float format, a velocity that no
  `velocity` stage wrote, a multisampled depth and sizes that do not fit. Each
  message names the pass and the target.
- The projection is jittered with FSR2's sequence. The history starts again
  as TAA's does: a new size, a camera cut, `ctx.gfx.r3d.resetHistory()`. The
  exposure is FSR2's automatic one.
- Switched off, or in the editor's Scene view, the pass copies `color`
  bilinearly to the size of its target.

FSR2 runs as six compute passes. A 3D project fetches the `fsr2` package, so
a 2D project never builds it. Direct3D 11 is checked to compile only.

The engine does not do reactive and transparency masks, so a transparent
surface takes the motion of what is behind it. It also has no half precision
mode, no dynamic resolution and no orthographic cameras: with one, the pass
copies.
