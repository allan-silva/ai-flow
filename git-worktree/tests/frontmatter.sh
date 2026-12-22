#!/usr/bin/env bash
# Static checks of this skill's SKILL.md frontmatter, ai-flow.json and
# allowed-tools. The checks live in tests/frontmatter.sh at the root of the
# ai-flow repository (shared by every skill); the expectations specific to
# this skill are in tests/permissions.txt next to this file.
#
# Usage: bash tests/frontmatter.sh
# Exit: 0 all checks passed, 1 otherwise (also when run outside the ai-flow
# repository, e.g. from an installed copy, where the shared check is missing).
set -euo pipefail
exec </dev/null

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SHARED="$SKILL_DIR/../tests/frontmatter.sh"
[ -f "$SHARED" ] || {
  printf 'error: %s not found; run the tests from the ai-flow repository\n' "$SHARED" >&2
  exit 1
}
exec bash "$SHARED" "$SKILL_DIR"
