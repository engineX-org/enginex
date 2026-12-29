# post-effect

A 2d game made with engineX. It draws a normal mapped crate sprite from the scene file. The ambient light is white and the point light in the scene is off, so the crate shows as drawn.

## Run it

```sh
zig build run                          # play
zig build run -- --editor              # the scene editor (Debug builds)
zig build run -- --headless --frames=60   # 60 ticks without a window
zig build test                         # the tests in src/main.zig
zig build -Doptimize=ReleaseFast       # a shipping build, without the editor
```

A first Debug build compiles the editor (Dear ImGui), about a third of a 2D first build.
`zig build run -Deditor=false` skips it, and `--editor` then needs a build with the editor.

Controls: arrow keys or WASD move the crate, Esc quits.

## Layout

| Path | What it is |
| --- | --- |
| `build.zig` | Calls `enginex.create` and its `addGame`. The profile (`2d`) decides which parts of the engine are built. |
| `src/main.zig` | The game: components, the world, input, the frame. |
| `src/scenes/main.scene` | The scene. The editor reads and writes it. |
| `src/post_effect.zon` | The render graph: the passes that draw a frame. Its name is the folder name in lowercase letters, digits and underscores (at most 32), `g_` first if it starts with a digit: `my-game 2` gives `my_game_2.zon`. |
| `assets/` | Runtime files: fonts, models, textures, sounds. Found from `zig build run` and from `zig-out/bin/assets`. |

## The engine dependency

`build.zig.zon` depends on the local copy of engineX at `../../..`.
To use the published package instead, replace that entry by running
the release archive: `zig fetch --save=enginex <archive>`.

The assets folder holds one font, `assets/fonts/Cinzel.ttf`, under the SIL Open
Font License
(`assets/fonts/OFL.txt`). Replace it with your own.
