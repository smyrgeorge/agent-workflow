#!/usr/bin/env bash
# The branch changes documentation only: Markdown files, docs/.
# 0: it does; 1: back to the docs agent, the other files named; 3: no diff to read.
set -uo pipefail
base="${MAIN_BRANCH:-main}"
files=$(git diff --name-only "$base...HEAD") || { echo "No diff against $base."; exit 3; }
others=$(printf '%s\n' "$files" | grep -v -E '(\.md$|^docs/|^$)')
if [ -n "$others" ]; then
  echo "Only documentation changes here; undo the changes to these (git checkout $base -- FILE):"
  printf '%s\n' "$others"
  exit 1
fi
