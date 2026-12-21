# anim3d

A rigged character on a flat ground, walking, running, jumping and waving
through an animation graph. It is
the example to read to learn `enginex.anim.graph`.

```sh
zig build anim3d                      # a window
zig build anim3d -- --demo            # a scripted walk, run, jump and wave
zig build anim3d -- --demo --shot=/abs/file.png --shot-tick=212
zig build test-anim3d                 # the headless check, no window or GPU
```

## Controls

| Action | Keyboard | Gamepad |
|---|---|---|
| Move | WASD or arrows (walks) | Left stick: a half tilt walks, a full tilt runs |
| Run | Shift with the move keys | RT or B |
| Jump | Space | A |
| Wave (upper body) | F | X or Y |
| Turn the camera | Q and E, or the mouse after Tab | Right stick |
| Quit | Esc | |

Keyboard and pad go through one action map (`game.zig`). The overlay shows the
state path of the graph, the
speed and its target, the device that was used last with the stick vector, the
weight of every clip, and how
many waves the graph reported.

## What the graph does

`anim/hero.animgraph` has one parameter for each thing the game tells it:

- `speed` (float) is the character's speed. It drives a 1D blend space:
  Idle-loop at 0, the run cycle at 0.6 speed
  at 1.6 (the walk), the run cycle at 3.2. The two run clips share a sync group,
  so their steps stay in phase.
- `jump` (trigger) starts the jump state with a crossfade. The state goes back
  to the ground after 85 % of the clip.
- `upper` (float) is the weight of a second layer that plays Attack1 on the
  joints below `Spine` only. The model
  has no wave clip, so the swing is the upper-body gesture; its `swing` event is
  counted in the overlay.

The character is moved by hand (`walkerSystem` in `game.zig`), not by physics.
The system runs before the
renderer's animation system, so the graph sees the parameters of the same tick.

## The check

`check.zig` runs the game headless, presses keys through `input.onEvent` and
sets the pad with
`gamepad.injectForTest`, and asserts the states and weights on given ticks: a
half stick tilt gives the walk clip
a weight of 1, a full tilt the run clip, a tilt in between a mix that adds up to
1, the jump trigger is consumed
and the state goes back to the ground, the wave layer reaches full weight and
reports one event. The same script
runs with 0 and with all workers and the state hashes of the graph must be
equal.

The model and the font are the ones of hero3d (`examples/hero3d/assets`, CC0).
