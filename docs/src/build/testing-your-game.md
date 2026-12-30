# Testing your game

`zig build test` runs the `test` blocks of the game's root module. A game tests
itself the way a player sees it: through its scene, its callbacks and its
world, with no window. `e.app.Harness(Game)` gives a test the same world, scene
and callbacks as `runGame`, in headless mode.

These tests use this game, whose scene has one crate with a `Mover`:

```zig
{{#include ../../snippets/testing-your-game.zig:game}}
```

## Tick and check the world

`h.tick(n)` runs `n` fixed ticks: the game's `tick`, then the world's systems.
`h.ctx` is the same `Ctx` the game gets, and `h.game` is the game:

```zig
{{#include ../../snippets/testing-your-game.zig:harness}}
```

`Harness(Game).init` runs the world's systems on the calling thread.
`initWorkers(gpa, options, n)` gives the world `n` worker threads, and
`initFlags(gpa, options, n, flags)` also passes the game's own flags as if
they were on the command line. The harness reads `project.zon` as a run does,
so it starts on the game's start scene with its bindings.
`initScene(gpa, options, "scenes/level2.scene")` starts on another scene, as
`--start-scene` does. Unless `Options.assets` is `false`, the harness
reads the assets the build gave the game.

## Press keys and actions

`h.press`, `h.release` and `h.tap` drive the input of the run as a player
does. A target is a key, a pad button, a mouse button or an action:
`.{ .key = .SPACE }`, `.{ .button = .a }`, `.{ .mouse = .left }` or
`.{ .action = .{ .map = .boost } }`. An action names the field of the game
that holds its action map, here `map`, and then the action.

- `press` holds the target. It is just pressed on the next tick and stays held
  until `release`.
- `tap` presses it, runs `options.ticks` ticks (default 1), and releases it. The
  release shows on the next tick.
- An action presses the first binding of its action map that is a key or a pad
  button. Stick and trigger bindings are skipped. When an action has no such
  binding, the call returns `error.NoInjectableBinding`.
- A pad button goes to pad 0, which counts as connected from then on.

A game may have several action maps, with the same action enum or not. The
field name picks the map.

```zig
{{#include ../../snippets/testing-your-game.zig:input}}
```

## Same state with any worker count

A game whose systems run in parallel must end in the same state with any
number of workers. Hash the state with `math.det.StateHash` and compare two
runs:

```zig
{{#include ../../snippets/testing-your-game.zig:workers}}
```

[Determinism](../manual/determinism.md) shows how to print one hash per tick
to find the first tick where two runs differ.

## Scenes

`h.reload(bytes)` loads the scene the run started on from text, as an edit in
the editor does. The other files `h.ctx.scenes` holds load again from their
files. A scene that does not load is reported, and the open scene stays:

```zig
{{#include ../../snippets/testing-your-game.zig:reload}}
```

`h.saveScene(gpa)` returns the text the editor would save:

```zig
{{#include ../../snippets/testing-your-game.zig:save}}
```

## Runs of the whole game

A test can also run the built game with flags, as a check script or CI does:

```sh
zig build run -- --headless --frames=600    # 600 ticks, exit code 0
zig build run -- --scene-check=src/scenes/main.scene    # exit code 1 when not canonical
zig build run -- --graph-check=src/my_game.zon    # exit code 1 when not canonical
```

`--scene-check` exits with code 1 when `--scene-fmt` would change the file. It
also exits with code 1, with each error, when the file names a component or
a field the game does not have or a prefab that does not load. A run of the
game loads such a file and logs a warning.
`--graph-check` does the same for the render graph, the `.zon` file that
`enginex init` names after the game: `src/my_game.zon` for a game in the folder
`my_game`. The graph `enginex init` writes passes the check, and a Save of the
Render Graph panel keeps it passing. `--graph-fmt` rewrites the file and keeps
its comments. For screenshots that repeat byte for byte, see
[Headless runs and CI](../platforms/headless-and-ci.md).
