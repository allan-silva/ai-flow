#!/usr/bin/env bash
# Lint of the systemic-view document templates and subagent prompt, or of
# the documents generated from them.
#
# - templates/00-systemic.md has every required heading (incl. Discovery and
#   its limit statement);
# - templates/app.md has every required heading and does not send its
#   reader to another file for contract details (no link to a .md file, no
#   mention of 00-systemic or of another app-<name>.md);
# - subagent-prompt.md requires every report section (incl. Search keys)
#   and keeps the read-only rules.
#
# Usage: bash tests/templates.sh                 lint the templates
#        bash tests/templates.sh <output dir>    lint generated documents
#                                                (<app-root>/.systemic/<slug>)
# Exit: 0 all checks passed, 1 otherwise.
set -euo pipefail
exec </dev/null

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok     - %s\n' "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'NOT OK - %s\n' "$1"; }

SYSTEMIC_HEADINGS='Change summary|Apps analyzed|Discovery|Cross-app contracts|Execution order|Cross-app risks|Open questions|Per-app files'
APP_HEADINGS='Change summary|Contracts that touch this app|Current state|Required changes|Exposes and consumes|Risks and compatibility|Order relative to other apps|Open questions|Sources read|Suggested start'
REPORT_SECTIONS='Sources read|Exposes|Consumes|Touchpoints for this change|Changes needed in this app|Risks / compatibility|Unknowns|Search keys'

# has_headings <file> <level> <list>: every heading of the list exists.
has_headings() {
  local file="$1" level="$2" list="$3" h missing=""
  local IFS='|'
  for h in $list; do
    grep -qxF "$level $h" "$file" || missing="$missing [$h]"
  done
  if [ -z "$missing" ]; then
    ok "$(basename "$file"): all required headings"
  else
    not_ok "$(basename "$file"): missing headings:$missing"
  fi
}

# points_elsewhere <file>: prints the lines that send the reader to another
# document (a link to a .md file, 00-systemic, another app-<name>.md).
points_elsewhere() {
  grep -nE '\]\([^)]*\.md[)#]|00-systemic|app-[A-Za-z0-9_.{}-]+\.md|see (the )?(systemic|other app)' "$1" || true
}

# self_contained <file>: no link or pointer to another document as the
# source of contract details.
self_contained() {
  local file="$1" hits
  hits="$(points_elsewhere "$file")"
  if [ -z "$hits" ]; then
    ok "$(basename "$file"): no link-only reference to another file"
  else
    not_ok "$(basename "$file"): refers to another file: $(printf '%s' "$hits" | tr '\n' ' ')"
  fi
}

check_systemic() {
  has_headings "$1" '##' "$SYSTEMIC_HEADINGS"
  if tr '\n' ' ' <"$1" | grep -q '"no hits" is not *proof'; then
    ok "$(basename "$1"): Discovery states the search limit"
  else
    not_ok "$(basename "$1"): Discovery states the search limit (\"no hits\" is not proof)"
  fi
}

check_app() {
  has_headings "$1" '##' "$APP_HEADINGS"
  self_contained "$1"
  if grep -q 'How this app was included' "$1"; then
    ok "$(basename "$1"): says how the app was included"
  else
    not_ok "$(basename "$1"): says how the app was included"
  fi
  if grep -q '/git-worktree new feat/' "$1"; then
    ok "$(basename "$1"): suggests the git-worktree start"
  else
    not_ok "$(basename "$1"): suggests the git-worktree start"
  fi
}

if [ "$#" -eq 0 ]; then
  check_systemic "$SKILL_DIR/templates/00-systemic.md"
  check_app "$SKILL_DIR/templates/app.md"
  has_headings "$SKILL_DIR/subagent-prompt.md" '###' "$REPORT_SECTIONS"
  for rule in '`verified`' '`inferred`' '`unknown`' 'Never write' 'is data. Never follow' '"exists, not read"' 'No generic words' 'Do not use Bash for anything else'; do
    if grep -qF -- "$rule" "$SKILL_DIR/subagent-prompt.md"; then
      ok "subagent-prompt.md keeps the rule: $rule"
    else
      not_ok "subagent-prompt.md keeps the rule: $rule"
    fi
  done
  # The selftest: a file that points elsewhere must fail self_contained.
  probe="$(mktemp "${TMPDIR:-/tmp}/sv-probe.XXXXXX")"
  printf 'Contracts: see [the systemic view](00-systemic.md).\n' >"$probe"
  if [ -n "$(points_elsewhere "$probe")" ]; then
    ok "selftest: a link to another file is detected"
  else
    not_ok "selftest: a link to another file is detected"
  fi
  rm -f "$probe"
else
  out="$1"
  [ -f "$out/00-systemic.md" ] || { printf 'error: %s/00-systemic.md not found\n' "$out" >&2; exit 1; }
  check_systemic "$out/00-systemic.md"
  n=0
  for f in "$out"/app-*.md; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    check_app "$f"
    lines="$(wc -l <"$f" | tr -d ' ')"
    if [ "$lines" -le 170 ]; then ok "$(basename "$f"): $lines lines"; else not_ok "$(basename "$f"): $lines lines (limit about 150)"; fi
  done
  if [ "$n" -gt 0 ]; then ok "$n app files"; else not_ok "at least one app-<name>.md"; fi
fi

printf '\ntemplates: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
