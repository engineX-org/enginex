# Headless runs and CI

Every game takes the flags of the game runner, so a check of a game is a run
of the game with flags. [The app loop](../manual/app-loop.md) lists them all.

## Headless runs

`--headless` runs the same ticks with no window, audio or GPU, as fast as the
CPU allows. `--frames=<n>` quits after `n` ticks with exit code 0:

```sh
zig build run -- --headless --frames=600
```

A headless run still records every frame, so the game's `render` and the
render hooks of the world run once per tick. Nothing is drawn.

There is no window, so `gfx.windowSize()` returns the base size of
the `.view` of `project.zon`, 1280 x 720 by default, and
`gfx.windowScale()` returns 1. `gfx.windowFormat()` returns `.NONE`.

## Lockstep runs

`--lockstep` runs exactly one tick per rendered frame and ignores the wall
clock, so screenshot runs repeat byte for byte. The render alpha is 1, and the
profiler clock advances by one tick per frame. A lockstep run ignores the
keyboard, the mouse and the gamepads, so touching them does not change the
frames. Courier, hero3d and boids also take `--seed=<n>`, which fixes their
random seed.

## Screenshots

`--shots=<dir>` with `--shot-frames=1,30,60` saves those rendered frames, the
first frame being 1, as `<dir>/frame_00001.png` and so on. The run quits a few
frames after the last one. A game saves a frame of its own choice with
`ctx.shot("name")`, which does nothing without `--shots`.

With `--lockstep` the engine draws every frame into an offscreen image of a
fixed size and saves that image, whatever the window or the monitor. The window
shows that image scaled to fit. The size is `--res=WxH` in points times
`--scale=<n>` in pixels per point. `Options.shot_scale` sets the default scale,
2, and `--lowdpi` makes it 1. A 1280 by 800 window at the default scale gives
2560 by 1600 shots. A game that sizes the image itself calls
`ctx.gfx.setFixedSize`. Only Metal does this in a window. On the other backends
the frame is drawn into the window and a shot has the size of the window, and
the run prints a message that says so.

## Offscreen runs

`--offscreen` renders on the GPU with no window and no display server. The
engine makes the device itself, draws every frame into an image of the shot
size and takes screenshots from that image. The run is lockstep even without
`--lockstep`, so a shot has the lockstep size, `--res` times `--scale`. The
run takes no input and plays no sound. It works on macOS with Metal and on
Linux with Vulkan. On OpenGL and Direct3D 11 the run prints why and opens a
window instead, and `ctx.mode` is then `.play`.

`app.Config.offscreen` asks for the same in code. Frames are `shot_size`
pixels, or `width` x `height` when it is not set. A check reads the frame
where it does in a window and gets the same pixels. An offscreen run needs no
display server, so it works on a locked screen and over ssh with `DISPLAY`
unset.

The editor runs offscreen too when a script or the editor check drives it, or
when `--shots` with `--shot-frames` ends the run after its last screenshot.
The image stands in for the window, and Dear ImGui, the Scene view and the
Game view are drawn into it. It has two pixels per point when the game asks
for `high_dpi` and one when it does not. An offscreen run takes no input, so an
editor session that nothing would end prints why and opens a window.

## Log levels

A passing check prints nothing. A failing one prints on stderr the measured
value, the limit and where, and exits with a code other than 0. Programs print
through `enginex.log`, at one of four levels:

| Level | What prints |
| --- | --- |
| `error` | Failures and anything broken: a file or a render graph that cannot load, a shader error, a scene that fails to reload. The default. |
| `warn` | And engine warnings: a particle emitter that gets fewer particles than it asks for, a navigation mesh that does not load. |
| `info` | And what the engine does: `editor: saved`, `ecs: N worker threads`, a skipped check. |
| `debug` | And every value a check measures, and the lines of a run that is expected to fail. |

`--verbosity=<level>` sets the level of a run, and an unknown level exits with
code 2 and lists the levels. The `ENGINEX_VERBOSITY` variable sets it too, and
the flag wins over the variable. `zig build -Dverbosity=debug <step>` sets the
variable for every run of the step.

A check prints its failures with `log.err` and its measurements with
`log.debug`. `log.result` does both:

```zig
{{#include ../../snippets/headless_and_ci.zig:check}}
```

A test that makes a check fail on purpose asserts that the error came.
`log.expectErr(.{ .contains = text })` makes `err` print the lines that contain
`text` as `XFAIL`, at `debug` only, and every other line as usual.
`log.endExpectedErr()` ends it and says whether such a line came:

```zig
{{#include ../../snippets/headless_and_ci.zig:expect}}
```

`log.expectedErrCount()` says how many such lines came so far.

## Rendered checks in CI

A rendered check needs a GPU. GitHub documents no GPU for its macOS runners,
and users report that they have no Metal device. engineX runs its own rendered
checks, `zig build test-rendered`, on a Linux machine with a GPU: offscreen
with Vulkan, and in windows on a headless Wayland server with OpenGL.
