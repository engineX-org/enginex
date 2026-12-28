# macOS

macOS has every feature of the engine. It draws with Metal, reads gamepads
through the GameController framework, has the GPU timer of the profiler and
takes screenshots. Metal is the only backend on macOS.

- `vsync = false`, or `--no-vsync`, turns off the display sync of the Metal
  layer. With `unthrottled = true` as well, frames render continuously
  instead of once per display refresh, for benchmarks.
- `--offscreen` renders with no window: the engine makes the Metal device
  itself and draws into an image of the shot size.
- A lockstep run draws every frame into an image of a fixed size, also in a
  window, so its screenshots do not depend on the display.

[Install](../start/install.md) lists what a Mac needs to build.
[Headless runs and CI](headless-and-ci.md) explains lockstep and offscreen
runs.
