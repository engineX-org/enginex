#!/bin/sh
set -eu

# Generates a 2D and a 3D game, builds each as a shipping build, scans the executable for paths of
# this machine and runs a copy of the build folder from elsewhere.
# A Linux shipping build links the libraries of a sysroot, so the arguments of `nix run .#check-linux`
# (`-Dlinux-sysroot=<dir>`) go in ENGINEX_ZIG_ARGS.
#   release-paths-test.sh <zig> <enginex-cli> <engine-dir> <work-dir> <scan-exe> <release-run.sh> <forbidden text>...

zig=$1
cli=$2
engine=$3
work=$4
scan=$5
runner=$6
shift 6

for dim in 2d 3d; do
    name=init_$dim
    dir=$work/$name
    rm -rf "$dir"
    "$cli" init "--$dim" --force --engine-path "$engine" "$dir"
    [ -f "$dir/src/$name.zon" ] && [ ! -e "$dir/src/render.zon" ] || { echo "release-paths: $name has the wrong render graph file" >&2; exit 1; }
    mkdir -p "$dir/src/materials"
    echo "embed-probe-7c1f2e9a" >"$dir/src/materials/embed_probe.material"
    # shellcheck disable=SC2086
    (cd "$dir" && "$zig" build -Doptimize=ReleaseSafe ${ENGINEX_ZIG_ARGS:-})
    grep -q "embed-probe-7c1f2e9a" "$dir/zig-out/bin/$name" || { echo "release-paths: $name does not embed a material added under src/materials" >&2; exit 1; }
    "$scan" "$@" "--forbid=$dir" "$dir/zig-out/bin/$name"
    [ -d "$dir/zig-out/bin/assets" ] || { echo "release-paths: $name installed no assets" >&2; exit 1; }
    sh "$runner" "$dir/zig-out/bin/$name" "$dir/zig-out/bin/assets" --headless --frames=5
    if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "release-paths: $name ok"; fi
    rm -rf "$dir"
done
