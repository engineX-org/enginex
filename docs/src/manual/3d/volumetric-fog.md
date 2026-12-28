# Volumetric fog

Volumetric fog scatters light in the air of the scene: shafts of the sun
through gaps, lamps that glow in the air, fog that is dark where a shadow
falls. Add a `volumetric_fog` stage to the graph after `light_binning` and the
shadow stages, and before the opaque pass:

```zig
{{#include ../../../snippets/volumetric_fog.zon:stage}}
```

The stage names no targets, since the engine owns its volumes. `reads` names
the shadow maps it uses, at most one of each kind. The fog comes from the
scene's `Environment`, and `FogVolume` entities add local fog:

```zig
{{#include ../../../snippets/volumetric_fog.scene:fog}}
```

`ctx.gfx.addToGraph(.volumetric_fog)` puts the stage into a running graph,
switched off. `ctx.gfx.setStage` or the Volumetric fog checkbox of the Render
Graph panel switches it on ([Quality settings](../quality-settings.md)):

```zig
{{#include ../../../snippets/volumetric_fog.zig:switch}}
```

While the stage runs it replaces the [distance
fog](environment.md#distance-fog).
A graph without the stage or with the stage off, a scene whose `Environment`
has a `volumetric_fog_density` of 0 and no `FogVolume`, and a scene without an
`Environment` draw the distance fog.

| `Environment` field              | Default | Meaning                                                                                                         |
| -------------------------------- | ------- | --------------------------------------------------------------------------------------------------------------- |
| `volumetric_fog_density`         | 0.05    | Per metre at `fog_height`. `fog_height` and `fog_height_falloff` shape it as they shape the distance fog.       |
| `volumetric_fog_albedo`          | white   | The sRGB colour of the light the fog scatters.                                                                  |
| `volumetric_fog_emission`        | black   | sRGB light the fog gives off per metre at density 1, lit or not.                                                |
| `volumetric_fog_anisotropy`      | 0.2     | -0.95 to 0.95. Above 0 the fog scatters light on towards where it was going, so shafts show when you look at a light. |
| `volumetric_fog_length`          | 64      | Metres the grid covers. Surfaces beyond it and the sky get the fog of its end.                                  |
| `volumetric_fog_detail_spread`   | 2       | The depth of grid coordinate `t` is `length * t^spread`: 1 is even, higher puts more cells near the camera.     |
| `volumetric_fog_ambient_inject`  | 0       | Scales the ambient light the fog scatters. 0 leaves the fog dark where no light reaches it.                     |
| `volumetric_fog_sky_affect`      | 1       | How much of the fog at the end of the grid the sky takes.                                                       |
| `volumetric_fog_reprojection`    | on      | Blends each frame's grid with the last one's at the same place in the world, which removes the noise.           |
| `volumetric_fog_temporal_amount` | 0.9     | The share of the history that stays, 0 to 0.99.                                                                 |

Each light has `volumetric_fog_energy` (1), the share of its light the fog
scatters. 0 leaves the light out of the fog.

A `FogVolume` is a box or an ellipsoid of local fog:

| `FogVolume` field | Default | Meaning                                                                       |
| ----------------- | ------- | ----------------------------------------------------------------------------- |
| `shape`           | `.box`  | `.box` or `.ellipsoid`.                                                       |
| `size`            | 4, 4, 4 | Metres along each local axis, times the entity's scale.                      |
| `density`         | 0.2     | Per metre. A negative density takes fog away.                                 |
| `albedo`, `emission` | white, black | As for the `Environment`.                                             |
| `edge_fade`       | 0.2     | The share of the half extent over which the density falls to zero.           |

A frame takes up to 32 volumes. The editor draws a volume as its box or its
ellipses.

## The grid

The fog lives on a grid aligned to the camera: x and y across the screen and
z along the view depth. `ctx.gfx.r3d.settings.volfog_grid` sets its cells,
160 x 90 x 64 by default. A change of the grid makes new volumes and drops
their history. The cost goes with the number of cells, and the lit passes
read the result with a few instructions per pixel.

A camera cut, `ctx.gfx.r3d.resetHistory()`, a change of the grid and a frame
without the stage drop the history. TAA and FSR2 drop theirs at the same
moments. Each view has its own volumes; the editor draws two. An orthographic
camera has no volumetric fog.

Metal and Vulkan run the stage. Direct3D 11 and OpenGL 4.3 compile it.

## Limits

- A cell does not know where the surfaces are, so the light of a lit cell just
  behind a wall leaks a little into the pixels in front of it. It shows
  against black.
- Shafts are as sharp as a cell, 10 pixels at 1600 pixels wide.
- There are no noise textures and no animated density.
