#!/usr/bin/env bash
# Turns the summary at the end of a LuaCov report into a Markdown table, lowest coverage first.
set -euo pipefail

rows=$(awk '/^Summary$/ { found = 1 } found && NF == 4 && $4 ~ /%$/ { print $4 + 0, $1, $2, $2 + $3 }' "$1")
if ! grep -q ' Total ' <<< "$rows"; then
  echo "::error::$1 has no LuaCov summary." >&2
  exit 1
fi

awk '$2 == "Total" { printf "## Unit test coverage: %.1f%%\n\n%d of %d lines ran.\n\n", $1, $3, $4 }' <<< "$rows"
echo '| File | Coverage | Lines |'
echo '| --- | --- | --- |'
grep -v ' Total ' <<< "$rows" | sort -n | awk '{ printf "| `%s` | %.1f%% | %d of %d |\n", $2, $1, $3, $4 }'
