# Animation level of detail

A crowd costs the pose, not the logic. Every animated entity steps its logic
every tick: clip times, graph parameters, state machines, events, root motion
and the state hash of `AnimGraph`. Only the pose, which is the sampling, the
blending and the palette, is cut, by four switches in the world's
`render3d.anim_lod.Settings`:

```zig
{{#include ../../../snippets/animation-lod.zig:settings}}
```

- `.{ .budget = 400 }` keeps the defaults and caps a tick at 400 evaluations.
- `anim_lod.off` turns every switch off, and every animator is evaluated in
  full every tick.
- `lod_pin` keeps an animator at full rate, never deferred or skipped.
- `lod_bias = 2` keeps an animator's full rate twice as long as the others'.

Update rate, shared poses and skipping hidden entities are on by default. The
budget is off. A state hash is the same with any setting, because the logic
does not depend on the pose.

| Setting                                       | Default          | Meaning                                                                                                       |
| --------------------------------------------- | ---------------- | ------------------------------------------------------------------------------------------------------------- |
| `rate_lod`                                    | true             | Evaluate small entities every 2nd, 4th or 8th tick.                                                           |
| `half_below`, `quarter_below`, `eighth_below` | 0.30, 0.12, 0.05 | Size on the screen, as a share of the screen height, below which the rate is 2, 4 or 8.                        |
| `hysteresis`                                  | 0.15             | A rate changes only once the size is this far past its threshold.                                              |
| `bias`                                        | 1                | Multiplies every size. `Animator3D.lod_bias` multiplies one.                                                   |
| `interpolate`                                 | true             | Between evaluations the palette moves on from the old pose to the new one. False holds the new pose.            |
| `base_rate`                                   | 4                | From this rate on, a graph evaluation leaves out its layers and IK is skipped.                                 |
| `catch_up`                                    | 3                | After a switch to a finer rate, the shown pose closes its gap over at least gap / `catch_up` ticks.            |
| `budget`                                      | 0                | Most evaluations in a tick, 0 for no limit.                                                                    |
| `max_defer`                                   | 16               | Ticks after which an entity is evaluated whatever the budget.                                                  |
| `share_poses`                                 | true             | Entities in the same state of the same model make one evaluation.                                              |
| `skip_hidden`                                 | true             | Entities that no draw list of the last frame held are not evaluated.                                           |

The settings are a resource of the world, so an editor's world and a game's
can differ. `lod_bias` and `lod_pin` are saved with the scene and show in the
Inspector with the rest of the `Animator3D`. Nothing else of the feature is
saved. Turning every switch off at run time frees the pose cache and evaluates
in full from the next tick.

## Update rate

An entity's size is its bounding sphere's diameter over the view's height at
its distance, from the camera that `CameraBrain3D` has. Without a camera,
every entity runs at full rate. The first evaluation of an entity falls on a
tick that depends on its index, so a crowd that spawned together does not
evaluate on the same tick.

With `interpolate`, an entity keeps the palette before its last evaluation and
the palette of it, `2 * joints * 48` bytes, or 21 MB for 5000 heroes. It shows
a blend of the two, so it moves every tick, a few ticks behind its state: up to
7 at rate 8. The blend shortens a bone that swings far in one interval by a few
percent, 3.4 % at the middle of a 60 degree swing, which is hidden at the sizes
that get rate 8. A held pose costs the same cache and pops by a whole interval.

## Budget

The rank of a due entity is its size times the ticks since its last
evaluation, with ties broken by entity index. The entities over the budget keep
their pose and blend toward their last one. An entity that has waited
`max_defer` ticks, a pinned one and a new one are evaluated beyond the budget,
so the budget is a target and the wait is the bound. The decisions use the tick
history, the entity index and the positions of the camera and the entity,
never wall time, thread order or the worker count.

## Shared poses

An evaluation depends on the model, the detail and the state: for a graph, its
parameters, machines and clip phases; for a plain `Animator3D`, its clips, their
times, the crossfade and the root lock, and the steps of its [IK](ik.md) rig.
Entities whose values match bit for bit make one evaluation, and the others
copy its rows, so each palette equals what the entity would have made alone. A
graph with a pose source never shares. Sharing pays when many entities stand in
the same state at the same phase, as a crowd that starts together does.

## Hidden entities

The renderer marks an entity when one of its draw lists holds it: the camera's
after occlusion, a sun cascade, or a spot or point shadow face. A skinned mesh
that the frustum, the draw distance or occlusion keeps out, and that casts into
no shadow map in view, is not evaluated. Its logic ticks as always.

A mesh that the next frame draws gets its pose first, and its motion vectors
start fresh. All the views the editor builds in one frame count as one frame,
so an entity that only a second view shows is not skipped. An entity spawned
after the first frame is not evaluated until a frame holds it.

For culling, a skinned model's box is the box around its vertices in every
pose its clips make, sampled at load, plus 10 % on each side. A pose source can
leave any box.

## Mesh levels of detail

A skinned model takes the generated mesh levels like a static one. See
[3D performance](../3d/performance.md).

## Stats and cost

`render3d.anim_lod.State.of(world).stats` has the counts of the last tick:
`animated`, `evaluated`, `shared`, `deferred`, `forced`, `hidden`, `base_only`
and `caught_up`.

The work of each entity runs in parallel on the world's workers, and the result
does not depend on the worker count. For 5000 heroes on an Apple M4 Pro, the
median tick takes 2.56 ms with every switch off and 1.10 ms with the defaults,
on one thread. With 8 workers they take 0.36 ms and 0.28 ms.
