#!/bin/sh
# Fails when a generated game's file is longer than its budget: a template that
# grows is doing by hand what the engine should do for it.
#
# usage: template-budget-test.sh <file> <max lines>
set -eu

file=$1
max=$2
lines=$(wc -l <"$file" | tr -d ' ')
if [ "$lines" -gt "$max" ]; then
    echo "template-budget: $file has $lines lines, the budget is $max" >&2
    exit 1
fi
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "template-budget: $file has $lines of $max lines"; fi
