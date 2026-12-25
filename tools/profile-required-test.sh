#!/bin/sh
# Fails unless a game whose build.zig leaves out `.profile` stops at configure
# time with the message that names both profiles.
#
# usage: profile-required-test.sh <zig> <generated game dir>
set -eu

zig=$1
dir=$2

cd "$dir"
grep -v '\.profile = ' build.zig >build.zig.new
if cmp -s build.zig build.zig.new; then
    echo "profile-required: build.zig has no .profile line to remove" >&2
    exit 1
fi
mv build.zig.new build.zig

if "$zig" build >out.txt 2>&1; then
    echo "profile-required: a game without .profile built" >&2
    exit 1
fi
for want in 'GameOptions.profile is required' '.profile = .@"2d"' '.profile = .@"3d"'; do
    if ! grep -qF -- "$want" out.txt; then
        echo "profile-required: the build error lacks: $want" >&2
        cat out.txt >&2
        exit 1
    fi
done
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "profile-required: a game without .profile stops with the message"; fi
