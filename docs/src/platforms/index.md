# Platform matrix

| | macOS | Windows | Linux |
| --- | --- | --- | --- |
| Default backend | Metal | Direct3D 11 | Vulkan |
| Other backends | none | `-Dbackend=vulkan` compiles, but does not link or run | OpenGL 4.3 with `-Dbackend=gl`, for a GPU without Vulkan |
| Gamepads | GameController framework | XInput | evdev, from `/dev/input` |
| GPU timer in the profiler | yes | no | yes, with Vulkan timestamp queries or GL timer queries |
| Screenshots | yes | no | yes |
| Offscreen runs, with no window | yes | no | with Vulkan only |
| Fixed-size screenshots in a window | yes | no | no |

Each system has a page with its requirements and limits:
[macOS](macos.md), [Windows](windows.md) and [Linux](linux.md).
[Cross-compiling](cross-compiling.md) builds for Windows and Linux from any
host.

Fixed-size screenshots in a window are what a lockstep screenshot run takes:
the engine draws each frame into an image of a fixed size, so the shot does
not depend on the display. On the other backends a shot has the size of the
window, unless the run is offscreen. [Headless runs and CI](headless-and-ci.md)
explains both.

## Graphics backends

`-Dbackend=<name>` picks the backend: `metal`, `d3d11`, `vulkan` or `gl`. A
build without it uses the default backend of its target. A backend that the
target does not have, such as `gl` on macOS or `metal` on Linux, stops the
build with an error that names the target's default.

The engine needs compute shaders with four storage images per stage. Every
backend above has them, Direct3D 11 from feature level 11.0. A device without
them prints the reason and exits at start. The build compiles every shader for
every backend, SPIR-V included, so one shader build serves them all. SDFGI
needs Metal or Vulkan.

## User data

`app.Config.app_name` names the folder where a game keeps its settings:

| System | Folder |
| --- | --- |
| macOS | `~/Library/Application Support/<app>` |
| Windows | `%APPDATA%\<app>` |
| Linux | `$XDG_CONFIG_HOME/<app>` when the variable is an absolute path, else `~/.config/<app>` |

## Other platforms

Consoles need sokol backends, which are under NDA, and platform files. The
code that differs by system is in small backend files: `src/platform/` for
threads and user data paths, `src/gamepad/` and `src/profiler/gpu_timer_*`. A
system without a threads or user data backend fails to compile with an error
that names the file to extend. Gamepads and the GPU timer fall back to stubs
that do nothing.
