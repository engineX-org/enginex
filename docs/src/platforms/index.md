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

A build without `-Dbackend` uses the default backend of its target. A backend
that the target does not have stops the build with an error that names the
target's default. Consoles need sokol backends that are under NDA.

Fixed-size screenshots in a window are what a lockstep screenshot run takes:
the engine draws each frame into an image of a fixed size, so the shot does
not depend on the display. On the other backends a shot has the size of the
window, unless the run is offscreen. [Headless runs and CI](headless-and-ci.md)
explains both.
