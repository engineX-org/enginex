# Your first 2D game

`enginex init --2d` writes a game that builds against engineX: a normal mapped
crate sprite and a point light, which the arrow keys or WASD move. This page
writes it, runs it, opens it in the editor and runs its tests.

## Pick a template

| Command | Graph | Sprites |
| --- | --- | --- |
| `enginex init --2d` | Lit: soft lights, normal maps and an ambient light | Show as drawn: the ambient light is white and the lamp is off |
| `enginex init --2d --unlit` | One world pass, no lights | Always show as drawn |

Pick the lit template for a game with lights. To light a scene, lower the
ambient light (`modulate` on the composite pass) with the `Ambient` swatch in the
editor's toolbar, and turn the lamp on. Pick `--unlit` for a game without
lights. Its graph has no lights pass, and moving to a lit graph later means
writing that graph from [2D lights](../manual/2d/lights.md).

## Get the `enginex` tool

In a clone of the engine, build and install the tool:

```sh
zig build install --prefix ~/.local
```

`zig build install` builds only `enginex` and puts it in `~/.local/bin`.
`zig build install-examples` builds and installs the examples too, which takes
much longer. Without installing, run the same tool through the build of the
clone, from its root: `zig build init -- --2d --engine-path . ../my_game`.

## Write the game

```sh
enginex init --2d --engine-path ~/src/enginex my_game
```

`--engine-path <dir>` writes a path dependency on that clone of engineX, and
nothing is fetched. Use it to build against a clone you work on.

Without `--engine-path`, `init` pins a release. It runs
`zig fetch --save=enginex` on the release archive of its own version,
`https://github.com/engineX-org/enginex/archive/refs/tags/v<version>.tar.gz`,
where `<version>` is `.version` in the engine's `build.zig.zon`. The fetch
writes the URL and the hash of that archive to the game's `build.zig.zon`. When
the fetch fails, for example offline or for a version that has no tag, `init`
keeps the game it wrote, prints the `zig fetch` command to run later and exits
with code 1. `--release-base <url-or-dir>` takes the archive
`v<version>.tar.gz` from another URL or folder.

`init` refuses a folder that is not empty unless you pass `--force`, which
replaces files of the same name. When it is done, it prints the next commands:

```text
Wrote a 2d game to my_game.

Next:
  cd my_game
  zig build run
  zig build run -- --editor
```

## Run it

```sh
cd my_game
zig build run                              # play
zig build run -- --editor                  # the scene editor (Debug builds)
zig build run -- --headless --frames=60    # 60 ticks without a window
zig build test                             # the tests in src/main_test.zig
```

The first Debug build compiles the editor, Dear ImGui and its bindings, which
is about a third of a 2D first build. `zig build run -Deditor=false` skips
them, and `--editor` then needs a build with the editor. Esc quits the game.

## Change the scene

`src/scenes/main.scene` holds four entities: a camera, the crate, the lamp,
which is off (`.enabled = false`; the `--unlit` template has no lamp), and the
hint at the top left of the window. The engine draws the `Sprite2D`, the
`PointLight2D` and the hint's `Label` from the scene file, and the game's code
only moves the crate. [UI](../manual/ui.md) describes the hint's `UiNode` and
`Label`:

```zig
{{#include ../../../tools/enginex/templates/2d/src/scenes/main.scene}}
```

Open it in the editor with `zig build run -- --editor`, lower the ambient light,
tick `enabled` on the lamp, move it and save.
The editor writes the scene back to `src/scenes/main.scene`. You can also edit
the file by hand: a Debug build reads the scene and the render graph from disk,
so a restart shows the change. A release build uses the copies compiled into
the executable.

## The code

`src/main.zig` is the whole game. `init` writes the folder name where the
template has `{{name}}`, and the file name of the render graph where it has
`{{graph}}`:

```zig
{{#include ../../../tools/enginex/templates/2d/src/main.zig}}
```

- `Mover` is a component of the game. `Game.components` lists it, so the scene
  file can name it.
- `install` calls `e.installDefaults`, which adds the transforms, the 2D
  camera, the sprites, the 2D lights, the [UI](../manual/ui.md) and the
  [timers](../manual/time.md#timers) to the world before the scene loads.
- `install` also installs the 2D physics. `Layer` names the collision layers,
  `Game.components` lists the `Collider2D` made with them, and
  `src/project.zon` says which layers touch. An entity with a `Body2D` and a
  `Collider2D`, added in the editor, takes part in the physics with no change
  to the code. The game is seen from above, so `.gravity = m.v2(0, 0)` turns gravity
  off. [2D physics](../manual/physics-2d.md) describes both components.
- `e.behaviour.install` makes the rules of the scene run: an `OnTouch`
  component added in the editor destroys an entity on a touch, with no code.
  `e.anim.install` adds the tweens, timelines and sprite clips, which a rule
  can start too. [Rules](../manual/behaviour.md) describes it.
- `tick` reads the controls and moves every entity with a `Mover`. `Act` names the actions, and `src/project.zon` gives each its
  keys, with the window size and the start scene.
  [Project settings](../manual/project-settings.md) describes the file.
- The `test` block at the end makes `zig build test` run the tests of
  `src/main_test.zig`:

```zig
{{#include ../../../tools/enginex/templates/2d/src/main_test.zig}}
```

Each test starts the game headless through `e.app.Harness`.

Zig rejects a local constant, variable or parameter that has the name of a
declaration around it. The file declares names such as `e`, `m`, `text` and
`options` at the top, so a local named `options` in any function of the file
fails the build:

```text
src/main.zig:40:15: error: local constant shadows declaration of 'options'
```

Give the local another name, such as `opts`. The same goes for a name you
declare at the top yourself, such as `target`.

[The app loop](../manual/app-loop.md) explains each callback, and
[Project layout](project-layout.md) explains each file `init` wrote.
