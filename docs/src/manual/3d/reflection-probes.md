# Reflection probes

A reflection probe captures the scene around the centre of its box. The
surfaces inside the box reflect that capture instead of the sky, so a glossy
floor in a room shows the room. A probe can also give the surfaces in its box
their ambient light.

A probe is an entity with a `ReflectionProbe3D` component and a `Transform3D`:

```zig
{{#include ../../../snippets/reflection_probes.scene:spawn}}
```

The box is the entity's `Transform3D` times `extents`, which are half the size
of the box along its local axes, in metres. The capture is taken at the
centre of the box.

| `ReflectionProbe3D` field | Default | Meaning |
| --- | --- | --- |
| `enabled` | true | Turns the probe off when false. |
| `extents` | 5, 3, 5 | Half the size of the box, in metres, before the entity's scale. |
| `capture` | `.once` | When the probe captures. See below. |
| `box_projection` | false | Turns the reflection vector to the point where it leaves the box, seen from the centre. A room's reflection then lines up with its walls. Off, the capture counts as infinitely far, like the sky. |
| `blend_distance` | 1 m | Metres inside the faces of the box over which the probe's share rises from 0 to all. 0 is a hard edge. |
| `interior` | false | The capture draws no sky and leaves out the environment's ambient light and reflections. Use it for a room that the sky does not reach. |
| `ambient` | `.environment` | The ambient light of the surfaces in the box: `.environment` keeps the environment's, `.color` uses `ambient_color`, `.captured` uses the diffuse light of the capture. |
| `ambient_color` | dark grey | An sRGB colour for `.color`. An interior capture also lights the scene with it. |
| `ambient_energy` | 1 | Multiplies the ambient light of `.color` and `.captured`. |
| `intensity` | 1 | Multiplies the reflection. |
| `resolution` | 128 | Pixels along a side of each of the six faces of a capture, 32 to 1024. |
| `max_distance` | 100 m | Metres from the centre that the capture sees. |
| `cull_mask` | all 20 bits | The capture draws a mesh when the two share a bit of this mask and the `layers` of `Mesh3D`. |

## When a probe captures

- `.once` captures when the probe appears, and again when the probe or its
  transform changes.
- `.on_request` captures when the probe appears, and in the frame after each
  call of `requestCapture`. Moving it does not capture.
- `.every_frame` captures every frame.

The method `requestCapture` of the component asks for a capture in the next
frame, in every mode.

In the editor, the Inspector shows a "Capture" button under a probe whose
`capture` is `.once` or `.on_request`. The Scene view draws the box, and a
second box `blend_distance` inside it where the probe's share is whole.

A frame captures at most `probe.max_captures_per_frame` probes, 4. Probes
without a capture go first, and the others wait for a later frame. A probe
lights nothing until its first capture.

A capture draws the six faces of a cube with the opaque pass of the graph: its
material, the lights, the decals and the sky. It does not draw transparent
meshes or the reflections of other probes.

A capture draws its own shadow maps, whatever the camera sees. The sun's shadow
covers the sphere around the probe's box, and outside it the sun casts no
shadow in the capture. The shadowed spot and point lights
that reach the box get shadow maps too, the nearest first, as many as the
graph's shadow targets hold: 4 of each. The capture draws them into the graph's
shadow targets, and the renderer draws the camera's shadow maps there again
before the camera's opaque pass. The faces become one
layer of a texture array that every probe shares, blurred for each roughness
as the environment's sky is, with the diffuse light as nine spherical
harmonics coefficients.

## How surfaces blend probes

A surface inside a box takes a share of that probe's reflection. The share is
0 at the faces of the box and rises to 1 at `blend_distance` inside them. The
probes that hold a point go smallest box first. Each takes its share, but at
most what the probes before it left, and the environment gets the rest. So:

- A probe fades into the sky over its `blend_distance`.
- Two boxes that overlap by `blend_distance` blend into each other with no
  seam.
- A small box inside a large one wins inside it.

Probes are binned into the light clusters with the lights and the decals. A
cluster holds every probe of the frame. A frame uses the 16 probes nearest to
the camera (`probe.max_probes`). The others are left out, and the first time
this happens the renderer logs one `render3d:` warning.

## Limits

- Probes light meshes only in a graph with a `sky` stage and an enabled
  `Environment`, like the environment's reflections.
- The `ssr` stage falls back to the probes where a ray misses.
- The prefiltered map of a probe is 512 by 256 pixels whatever its
  `resolution`.
- The texture array has a layer for each of the 16 probes and one for the
  spherical harmonics. It takes about 24 MB of video memory, made with the
  first capture.
- Reflection probes exist only in 3D projects.
