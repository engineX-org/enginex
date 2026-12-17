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
zig build run -- --autopilot=full --shots=/abs/dir   # windowed run that saves screenshots
zig build -Doptimize=ReleaseFast bench          # headless profile report in zig-out/bench/headless.json
zig-out/bin/bench-compare a.json b.json         # compare two reports, exit 1 on regression
zig build -Doptimize=ReleaseFast                # release binary in zig-out/bin/courier
zig build -Doptimize=ReleaseFast ecs-bench      # ECS benchmark report in zig-out/bench/ecs.json
zig build test-ecs                              # only the ECS tests, both entity widths
```

`--seed=N` fixes the random seed. `--log=<file>` writes the autopilot trace.
`--assets=<dir>`
points at the Godot project when the binary does not run from `engine/`.

Screenshots work on Metal (offscreen copy plus blit readback) and on the GL build.

F3 toggles the profiler overlay. `-Dprofile=false` compiles the profiler out. `--bench=<out.json>`
with `--frames=N` and `--warmup=N` writes a report; see `src/engine/profiler.zig`.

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

## ECS

`src/engine/ecs/` is an archetype ECS with a worker pool, exported as `engine.ecs`.

```zig
var world = try ecs.World.init(alloc, .{ .threads = null }); // null = cpu count - 1 workers
defer world.deinit();
const e = world.spawn(.{ Position{ ... }, Velocity{ ... } });
world.addSystem(.update, move); // fn move(q: ecs.Query(.{ *Position, Velocity }), time: ecs.Res(Time)) void
world.update(dt);
```

- Components are plain structs. Zero-sized structs are tags and take no storage.
- Rows live in 16 KiB chunks with one column per component. Chunks are the unit of parallel work.
- `world.query(.{ *Position, Velocity })` makes a query. In a system the query is a parameter. `q.each(f)`,
  `q.chunks()` and `q.parEach(f)` iterate it. `parEach` splits chunks across workers.
- `ecs.Lookup(.{ *Health, Transform })` is a system parameter for access by entity. A system that
  takes `*World` is exclusive and runs alone.
- Systems and `parEach` callbacks change structure through `*ecs.Commands`. The world applies the
  records after each phase in system and chunk order, so a run does not depend on thread timing.
- Systems that touch the same component or resource in conflicting ways run in registration order.
  The others run in parallel.
- Script components with `start`, `update` or `onDestroy` hooks run on the calling thread after
  the `.update` systems.
- `-Dentity64=true` widens entity handles from 20+12 bits (u32) to 32+32 bits (u64).
- Zones `ecs.*` appear in profiler reports. Call `sokol.time.setup()` first when no app loop does.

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
