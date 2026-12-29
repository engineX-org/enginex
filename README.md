<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/src/brand/engineX-Master-v0.2.svg">
    <img src="docs/src/brand/engineX-Light-v0.2.svg" alt="engineX" width="320">
  </picture>
</h1>

engineX is a game engine in Zig 0.17.1 for 2D and 3D games. A game is a Zig
program that imports the `enginex` module. The engine has an ECS, a render
graph in a data file, scenes and prefabs in text files, and a scene editor.

The [user guide](https://enginex-org.github.io/enginex/guide/index.html) covers
every system, and the [API
reference](https://enginex-org.github.io/enginex/api/index.html) documents
every public declaration.

## Start a game

You need Zig 0.17.1. On macOS you also need the Xcode command line tools, and
on Linux the development packages that
[Install](https://enginex-org.github.io/enginex/guide/start/install.html)
lists.

```sh
git clone https://github.com/engineX-org/enginex && cd enginex
zig build init -- --2d --engine-path . ../my_game
cd ../my_game && zig build run
```

The game opens a window with a crate, which the arrow keys move.
Use `--3d` in place of `--2d` for a 3D game, and `--2d --unlit` for a 2D game
with no lights. `--engine-path` makes the game
depend on the clone; without it, `init` pins the release archive of its own
version.
[Your first 2D
game](https://enginex-org.github.io/enginex/guide/start/first-2d-game.html)
explains each file, the editor and the tests.

## Platforms and backends

| Platform | Default backend | Other backends |
| --- | --- | --- |
| macOS | Metal | none |
| Windows | Direct3D 11 | none |
| Linux | Vulkan | OpenGL 4.3 with `-Dbackend=gl` |

Gamepads work on all three. The [platform
matrix](https://enginex-org.github.io/enginex/guide/platforms/index.html) lists
what else each platform supports.

## What it has

2D sprites, lights and particles, 3D models with PBR materials and post
effects, skeletal animation and animation graphs, Box2D and Jolt physics,
navigation, audio and deterministic math. The [guide's home
page](https://enginex-org.github.io/enginex/guide/index.html) lists every
feature, and the manual has a page for each one.

## Learn more

- [Your first 3D
  game](https://enginex-org.github.io/enginex/guide/start/first-3d-game.html)
- [Add engineX to an existing
  project](https://enginex-org.github.io/enginex/guide/start/existing-project.html)
- [Examples](https://enginex-org.github.io/enginex/guide/start/examples.html):
  `zig build courier` runs a 2D game and `zig build hero3d` a 3D one.
- [Contributing](CONTRIBUTING.md)

## License

engineX is licensed under the Apache License 2.0; see [LICENSE](LICENSE).
Third-party code has its own licences, listed in
[Licenses](https://enginex-org.github.io/enginex/guide/project/licenses.html)
and in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
