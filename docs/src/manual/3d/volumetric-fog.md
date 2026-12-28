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

The [components reference](../../reference/components.md#environment) lists the
`volumetric_fog_*` fields of the `Environment` with their defaults.

Each light has `volumetric_fog_energy` (1), the share of its light the fog
scatters. 0 leaves the light out of the fog.

A `FogVolume` is a box or an ellipsoid of local fog:

Its fields are in the [components
reference](../../reference/components.md#fogvolume).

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
