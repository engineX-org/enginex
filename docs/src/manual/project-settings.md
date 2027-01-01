# Project settings

A game keeps its window, its canvas, its start scene, the bindings of its
input actions and which collision layers touch in `project.zon`, in the project folder next to `main.zig`.
The runner reads the file when the game starts. A change to the file needs
no rebuild: run the game again. `enginex init` writes the file.

```zig
{{#include ../../snippets/project.zon}}
```

Every field but `.version` may be left out, and a game with no `project.zon`
runs with the defaults.

| Field | What it sets | Default |
| --- | --- | --- |
| `.window.title` | The window title. | The game's name, `Options.name`. |
| `.window.width`, `.window.height` | The window size in points. `--res` overrides it for one run. | 1600 by 900 |
| `.view` | The canvas, an `e.gfx.ViewPolicy`. [Canvas units](text.md#canvas-units) explains its fields. | A base of 1280 by 720, `.expand`, `.fractional` |
| `.start_scene` | The scene the runner loads first, relative to the project folder. With none, the game owns its world. | None |
| `.actions` | The bindings of the input actions, by action name. | None |
| `.collisions` | The collision layers that touch, by layer name. | None: no two layers touch |

`--start-scene=<file>` starts one run on another scene, and
`Harness.initScene` does the same for a test of one level. Both are for a game
whose file names a start scene.

A Debug build reads the file from the project folder. A shipping build has
the file compiled in with the other project files, as
[Assets and files](assets-and-files.md) describes, so it runs with the
settings the build had.

## Input actions

The action names stay in code, as the enum of an `input.ActionMap` field of
the game type, so `g.map.justPressed(.jump)` is checked by the compiler. The
file gives each action its bindings:

```zig
{{#include ../../snippets/project_settings.zig:game}}
```

After the game is made, the runner gives each action of the file its
bindings, in every `input.ActionMap` field of the game type whose enum has
the action. The bindings of the file take the place of the ones the game
bound in code for that action. An action the file does not name keeps its
bindings from code.

A binding is one of four:

| Binding | Example |
| --- | --- |
| A key, an `input.Key` | `.{ .key = .SPACE }` |
| A gamepad button | `.{ .button = .a }` |
| A mouse button: `.left`, `.right` or `.middle` | `.{ .mouse = .left }` |
| Half of a stick or trigger axis, `.dir` -1 or 1 | `.{ .axis = .{ .axis = .left_x, .dir = -1 } }` |

An action takes at most 8 bindings.

## Collision layers

The layer names stay in code, as the enum the game makes its colliders with,
so `.layer = .pikup` in a scene file is an error when the scene loads. The
file says which layers touch. A row of `.collisions` is a layer and the layers
it touches:

```zig
{{#include ../../snippets/collisions.zon}}
```

Two layers touch when either row names the other, so the player and the enemy
of this file touch. Layers that no row puts together pass through each other
and raise no events. The game asks the file for the matrix when it installs
the physics:

```zig
{{#include ../../snippets/project_settings.zig:collisions}}
```

`collisionMatrix` gives the same matrix type to `physics3d.install`. A game
whose file has `.collisions` while its physics runs with another matrix, or
with none, logs a warning with the file and the line when it starts. A game
that is its own editor host keeps its colliders in its own registry, so the
runner does not warn it about a file with no collider.
[2D physics](physics-2d.md) and [3D physics](physics-3d.md) describe bodies,
colliders and the events of a touch.

## Errors

A file that is wrong stops the start. The message has the file, the line, the
column and the reason:

```text
project.zon:8:10: error: the game has no action .jmp (its actions are: left, right, jump, fire)
project.zon:2:3: error: unknown field .title (a project file has: version, window, view, start_scene, actions, collisions)
project.zon:14:9: error: the game has no collision layer .pikup (its layers are: world, player, enemy, pickup)
```

The first is an action in the file that no `input.ActionMap` field of the game
type has. The third is a layer in the file that the enum given to
`collisionMatrix` lacks.

## In the editor

Window, Project Settings opens a panel with the window, the view, the start
scene, the input actions and the collision layers. Each edit
writes `project.zon` at once and is one undo step. A change to the view shows
in the Game view in the same frame. The start scene is picked from the scene
files of the project. Add key waits for the next key press and binds it, and
the two lists beside it add a mouse button or a gamepad button. Reset takes an
action out of the file, so it has the bindings of the game's code again. An
axis binding is written in the file by hand, and the panel keeps it.

Collision layers is a grid of checkboxes with a row and a column for each
layer of the enum the game makes its colliders with. A tick makes the two
layers touch. The cell of player and pickup and the cell of pickup and player
show the same pair, so a click on either changes both. To make two layers
touch, the panel adds the second layer to the row of the first in
`.collisions`, or to the row of the second when only that one is in the file.
To part them, it takes each layer out of the row of the other, and a row left
empty goes out of the file.

The panel takes the layers from the collider types in the scene registry the
editor edits with, so a game that is its own editor host has the same grid. A
game that registers `Collider2D` and `Collider3D` has one grid, since both
physics read the same rows. The grid has the layers both enums have. A
layer of the file that the game lacks is listed in red below the grid. The
panel keeps its rows until Remove takes the layer out of the file.

The window, the start scene and the actions take effect the next time the game
starts. The collision layers take effect at the next Play: a Play that is
running keeps its matrix until it stops. Play leaves out the layers the game
lacks. A game that is its own editor host takes the rows in `editorCollisions`.

## Reading the file in a tool

`e.project.Project.parse` reads the text of a file, and `write` gives the text
the editor saves. `touches` says whether the file lets two layers touch, as in
`p.touches("player", "pickup")`. A game reads its own settings as `ctx.project`.

```zig
{{#include ../../snippets/project_settings.zig:read}}
```
