# A post effect

This tutorial adds a post effect of your own to the game that `enginex init
--2d` writes: a pixelate pass that draws the picture in large square pixels.
It writes a shader, a material that gives the shader its pixel size, and a
render graph pass that draws with the material. The game changes the pixel
size with Q and E, and the editor tunes it with a slider.

![Before: the crate of the template, drawn as it is](post-effect/before.jpg)

![After: the same crate in square pixels 12 pixels
across](post-effect/after.jpg)

The finished game is in the engine repository, in
`docs/tutorials/post-effect`. Run it from that folder with `zig build run`.

## Start from the template

[Your first 2D game](../start/first-2d-game.md) installs the `enginex` tool.
Write the game next to your clone of the engine:

```sh
enginex init --2d --engine-path ~/src/enginex post-effect
cd post-effect
```

`--engine-path` makes the game depend on that clone. Without it, `init` pins
the release archive of its own version. The game reads its render graph from
`src/post_effect.zon`, named after the folder.

## Step 1: the shader

A shader is a sokol-shdc GLSL file with a vertex stage, a fragment stage and
a program. Write `src/shaders/pixelate.glsl`:

```glsl
{{#include ../../tutorials/post-effect/src/shaders/pixelate.glsl}}
```

- The vertex stage draws one triangle over the whole target, with no vertex
  data.
- The fragment stage reads the input picture `src` once per cell of
  `pixel_size` pixels, at the middle of the cell, so every pixel of a cell has
  the same colour.
- The engine fills the members whose names start with `sys_`.
  `sys_flip` tells the vertex stage that a sampled target is stored bottom-up,
  and `sys_texel_src` is one over the size of `src` in pixels.
- `sys_enabled` is 1 while the pass is on. When the pass is switched off, the
  shader copies its input, so the picture goes on without the effect.
- `// @range 1 32` gives the editor a slider from 1 to 32 for `pixel_size`.

[Materials and shaders](../manual/materials-and-shaders.md#your-own-shader)
explains shaders of a game, and the [material
format](../reference/material-format.md#members-the-engine-fills) page lists
every `sys_` member.

## Step 2: compile it

The build compiles the shader for every backend. In `build.zig`, keep the game
that `addGame` returns and add the shader to it:

```zig
{{#include ../../tutorials/post-effect/build.zig}}
```

The game then imports the compiled shader as `shd_pixelate`. List its program
in `shaders` of the game's options, at the end of `src/main.zig`:

```zig
{{#include ../../tutorials/post-effect/src/main.zig:options}}
```

`e.gfx.Program.of` reads the uniforms and textures of the program `pixelate`
from the text of the shader when the game compiles. A material can then name
the program.

## Step 3: the material

A material names a program and gives a value to each of its parameters.
Write `src/materials/pixelate.material`:

```zig
{{#include ../../tutorials/post-effect/src/materials/pixelate.material}}
```

`pixel_size` is the one parameter of the shader: `sys_` members are not
parameters. The `.textures` entry gives the sampler that reads `src` nearest
filtering, so it takes the colour of one pixel of the input, not a blend of
four. The engine checks the file against the shader, and a
missing or unknown parameter is an error with its file, line and column.

## Step 4: the pass

The template's graph draws the lit world into the `scene` target, then the
`look` pass adds a vignette and FXAA draws the picture to the window. The
pixelate pass goes between them. In `src/post_effect.zon`, add a target for
its picture to `targets`:

```zig
{{#include ../../tutorials/post-effect/src/post_effect.zon:target}}
```

Add the pass after `composite`, and make `look` read `pixels` instead of
`scene`:

```zig
{{#include ../../tutorials/post-effect/src/post_effect.zon:pass}}
```

`.material` is a path from the folder of the graph. The pass gives the
material's `src` texture the `scene` target. The HUD is drawn by the last pass
on top of the picture, so the text stays sharp.
[Render graph](../manual/render-graph.md) explains passes and targets.

Check the graph with the engine's formatter. It exits with code 0 when the file
is in the form the editor saves:

```sh
zig build run -- --graph-check=src/post_effect.zon
```

Run the game: the crate is drawn in squares 12 pixels across.

## Step 5: tune it from the game

A parameter of a material is a uniform of the pass that draws with it, named
`<pass>.<parameter>`. Add a type that reads and changes it:

```zig
{{#include ../../tutorials/post-effect/src/main.zig:pixel_size}}
```

`ctx.gfx.uniform` looks the name up once and returns a handle, or
`error.UnknownUniform` when the running graph has no such uniform.
`ctx.gfx.getUniform` writes the value into the buffer and returns the numbers
it wrote, and `ctx.gfx.setUniform` sets it. The game looks the handle up at
its first frame. Q and E change the size, and the HUD shows it. This is the
whole `Game`:

```zig
{{#include ../../tutorials/post-effect/src/main.zig:game}}
```

Run the game and press E a few times: the pixels grow, up to 32.

## Step 6: tune it in the editor

Open the editor with `zig build run -- --editor`:

1. Click the Render Graph tab, next to Profiler.
2. Select the `pixelate` pass in the list of passes. Its settings are the
   parameters of its material, and `pixel_size` has a slider from 1 to 32.
3. Drag the slider: the Scene and Game views change as you drag.
4. Click Save material to write the value to
   `src/materials/pixelate.material`.

The switch beside the pass turns it off, which shows the picture without the
effect. [The editor](../manual/editor.md#render-graph) describes the panel.

An editor build also compiles a changed shader while the game runs: it
watches the game's `src/shaders` folder with no setting, as
[shader hot reload](../manual/materials-and-shaders.md#shader-hot-reload)
explains.

## Test it

A test loads the game's graph and material without a window and checks the
functions of step 5:

```zig
{{#include ../../tutorials/post-effect/src/main.zig:test}}
```

`setupHeadless` loads a graph in a run with no GPU, so a test can read and set
its uniforms. Run the tests, and a run of 300 ticks without a window:

```sh
zig build test
zig build run -- --headless --frames=300
```
