# {{name}}

A {{profile}} game made with engineX. {{what}}

## Run it

```sh
zig build run                          # play
zig build run -- --editor              # the scene editor (Debug builds)
zig build run -- --headless --frames=60   # 60 ticks without a window
zig build test                         # the tests in src/main.zig
zig build -Doptimize=ReleaseFast       # a shipping build, without the editor
```

Controls: {{keys}}

## Layout

| Path | What it is |
| --- | --- |
| `build.zig` | Calls `enginex.addGame`. The profile (`{{profile}}`) decides which parts of the engine are built. |
| `src/main.zig` | The game: components, the world, input, the frame. |
| `src/scenes/main.scene` | The scene. The editor reads and writes it. |
| `src/render.zon` | The render graph: the passes that draw a frame. |
| `assets/` | Runtime files: fonts, models, textures, sounds. Found from `zig build run` and from `zig-out/bin/assets`. |

## The engine dependency

{{engine_note}}

The assets folder holds one font, `assets/fonts/Cinzel.ttf`, under the SIL Open
Font License
(`assets/fonts/OFL.txt`). Replace it with your own.
