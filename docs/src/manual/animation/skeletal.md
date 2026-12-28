# Skeletal animation

`render3d.Animator3D` plays the clips of a skinned glTF model. The entity also
has a `Transform3D` and a `Mesh3D` with the model:

```zig
{{#include ../../../snippets/skeletal.zig:spawn}}
```

`clip` is the clip that plays when the entity first appears. Empty plays
nothing, and the model stays in its rest pose.

## Playing clips

```zig
{{#include ../../../snippets/skeletal.zig:play}}
```

- `play(name, fade)` crossfades to `name` over `fade` seconds. It loops when
  the name ends in "loop", in any case.
- `playLoop` always loops, and `playOnce` plays the clip once and holds its
  last pose.
- Playing the clip that is already playing does nothing.
- The request takes effect on the next update, when the model is known.
- `finished()` is true when a one-shot clip has reached its end.
- `currentName(model)` is the name of the clip that plays.
- `speed` scales the clip's time and `paused` stops it.

## Root motion

`root_motion` is `.off` by default. The horizontal translation of the root
joint is then held at its value at the start of the clip, so a run cycle stays
in place. `.extract` leaves the pose as the clip has it and puts the root's
horizontal movement of the last update in `root_delta`, in model space.
`.apply` also moves the entity's `Transform3D` by it.

## Determinism

A pose, a palette, a root motion delta and a joint's matrix are the same on one
machine with one binary. They are not bit-identical across CPUs, because the
sampler uses optimized float mode. Poses are presentation and stay out of a
state hash. A lockstep game that runs on different CPUs should not drive
gameplay from root motion or from a joint's position. See
[Determinism](../determinism.md).

## Clips

At load the engine bakes each glTF clip into a uniformly sampled clip. The bake
picks the lowest of 24, 30, 48, 60, 90, 120 and 240 samples per second at which
the clip stays within 1e-4 of its keys, with every step key on a sample.
`Clip.report` says what the bake kept. Cubic spline channels keep their
tangents.

A model may have more than one root joint, and nodes that are not joints
between its joints. A channel that animates a node that is not a joint is
dropped.

## Palettes

An update writes the entity's palette, one 3x4 matrix per joint, into the
frame's palette buffer. `FramePalettes` holds it:

```zig
{{#include ../../../snippets/skeletal.zig:palette}}
```

`current(animator)` is the palette of the last update. `previous(animator)` is
the palette of the last drawn frame, which the velocity pass reads for temporal
antialiasing however many ticks ran between two frames.

## Limits

- A file has one skin.
- A skin has at most 256 joints, since a vertex names its joints with one
  byte.
- A skinned file has at most 1024 nodes.
- A vertex has up to 8 joint influences, from `JOINTS_0`/`WEIGHTS_0` and
  `JOINTS_1`/`WEIGHTS_1`. The loader rescales the weights to sum to 255. A file
  with more sets keeps the 8 largest weights of each vertex and prints one
  message for the file.

A model over a limit fails to load with an error that names the file.

A mesh with 4 influences keeps its 8-byte skin stream, and a mesh with 8 has a
second one. The choice is per mesh, so a scene of 4-influence models pays
nothing for it.

## Cost

The renderer skins each mesh once a frame, into a skin cache that every pass
draws from. The cache holds 40 bytes for each skinned vertex a frame draws, in
each view, or 52 bytes when the render graph has a `velocity` stage. The hero
model has 17,884 vertices, so 200 heroes in 200 poses take 143 MB, or 186 MB
with the velocity stage. Entities with the same mesh and the same palette share
one skinned output. `ctx.gfx.r3d.last_stats.skin_vertices` counts the vertices
of the last frame.

A skinned mesh draws with the `.static_mesh` material layout, so a custom
[material](../materials-and-shaders.md) needs no skinned variant and sees all
8 influences.

[Animation level of detail](lod.md) cuts the cost of poses for a crowd.
