#!/bin/sh
set -eu

# Runs an editor session from a working directory that is not the project folder and checks that the
# session wrote there nothing and wrote a file in the project folder instead.
#   editor-cwd-test.sh <exe> <cwd> <project-dir> <written-file> [args...]
# <cwd> is a folder to run in, or "-" for a new empty one. <written-file> is relative to <project-dir>.

absolute() {
    case $1 in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "$PWD" "$1" ;;
    esac
}

exe=$(absolute "$1")
project=$(absolute "$3")
written=$project/$4
cwd=$2
shift 4

made=
if [ "$cwd" = "-" ]; then
    cwd=$(mktemp -d "${TMPDIR:-/tmp}/enginex-editor-cwd.XXXXXX")
    made=$cwd
fi
trap '[ -z "$made" ] || rm -rf "$made"' EXIT

rm -f "$written"
cd "$cwd"
before=$(ls -A)
"$exe" "$@"
after=$(ls -A)
if [ "$before" != "$after" ]; then
    echo "editor cwd: the session changed the working directory $cwd:" >&2
    echo "$after" >&2
    exit 1
fi
[ -f "$written" ] || { echo "editor cwd: the session did not write $written" >&2; exit 1; }
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "editor cwd: ok"; fi
