# Your first 3D game

`enginex init --3d` writes a 3D game: a cube on a ground, lit by a sun and a
lamp, with shadows. The arrow keys or WASD move the cube. Get the `enginex`
tool first, as [Your first 2D game](first-2d-game.md) shows, then write the
game:

```sh
enginex init --3d --engine-path ~/src/enginex my_game
cd my_game
zig build run                              # play
zig build run -- --editor                  # the scene editor (Debug builds)
zig build run -- --headless --frames=60    # 60 ticks without a window
zig build test                             # the tests in src/main_test.zig
```

`--engine-path`, `--release-base` and `--force` work as they do for a 2D
game. A 3D game builds with `.profile = .@"3d"`, so its first build also
fetches and compiles Jolt, Recast, meshoptimizer, cgltf and FSR2. It takes
longer than a 2D first build.

## The scene

`src/scenes/main.scene` holds the ground, the cube, the camera, the sun, the
lamp, and an `Environment` entity: the sky and the light the sky casts on
the scene. The
cube and the ground are the built-in meshes `builtin:cube` and
`builtin:ground`, so the game needs no model files:

```zig
{{#include ../../../tools/enginex/templates/3d/src/scenes/main.scene}}
```

Next to the scene, `src/materials/` holds the materials the render graph names:
`pbr.material` for the meshes, `ssao.material` and `ssao_blur.material` for
ambient occlusion and `tonemap.material` for the tonemap pass. The 3D game has
no
`assets/art/` folder.

## The code

`init` writes the folder name where the template has `{{name}}`, and the file
name of the render graph where it has `{{graph}}`:

```zig
{{#include ../../../tools/enginex/templates/3d/src/main.zig}}
```

It differs from the 2D game in a few places:

- `install` calls `e.installDefaults`, which in a 3D build adds the 3D
  transforms, the 3D cameras, the 3D renderer, the [UI](../manual/ui.md) and
  the [timers](../manual/time.md#timers). The hint at the top left is a
  `Label` in the scene, as in the 2D game.
- `install` installs the 3D physics, and `Game.components` lists the
  `Collider3D` made with `Layer`. [3D physics](../manual/physics-3d.md)
  describes `Body3D` and `Collider3D`.
- `Mover.speed` is in metres per second, and `push` moves `Transform3D`.
- The options set `.high_dpi = false`, one pixel per point, and
  `.loading_frame = true`, which shows one frame of the render graph's clear
  colours before the first tick.
- `.editor` makes a new entity in the editor start with a `Transform3D` and
  sets the grid to 1 metre.
- In a headless run `sceneLoaded` snaps the cameras into place, so the first
  tick starts from a settled view.

The tests are in `src/main_test.zig`, as in the 2D game.

[Project layout](project-layout.md) explains each file `init` wrote.
