# Lights and shadows

A light is an entity with a `Transform3D` and one of three components:

- `DirectionalLight3D` is the sun. It shines along the entity's -z.
- `PointLight3D` shines in every direction from the entity.
- `SpotLight3D` shines a cone along the entity's -z.

```zig
{{#include ../../../snippets/lights_and_shadows.scene:lights}}
```

A `color` is sRGB, as written. The renderer converts it to linear light once
and multiplies it by `intensity` ([Colours](environment.md#colours)). A point
or spot light gives `colour * intensity / d^2` at a distance `d`, faded to
zero at `range`. The sun gives `colour * intensity` everywhere.

| `DirectionalLight3D` field | Default | Meaning                                                                                |
| -------------------------- | ------- | -------------------------------------------------------------------------------------- |
| `color`, `intensity`       | white, 3 | The light.                                                                            |
| `enabled`, `cast_shadows`  | on, on  |                                                                                        |
| `cascades`                 | 4       | Cascades of the shadow map, 1 to 4.                                                    |
| `shadow_distance`          | 60      | Metres from the camera the shadows reach. Farther surfaces are lit without a shadow.  |
| `split_lambda`             | 0.8     | How the cascades split the distance: 0 evenly, 1 with more detail near the camera.   |
| `depth_bias`, `normal_bias` | 0.02, 1.5 | See [Shadow bias](#shadow-bias).                                                    |
| `angular_size_deg`         | 0       | The size of the sun in the sky. See [Soft shadows](#soft-shadows).                    |
| `volumetric_fog_energy`    | 1       | The share of the light the [volumetric fog](volumetric-fog.md) scatters. 0 leaves it out. |

| `PointLight3D` field      | Default  | Meaning                                    |
| ------------------------- | -------- | ------------------------------------------ |
| `color`, `intensity`      | white, 10 | The light.                                |
| `range`                   | 8        | Metres. The light reaches no farther.      |
| `enabled`, `cast_shadows` | on, on   |                                            |
| `depth_bias`              | 0.03     | See [Shadow bias](#shadow-bias).           |
| `volumetric_fog_energy`   | 1        | As for the sun.                            |

| `SpotLight3D` field       | Default  | Meaning                                                              |
| ------------------------- | -------- | -------------------------------------------------------------------- |
| `color`, `intensity`      | white, 40 | The light.                                                          |
| `range`                   | 14       | Metres.                                                              |
| `inner_deg`, `outer_deg`  | 20, 32   | Half angles of the cone: full light inside `inner`, none outside `outer`. |
| `enabled`, `cast_shadows` | on, on   |                                                                      |
| `depth_bias`              | 0.02     | See [Shadow bias](#shadow-bias).                                     |
| `radius`                  | 0        | Metres. The size of the light. See [Soft shadows](#soft-shadows).    |
| `volumetric_fog_energy`   | 1        | As for the sun.                                                      |

## How many lights

The renderer lights the meshes in one pass with clustered forward shading. The
`light_binning` stage of the render graph sorts the point and spot lights into
16 x 9 x 24 clusters of the view. A frame takes up to 1024 point and spot
lights, and a cluster up to 64 of them. The first enabled sun lights the
scene.

## Shadows

Every light casts shadows by default. Set `cast_shadows = false` on small fill
lights so that the shadow maps go to the lights that matter. Each kind of
light has its own stage and `depth` target in the render graph, and a graph
without the stage has no shadows of that kind:

| Stage           | Shadows                                                                                       |
| --------------- | --------------------------------------------------------------------------------------------- |
| `sun_shadow`    | The cascades of the first enabled sun that casts shadows. Each cascade is a quarter of the target. |
| `spot_shadows`  | The four spot lights nearest the camera. Each map is a quarter of the target.                |
| `point_shadows` | Four point lights: six faces each, in a grid of 6 tiles across and 4 down.                   |

A point light's tile is the smaller of the target's width over 6 and its
height over 4, so a 3072 x 2048 target gives tiles of 512 texels. The four
point lights with the lowest distance to the camera over their range get the
faces, ties going to the lower entity index. A face with no casters in it, or
that the view cannot reach, is not drawn. The opaque and transparent passes
list the shadow targets in `reads`.
[The render graph format](../../reference/render-graph-format.md#scene3d) has
the fields.

`ctx.gfx.r3d.settings.shadows = false` turns off every shadow, and
`point_shadows = false` turns off the point light shadows alone, for example on
a low quality setting:

```zig
{{#include ../../../snippets/lights_and_shadows.zig:budget}}
```

Masked and blended primitives cast no shadows.

### Soft shadows

The sun and the spot lights filter their shadow edge over a disk 2 texels
wide, in metres the same across the seams of the cascades. A sun with
`angular_size_deg` above 0 (the real sun is about 0.5) and a spot light with a
`radius` above 0 soften the edge with the distance from the caster to the lit
surface, up to 10 texels. Where the caster touches the surface the shadow
stays sharp. Point lights filter over 3 x 3 texels and do not soften.

The filter turns its pattern per pixel. With TAA or FSR2 in the graph the
pattern also changes every frame, and the temporal pass averages it. Without
one, a still camera shows the same fine dither in every frame. The
[volumetric fog](volumetric-fog.md) takes the same filter.

### Shadow bias

Every bias is in metres, so a shadow starts as far from its caster at 2 m as
at 12 m, and in every cascade.

- `DirectionalLight3D.depth_bias` (0.02) is along the light.
  `normal_bias` (1.5) is in texels of the cascade a point falls in, scaled by
  `1 - N.L`, because the offset a flat surface needs follows the texel.
- `SpotLight3D.depth_bias` (0.02) is along the axis of the cone. A point is
  also moved 2 cm along its normal, scaled by `1 - N.L`.
- `PointLight3D.depth_bias` (0.03) is along the axis of the face. The normal
  offset follows the size of a texel at the point's distance.

Too little bias lets a lit surface shadow itself. Too much lifts the shadow
off its caster. The back face of a double-sided mesh is offset towards the
side the light reaches.

### Counting the shadows

`ctx.gfx.r3d.stats` holds the counts of the frame being built:
`point_lights` (point lights with faces), `point_faces` (faces with casters),
`point_draws` and `shadow_draws`. A game plots them with `prof.counter`, as
hero3d does ([Profiling](../profiling.md)).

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
