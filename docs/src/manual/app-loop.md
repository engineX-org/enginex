# The app loop

`e.app.runGame(Game, init, options)` runs a game. It parses the flags, finds
the assets, makes the world, the scene registry and the scene sources, loads
the scene, hosts the editor and runs the app loop. It is the only way to run a
game: the loop itself is not public. A game is a struct whose declarations the
runner calls:

```zig
{{#include ../../snippets/app-loop.zig:game}}
```

The window, the canvas, the scene the game starts on and the bindings of its
input actions are not in `options`. They are in `project.zon`, which
[Project settings](project-settings.md) describes.

## The callbacks

Every callback is optional.

| Callback | When it runs |
| --- | --- |
| `install(ctx[, flags])` | The world exists and the scene is not loaded yet. Add systems and install modules here. |
| `create(.{ .gpa, .ctx[, .flags] })` | The scene is loaded. Allocate the game with `o.gpa` and return it. |
| `destroy(g)` | The run ends. Free what `create` made, the game too. A game with `create` must have `destroy`. |
| `sceneLoaded(g, ctx)` | After the first load, after each reload of the scenes, and after a tick in which the game changed what `ctx.scenes` holds, before the world updates. Entity handles do not survive a reload or an unload, so refresh them here. |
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
| `sceneName(ctx[, flags]) ?[]const u8` | Picks the scene from a flag. null keeps the start scene of `project.zon`. |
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

Write movement in `tick`, before or after `world.update` in a game that owns
its world, or in a system: each is drawn between the two ticks. Move an
entity with `transform.teleport2D` or `teleport3D` when it must jump instead.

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
| `view` | 1280 x 720, `expand`, `fractional` | The canvas size, how it fills a window of another shape and how it scales, as [Canvas units](text.md#canvas-units) explains. |
| `loading_frame` | `false` | Present one frame of the render graph's clear colours before the first tick. |
| `workers` | `null` | Worker threads of the world when `--workers` is absent. `null`: the engine default. |
| `world_update` | `.after_tick` | `.game`: the game's `tick` calls `world.update` itself. |
| `shot_scale` | 2 | Pixels per point of a lockstep screenshot run. |
| `shaders` | none | The game's own shader programs, `e.gfx.Program.of` of an `addShader` module. A material names one by its `@program` name, as [Materials and shaders](materials-and-shaders.md#your-own-shader) shows. |
| `editor` | | What a new entity in the editor starts with, the grid size and the world layer. |

A game that sets `scene` lets the runner own the world and its scenes.
`ctx.world` keeps its address when the scenes reload. A game that sets
`scene = null` makes and owns its own world and does its own loading, with its
own `scene.Scenes` when it changes scenes.

## The context

`ctx` is the `e.app.Ctx` of the run:

- `ctx.world` is the world, and `ctx.input` the keyboard, mouse and gamepad
  state. `ctx.audio` is the mixer and `ctx.assets` the asset store.
- `ctx.gfx` is the renderer of the run, an `enginex.gfx.Gfx`: the layers to
  draw into, the view size, the quality settings and screenshots. Code that has
  only a world reaches it with `e.gfx.Gfx.of(world)`, which is null for a world
  no run draws. A layer is an `e.gfx.Canvas`, as the
  [render graph](render-graph.md#layers-targets-and-passes) shows.
- `ctx.mode` is `.play`, `.headless`, `.offscreen` or `.editor`. `--offscreen`
  on a backend that needs a window gives `.play`.
- `ctx.flags` holds the parsed standard flags.
- `ctx.canvasSize()` is the canvas size of the frame in canvas units, and
  `ctx.mouseCanvas()` the canvas point under the mouse, as
  [Canvas units](text.md#canvas-units) explains.
- `ctx.quit(code)` ends the run after this tick with an exit code.
- `ctx.scenes` is the `scene.Scenes` of the world: the scene files loaded
  into it. `ctx.scenes.change(path, .{})` changes to another scene file, and
  `load` and `unload` add and remove files beside it. See
  [Changing scenes while the game runs](scenes.md#changing-scenes-while-the-game-runs).
- `ctx.reloadScene()` makes the world again after the current tick and loads
  again every file `ctx.scenes` holds, as the editor's rebuild does. Use it to
  restart a level.
- `ctx.report(fmt, args)` records an error line, as [reports](#reports)
  describes.
- `ctx.run` is the `app.Run` of this run: `time_scale`, the profiler's
  measurements in `ctx.run.profiler`, and `requestQuit`, `lockMouse` and
  `setFullscreen`.

A scene that does not load prints `file:line:column: error: ...` and exits
with code 1. In the editor the error goes to the console and the scene that
was open comes back.

## Game state, rules and systems

A game that grows past a few entities splits its code this way:

- The game struct holds the state of the whole run: the score, the round,
  the settings. It keeps it across `ctx.reloadScene`, which makes the world
  again.
- Components hold the state of one entity: where a coin is and what it is
  worth.
- Systems hold the rules. A system reaches the game with `e.ecs.Res(Game)`
  or `e.ecs.ResMut(Game)`: from `create` on, the game is a resource of the
  world, and the runner adds it again to every world it makes. A system
  reads the time of the tick from `e.ecs.Time`, as
  [Time, timers and pause](time.md) describes, and the game's input from
  `e.ecs.Res(e.input.ActionMap(Act))`, as
  [Input](input.md#systems-and-scripts) describes.
- Events carry what happened from the system that saw it to the systems
  that act on it, as [ECS](ecs.md#events) describes.
- A [rule](behaviour.md) of a scene tells the game what happened with a
  `send` action, and a system reads the signal as it reads any event. [A
  signal to game code](behaviour.md#a-signal-to-game-code) shows a seed whose
  rule sends `seed_eaten` and the system that adds its points to the score.
- `tick` keeps the work that needs `ctx`: input, scene changes, quitting.

```zig
{{#include ../../snippets/app-loop.zig:layout}}
```

`run`, `collect` and `count` share data, so they run in the order they were
added, and `count` reads each `Collected` in the tick it is sent. A game that
owns its world makes the game a resource itself, with
`world.borrowResource(Game, g)` on each world it makes.

## Reports

`enginex.report` records the problems that a loader, a system or the game
finds in the world it runs in: a scene that does not reload, a joint name a
model lacks, a door without a key. `e.report.add(world, fmt, args)` adds a line,
and `ctx.report` does the same for the world of the run:

```zig
{{#include ../../snippets/app-loop.zig:report}}
```

In a game the runner prints each line to stderr, and the editor shows it in
its console. The run of an `e.app.Harness` and a world that no run owns only
record. A test reads the newest line with `e.report.last(world)`, and
`e.report.of(world)` holds the last 32 lines, each cut at 512 bytes.

## Flags

Every game takes the standard flags, as `--name=value` or `--name`. The
[command line](../reference/command-line.md) reference lists each one with its
default. A flag the game does not know exits with code 2 and lists the known
ones.

A game adds its own flags with a `Flags` struct, such as
`pub const Flags = struct { fast: bool = false, shot_tick: u32 = 200 };` for
`--fast` and `--shot-tick=7`. The runner passes the parsed struct to
`install`, `create` and the other callbacks that take `flags`.

[Testing your game](../build/testing-your-game.md) runs the same world and
callbacks headless with `e.app.Harness`.

## Below the runner

The runner sets up sokol for the window, the graphics, the audio and the
clock. `enginex.sokol` is that sokol binding, for code that needs it
directly: a game that feeds its own `input.State` gets `e.sokol.app.Event`
values, as [input](input.md) shows. `sokol.time` can time work outside a run,
in a tool or a benchmark. `enginex.clock.ensure()` sets it up once per
process, which the runner also does, and is safe to call from any thread:

```zig
{{#include ../../snippets/app-loop.zig:time}}
```

`enginex.c` is five C libraries of the engine: stb_image, stb_image_write,
stb_truetype, stb_vorbis and dr_mp3. A tool that writes images calls them
directly:

```zig
{{#include ../../snippets/app-loop.zig:png}}
```
