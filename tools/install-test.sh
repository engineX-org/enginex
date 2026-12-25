#!/bin/sh
# The path from a clean machine to a running game: install the CLI, `enginex init`, run the game.
# Fails unless `zig build install` installs only `enginex`, `init` pins the release archive, and
# the game builds and runs without building Jolt, Recast, FSR2 or meshoptimizer.
#
# usage: install-test.sh <zig> <engine checkout> <work dir> <installed file>...
# The installed files are the ones the install step declares: the executable and its debug-info file.
set -eu

zig=$1
engine=$2
work=$3
shift 3

here=$(cd "$(dirname "$0")" && pwd)
engine=$(cd "$engine" && pwd)
mkdir -p "$work"
work=$(cd "$work" && pwd)
rm -rf "$work"
mkdir -p "$work"

(cd "$engine" && "$zig" build install --prefix "$work/prefix" --cache-dir "$work/cache")
installed=$(cd "$work/prefix" && find . -type f | sort | tr '\n' ' ')
expected=$(for f in "$@"; do echo "./bin/$f"; done | sort | tr '\n' ' ')
if [ "$installed" != "$expected" ]; then
    echo "install: zig build install installed: $installed, expected: $expected" >&2
    exit 1
fi

sh "$here/engine-archive.sh" "$engine" "$work/release"
cd "$work"
ENGINEX_ZIG=$zig "$work/prefix/bin/enginex" init --2d --release-base "$work/release" my_game
cd my_game
sh "$here/pin-test.sh" "$engine"
"$zig" build run --summary all -- --headless --frames=5 >build.log 2>&1 || {
    cat build.log >&2
    echo "install: the game did not build and run" >&2
    exit 1
}
if grep -qi 'jolt\|recast\|fsr2\|meshopt' build.log; then
    grep -i 'jolt\|recast\|fsr2\|meshopt' build.log >&2
    echo "install: the build of the game touched a 3D library" >&2
    exit 1
fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "install: only enginex is installed, init pins the release, the game builds and runs"; fi
