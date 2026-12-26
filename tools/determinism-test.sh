#!/bin/sh
set -eu

first=$1
second=$2
first_shots=$(cd "$first" && find . -type f -name '*.png' | sed 's|^\./||' | sort)
second_shots=$(cd "$second" && find . -type f -name '*.png' | sed 's|^\./||' | sort)
if [ -z "$first_shots" ]; then
    echo "determinism: the first run saved no shots in $first" >&2
    exit 1
fi
differ=0
for shot in $first_shots; do
    if [ ! -f "$second/$shot" ]; then
        echo "determinism: $shot is missing from the second run" >&2
        differ=1
    elif ! cmp -s "$first/$shot" "$second/$shot"; then
        echo "determinism: $shot differs between the two runs" >&2
        differ=1
    fi
done
for shot in $second_shots; do
    if [ ! -f "$first/$shot" ]; then
        echo "determinism: $shot is missing from the first run" >&2
        differ=1
    fi
done
if [ "$differ" -ne 0 ]; then
    echo "determinism: the shots of the two runs are in $first and $second" >&2
    exit 1
fi
rm -rf "$first" "$second"
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "determinism: $(echo "$first_shots" | wc -l | tr -d ' ') shots are the same in both runs"; fi
