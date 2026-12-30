# Project layout

`enginex init --2d my_game` writes this folder:

```text
my_game/
  build.zig              calls enginex.create and addGame
  build.zig.zon          depends on engineX
  src/main.zig           the game: components, input, the tick and the HUD
  src/main_test.zig      the tests of the game
  src/project.zon        the window, the view, the start scene, the keys and the collision layers
  src/scenes/main.scene  the scene, which the editor reads and writes
  src/my_game.zon        the render graph
  assets/fonts/          Cinzel.ttf and its SIL Open Font License, OFL.txt
  assets/art/            the crate and its normal map, CC0 (2D only)
  README.md              how to run, test and ship the game
  .gitignore             .zig-cache/, zig-out/, zig-pkg/ and .enginex/
```

A 3D game has no `assets/art/` and has `src/materials/` with `pbr.material`,
`ssao.material`, `ssao_blur.material` and `tonemap.material`.

## `build.zig`

```zig
{{#include ../../../tools/enginex/templates/common/build.zig}}
```

`init` writes the folder name for `{{name}}` and `2d` or `3d` for
`{{profile}}`. [Add a game to a build](../build/add-game.md) lists every field
of `addGame` and what the profile leaves out.

## `build.zig.zon`

The package is named after the folder, in lowercase letters, digits and
underscores, at most 32 of them, with `g_` first when the name starts with a
digit. Its only dependency is `enginex`: a `.path` to a clone with
`--engine-path`, or the URL and hash of a release archive. `.paths` lists
`build.zig`, `build.zig.zon`, `src`, `assets` and `README.md`.

## `src/`

`src/` is the project folder: `.project_dir = b.path("src")` in `build.zig`.
The editor reads and writes the scenes and the render graph there. `addGame`
compiles every data file under it into the module `game_files`: `.scene`,
`.material`, `.zon`, `.animgraph`, `.anim2d`, `.timeline`, `.atlas`, `.skel2d`
and `.clips2d`, and each ending listed in `.data_extensions` of the game's
options (`&.{".style"}`). `main.zig` passes the module to the runner as
`.files = @import("game_files").files`. A build that knows its project folder,
which is every build but a shipping one, reads those files from disk first, so
an edit shows after a restart. A shipping build has only the compiled copies.
The build stops, naming the file, when a compiled file names a data file that is
not compiled in and is not in `assets/`.

The render graph is `src/<name>.zon`, with the same name rules as the package:
`my-game 2` gives `my_game_2.zon`. `main.zig` names it in `.graph`.

## `assets/`

`assets/` holds the files the game loads at run time: fonts, textures, models
and sounds. The build installs a copy next to the executable as
`zig-out/bin/assets`. A run finds the `assets` folder of the source tree when
it exists, else the one next to the executable, so `zig build run` and
`zig-out/bin/my_game` both find it. `--assets=<dir>` points a run at another
folder.
