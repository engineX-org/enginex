#!/bin/sh
# Fails unless a game builds against the package that a consumer fetches: the release archive of
# the files that build.zig.zon lists under `.paths` and nothing else.
#
# usage: package-test.sh <zig> <enginex cli> <engine checkout> <work dir>
set -eu

zig=$1
cli=$2
engine=$3
work=$4

here=$(cd "$(dirname "$0")" && pwd)
engine=$(cd "$engine" && pwd)
rm -rf "$work"
mkdir -p "$work"
sh "$here/engine-archive.sh" "$engine" "$work/release"

ENGINEX_ZIG=$zig "$cli" init --2d --force --release-base "$work/release" "$work/game"
cd "$work/game"
sh "$here/pin-test.sh" "$engine"
"$zig" build
./zig-out/bin/game --headless --frames=5
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "package-test: a game builds against the release archive of .paths"; fi
