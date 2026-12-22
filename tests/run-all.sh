#!/usr/bin/env bash
# Runs every test of this repository: the shared frontmatter check, then each
# skill's tests/run.sh. Usage: bash tests/run-all.sh
# Exit: 0 when everything passed, 1 otherwise.
set -euo pipefail
exec </dev/null

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
failed=""

printf '# tests/frontmatter.sh\n'
bash "$REPO/tests/frontmatter.sh" || failed="$failed frontmatter"

for t in "$REPO"/*/tests/run.sh; do
  [ -f "$t" ] || continue
  skill="$(basename "$(dirname "$(dirname "$t")")")"
  printf '\n# %s/tests/run.sh\n' "$skill"
  bash "$t" || failed="$failed $skill"
done

if [ -n "$failed" ]; then
  printf '\nFAILED:%s\n' "$failed"
  exit 1
fi
printf '\nall tests passed\n'
