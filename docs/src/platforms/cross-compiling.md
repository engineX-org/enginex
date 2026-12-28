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
the tools and the engine unit tests. Arguments after `--` go to `zig build`:
CI runs it with `-Doptimize=ReleaseSafe`, once per backend, so the shipping
build links for both CPUs with Vulkan and with GL.

By hand, with a sysroot at `$ROOT`:

```sh
PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$ROOT/lib/pkgconfig:$ROOT/share/pkgconfig" \
  zig build -Dtarget=x86_64-linux-gnu -Dlinux-sysroot="$ROOT" linux-link
```

Set `PKG_CONFIG_LIBDIR` as shown. Zig runs the host's pkg-config, and without
the restriction it can pick host libraries of the wrong format.

## The glibc floor

A build with `-Dlinux-sysroot` targets glibc 2.38, `sysroot_glibc` in
`enginex-build/game.zig`, unless `-Dtarget` names a version. That is the newest
glibc version a library of the sysroot needs, and so the oldest glibc the
player's machine can have: Debian 13, Ubuntu 24.04, Fedora 39, RHEL 10 and
later. [Shipping builds](../build/shipping.md#linux) lists what else the player
needs.

The floor comes from the nixpkgs that `flake.lock` pins. A build with
`-Dlinux-sysroot` reads the glibc versions that each library in the sysroot's
`lib` folder needs, and stops when one needs a newer glibc than
`sysroot_glibc`. When an update of `flake.lock` brings such a library, the
`linux-link` job of CI fails with a message such as:

```text
error: -Dlinux-sysroot: libvulkan.so.1 needs glibc 2.40, newer than sysroot_glibc (2.38) in enginex-build/game.zig. ...
```

The link itself stays checked too: lld fails on a library whose glibc imports
the target does not have.

To raise the floor, build the sysroot of each CPU with the new `flake.lock`
and set `sysroot_glibc` to the newest version that the messages name, or that
`objdump -T` lists:

```sh
nix build .#linux-sysroot-x86_64 -o linux-sysroot-x86_64
for f in linux-sysroot-x86_64/lib/*.so.*; do
  objdump -T "$f" | grep -o 'GLIBC_2\.[0-9.]*'
done | sort -V -u | tail -1
```

Do the same for `linux-sysroot-aarch64`, take the higher of the two, and update
the distributions named here and in [Shipping
builds](../build/shipping.md#linux).
