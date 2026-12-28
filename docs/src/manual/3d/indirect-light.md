# Indirect light

Indirect light is the light that surfaces bounce onto one another: a red wall
in the sun tints the floor beside it, and a lit panel brightens the shaded wall
that faces it. The renderer has two stages for it:

| Stage   | Bounces light from                         | Cost                                  |
| ------- | ------------------------------------------ | ------------------------------------- |
| `ssil`  | What the camera sees, one bounce.          | Fragment shaders at the size of the picture. |
| `sdfgi` | The static meshes around the camera, on screen or off, with many bounces. | Compute shaders on volumes around the camera; Metal and Vulkan only. |

Both add to the ambient diffuse light of the opaque meshes and leave direct
light, emission and the sky alone.

## Screen-space indirect lighting

Add an `ssil` stage to the graph before the opaque pass, with a target of its
own, and list that target in the opaque pass's `reads`:

```zig
{{#include ../../../snippets/indirect_light.zon:ssil_target}}
```

```zig
{{#include ../../../snippets/indirect_light.zon:ssil_pass}}
```

```zig
{{#include ../../../snippets/indirect_light.zon:opaque}}
```

`reads[0]` is a single-sample depth that a `depth_prepass` wrote before the
stage: the `depth_ao` of [ambient occlusion](environment.md#ambient-occlusion),
or a prepass of its own, since the depth of a multisampled target cannot be
read. `reads[1]` is the lit scene colour, the target the opaque and sky passes
draw into. `color` is a single-sample `rgba16f` target of the same size. The
rgb of the target is the bounced light and its alpha is how open the
hemisphere is.

`ctx.gfx.addToGraph(.ssil)` puts all of it into a running graph, switched off,
with a depth prepass of its own when the graph has none.
`ctx.gfx.setStage(.{ .s = .ssil, .on = true })` or the Screen-space indirect
lighting checkbox of the Render Graph panel switches it on
([Quality settings](../quality-settings.md)). A graph without the stage, a
stage that is off and a scene without an `Environment` draw without it.

```zig
{{#include ../../../snippets/indirect_light.scene:ssil}}
```

| `Environment` field     | Default | Meaning                                                                                                                       |
| ----------------------- | ------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `ssil_radius`           | 5.0     | Metres around a pixel that bounce light reaches it from, and that occlude it.                                                |
| `ssil_intensity`        | 1.0     | Scales the bounced light, not the occlusion. Above `1 / albedo` an enclosed room could feed on itself; a cap bounds it.     |
| `ssil_sharpness`        | 0.98    | 0 to 1: how little the filter takes across a change of depth.                                                                |
| `ssil_normal_rejection` | 1.0     | 0 to 8: how much the filter rejects neighbours that face another way. 0 ignores normals.                                    |
| `ssil_half_resolution`  | off     | Computes the light at half the size of the picture and upsamples it.                                                         |

The opaque pass adds `albedo * light * intensity * (1 - metallic)` to its
ambient diffuse light. It multiplies the diffuse part of the environment's
ambient light by the openness, the stage's own occlusion. With an ambient
occlusion map in the graph the smaller of the two counts. A metal surface,
which has no diffuse light, is untouched.

The source of the light is the picture as the last frame left it, moved to
where each surface is now. That has consequences a game sees:

- The light from a surface that moves lags by a frame. A fast moving surface
  gives none.
- The first frame after a camera cut or `ctx.gfx.r3d.resetHistory()` has the
  occlusion and no bounce, and the next frame has about half of it.
- When the stage appears, switched on or added to the graph, its light fades
  in over 8 frames.
- The bounce does not grow without bound: the brightness the stage takes from
  the picture is capped at 16, linear.
- Only what is on the screen bounces. A surface behind the camera does not
  light the floor in front of it.

With MSAA the stage reads the resolved scene, so its cost does not change. A
render scale below 1 and FSR2 shrink its images with the scene's. TAA and FSR2
take its light as part of the scene. Its memory is six `rgba16f` images of the
scene's size, 48 bytes a pixel, about 100 MB at 1920 x 1080, less at half
size.

Limits:

- A thin wall can leak. A point behind a surface the camera sees counts as lit
  by what is in front of it within the radius, whatever stands between.
- A silhouette against a far background can halo a little where the filter
  upsamples.
- Blended surfaces neither give nor take the light.

A graph without the stage pays nothing, and a stage that is off runs none of
its passes. Half size runs the trace and the filter on a quarter of the
pixels. The cost does not depend on what is in view.

## SDFGI

SDFGI, global illumination from signed distance fields, lets the meshes marked
`static` bounce diffuse light off one another at any distance and off screen,
and rough surfaces reflect it. A lamp lights the floor it stands on, a red
wall in the sun tints the room, and the light does not pass through a wall.
It replaces the sky's ambient diffuse light where its volumes reach, and the
sky's light still comes in wherever rays leave the room.

Add an `sdfgi` stage to the graph before the opaque pass:

```zig
{{#include ../../../snippets/indirect_light.zon:sdfgi_pass}}
```

```zig
{{#include ../../../snippets/indirect_light.scene:sdfgi}}
```

`ctx.gfx.addToGraph(.sdfgi)` puts the stage into a running graph, switched
off, and `setStage` or the SDFGI checkbox of the Render Graph panel switches
it on:

```zig
{{#include ../../../snippets/indirect_light.zig:switch}}
```

A graph without the stage, a stage that is off and a scene without an
`Environment` keep the sky's ambient light.

SDFGI needs Metal or Vulkan. Under OpenGL the stage never runs: a scene that
asks for it renders with the sky's ambient light and logs one line,
`gfx: SDFGI needs Metal or Vulkan: scenes render without it`.
`stageAvailability(.sdfgi)` returns that reason, `setStage` and `addToGraph`
refuse, and the editor's SDFGI checkbox is greyed with it. Linux builds with
Vulkan by default; `-Dbackend=gl` is the build without SDFGI.

The [ambient occlusion](environment.md#ambient-occlusion) map multiplies the
light of SDFGI as it does the sky's. It gives the contact shading at joints and
under objects that SDFGI is too coarse for.

### Which meshes take part

`Mesh3D.gi_mode` says how a mesh takes part:

```zig
{{#include ../../../snippets/indirect_light.scene:static}}
```

| Mode                | Meaning                                                                                                                  |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `.static` (default) | In the field: the mesh bounces light, occludes it and receives it. Moving, hiding or changing it bakes the cells it touches again. |
| `.dynamic`          | Receives the light but is not in the field. It neither occludes nor bounces, so it is free to move.                     |
| `.disabled`         | Not in the field, and lit as if SDFGI were off.                                                                          |

A skinned mesh and a blended primitive are never in the field. Light comes
from the meshes' base colour and emission, averaged over their textures, one
colour per mesh. Metals bounce nothing. A static mesh that moves every frame
bakes its cells and resets its volumes every frame; make it `.dynamic`.

### Settings

| `Environment` field     | Default | Meaning                                                                                                    |
| ----------------------- | ------- | ---------------------------------------------------------------------------------------------------------- |
| `sdfgi_cascades`        | 4       | Nested volumes around the camera, 1 to 8. Each has cells twice as large as the one before.                |
| `sdfgi_min_cell_size`   | 0.2     | Metres per cell of the finest volume, which is 96 cells across: 19 m at the default.                      |
| `sdfgi_y_scale`         | 0.75    | Height of a volume relative to its width, 0.5 to 1.                                                        |
| `sdfgi_use_occlusion`   | on      | Weighs a probe by whether it sees the point it lights. Off, light leaks through walls.                    |
| `sdfgi_read_sky_light`  | on      | The sky lights the probes where their rays leave the volumes. Off for an interior.                        |
| `sdfgi_bounce_feedback` | 0.5     | 0 to 4: how much of the light that reaches a surface bounces on. 1 is the physical value.                 |
| `sdfgi_energy`          | 1       | Scales the light the probes give.                                                                          |
| `sdfgi_normal_bias`     | 2.5     | Cells a lit point moves along its normal before the probes are read. Under 2 lets light in from behind a wall. |
| `sdfgi_probe_ray_count` | 16      | Rays per probe and frame of the finest volume, 1 to 64, rounded down to a power of two. See the cost below. |
| `sdfgi_warmup_sweeps`   | 48      | Rounds of work a volume runs in its first frame, so the light is settled when it first shows.             |

A probe shows the average of its last 24 frames of rays. Fewer rays are
noisier; they do not make the light follow a change more slowly.

### Warm-up and changes

A volume that starts from nothing runs its warm-up in its first frame and
shows the settled light at once, with no climb from black and no flicker. That
happens on the first frame with SDFGI on, after `resetHistory` or a camera
cut, and when the camera jumps farther than a volume is wide. The first frame
costs more, so a game can switch SDFGI on behind a loading screen. With
`sdfgi_warmup_sweeps = 0` the light builds up over the following frames and
flickers while it does.

A light that changes reaches the picture over the 24 frames of the history,
so a point light that moves is followed with a lag of about half a second. A
static mesh that moves, appears or goes changes the voxels; the light then
fades to the new state in about 20 frames.

### Limits

- Cells are 20 cm in the finest volume, so a wall thinner than a cell is not
  in the field, and the field reaches up to a cell past a surface. Contact
  shadows finer than that come from ambient occlusion.
- Probes are 1.2 m apart in the finest volume. A small bright light close to a
  surface, such as a lamp 0.5 m from a wall, lights a wide soft patch, not a
  sharp one. Make a lamp that has to light its surroundings sharply a real
  light.
- An emissive mesh lights the room in proportion to its area, within the
  noise of the rays. A lamp of one or two cells is seen by few rays, so its
  place against the probes changes its light by up to 1.3 times.
- The probes' light is 4 / pi times the physical value at every bounce, so
  colour builds up where a saturated wall and a pale one face each other.
- The finest volume reaches 9.6 m from the camera. What is farther is lit by
  the next volume, with cells twice the size.

### Cost and memory

SDFGI does the same work in every frame, whether the lights, the sun and the
sky change or not: a moving point light or a turning sun costs what a still
room costs. With the defaults that is 28 rays for each probe position, 16, 4,
4 and 4 in the four volumes, and the lookups every lit pixel makes in the
probes. Only a change of the voxels and a moved volume cost more in their
frame.

At 4 volumes of 96 x 72 x 96 cells SDFGI holds about 238 MB of GPU memory.
`ctx.gfx.r3d.sdfgiMemoryBytes()` returns the figure for the running settings;
`sdfgi_cascades` sets most of it. A graph without the stage pays nothing, and
a stage that is off runs none of its passes.
