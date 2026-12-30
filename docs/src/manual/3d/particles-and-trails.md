# GPU particles and trails

GPU particles are emitters that the GPU simulates and draws. Trails are
ribbons that follow a path and fade along it. A game uses a `GpuParticles3D`
component for an emitter and a `Trail3D` component for a moving entity.

## GPU particles

The particles stage draws every emitter after the meshes. It draws the
particles as camera facing quads, alpha blended or added, and tests them
against the depth of the scene. A graph without the stage draws no particles.

```zig
{{#include ../../../snippets/post.zon:particles}}
```

A game switches the stage on with `setStage`, or adds it to a graph that lacks
it:

```zig
{{#include ../../../snippets/particles-and-trails.zig:enable}}
```

An emitter is an entity with a `GpuParticles3D` component:

```zig
{{#include ../../../snippets/particles.scene:emitter}}
```

| Field | Default | Meaning |
| --- | --- | --- |
| `emitting` | true | Starts the emitter when it changes from false to true. |
| `amount` | 8 | Particles alive at once, at most 4194304. |
| `lifetime` | 1 s | Seconds a particle lives. |
| `one_shot` | false | Emits one cycle, then stops. |
| `preprocess` | 0 | Seconds simulated before the first frame, at most 10. |
| `speed_scale` | 1 | The speed of the emitter's clock. 0 pauses it. |
| `explosiveness` | 0 | 1 makes every particle start at once. |
| `randomness`, `lifetime_randomness` | 0 | Scatter of the birth times, and of the lifetimes. |
| `local_coords` | false | The particles move with the emitter. |
| `seed` | 0 | Mixed with the entity's index. |
| `visible` | true | False hides the particles. They are still simulated. |
| `blend` | `.alpha` | `.additive` for fire and sparks. |
| `billboard` | `.camera` | `.y_axis`, which keeps the quad upright, or `.stretched`, which stretches it along its velocity by `stretch` per metre per second. |
| `stretch` | 0.1 | How far a `.stretched` particle stretches. |
| `size` | 0.25, 0.25 m | The width and height of a particle. |
| `edge_softness` | 0.5 | The fade of the rim of a round particle. |
| `softness` | 0.25 m | A particle fades out over this distance before the surface it cuts into. 0 turns it off. |
| `square` | false | Draws a square in place of the dot. |
| `texture`, `h_frames`, `v_frames`, `anim_speed`, `anim_offset` | none, 1, 1, 1, 0 | A PNG drawn in place of the dot. A sheet of frames is played over the life of a particle. |
| `energy` | 1 | Multiplies the colour. Above 1, the particle is brighter than white. |
| `process` | | The movement of the particles, in the fields below. |

The `process` field sets how particles move:

- `emission_shape`: `.point`, `.sphere`, `.sphere_surface`, `.box` or `.ring`.
- `direction` and `spread_deg`: the axis of the cone of starting velocities,
  and its half angle. The defaults are `1, 0, 0` and 45 degrees.
- `initial_velocity_min` and `initial_velocity_max`, in metres per second.
- `gravity`: the default is `0, -9.8, 0`.
- `linear_accel`, `radial_accel`, `tangential_accel` and `damping`: each has a
  minimum and a maximum.
- `turbulence_strength`: a force from smooth noise. 0 is off.
- `collision_mode`: `.disabled`, `.rigid` or `.hide_on_contact`. A particle
  collides with the `ParticleCollider` components of the world. The first
  eight count. A collider is a plane, a sphere or a box.
- `scale_min`, `scale_max`, `scale_curve` and `color_ramp`: the size and colour
  over a life. The curves have four values, at 0, 1/3, 2/3 and 1 of the life.

- A tick of the game records the emitter's clock, and the next frame
  simulates those steps on the GPU. The result depends on the ticks and not on
  the frame rate.
- Each particle uses 48 bytes of device memory, plus a copy for the swap.
- Particles are not lit, and fog does not reach them.
- Soft edges need a depth to read: the scene depth that an earlier pass
  resolved with `depth_resolve`, or another single sample depth.
  `addToGraph(.particles)` reads the scene depth and gives the opaque pass a
  `depth_resolve`. A graph without either gives hard lines where particles
  meet a surface.
- Particles draw into the velocity target. Under TAA, a moving particle
  follows its own motion.
- Not supported: sub-emitters, particles drawn as meshes, emission from the
  points of a mesh, attractors and depth sorting.

## Trails

A trail is a ribbon that follows a path and fades along it. There are two
ways to make one.

- A `Trail3D` component on a moving entity, such as a sword tip or a
  projectile. The entity's position is recorded at every tick.
- `trail_enabled` on a `GpuParticles3D`. Each particle leaves a ribbon.

Both are drawn by the particles stage. When a `Trail3D` exists and the stage
is missing or off for three frames, the engine logs one `gfx: warning:` line.

```zig
{{#include ../../../snippets/particles.scene:trail}}
```

| Field of `Trail3D` | Default | Meaning |
| --- | --- | --- |
| `emitting` | true | False stops recording, and the path that is there fades out. A new start does not join the old path. |
| `lifetime` | 0.5 s | Seconds of path shown, at most 60. |
| `offset` | 0, 0, 0 | The point of the entity that leaves the trail, in the entity's space. |
| `visible` | true | False hides the ribbon. The recording goes on. |
| `smooth` | 3 | Pieces drawn between two recorded points, from 1 to 8. 1 gives straight lines. |
| `break_distance` | 0 | A jump longer than this, in metres, starts a new path. 0 joins every point. |
| `look` | see below | The width, colour and texture of the ribbon. |

| Field of `Look` | Default | Meaning |
| --- | --- | --- |
| `width` | 0.2 m | The width at the head, times `width_curve`. |
| `width_curve` | 1, 0.7, 0.35, 0 | The width over the length, from head to tail. |
| `color_ramp` | white, alpha 1, 0.7, 0.35, 0 | The colour over the length, in four steps. |
| `energy` | 1 | Multiplies the colour. Above 1, the trail shows in the glow. |
| `blend` | `.alpha` | `.additive` adds the trail to the picture. |
| `texture` | none | A PNG. Its alpha shapes the ribbon. |
| `texture_repeat` | 1 | Repeats of the texture along the length. |
| `edge_softness` | 0.5 | Sharpness of the sides of a plain ribbon. |
| `softness` | 0.25 m | How far the ribbon fades before the surface it cuts into. |

- A frame draws the head where the entity is between the last two ticks. A
  frame rate below the tick rate does not thin the path.
- A younger trail stretches over the length it has, so it starts as a point.
- A particle trail keeps `trail_points` positions for each particle, from 2 to
  64. The default is 16. The trail is `trail_lifetime` seconds long, 0.3 s by
  default. The positions take at most 64 MiB for each emitter.

Not supported: trails that follow a skeleton, and sorting trails against each
other.
