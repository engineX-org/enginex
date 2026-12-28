#!/bin/sh
set -u

# Checks that every render graph file (a .zon with `.passes`) under examples/, checks/, docs/ and
# tools/ is what `--graph-fmt` writes for it, and lists the ones that are not. Run from the
# repository root.
#   graph-check.sh <2d exe> <3d exe>

if [ $# -ne 2 ]; then
    echo "usage: graph-check.sh <2d exe> <3d exe>" >&2
    exit 2
fi

total=0
stale=0
for file in $(find examples checks docs tools -name .enginex -prune -o -name .zig-cache -prune -o -name '*.zon' -print | sort); do
    grep -q '\.passes *=' "$file" || continue
    total=$((total + 1))
    exe=$1
    if grep -q '\.scene3d *=' "$file"; then exe=$2; fi
    if ! "$exe" --graph-check="$file" >&2; then
        stale=$((stale + 1))
    fi
done

if [ $total -eq 0 ]; then
    echo "graph check: found no render graph under examples/, checks/, docs/ and tools/" >&2
    exit 1
fi
if [ $stale -ne 0 ]; then
    echo "graph check: $stale of $total render graphs failed" >&2
    exit 1
fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "graph check: $total render graphs ok"; fi
