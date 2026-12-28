# Windows

Windows builds and runs on Direct3D 11, with XInput gamepads. There is no GPU
timer and no screenshot readback yet, and a run with `--offscreen` opens a
window, with a message that says why.

`-Dbackend=vulkan` is a compile check only. The Zig code compiles, but nothing
links or runs, since the cross setup has no Vulkan loader.

[Cross-compiling](cross-compiling.md) builds and links a Windows executable
from macOS or Linux.
