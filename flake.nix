{
  description = "Linux sysroots for cross-linking engineX from any host";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      # nixos-unstable dropped x86_64-darwin in 26.11.
      hosts = [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
      forHosts = f: nixpkgs.lib.genAttrs hosts f;

      # The libraries sokol links on Linux: X11 Xi Xcursor GL pulse pulse-simple, plus the
      # pkg-config dependencies of those (xcb, Xau, Xdmcp, Xext, Xfixes, Xrender, xorgproto).
      # vulkan-loader and vulkan-headers are for the Vulkan backend, the Linux default; sokol links
      # libvulkan instead of libGL there, and -Dbackend=gl links libGL. The headers are plain C and
      # also serve the Windows compile check.
      sysrootPkgs = tp: with tp; [
        libx11 libxi libxcursor xorgproto libxcb libxext libxfixes libxrender libxau libxdmcp
        libglvnd libpulseaudio vulkan-loader vulkan-headers
      ];

      sysroot = host: linuxSystem:
        let
          pkgs = nixpkgs.legacyPackages.${host};
          tp = nixpkgs.legacyPackages.${linuxSystem};
        in pkgs.symlinkJoin {
          name = "linux-sysroot-${linuxSystem}";
          paths = builtins.concatMap (p: [ (tp.lib.getLib p) (tp.lib.getDev p) ]) (sysrootPkgs tp);
        };

      checkLinux = host:
        let pkgs = nixpkgs.legacyPackages.${host}; in
        pkgs.writeShellApplication {
          name = "check-linux";
          runtimeInputs = [ pkgs.pkg-config ];
          text = ''
            # Cross-link the examples, ecs-bench, the enginex tool and the unit tests for Linux into
            # zig-out/linux-<arch>/ (the `linux-link` step).
            # Links the Vulkan variant; pass -Dbackend=gl to link the GL one instead.
            # Extra arguments go to zig build.
            for arch in x86_64 aarch64; do
              case $arch in
                x86_64) root=${sysroot host "x86_64-linux"} ;;
                aarch64) root=${sysroot host "aarch64-linux"} ;;
              esac
              echo "== $arch-linux-gnu with sysroot $root"
              PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$root/lib/pkgconfig:$root/share/pkgconfig" \
                zig build -Dtarget="$arch-linux-gnu" -Dlinux-sysroot="$root" \
                  --prefix "zig-out/linux-$arch" "$@" linux-link
            done
          '';
        };
    in {
      packages = forHosts (host: {
        linux-sysroot-x86_64 = sysroot host "x86_64-linux";
        linux-sysroot-aarch64 = sysroot host "aarch64-linux";
      });
      apps = forHosts (host: {
        check-linux = { type = "app"; program = "${checkLinux host}/bin/check-linux"; };
      });
      # `nix develop`: the pinned Zig (0.17.1) and pkg-config on every host. On Linux hosts it also
      # brings the X11, GL and PulseAudio development files sokol needs, so native builds link.
      # On macOS the shell has no C compiler wrapper and unsets NIX_CFLAGS_COMPILE and NIX_LDFLAGS:
      # Zig skips its macOS SDK lookup when either is set, and then cannot find Metal, AppKit and the
      # other frameworks sokol links.
      devShells = forHosts (host:
        let
          pkgs = nixpkgs.legacyPackages.${host};
          mkShell = if pkgs.stdenv.hostPlatform.isDarwin then pkgs.mkShellNoCC else pkgs.mkShell;
        in {
          default = mkShell {
            packages = [ pkgs.zig_0_17 pkgs.pkg-config pkgs.prek pkgs.shellcheck pkgs.actionlint pkgs.just ]
              ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux (sysrootPkgs pkgs ++ [ pkgs.vulkan-tools pkgs.vulkan-validation-layers ]);
            shellHook = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
              unset NIX_CFLAGS_COMPILE NIX_LDFLAGS
            '';
          };
        });
    };
}
