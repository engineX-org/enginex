#!/bin/sh
set -eu

# Copies an executable and its assets folder to a new temporary folder and runs the copy from
# another working directory.
#   release-run.sh <exe> <assets-dir> [args...]

exe=$1
assets=$2
shift 2

copy=$(mktemp -d "${TMPDIR:-/tmp}/enginex-release-run.XXXXXX")
elsewhere=$(mktemp -d "${TMPDIR:-/tmp}/enginex-release-cwd.XXXXXX")
trap 'rm -rf "$copy" "$elsewhere"' EXIT

cp "$exe" "$copy/"
cp -R "$assets" "$copy/assets"
cd "$elsewhere"
"$copy/$(basename "$exe")" "$@"
