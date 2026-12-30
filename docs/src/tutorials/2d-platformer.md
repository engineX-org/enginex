# A 2D platformer

This tutorial turns the game that `enginex init --2d` writes into a small
platformer. A crate runs and jumps on rock ledges in a dark cave. A lantern
lights the way, a camera follows the crate, and touching the crystal at the far
end lifts it away with tweens and opens a second scene. Each step adds one
thing and ends with a run.

![The finished game: the crate touches the crystal, which rises and
shrinks](2d-platformer/step5.jpg)

The finished game is in the engine repository, in
`docs/tutorials/2d-platformer`. `zig build tutorial-2d-platformer` runs it from
the root of a clone.

## Start from the template

[Your first 2D game](../start/first-2d-game.md) installs the `enginex` tool.
Write the game next to your clone of the engine:

```sh
enginex init --2d --engine-path ~/src/enginex platformer
cd platformer
```

`--engine-path` makes the game depend on that clone. Without it, `init` pins
the release archive of its own version. The game reads its render graph from
`src/platformer.zon`, named after the folder.

The level uses four images from the examples in the engine repository. They are
CC0, as `docs/tutorials/2d-platformer/assets/art/LICENSES.md` says. Copy them
into the game:

```sh
cp ~/src/enginex/examples/courier/assets/art/rock_mine.png assets/art/
cp ~/src/enginex/examples/courier/assets/art/props/lantern.png assets/art/
cp ~/src/enginex/examples/courier/assets/art/props/crystal.png assets/art/
```

## Step 1: give the crate a body

The crate becomes a Box2D character that runs and jumps.
[2D physics](../manual/physics-2d.md) explains bodies, colliders and layers.

In `src/main.zig`, delete `Mover`, `Move`, `push` and the two tests. Then add
the collision layers and the function that installs the physics world:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:layers}}
```

The player collides with the level and with pickups. Pickups come in step 5.
Box2D gives no gravity to a character body, so the game applies it:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:player}}
```

- `run` is called once per tick. `CharacterState2D` says what the body touched
  in the last physics step.
- A jump only starts from the floor. A ceiling stops the body going up.
- The physics step moves the body by `Body2D.velocity` and slides it along
  what it hits.

Replace `Game` with this one:

```zig
{{#include ../../tutorials/2d-platformer/step1.zig:game}}
```

`components` lists `physics2d.Layers(Layer).Collider2D`, the collider type of
these layers, so the scene file can name it as `Collider2D`. `install` adds the
physics world next to
the transforms, the camera, the sprites, the lights and the timers of
`e.installDefaults`.
Space, Up, W or the A button of a gamepad jumps.

In `src/scenes/main.scene`, replace the crate entity with the player:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:player}}
```

Then add the level after the lamp: a floor, three ledges and two walls. Each one
has
a static body, a box collider and a sprite cut from the rock texture with
`region`:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:level}}
```

A box collider gives half its width and height, in pixels. A collider does not
follow `Transform2D.scale`, so the floor's sprite is scaled to the size of its
collider. A character's box becomes the capsule inside it.

The lamp of the template is off and its ambient light is white. To light the
ledges, lower the `modulate` of the `composite` pass in `src/platformer.zon` to
`0.22, 0.24, 0.32, 1`, then delete `.enabled = false` from the `PointLight2D` of
the `lamp` entity in `src/scenes/main.scene`, or tick `enabled` in the editor.

Run the game with `zig build run`. The crate falls onto the floor, runs with
the arrow keys and jumps onto the ledges.

![Step 1: the crate stands on the rock floor, and the lamp of the template
lights the ledges](2d-platformer/step1.jpg)

## Step 2: a camera rig

The camera of the template stays where it is. Give it behaviours that follow
the player. [2D cameras](../manual/2d/cameras.md) explains each one.

In the editor, `zig build run -- --editor`:

1. Select `camera` in the Hierarchy.
2. In the Inspector, click Add component and pick `CameraFollow2D`. Pick
   `player` as its `target` and set `offset` to 0, -120.
3. Add `CameraDeadZone2D` and set `half_size` to 120, 80.
4. Add `CameraConfiner2D` and set `limits` to -880, -700, 2960, 1100.
5. Press Ctrl+S to save the scene.

With the camera selected, the Scene view draws the rig: the white rectangle is
the view, the yellow one the dead zone, the red one the limits, and the cyan
line runs to the player.

![Step 2: the editor with the camera selected, its view, dead zone and limits
drawn over the level](2d-platformer/step2.jpg)

The camera entity in the scene file is then:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:camera}}
```

- `CameraFollow2D` moves the camera toward the player, 120 pixels above it.
- `CameraDeadZone2D` holds the camera still while the player moves inside a box
  of 240 by 160 pixels around its aim.
- `CameraConfiner2D.limits` is the rectangle the view stays in: x, y, width and
  height. The camera never shows past the walls.

`sceneLoaded` of the template calls `e.camera2d.snap`, so the first frame
already shows the camera where it wants to be. Run the game and run right: the
view follows the crate and stops at the right wall.

## Step 3: dress the level

Add a backdrop and a lantern to the scene, after the level:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:dressing}}
```

- `Parallax2D` draws the backdrop at 0.4 of the camera's motion, so it looks
  far away. `repeat` tiles the 512 pixel texture over the whole view.
- `z` orders sprites in a layer: the backdrop at -10 is behind the level, and
  the lantern at -1 is behind the player.
- `pivot` is the point of the sprite at the entity's position, in texels from
  its centre. 43.5 is half the height of `lantern.png`, so the lantern stands on
  the floor.
- `modulate` tints the backdrop darker than the level.

[Sprites](../manual/2d/sprites.md) lists every field of `Sprite2D` and
`Parallax2D`.

![Step 3: a rock backdrop behind the level and a lantern on the
floor](2d-platformer/step3.jpg)

## Step 4: light the cave

Delete the `lamp` entity of the template. Then add a light in the lantern, a
light that follows the player, and a darker ambient light:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:lights}}
```

- `ChildOf` makes the light a child: its `Transform2D` is relative to its
  parent. The lantern light sits at the glass of the lantern, and the player
  light moves with the player. [Transforms](../manual/transforms.md) explains
  parents and children.
- `height` lifts a light above the canvas, so it lights the normal map of the
  crate from the front.
- `CanvasModulate` is the light where no lamp reaches.

[2D lights](../manual/2d/lights.md) has the rest of the lights and the
shadows.

![Step 4: the cave is dark, the lantern lights the floor around it and a blue
light follows the crate](2d-platformer/step4.jpg)

## Step 5: lift the crystal with tweens

Touching the crystal plays three tweens at once: it rises, it shrinks and its
light goes out. [Tweens and
timelines](../manual/animation/tweens-and-timelines.md)
explains tweens, sequences and groups.

Add the `Crystal` component to `src/main.zig`:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:crystal}}
```

- `onTriggerEnter` is a collision hook. The physics step calls it when a
  trigger collider on the entity starts to overlap another collider.
- `scene_skip` keeps `taken` out of the scene file, since it is state of the
  run.
- `parallel` groups the tweens so they start together. A path is
  `Component.field`, the names of the scene file.
- A tween goes through `Commands`, so it starts after the next sync point of
  the world.

`Game` lists the new component and installs the animation module. Its `render`
changes the line of the HUD once the crystal is taken:

```zig
{{#include ../../tutorials/2d-platformer/step5.zig:game}}
```

Add the crystal to the end of the scene. Its collider is a trigger on the
`pickup` layer, and it has its own light:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/main.scene:crystal}}
```

Run the game and run to the right end of the cave. The crystal rises out of
reach, shrinks to nothing and its light fades, and the HUD says that you found
it.

![Step 5: the crystal rises and shrinks above the
crate](2d-platformer/step5.jpg)

## Step 6: a second scene

When the crystal has risen, the game changes to a second scene: a small room
where the crystal rests on a pedestal. Enter changes back to the level.
[Scenes](../manual/scenes.md#changing-scenes-while-the-game-runs) explains
how a game changes scene files.

Write the room as `src/scenes/end.scene`. It reuses the rock, the lantern and
the crystal, with no player and no bodies:

```zig
{{#include ../../tutorials/2d-platformer/src/scenes/end.scene}}
```

In the editor, File > Save as writes the open scene under a new name, so you
can also start the room from a copy of the level and delete what it does not
need.

The tweens of step 5 are one group, and the animation module reports
`group_done` with the crystal as the target on the tick the last of them
ends. Add the names of the two scenes and the function that finds the event to
`src/main.zig`:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:scenes}}
```

`tick` runs before the world updates, so it reads the events of the last
step. The game keeps its place in the events in `anim_events`, so it reads
each event once. This is the finished `Game`:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:game}}
```

- `ctx.scenes` holds the scene files of the run. Its first file is
  the `.start_scene` of `src/project.zon`, which is `level_scene`.
- `ctx.scenes.change(path, .{})` loads the new file, then unloads the others.
  The level's entities, the crate and the crystal among them, go away, and
  the room's come in their place in the same world.
- A file that does not load leaves the level running, and `ctx.report` puts
  the error on stderr and in the editor's Console.
- The runner calls [`sceneLoaded`](../manual/app-loop.md#the-callbacks) after
  a tick that changed the scenes, so the camera of the new scene is placed
  before it draws.
- `ctx.scenes.find(end_scene)` tells which scene is running, for the key and
  for the line of the HUD. Enter, or Start on a gamepad, changes back to the
  level, which starts again from its file.

Run the game and run to the crystal. Once it has risen, the room appears.
Press Enter to play the level again.

![Step 6: the crystal on its pedestal between two lanterns, and the HUD line
"The crystal is yours. Enter plays again"](2d-platformer/step6.jpg)

## Test it

The game's tests drive `run` and the world the way the game does, through
`e.app.Harness`, with no window. This one checks the crystal:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:crystal_test}}
```

This one checks the change of scene. `h.tick` runs the game's own `tick` and
the world, so the game sees the event and changes the scene as it does when
you play. Then it taps the `again` action for one tick and checks that the
level is back, with its camera already where it follows the crate, since
`sceneLoaded` snapped it:

```zig
{{#include ../../tutorials/2d-platformer/src/main.zig:end_test}}
```

`play` calls `run` and `world.update` once per tick, as `tick` and the runner
do. Run the tests, and a run of 600 ticks without a window:

```sh
zig build test
zig build run -- --headless --frames=600
```

[Testing your game](../build/testing-your-game.md) covers the harness and
headless runs.
