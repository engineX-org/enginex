#!/bin/sh
set -eu

zig=$1
cli=$2
engine=$3
work=$4
name=$(basename "$work")

fail() {
    echo "smaa-detect: FAIL $*" >&2
    exit 1
}

has_smaa_package() {
    for d in zig-pkg/smaa-*; do
        [ -e "$d" ] && return 0
    done
    return 1
}

# A global cache that already holds the package unpacks it into zig-pkg without being asked, so the
# check needs an empty one.
global_cache="$work-cache"
rm -rf "$work" "$global_cache"
export ZIG_GLOBAL_CACHE_DIR="$global_cache"
"$cli" init --2d --force --engine-path "$engine" "$work"
cd "$work"
graph=src/$name.zon
grep -q '"builtin:fxaa"' "$graph" || fail "the template graph has no fxaa pass to switch"

"$zig" build
has_smaa_package && fail "a game without an smaa pass fetched the smaa package"
./zig-out/bin/"$name" --headless --frames=5

sed 's/\.effect = "builtin:fxaa"/.effect = "builtin:smaa"/' "$graph" >"$graph.new"
mv "$graph.new" "$graph"
grep -q '"builtin:smaa"' "$graph" || fail "the graph was not changed"

./zig-out/bin/"$name" --headless --frames=5 --verbosity=warn >old.log 2>&1 || fail "the build without SMAA could not run a graph with an smaa pass: $(cat old.log)"
grep -q 'SMAA is not in this build: rebuild to use it' old.log || fail "the build without SMAA did not warn: $(cat old.log)"

"$zig" build
has_smaa_package || fail "adding an smaa pass to a graph did not fetch the smaa package"
./zig-out/bin/"$name" --headless --frames=5 --verbosity=warn >new.log 2>&1 || fail "the rebuilt game failed: $(cat new.log)"
if grep -q 'SMAA is not in this build' new.log; then fail "the rebuilt game still warns that SMAA is missing"; fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "smaa-detect: ok"; fi
