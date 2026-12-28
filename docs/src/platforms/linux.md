# Linux

Linux runs on X11 or Xwayland. It draws with Vulkan by default, or with OpenGL
4.3 for a GPU without Vulkan (`-Dbackend=gl`). Gamepads come through evdev,
from `/dev/input`. [Install](../start/install.md) lists the packages a build
links.

- A Vulkan build links `libvulkan` and a GL build links `libGL`. Both link
  X11, Xi, Xcursor and PulseAudio.
- The profiler's GPU timer uses Vulkan timestamp queries or GL timer queries.
- Screenshots read the window's image after the frame, so they include
  everything the frame drew, the profiler overlay too.
- `--offscreen` works with Vulkan: the engine makes a device with no surface
  and no swapchain and draws into an image of the shot size. With OpenGL the
  run opens a window instead, since a GL context needs one.

## Shipping

A shipping build for Linux links the libraries of a Linux sysroot from the
engine's flake, on macOS or Linux, and runs on glibc 2.38 or newer: Debian 13,
Ubuntu 24.04, Fedora 39, RHEL 10 and later, not Debian 12, Ubuntu 22.04 or
RHEL 9. The Vulkan build needs a Vulkan 1.3 loader and driver, the GL build
OpenGL 4.3. [Shipping
builds](../build/shipping.md#linux) has the commands and the libraries a
player needs.

## The window and vsync

sokol_app multiplies the window by `Xft.dpi / 96`. An app with `high_dpi =
false` is resized back at start, so a 1600 x 900 request stays 1600 x 900
pixels.

`vsync = false`, or `--no-vsync`, selects the immediate present mode on Vulkan.
Vulkan has only FIFO and immediate, no mailbox. On OpenGL the engine asks for
swap interval 0 and sets Mesa's `vblank_mode=0`. A 30 Hz display, such as a
capture dongle, caps vsynced runs at 33.3 ms a frame.

## Vulkan

sokol documents its Vulkan backend as experimental. In engineX everything
renders on it: the 2D and 3D graphs, the editor and its views, compute passes
and shader hot reload. The engine sets sokol's staging buffer for the transient
writes of a frame to 128 MiB. sokol's default of 16 MB drops sprites past
about 80000 a frame, with an error in the log.

## Software renderers

On OpenGL a software renderer, llvmpipe, softpipe or swrast, prints one
warning line that names it. Its pictures differ from a GPU's, and the engine's
rendered 3D checks fail with that reason.
