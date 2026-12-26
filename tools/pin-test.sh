#!/bin/sh
# Fails unless the build.zig.zon of a generated game pins the release archive of the engine's
# version: an `enginex` dependency with a url that names v<version>.tar.gz and a hash, and no
# path and no branch.
#
# usage, in the game folder: pin-test.sh <engine checkout>
set -eu

engine=$1
version=$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$engine/build.zig.zon")
zon=build.zig.zon

grep -q '^        \.enginex = \.{$' "$zon" || { echo "pin: $zon has no enginex dependency" >&2; exit 1; }
grep -q "\.url = \".*v$version\.tar\.gz\"," "$zon" || { echo "pin: the enginex url does not name v$version.tar.gz" >&2; cat "$zon" >&2; exit 1; }
grep -q '\.hash = "[A-Za-z0-9._-]\{20,\}",' "$zon" || { echo "pin: the enginex dependency has no hash" >&2; exit 1; }
if grep -q 'git+\|\.path = \|refs/heads/\|#main\|/main\.tar\.gz' "$zon"; then
    echo "pin: $zon follows a branch or a path" >&2
    exit 1
fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "pin: engineX $version is pinned by archive and hash"; fi
