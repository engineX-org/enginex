# Add engineX to an existing project

A Zig project that already has a `build.zig` takes engineX in three steps.

1. Add the dependency. In the project folder, either run
   `zig fetch --save=enginex <release archive>`, with the archive URL that
   [Your first 2D game](first-2d-game.md) gives, or add a `.path` dependency
   named `enginex` to `build.zig.zon` that points at a clone of engineX.
2. In `build.zig`, call `enginex.create(b)` once and its `addGame` for the
   game, as [Add a game to a build](../build/add-game.md) shows. `addGame`
   needs a `.profile`.
3. In the game's root file, import the engine with
   `const e = @import("enginex");` and start the game from `main` with
   `e.app.runGame`, as [The app loop](../manual/app-loop.md) shows.

The game that `enginex init` writes is the shortest complete example of all
three steps. Write one into a scratch folder and copy what you need.

`addGame` adds its own `run` and `test` steps and installs the executable. A
`build.zig` that already has those steps passes `.standard_steps = false` and
wires the `run_step` and `test_step` that `addGame` returns into its own
steps. It then installs `exe` and the assets itself, and gives `addGame` the
name of its run step as `.run_step`, which the editor's Rebuild and restart
runs.

The editor needs a few methods on the game type when the game owns its world
instead of letting the runner load a scene. The comment at the head of
`src/runner.zig` in the engine lists them.
