# {{name}}

A {{profile}} game made with engineX. {{what}}

## Run it

```sh
zig build run                          # play
zig build run -- --editor              # the scene editor (Debug builds)
zig build run -- --headless --frames=60   # 60 ticks without a window
zig build test                         # the tests in src/main_test.zig
zig build -Doptimize=ReleaseFast       # a shipping build, without the editor
```

A first Debug build compiles the editor (Dear ImGui), about a third of a 2D first build.
`zig build run -Deditor=false` skips it, and `--editor` then needs a build with the editor.

Controls: {{keys}}

{{physics}}

## Layout

| Path | What it is |
| --- | --- |
| `build.zig` | Calls `enginex.create` and its `addGame`. The profile (`{{profile}}`) decides which parts of the engine are built. |
| `src/main.zig` | The game: components, the world, input, the frame. |
| `src/main_test.zig` | The tests of the game. Each starts the game headless. |
| `src/project.zon` | The project settings: the window, the view, the start scene, the keys of each input action and the collision layers that touch. The game reads it when it starts, and the editor's Project Settings panel edits it. |
| `src/scenes/main.scene` | The scene. The editor reads and writes it. |
| `src/{{graph}}` | The render graph: the passes that draw a frame. Its name is the folder name in lowercase letters, digits and underscores (at most 32), `g_` first if it starts with a digit: `my-game 2` gives `my_game_2.zon`. |
| `assets/` | Runtime files: fonts, models, textures, sounds. Found from `zig build run` and from `zig-out/bin/assets`. |

## The engine dependency

{{engine_note}}

The assets folder holds one font, `assets/fonts/Cinzel.ttf`, under the SIL Open
Font License
(`assets/fonts/OFL.txt`). Replace it with your own.
