#!/usr/bin/env bash
# Static checks of the SKILL.md frontmatter and ai-flow.json.
#
# - Only keys Claude Code knows (a custom key such as `scope` can keep the
#   skill from being detected, issue #2); no disable-model-invocation.
# - allowed-tools pre-approves the non-destructive scripts only: no bare
#   `bash *` / `cd *`, nothing that matches remove.sh or `bash -c`, flags to
#   bash before the script, or another path ending in the same file name.
#   ($(...), backticks, <(...), redirections and newlines are refused by
#   Claude Code's own command parser, not by the rule: see the README.)
#
# Usage: bash tests/frontmatter.sh [path/to/SKILL.md]
# Exit: 0 all checks passed, 1 otherwise.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SKILL_MD="${1:-$SKILL_DIR/SKILL.md}"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'ok     - %s\n' "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'NOT OK - %s\n' "$1"; }

# Frontmatter: the lines between the first two `---` lines.
FRONT="$(awk 'NR==1 && /^---$/ {f=1; next} f && /^---$/ {exit} f' "$SKILL_MD")"
[ -n "$FRONT" ] && ok "SKILL.md has a frontmatter" || not_ok "SKILL.md has a frontmatter"

KNOWN='name|description|allowed-tools|disallowed-tools|disable-model-invocation|user-invocable|argument-hint|arguments|context|agent|paths|model'
unknown="$(printf '%s\n' "$FRONT" | grep -E '^[A-Za-z_-]+:' | cut -d: -f1 | grep -vxE "$KNOWN" || true)"
if [ -z "$unknown" ]; then
  ok "frontmatter uses only Claude Code keys"
else
  not_ok "frontmatter uses only Claude Code keys (unknown: $(printf '%s' "$unknown" | tr '\n' ' '))"
fi

if printf '%s\n' "$FRONT" | grep -q '^disable-model-invocation:'; then
  not_ok "frontmatter has no disable-model-invocation"
else
  ok "frontmatter has no disable-model-invocation"
fi

if grep -qE '"scope"[[:space:]]*:[[:space:]]*"root"' "$SKILL_DIR/ai-flow.json"; then
  ok "ai-flow.json declares scope root"
else
  not_ok "ai-flow.json declares scope root"
fi

# --- allowed-tools ----------------------------------------------------------------
# The allowed-tools block: its own line plus the indented list items below it.
BLOCK="$(printf '%s\n' "$FRONT" | awk '/^allowed-tools:/ {f=1; print; next} f && /^[^[:space:]]/ {exit} f')"
PATTERNS=()
while IFS= read -r p; do
  [ -n "$p" ] && PATTERNS+=("$p")
done < <(printf '%s\n' "$BLOCK" | grep -oE 'Bash\([^)]*\)' | sed -E 's/^Bash\((.*)\)$/\1/; s/:\*$/ */')

# matches <rule pattern> <command>: Claude Code rule semantics, where `*`
# matches any text (spaces included) and a trailing " *" also matches the
# bare command. Other glob characters are made literal.
matches() {
  local p="$1" cmd="$2"
  p="${p//\\/\\\\}"
  p="${p//\?/\\?}"
  p="${p//\[/\\[}"
  # shellcheck disable=SC2053 # $p is a pattern on purpose
  [[ $cmd == $p ]] && return 0
  [[ $p == *' *' ]] && [[ $cmd == ${p% \*} ]] && return 0
  return 1
}

matched_by_any() { # matched_by_any <command>: prints the first rule that matches it
  local p
  for p in ${PATTERNS[@]+"${PATTERNS[@]}"}; do
    if matches "$p" "$1"; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

D='${CLAUDE_SKILL_DIR}'
for p in ${PATTERNS[@]+"${PATTERNS[@]}"}; do
  case "$p" in
    'bash *' | 'bash*' | 'cd *' | 'cd*' | '*')
      not_ok "allowed-tools has no bare Bash($p)" ;;
  esac
done
if printf '%s\n' "$BLOCK" | grep -q 'remove\.sh'; then
  not_ok "allowed-tools does not name remove.sh"
else
  ok "allowed-tools does not name remove.sh"
fi

for cmd in \
  "bash \"$D/remove.sh\" \"feat/x\"" \
  "bash \"$D/remove.sh\" \"feat/x\" --discard-ignored" \
  "bash '$D/remove.sh' 'feat/x'" \
  "bash $D/remove.sh feat/x" \
  "bash -c \"echo test\"" \
  "bash -c 'bash \"$D/list.sh\"'" \
  "bash /tmp/evil.sh" \
  "bash \"/tmp/other/new.sh\" feat/x" \
  "bash -x \"$D/list.sh\"" \
  "bash -x \"$D/new.sh\" feat/x" \
  "bash --rcfile /tmp/rc \"$D/sync.sh\"" \
  "cd /tmp" \
  "rm -rf /tmp/x"; do
  if rule="$(matched_by_any "$cmd")"; then
    not_ok "not pre-approved: $cmd (matched by Bash($rule))"
  else
    ok "not pre-approved: $cmd"
  fi
done

# The safe actions must stay pre-approved, in the exact form SKILL.md uses.
for cmd in \
  "bash \"$D/new.sh\" \"feat/x\"" \
  "bash \"$D/list.sh\"" \
  "bash \"$D/sync.sh\"" \
  "bash \"$D/sync.sh\" \"feat/x\"" \
  "bash \"$D/finish.sh\"" \
  "bash \"$D/finish.sh\" \"feat/x\""; do
  if matched_by_any "$cmd" >/dev/null; then
    ok "pre-approved: $cmd"
  else
    not_ok "pre-approved: $cmd"
  fi
done

printf '\nfrontmatter: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
