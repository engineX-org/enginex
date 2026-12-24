#!/bin/sh
# Fails unless a game builds against the package that a consumer fetches: the files that
# build.zig.zon lists under `.paths` and nothing else.
#
# usage: package-test.sh <zig> <enginex cli> <engine checkout> <work dir>
set -eu

zig=$1
cli=$2
engine=$3
work=$4

rm -rf "$work"
mkdir -p "$work/package"
sed -n '/^    \.paths = \.{/,/^    },/p' "$engine/build.zig.zon" | grep -E '^[[:space:]]+"' | tr -d ' ",' >"$work/paths.txt"
[ -s "$work/paths.txt" ] || {
    echo "package-test: build.zig.zon lists no .paths" >&2
    exit 1
}
while read -r p; do
    mkdir -p "$work/package/$(dirname "$p")"
    cp -R "$engine/$p" "$work/package/$p"
done <"$work/paths.txt"

"$cli" init --2d --force --engine-path "$work/package" "$work/game"
cd "$work/game"
"$zig" build
./zig-out/bin/game --headless --frames=5
echo "package-test: a game builds against the files of .paths"
