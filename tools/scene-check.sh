#!/bin/sh
set -u

# Checks that every .scene file under examples/ and checks/ is what `--scene-fmt` writes for it, and
# lists the ones that are not. Run from the repository root.
#   scene-check.sh <dir> <exe> [<dir> <exe> ...]
# Each <exe> is the game that checks the files below <dir> (`<exe> --scene-check=<file>`). A scene file
# below no <dir> fails the check.

if [ $# -eq 0 ] || [ $(($# % 2)) -ne 0 ]; then
    echo "usage: scene-check.sh <dir> <exe> [<dir> <exe> ...]" >&2
    exit 2
fi

game_for() {
    scene=$1
    shift
    while [ $# -ge 2 ]; do
        case $scene in
        "$1"/*)
            printf '%s\n' "$2"
            return
            ;;
        esac
        shift 2
    done
}

total=0
stale=0
for file in $(find examples checks -name .enginex -prune -o -name '*.scene' -print | sort); do
    total=$((total + 1))
    exe=$(game_for "$file" "$@")
    if [ -z "$exe" ]; then
        echo "$file: no game checks this folder (add it to check-scenes in enginex-build/test.zig)" >&2
        stale=$((stale + 1))
    elif ! "$exe" --scene-check="$file" >&2; then
        stale=$((stale + 1))
    fi
done

if [ $total -eq 0 ]; then
    echo "scene check: found no .scene file under examples/ and checks/" >&2
    exit 1
fi
if [ $stale -ne 0 ]; then
    echo "scene check: $stale of $total scene files failed" >&2
    exit 1
fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "scene check: $total scene files ok"; fi
