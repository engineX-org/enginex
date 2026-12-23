# anim3d

A rigged character on a flat ground, idling, walking, running, jumping and
making a gesture with its upper body, all through an animation graph. It is the
example to read to learn `enginex.anim.graph`. The character is Quaternius'
Universal Animation Library mannequin (CC0, see `assets/LICENSES.md`).

Beside it stands a second character, a MakeHuman figure (CC0) with a rich rig:
163 joints with fingers and a face, up to eight joint influences per vertex and
52 ARKit face targets. Its `Animator` plays `Talk_Loop`, a talk clip that drives
the jaw bone and a dozen targets (jaw, mouth, brows, eyes) together, or
`Idle_Loop` (breath, head turn, finger curls, blinks, a smile). The clips of the
mannequin use another rig and cannot play on it.

```sh
zig build anim3d                      # a window
zig build anim3d -- --demo            # a scripted walk, run, jump and gesture
zig build anim3d -- --demo --shot=/abs/file.png --shot-tick=490
zig build anim3d -- --editor          # the scene editor (Debug builds)
zig build anim3d -- --face-cam        # the camera on the face of the human character
zig build test-anim3d                 # the headless check, no window or GPU
zig build test-anim3d-editor          # the editor loads the scene and saves it back (window and GPU)
zig build test-anim3d-face            # a face target changes the picture around the face only (window and GPU)
```

## Controls

| Action | Keyboard | Gamepad |
|---|---|---|
| Move | WASD or arrows (walks) | Left stick: a half tilt walks, a full tilt runs |
| Run | Shift with the move keys | RT or B |
| Jump | Space | A |
| Gesture (upper body) | F | X or Y |
| Human: talk or idle | T | LB |
| Turn the camera | Q and E, or the mouse after Tab | Right stick |
| Quit | Esc | |

Keyboard and pad go through one action map (`game.zig`). The overlay shows the
state path of the graph, the speed and its target, the device that was used
last with the stick vector, the weight of every clip, and how many gestures the
graph reported.

## The editor

`zig build anim3d -- --editor` opens `scenes/main.scene` in the scene editor:
the ground, the sun, the environment, the character with its `MeshRenderer`,
`Animator`, `AnimGraph` and `Walker`, and the camera that orbits it. Play runs
the game inside the editor with live keyboard input, and Stop brings the scene
back. The world is built from the scene (`Game.create` takes the scene text, so
the editor can build it again after an edit); the controls, the camera follow
and the overlay are game code.

## What the graph does

`anim/character.animgraph` has one parameter for each thing the game tells it:

- `speed` (float) is the character's speed in m/s. It drives a 1D blend space:
  `Idle_Loop` at 0, `Walk_Loop` at 1.0 and `Jog_Fwd_Loop` at 5.4. The two
  locomotion clips share a sync group, so their steps stay in phase.
- `jump` (trigger) starts the jump states with a crossfade: `Jump_Start` (played
  at 2.5 times its speed) runs into `Jump_Loop`, and `Jump_Land` (at 1.5 times)
  plays when `grounded` (bool) is true again, then the state goes back to the
  ground after 80 % of the clip.
- `upper` (float) is the weight of a second layer that plays `Interact` on the
  joints below `spine_01` only, so the legs and hips keep their locomotion. The
  pack has no wave clip: `Interact` is an arm reaching forward. Its `gesture`
  event is counted in the overlay.

The speeds come from the clips. In the pack's root motion file `Walk_Loop` moves
the character 1.3 m in 1.33 s (0.975 m/s) and `Jog_Fwd_Loop` 5 m in 0.93 s
(5.36 m/s); the game walks at 1.0 and runs at 5.4 m/s, so the feet stay under
the body within 3 %. A tilt in between mixes the two clips, and a clip that
covers a different distance than the speed would slide, so a tilt between the
walk and the run slides a little.

The character is moved by hand (`walkerSystem` in `game.zig`), not by physics.
The system runs before the renderer's animation system, so the graph sees the
parameters of the same tick.

## The check

`check.zig` runs the game headless, presses keys through `input.onEvent` and
sets the pad with `gamepad.injectForTest`, and asserts the states and weights on
given ticks: a half stick tilt gives the walk clip a weight of 1, a full tilt
the run clip, a tilt in between a mix that adds up to 1, the jump trigger is
consumed and the states go from start to air, land and the ground, the gesture
layer reaches full weight and reports one event. The same script runs with 0 and
with all workers and the state hashes of the graph must be equal. A second case
checks that the scene has the character and the camera and is in the form the
editor saves.

`check.zig` also loads the human character and asserts its 163 joints, the 8
influences of its skin, the 52 targets on every mesh that has any (the clothes
have none), finite palettes for both clips, and that the bounds of the model hold
every posed vertex.

`zig build test-anim3d-face` (`face_check.zig`, a window and a GPU, run with the
blend on the GPU and with `--morph=cpu`) poses the human at the start of
`Idle_Loop`, takes a shot with every target off, shots with `jawOpen`,
`browInnerUp` and `mouthFunnel` at weight 1, and a second shot with all off. The
two shots with everything off must be identical. Each shot with a target on must
differ from the first in at least 40 pixels (at 1080 lines; fewer on a smaller picture) inside the screen box of the vertices
that target moves, and in at most 16 pixels outside it (the shadow of the moved
face on the collar). `--face-mutation=ignore` leaves the weights at 0 and must
fail it. Build with `-Dbackend=gl` to run it on OpenGL, where the targets blend on
the CPU.

`zig build test-anim3d-editor` opens the editor on the scene with
`ENGINEX_EDITOR_CHECK=1` (`src/editor/check.zig`): the scene loads, the Scene
view draws the character, an edit saves, undoes and saves again to the same
bytes. It then drives the Animation Graph panel on the character: the preview
reads the saved state without changing the scene, a parameter and the time
change it, a reset clears it, swapping the asset for `anim/idle_only.animgraph`
(one parameter) shows that graph, and Play, Pause and Stop switch the panel
between the live graph and the preview.

`zig build anim3d -- --scene-fmt=examples/anim3d/scenes/main.scene` rewrites the
scene as the editor would save it.

The character is two files: `assets/character.glb` is the mesh and the skeleton, with no clips, and
`assets/character_clips.glb` is the library of its ten clips. The scene names the library in
`Animator.libraries`, and the graph binds its clip nodes to the library by name (see "Clips from other
files" in the engine README). Another mesh with the same joint names could take the same file. The
human is `assets/human.glb`, which `tools/make_human/` builds. The font is the one of hero3d, a copy in
`assets/fonts`.
