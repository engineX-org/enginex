# Cross-compiling

## Compile checks

`zig build check-cross` compiles the engine, the examples and the engine unit
tests for other targets, on any host, without running them:

| Target | Backends | Result |
| --- | --- | --- |
| `x86_64-windows-gnu` | Direct3D 11 | Linked executables |
| `x86_64-linux-gnu` | Vulkan and OpenGL | Zig objects, not linked |
| `aarch64-linux-gnu` | Vulkan and OpenGL | Zig objects, not linked |

It ignores `-Dbackend` and does not need Nix. `zig build check-cross-c`
compiles sokol's C sources for Linux, with Vulkan and with GL, and for Windows
with Vulkan too when given `-Dbackend=vulkan`. It needs the Linux headers
`GL/gl.h`, `vulkan/vulkan.h`, `pulse/simple.h` and the X11 ones, so it fails on
a host without a Linux sysroot.

## Linking for Linux with Nix

Linking for Linux needs the X11, Xi, Xcursor, PulseAudio and Vulkan or GL
libraries. On a Mac, or any host without them, `flake.nix` builds a sysroot per
CPU from the prebuilt Linux packages on cache.nixos.org, so no Linux builder is
needed:

```sh
nix run .#check-linux                   # links into zig-out/linux-x86_64 and zig-out/linux-aarch64
nix run .#check-linux -- -Dbackend=gl   # the same with OpenGL
nix build .#linux-sysroot-x86_64        # or linux-sysroot-aarch64, to get the prefix yourself
```

`check-linux` runs the `linux-link` step for both CPUs. It links every example,
the tools and the engine unit tests. By hand, with a sysroot at `$ROOT`:

```sh
PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$ROOT/lib/pkgconfig:$ROOT/share/pkgconfig" \
  zig build -Dtarget=x86_64-linux-gnu -Dlinux-sysroot="$ROOT" linux-link
```

Set `PKG_CONFIG_LIBDIR` as shown. Zig runs the host's pkg-config, and without
the restriction it can pick host libraries of the wrong format.
