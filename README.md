# Courier on a Zig engine

A small 2D engine in Zig and a port of Chapter I of Courier onto it. The Godot
project in
`../game` is still the source of the art, audio and fonts. This build reads them
from there.

## Stack

| Part | Library |
|---|---|
| Window, input, audio device | sokol_app, sokol_audio |
| Rendering | sokol_gfx (Metal on macOS, D3D11 on Windows, GL on Linux), shaders cross-compiled by sokol-shdc |
| 2D physics | Box2D 3.2, character mover API |
| 3D physics | Jolt-shaped interface in `src/engine/physics3d.zig`, reference backend for now |
| Images, fonts, MP3 | stb_image, stb_truetype, dr_mp3 (vendored in `third_party/`) |

Zig 0.17.1 is required.

## Commands

Run these from this directory.

```sh
zig build run                                   # play
zig build test                                  # engine unit tests, autopilot (normal and sloppy), mech and jump probes
zig build run -- --headless --autopilot=full    # one regression run, exits 1 when a step gets stuck
zig build run -- --headless --probe=jump_probe  # jump heights, compared with the Godot build
zig build -Dgl=true run -- --autopilot=full --shots=/abs/dir   # windowed run that saves screenshots
zig build -Doptimize=ReleaseFast                # release binary in zig-out/bin/courier
```

`--seed=N` fixes the random seed. `--log=<file>` writes the autopilot trace.
`--assets=<dir>`
points at the Godot project when the binary does not run from `engine/`.

Screenshots need the GL backend because sokol_gfx has no image readback. The
default Metal
build prints a note and skips them.

## Layout

```
src/engine/    reusable engine: app loop, gfx, text, audio, input, physics2d, physics3d, fx
src/game/      Courier: level data, player, enemies, story, HUD, menus, autopilot
third_party/   single-header C libraries
```

The app loop runs physics at a fixed 60 Hz and interpolates rendering between
ticks, like Godot
with physics interpolation on. `Engine.time_scale` (hit-stop) scales the tick
delta, not the
tick rate, as in Godot.

A frame renders in this order. The background layer draws first. The world layer
draws into an
albedo target and a lit mask. Scene lights add into a light buffer, with hard
shadows from the
level rectangles. A composite pass applies the canvas tint and the lights. The
foreground layer,
the post shader and the glow chain follow. The HUD draws last on the swapchain.

## Input and gamepads

`src/engine/input.zig` has a generic action map. A game declares its own action enum and binds
keys, gamepad buttons and stick or trigger directions to each action:

```zig
const Act = enum { left, right, jump };
var map = engine.input.ActionMap(Act){};
map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
map.setDeadzone(.left, 0.3);
```

Call `map.update()` at the start of each physics tick. Then `pressed`, `justPressed`,
`justReleased`, `strength` and `axis(neg, pos)` behave like Godot's Input functions. Actions
listen to every connected pad. Courier's bindings are in `src/game/controls.zig`.

`src/engine/gamepad.zig` gives direct access to up to four pads with an Xbox layout. The engine
polls them once per tick and logs connects and disconnects. On macOS the backend is the
GameController framework, which supports Xbox, PlayStation and Switch Pro controllers over USB
or Bluetooth. Another platform needs one C function, `gp_native_poll` in
`src/engine/gamepad/gamepad_native.h`, and a line in `build.zig` to compile it.

## Plugging in Jolt

`physics3d.zig` defines `World3D` with the calls a Jolt backend needs: add and
remove bodies,
set and read positions and velocities, step, ray cast. The steps for adding the
Jolt backend
are at the top of that file. `zig build -Djolt=true` fails with a pointer to
those steps until
the backend exists.

## Differences from the Godot build

- Gamepads work on macOS only. Windows and Linux report no pads until a backend is written.
- Light shadows have hard edges. Godot filters them with PCF.
- Font weights are approximated. The Godot build selects weights 500 and 600
  from variable
  fonts. stb_truetype cannot select them, so the SDF text shader thickens the
  glyphs instead.
- Terrain roughness and foreground placement use a different random generator
  with the same
  seeds, so the exact shapes differ.
- Enemy bark labels use Cormorant instead of Godot's default theme font.
