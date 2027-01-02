# A 3D character

This tutorial turns the game that `enginex init --3d` writes into a small
chase. A hooded hero runs and jumps around a few blocks under an orbit camera.
Two wolves find their way round a wall to the hero over a navigation mesh, and
steer so they do not run into each other. Each step adds one thing and ends
with a run.

![The finished game: two wolves have reached the hero, one on each
side](3d-character/wolves-arrive.jpg)

The finished game is in the engine repository, in
`docs/tutorials/3d-character`. `zig build tutorial-3d-character` runs it from
the root of a clone.

## Start from the template

[Your first 3D game](../start/first-3d-game.md) installs the `enginex` tool.
Write the game next to your clone of the engine:

```sh
enginex init --3d --engine-path ~/src/enginex chase
cd chase
```

`--engine-path` makes the game depend on that clone. Without it, `init` pins
the release archive of its own version. The game reads its render graph from
`src/chase.zon`, named after the folder.

The hero and the wolves are the models of `examples/hero3d` in the engine
repository. They are CC0, as `assets/3d/LICENSES.md` there says. Copy them
into the game:

```sh
cp ~/src/enginex/assets/3d/hero.glb ~/src/enginex/assets/3d/wolf.glb assets/
```

## Step 1: a Jolt character with an animation graph

The cube becomes a hero with a Jolt character body, and an animation graph
blends its idle, run and jump clips.
[3D physics](../manual/physics-3d.md) explains bodies and characters, and
[Animation graph](../manual/animation/graph.md) explains graphs.

In `src/main.zig`, delete `Mover`, `Move`, `push` and the test. Add the
collision layers and the function that installs the physics world:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:layers}}
```

The wolves of step 3 use the `enemy` layer. Then add the player and the
functions that move it:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:player}}
```

- Jolt gives a character body no gravity, so `fall` adds it while the body is
  in the air. It works on every character, the wolves too.
- `run` sets the velocity of the player. The physics step slides the body
  along what it touches and writes the slid velocity back.
- `faceMovement` turns each character toward the way it moves. The models
  look along +z, and `atan2(x, z)` is the angle about the y axis from +z.

The graph is a file, `src/anim/character.animgraph`:

```zig
{{#include ../../tutorials/3d-character/src/anim/character.animgraph}}
```

A blend space on `speed` mixes `Idle-loop` and `Run-loop`, the clips of
`hero.glb`. A state machine goes to the `jump` state when the `jump` trigger
fires, and back to the ground after 85 percent of the clip. The code loads the
graph once and finds its parameters by name, then sets them by handle each
tick:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:animation}}
```

Replace `Game` with this one:

```zig
{{#include ../../tutorials/3d-character/step1.zig:game}}
```

`components` lists `physics3d.Layers(Layer).Collider3D`, the collider type of
these layers, so the scene file can name it as `Collider3D`. `install` may
return an error: a graph that does not load ends the run with exit code 1.

In `src/scenes/main.scene`, give the ground a body. A box collider gives half
its size, and colliders do not follow `Transform3D.scale`:

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:ground}}
```

Replace the cube with the hero. `Animator3D` holds the pose that the graph
writes, and the capsule stands on the feet of the model:

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:player}}
```

Add three blocks at the end of `.entities`: a wall, a block and a low step that
the hero can walk up, since it is lower than `step_height`:

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:blocks}}
```

Run the game with `zig build run`. The hero stands idle, runs with the arrow
keys or WASD and jumps with Space.

![Step 1: the hero stands on the tiled ground in front of the wall, the block
and the step](3d-character/step1.jpg)

## Step 2: an orbit camera

The camera of the template stays where it is. A `CameraSwingArm3D` holds the
camera on an arm behind the hero instead, and the controls turn with it.
[3D cameras](../manual/3d/cameras.md) explains the rigs.

Add the functions that turn the camera and turn the controls with it:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:camera}}
```

`look` takes radians: `ctx.input.look(dt)` gives the mouse while the pointer
is captured and the right stick of a gamepad. `fromCamera` turns the stick by
the yaw of the camera, so forward always runs away from the camera.

Replace `Game` with this one:

```zig
{{#include ../../tutorials/3d-character/step2.zig:game}}
```

`physics3d.installCameraCollision` keeps the camera out of the blocks. Tab
captures the mouse with `ctx.run.lockMouse`, and Q and E turn the camera from
the keyboard.

In the editor, `zig build run -- --editor`:

1. Select `camera` in the Hierarchy.
2. In the Inspector, click Add component and pick `CameraSwingArm3D`.
3. Pick `player` as its `target`. Set `target_offset` to 0, 0.9, 0,
   `pitch_deg` to 20, `length` to 5 and `collision_radius` to 0.2.
4. Press Ctrl+S to save the scene.

The camera entity in the scene file is then:

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:camera}}
```

The arm places the camera itself, so the `Transform3D` of the camera is only
where it starts. Run the game: the camera follows the hero from behind, and W
runs away from it whichever way you turn it.

![Step 2: the camera looks over the hero toward the
wall](3d-character/step2.jpg)

## Step 3: wolves that find the hero

Two wolves chase the hero. A navigation mesh gives them a path round the
wall, and steering keeps them apart. [Navigation](../manual/navigation.md) and
[Steering](../manual/steering.md) explain both.

`wolf.glb` has no `Jump` clip, and a graph on a model that lacks one of its
clips reports an error. The wolves get a graph of their own,
`src/anim/wolf.animgraph`:

```zig
{{#include ../../tutorials/3d-character/src/anim/wolf.animgraph}}
```

Add the function that installs navigation and steering, and the one that
animates the wolves:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:wolves}}
```

- `nav3d.bakeFrom` tells navigation which collider type a bake reads, so the
  editor can bake the level.
- The steering system takes the velocity that navigation wants for each
  agent, makes the agents give way to each other, and writes x and z of
  `Body3D.velocity`. `fall` still pulls the wolves down.
- `animateWolves` finds the wolves by their `NavAgent3D`.

`Game` calls the two functions. This is the finished `Game`:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:game}}
```

Add the navigation mesh and the wolves to the end of the scene. Each wolf's
`NavAgent3D` has the hero as its `goal`, so the wolves start to chase on the
first tick with no game code:

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:navmesh}}
```

```zig
{{#include ../../tutorials/3d-character/src/scenes/main.scene:wolves}}
```

The mesh is baked from the static colliders of the scene. In the editor,
select `navigation` in the Hierarchy and click Bake navigation under its
`NavMesh3D` in the Inspector. The editor writes `assets/chase.navmesh` and its
stamp, `assets/chase.navmesh.stamp`. Commit both. Bake again whenever a static
collider or the bake settings change: the Inspector shows "stale" in red
until you do.

Run the game. The wolves run round the ends of the wall toward the hero and
stop about a metre away, one on each side.

![Step 3: the wolves come round the ends of the
wall](3d-character/wolves-round.jpg)

## Test it

The game's tests run the world with no window, through `e.app.Harness`, and
call the game's own functions the way `tick` does. This one checks the wolves:

```zig
{{#include ../../tutorials/3d-character/src/main.zig:wolves_test}}
```

Another test checks that the committed mesh is a fresh bake of the scene: the
stamp beside it matches `nav3d.sourceHash`. Run the tests, and a run of 600
ticks without a window:

```sh
zig build test
zig build run -- --headless --frames=600
```

[Testing your game](../build/testing-your-game.md) covers the harness and
headless runs.
