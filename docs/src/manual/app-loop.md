# The app loop

`e.app.runGame(Game, init, options)` runs a game. It parses the flags, finds
the assets, makes the world, the scene registry and the scene sources, loads
the scene, hosts the editor and runs the app loop. It is the only way to run a
game: the loop itself is not public. A game is a struct whose declarations the
runner calls:

```zig
{{#include ../../snippets/app-loop.zig:game}}
```

## The callbacks

Every callback is optional.

| Callback | When it runs |
| --- | --- |
| `install(ctx[, flags])` | The world exists and the scene is not loaded yet. Add systems and install modules here. |
| `create(.{ .gpa, .ctx[, .flags] })` | The scene is loaded. Allocate the game with `o.gpa` and return it. |
| `destroy(g)` | The run ends. Free what `create` made, the game too. A game with `create` must have `destroy`. |
| `sceneLoaded(g, ctx)` | After the first load and after each reload of the scene. Entity handles do not survive a reload, so refresh them here. |
| `tick(g, ctx, dt)` | Once per fixed tick. The world updates after it. |
| `render(g, ctx, alpha)` | Once per rendered frame, after the render hooks of the world ran. Draw the HUD and overlays here. |

`o.gpa` is the allocator of the run, also `ctx.gpa`. A game without `create` is
made as `.{}` and freed by the runner. The game is a pointer from `create` on,
and its address never changes, so it may hand out pointers into itself.

A few callbacks change how a run starts:

| Callback | What it does |
| --- | --- |
| `tool(ctx[, flags]) ?u8` | Runs before any window. A code it returns ends the run with that exit code. |
| `configure(cfg[, flags])` | Gets the last word on the `app.Config` of the run. |
| `sceneName(ctx[, flags]) ?[]const u8` | Picks the scene from a flag. null keeps `Options.scene`. |
| `graphName(ctx[, flags]) []const u8` | Picks the render graph from a flag. |
| `wantsShots(flags) bool` | Makes the run take screenshots without `--shots`. |

The editor calls more methods when the game has them, such as
`configureEditor`, `editorOverlay` and `editorScript`. The comment at the head
of `src/runner.zig` lists them.

## The fixed tick

The loop ticks at 60 Hz: `e.app.tick_seconds` is 1/60. `dt` is
`tick_seconds * ctx.run.time_scale`, so `time_scale` slows the game down or
speeds it up without changing the tick rate. A frame runs as many ticks as the
wall clock asks for. A frame that took longer than 0.25 s counts as 0.25 s.
`app.Config.max_ticks_per_frame`, set in `configure`, caps the ticks of one
frame, so a simulation
that costs more than a frame slows down instead of falling further behind.

`alpha` in `render` is how far the frame is between the last two ticks, from 0
to 1. Draw a moving thing at the position interpolated by `alpha`. The built-in
components already do this through `PrevTransform2D`, which
[Transforms](transforms.md) explains.

## Options

`e.app.Options` holds what the runner needs to know about the game:

| Field | Default | Meaning |
| --- | --- | --- |
| `name` | required | The window title and the name of the per-user data folder. |
| `scene` | `null` | The scene to load, relative to the project folder. `null`: the game owns its world. |
| `graph` | `"render.zon"` | The render graph file. |
| `files` | none | The project files compiled in: `@import("game_files").files`. |
| `assets` | `true` | `false`: the game has no assets folder, and a run without `--assets` does not look for one. |
| `audio` | `true` | Open the audio device. |
| `width`, `height` | 1600, 900 | The window size in points. |
| `high_dpi` | `true` | `false` asks for one pixel per point. |
| `loading_frame` | `false` | Present one frame of the render graph's clear colours before the first tick. |
| `workers` | `null` | Worker threads of the world when `--workers` is absent. `null`: the engine default. |
| `world_update` | `.after_tick` | `.game`: the game's `tick` calls `world.update` itself. |
| `shot_scale` | 2 | Pixels per point of a lockstep screenshot run. |
| `effects` | none | The game's own shader effects, which the render graph can name. |
| `editor` | | What a new entity in the editor starts with, the grid size and the world layer. |

A game that sets `scene` lets the runner own the world. `ctx.world` keeps its
address when the scene reloads. A game that sets `scene = null` makes and owns
its own world and does its own loading.

## The context

`ctx` is the `e.app.Ctx` of the run:

- `ctx.world` is the world, and `ctx.input` the keyboard, mouse and gamepad
  state. `ctx.audio` is the mixer and `ctx.assets` the asset store.
- `ctx.gfx` is the renderer of the run: the layers to draw into, the view size,
  the quality settings and screenshots. Code that has only a world reaches it
  with `gfx.Gfx.of(world)`, which is null for a world no run draws.
- `ctx.mode` is `.play`, `.headless`, `.offscreen` or `.editor`. `--offscreen`
  on a backend that needs a window gives `.play`.
- `ctx.flags` holds the parsed standard flags.
- `ctx.quit(code)` ends the run after this tick with an exit code.
- `ctx.reloadScene()` makes the world again and loads the scene again after
  the current tick, as the editor's reload does. Use it to restart a level.
- `ctx.report(fmt, args)` records an error line. A run prints it to stderr,
  and the editor shows it in its console.
- `ctx.run` is the `app.Run` of this run: `time_scale`, the profiler's
  measurements in `ctx.run.profiler`, and `requestQuit`, `lockMouse` and
  `setFullscreen`.

A scene that does not load prints `file:line:column: error: ...` and exits
with code 1. In the editor the error goes to the console and the scene that
was open comes back.

## Flags

Every game takes these flags, as `--name=value` or `--name`. `-` and `_` are
the same in a name.

| Flag | Meaning |
| --- | --- |
| `--help` | List the flags and exit. |
| `--verbosity=<level>` | `error` (the default), `warn`, `info` or `debug`. |
| `--assets=<dir>` | The asset folder. |
| `--headless` | Run the ticks with no window, audio or GPU. |
| `--frames=<n>` | Quit after `n` ticks. With `--bench`, the measured frames. |
| `--lockstep` | One tick per rendered frame, with no wall clock. |
| `--offscreen` | Render with no window. |
| `--editor` | Open the scene editor. Needs a build with the editor. |
| `--graph=<file>` | Load this render graph file. |
| `--shots=<dir>`, `--shot-frames=1,30` | Save these rendered frames as PNG files. |
| `--res=WxH`, `--scale=<n>`, `--lowdpi` | The window size in points, the pixels per point of a shot, and one pixel per point. |
| `--bench=<out>`, `--warmup=<n>` | Write a profiler report. |
| `--no-vsync`, `--unthrottled` | Do not wait for vblank. With both, Metal renders frames continuously instead of once per display refresh. |
| `--report-startup` | Print how long the run took to its first frame. |
| `--workers=<n>` | Worker threads of the world. 0 runs everything on the calling thread. |
| `--scene-fmt=<file>`, `--scene-check=<file>` | Rewrite a scene file in canonical form, or fail when that would change it. |
| `--graph-fmt=<file>`, `--graph-check=<file>` | The same for a render graph file. |

`--scene-check` writes nothing and exits with code 1 and the file's name when
`--scene-fmt` would change the file. A flag the game does not know exits with
code 2 and lists the known ones.

A game adds its own flags with a `Flags` struct, such as
`pub const Flags = struct { fast: bool = false, shot_tick: u32 = 200 };` for
`--fast` and `--shot-tick=7`. The runner passes the parsed struct to
`install`, `create` and the other callbacks that take `flags`.

[Testing your game](../build/testing-your-game.md) runs the same world and
callbacks headless with `e.app.Harness`.
