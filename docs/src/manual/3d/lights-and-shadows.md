# Lights and shadows

## Roughness limiter

A highlight narrower than a pixel flickers when the camera moves. A detailed
normal map or a thin curved surface turns the normal fast from one pixel to
the next, so the sun's glint lands on a pixel centre in one frame and between
two pixels in the next. The roughness limiter widens the highlight where the
normal changes fast. The squared roughness of a pixel grows by
`2 * amount * (|dN/dx|^2 + |dN/dy|^2)`, at most by `limit`. `N` is the shading
normal after the normal map, and the derivatives are those of the pixel quad.
A flat surface, or a smooth one that curves slowly, keeps its roughness.

The limiter is a setting of the renderer and not of a scene, so it is in
`ctx.gfx.r3d.settings` and not in the `Environment` component. A scene without
an `Environment` has it too. Each run has its own `ctx.gfx.r3d`.

| Field                      | Default | Meaning                                                                                       |
| -------------------------- | ------- | --------------------------------------------------------------------------------------------- |
| `roughness_limiter`        | `true`  | Switches it on. Off draws what a build without the limiter draws.                             |
| `roughness_limiter_amount` | `0.25`  | 0 to 4. How much the change of the normal widens the highlight.                              |
| `roughness_limiter_limit`  | `0.18`  | 0 to 1. The most the squared roughness grows by: a roughness of 0.04 rises to 0.43 at most. |

```zig
{{#include ../../../snippets/lights_and_shadows.zig:limiter}}
```

The limiter leaves a mirror-smooth flat surface alone and softens the sparkle
of a rippled shiny floor. It also makes a rippled surface look glossier, since
the wider highlight covers more pixels, so a floor made to sparkle looks
different with it on. It costs a few instructions per pixel in the mesh passes
that draw with the built-in `pbr` program. A shader of the game's own does not
get it, and neither do the screen space reflections.
