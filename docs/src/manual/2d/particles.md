# 2D particles

`enginex.particles2d` is the `GpuParticles2D` component and its canvas draw. It
runs the simulation of the [3D particles](../3d/particles-and-trails.md) in the
x y plane and draws textured quads into a canvas, alpha blended or added. A 2D
build has no 3D code in it.

```zig
{{#include ../../../snippets/particles_2d.zig:install}}
```

`particles2d.install` adds the `.update` system that ticks the emitters and the
render hook that draws them. Calling it again does nothing. `GpuParticles2D` is
a
built-in scene component, so scene files and the inspector have it. The entity
needs a `Transform2D`. Units are the canvas's: velocities are units per second,
and the default gravity is 98 down, since y grows downwards.

```zig
{{#include ../../../snippets/particles_2d.zig:burst}}
```

## Differences from the 3D emitter

- A shape is flat. `point` is a point, `sphere` a disc, `sphere_surface` a
  circle, `box` a rectangle of `emission_extents.x` and `.y`, and `ring` an
  annulus.
- `spread_deg` is a fan of angles around `direction`. 180 is a full circle.
- Tangential acceleration turns around the z axis, and nothing moves in z.
- There is no collision.

The `process` fields are the 3D ones, and only their x and y parts count.

## Fields

| Field                                                                                                                                                  | Default          | Meaning                                                                                                                  |
| ------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `emitting`, `amount`, `lifetime`, `one_shot`, `preprocess`, `speed_scale`, `explosiveness`, `randomness`, `lifetime_randomness`, `local_coords`, `seed`, `visible` | as in 3D         | `amount` is 8, at most 4194304.                                                                                         |
| `despawn_when_done`                                                                                                                                    | false            | With `one_shot`, the entity is removed once the last particle of the burst is dead.                                     |
| `process`                                                                                                                                              | gravity (0, 98)  | The process material.                                                                                                    |
| `blend`                                                                                                                                                | `alpha`          | `additive` for fire, sparks and glow.                                                                                    |
| `size`                                                                                                                                                 | 8 x 8            | Quad size in canvas units before `process.scale_*`.                                                                      |
| `edge_softness`, `square`                                                                                                                              | 0.5, false       | The untextured particle is a soft disc, or a square.                                                                     |
| `texture`, `h_frames`, `v_frames`, `anim_speed`, `anim_offset`                                                                                        | none, 1, 1, 1, 0 | A sheet that a particle plays over its life, `anim_speed` times. `anim_offset` 1 starts each particle on its own frame. |
| `align_to_velocity`                                                                                                                                    | false            | The quad's x axis follows the velocity, for sparks and rain.                                                             |
| `energy`, `modulate`                                                                                                                                   | 1, white         | Multiply the colour. `energy` above 1 shows in glow.                                                                     |
| `z`                                                                                                                                                    | 0                | Place in the canvas's draw order, like a sprite.                                                                         |
| `layer`                                                                                                                                                | `"world"`        | The canvas layer that draws the particles.                                                                               |
| `lit`, `light_layers`                                                                                                                                  | false, 0         | See below.                                                                                                               |

## Lights

Particles are not lit by default. With `lit` set on the emitter and on the
canvas, an alpha blended particle takes the diffuse light of the
[soft lights](lights.md), like a sprite without a normal map. Additive particles
are never lit. Unlit particles in a lit graph show `albedo * ambient`, as unlit
sprites do.

## Culling

Each frame an emitter hands the canvas the rectangle its particles can be in.
It covers the shape, the starting speed, every acceleration, and where the
emitter stood during the last lifetime. The bound is not tight. The canvas keeps
the draw for the outputs whose view sees it and leaves it out of the others, as
[2D culling](culling.md) describes. `ctx.gfx.cull_stats` counts it.
`particles2d.Emitters.of(world).drawn` counts the emitters of that world the
last frame drew. An emitter that is left out still simulates, so panning to it
shows the right particles.

## Timing

A tick only records the emitter's clock and place. Before the passes of the next
frame the renderer replays those steps, since compute passes cannot run inside
a canvas pass. A run depends on the ticks and not on the frame rate. A frame
between two ticks draws the particles moved back along their velocity. The same
scene and seed give the same particles in every run, and under `--lockstep` the
same bytes. `particles2d.replay` computes the same particles on the CPU, for
tests.

## Cost and examples

On an Apple M-series Mac at 1280 x 720, 100,000 alpha blended particles take
about 2.4 ms of GPU time a frame, and additive ones about 3 ms. Courier's
bursts, motes and menu embers are `GpuParticles2D` entities.
`zig build particles2d -- --scene=burst|sheet|blend|cull|fountain|lit|demo`
shows the example's scenes. `demo` has fire, smoke, sparks, a portal ring and
confetti from a sheet.
