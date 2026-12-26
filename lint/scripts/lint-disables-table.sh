#!/usr/bin/env bash
# Prints a Markdown table of the `zlinter-disable` comments a pull request adds: a link to the line, the
# rules it disables and the reason after " - ". Prints nothing when the pull request adds none.
#
# usage: lint-disables-table.sh <base> <repo> <head-sha> [<head>]
#   <base>      the revision the pull request is compared with, such as origin/main
#   <repo>      owner/name, for the links
#   <head-sha>  the commit the links point at
#   <head>      the revision the pull request is, HEAD by default
#
# The text of a comment comes from the pull request, which can come from a fork: it goes into the table
# inside code spans, with pipes, backticks and line breaks taken out, and is cut at 300 characters.
set -euo pipefail

base=${1:?base}
repo=${2:?repo}
sha=${3:?head sha}
head=${4:-HEAD}

git diff -U0 --no-color "$base...$head" -- '*.zig' |
    awk -v repo="$repo" -v sha="$sha" '
        function clean(s) {
            gsub(/\r/, "", s)
            gsub(/\|/, "/", s)
            gsub(/`/, "\047", s)
            if (length(s) > 300) s = substr(s, 1, 300) "..."
            return s
        }
        /^\+\+\+ / { file = substr($0, 7); next }
        /^@@ / {
            split($3, hunk, ",")
            line = substr(hunk[1], 2) + 0
            next
        }
        /^\+/ {
            text = substr($0, 2)
            if (match(text, /\/\/[ \t]*zlinter-disable(-next-line|-current-line)?([ \t]|$)/)) {
                rest = substr(text, RSTART)
                sub(/^\/\/[ \t]*zlinter-disable(-next-line|-current-line)?[ \t]*/, "", rest)
                reason = ""
                at = index(rest, " - ")
                if (at > 0) {
                    reason = substr(rest, at + 3)
                    rest = substr(rest, 1, at - 1)
                } else if (substr(rest, 1, 2) == "- ") {
                    reason = substr(rest, 3)
                    rest = ""
                }
                if (rest == "") rest = "every rule"
                if (reason == "") reason = "no reason given"
                if (!printed) {
                    print "| Line | Rules | Reason |"
                    print "|---|---|---|"
                    printed = 1
                }
                printf "| [%s:%d](https://github.com/%s/blob/%s/%s#L%d) | `%s` | `%s` |\n", clean(file), line, repo, sha, file, line, clean(rest), clean(reason)
            }
            line++
        }
    '
