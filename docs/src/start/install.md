# Install

engineX needs the Zig version that `build.zig.zon` names as
`minimum_zig_version`, Zig {{#include ../zig-version.txt}} for the engine this
guide describes. `zig build` fetches every other dependency that
`build.zig.zon` lists.

## macOS

A macOS build draws with Metal. Zig takes Metal, AppKit and the other
frameworks from the macOS SDK, so install the Xcode command line tools with
`xcode-select --install`.

## Windows

Zig is the only requirement. A Windows build draws with Direct3D 11.

## Linux

A Linux build draws with Vulkan and links the X11, Xi, Xcursor, Vulkan and
PulseAudio libraries, so it needs their development packages. A build with
`-Dbackend=gl` links OpenGL in place of Vulkan and needs the GL development
package. On Debian and Ubuntu:

```sh
sudo apt install libx11-dev libxi-dev libxcursor-dev libvulkan-dev libpulse-dev
sudo apt install libgl-dev    # only for -Dbackend=gl
```

The engine reads gamepads from `/dev/input`, so the user needs read access to
the event nodes.

## The Nix shell

`flake.nix` has a dev shell for macOS on Apple silicon and for Linux on x86_64
and aarch64. `nix develop` gives Zig, pkg-config, just, prek, shellcheck,
actionlint and mdbook. On Linux it also brings the X11, GL, PulseAudio and
Vulkan libraries, `vulkan-tools` and the Vulkan validation layers, so a native
build links with no system packages.

```sh
nix develop
zig build courier
```

The [API reference](../../api/index.html) documents every public declaration
of the `enginex` module.
