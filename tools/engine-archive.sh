#!/bin/sh
# Writes the release archive of the engine at <engine checkout> to <out dir>/v<version>.tar.gz: the
# files that build.zig.zon lists under `.paths`, below one folder, as a GitHub tag archive is laid out.
# `enginex init --release-base <out dir>` pins it like the archive of a real tag.
#
# usage: engine-archive.sh <engine checkout> <out dir>
set -eu

engine=$1
out=$2

version=$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$engine/build.zig.zon")
[ -n "$version" ] || {
    echo "engine-archive: build.zig.zon has no .version" >&2
    exit 1
}

rm -rf "$out"
stage="$out/stage/enginex-$version"
mkdir -p "$stage"
sed -n '/^    \.paths = \.{/,/^    },/p' "$engine/build.zig.zon" | grep -E '^[[:space:]]+"' | tr -d ' ",' >"$out/paths.txt"
[ -s "$out/paths.txt" ] || {
    echo "engine-archive: build.zig.zon lists no .paths" >&2
    exit 1
}
while read -r p; do
    mkdir -p "$stage/$(dirname "$p")"
    cp -R "$engine/$p" "$stage/$p"
done <"$out/paths.txt"
tar -czf "$out/v$version.tar.gz" -C "$out/stage" "enginex-$version"
rm -rf "$out/stage"
