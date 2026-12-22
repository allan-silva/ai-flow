#!/usr/bin/env bash
# Static checks of every skill's SKILL.md frontmatter and ai-flow.json.
#
# For each skill (a folder one level below the repository root that holds a
# SKILL.md), or for the skill folders given as arguments:
#
# - Only keys Claude Code knows (a custom key such as `scope` can keep the
#   skill from being detected, issue #2); no disable-model-invocation; `name`
#   equals the folder name; `description` is not empty.
# - ai-flow.json exists and declares `"scope": "root"` or `"scope": "app"`.
# - allowed-tools is narrow: every entry has the exact form
#   Bash(bash "${CLAUDE_SKILL_DIR}/<script>.sh") or the same with ` *`, the
#   script exists and is not the shared lib.sh. No other tool, no bare
#   `bash *` / `cd *`.
# - Generic commands that must never be pre-approved, for every script of the
#   skill: `bash -c`, flags to bash before the script (`-x`, `--rcfile`), an
#   environment-variable prefix (`BASH_ENV=...`), a look-alike path ending in
#   the same file name, plus `cd`, `rm -rf` and an unrelated script.
# - Skill-specific expectations from <skill>/tests/permissions.txt, one per
#   line: `allow <command>` must match a rule, `deny <command>` must not.
#   `${CLAUDE_SKILL_DIR}` is written literally there, as in the rules.
#   ($(...), backticks, <(...), redirections and newlines are refused by
#   Claude Code's own command parser, not by the rule: see the README.)
#
# Usage: bash tests/frontmatter.sh [<skill dir>...]
# Exit: 0 all checks passed, 1 otherwise.
set -euo pipefail
exec </dev/null

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PASS=0
FAIL=0
SKILL=""

ok() { PASS=$((PASS + 1)); printf 'ok     - %s: %s\n' "$SKILL" "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'NOT OK - %s: %s\n' "$SKILL" "$1"; }

KNOWN='name|description|allowed-tools|disallowed-tools|disable-model-invocation|user-invocable|argument-hint|arguments|context|agent|paths|model'
D='${CLAUDE_SKILL_DIR}'
RULE_RE='^Bash\(bash "\$\{CLAUDE_SKILL_DIR\}/[A-Za-z0-9_-]+\.sh"( \*)?\)$'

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

PATTERNS=()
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

expect_denied() {
  local rule
  if rule="$(matched_by_any "$1")"; then
    not_ok "not pre-approved: $1 (matched by Bash($rule))"
  else
    ok "not pre-approved: $1"
  fi
}

expect_allowed() {
  if matched_by_any "$1" >/dev/null; then
    ok "pre-approved: $1"
  else
    not_ok "pre-approved: $1"
  fi
}

check_skill() {
  local dir="$1" md front unknown name desc block items item script p
  SKILL="$(basename "$dir")"
  md="$dir/SKILL.md"
  PATTERNS=()

  # Frontmatter: the lines between the first two `---` lines.
  front="$(awk 'NR==1 && /^---$/ {f=1; next} f && /^---$/ {exit} f' "$md")"
  if [ -n "$front" ]; then ok "SKILL.md has a frontmatter"; else not_ok "SKILL.md has a frontmatter"; fi

  unknown="$(printf '%s\n' "$front" | grep -E '^[A-Za-z_-]+:' | cut -d: -f1 | grep -vxE "$KNOWN" || true)"
  if [ -z "$unknown" ]; then
    ok "frontmatter uses only Claude Code keys"
  else
    not_ok "frontmatter uses only Claude Code keys (unknown: $(printf '%s' "$unknown" | tr '\n' ' '))"
  fi

  if printf '%s\n' "$front" | grep -q '^disable-model-invocation:'; then
    not_ok "frontmatter has no disable-model-invocation"
  else
    ok "frontmatter has no disable-model-invocation"
  fi

  name="$(printf '%s\n' "$front" | sed -n 's/^name:[[:space:]]*//p' | head -n 1)"
  if [ "$name" = "$SKILL" ]; then ok "name equals the folder name"; else not_ok "name equals the folder name (got '$name')"; fi
  desc="$(printf '%s\n' "$front" | sed -n 's/^description:[[:space:]]*//p' | head -n 1)"
  if [ -n "$desc" ]; then ok "description is not empty"; else not_ok "description is not empty"; fi

  if [ -f "$dir/ai-flow.json" ] &&
    grep -qE '"scope"[[:space:]]*:[[:space:]]*"(root|app)"' "$dir/ai-flow.json"; then
    ok "ai-flow.json declares scope root or app"
  else
    not_ok "ai-flow.json declares scope root or app"
  fi

  # --- allowed-tools --------------------------------------------------------------
  # The allowed-tools block: its own line plus the indented lines below it.
  block="$(printf '%s\n' "$front" | awk '/^allowed-tools:/ {f=1; print; next} f && /^[^[:space:]]/ {exit} f')"
  # Entries: list items, or an inline value on the allowed-tools line.
  items="$(printf '%s\n' "$block" | sed -n -e 's/^allowed-tools:[[:space:]]*//p' -e 's/^[[:space:]]*-[[:space:]]*//p' | grep -v '^$' || true)"
  if [ -n "$items" ]; then
    while IFS= read -r item; do
      if ! printf '%s\n' "$item" | grep -Eq "$RULE_RE"; then
        not_ok "allowed-tools entry has the form Bash(bash \"\${CLAUDE_SKILL_DIR}/<script>.sh\"[ *]): $item"
        # Still count a wider Bash rule, so the deny checks show what it opens.
        case "$item" in Bash\(*\)) PATTERNS+=("$(printf '%s\n' "$item" | sed -E 's/^Bash\((.*)\)$/\1/; s/:\*$/ */')") ;; esac
        continue
      fi
      p="$(printf '%s\n' "$item" | sed -E 's/^Bash\((.*)\)$/\1/')"
      script="$(printf '%s\n' "$p" | sed -E 's|^bash "\$\{CLAUDE_SKILL_DIR\}/([^"]+)".*$|\1|')"
      if [ "$script" = "lib.sh" ]; then
        not_ok "allowed-tools does not name the shared lib.sh"
      elif [ -f "$dir/$script" ]; then
        ok "allowed-tools entry is narrow and its script exists: $item"
      else
        not_ok "allowed-tools script exists: $script"
      fi
      PATTERNS+=("$p")
    done <<EOF
$items
EOF
  fi

  # Generic commands that must never be pre-approved, for every script.
  for script in "$dir"/*.sh; do
    [ -f "$script" ] || continue
    script="$(basename "$script")"
    expect_denied "bash -c 'bash \"$D/$script\"'"
    expect_denied "bash -x \"$D/$script\""
    expect_denied "bash --rcfile /tmp/rc \"$D/$script\""
    expect_denied "BASH_ENV=/tmp/x bash \"$D/$script\""
    expect_denied "bash \"/tmp/other/$script\""
    expect_denied "bash /tmp/other/$script"
  done
  expect_denied "bash \"$D/lib.sh\""
  expect_denied "bash -c \"echo test\""
  expect_denied "bash /tmp/evil.sh"
  expect_denied "cd /tmp"
  expect_denied "rm -rf /tmp/x"

  # Skill-specific expectations.
  if [ -f "$dir/tests/permissions.txt" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        '' | '#'*) ;;
        'allow '*) expect_allowed "${line#allow }" ;;
        'deny '*) expect_denied "${line#deny }" ;;
        *) not_ok "permissions.txt line starts with allow/deny: $line" ;;
      esac
    done <"$dir/tests/permissions.txt"
  elif [ -n "$items" ]; then
    not_ok "tests/permissions.txt lists the expected allow/deny commands"
  fi
}

if [ "$#" -gt 0 ]; then
  for d in "$@"; do
    [ -f "$d/SKILL.md" ] || { printf 'error: no SKILL.md in %s\n' "$d" >&2; exit 1; }
    check_skill "$(cd "$d" && pwd -P)"
  done
else
  found=0
  for md in "$REPO"/*/SKILL.md; do
    [ -f "$md" ] || continue
    found=1
    check_skill "$(dirname "$md")"
  done
  [ "$found" = 1 ] || { printf 'error: no */SKILL.md under %s\n' "$REPO" >&2; exit 1; }
fi

printf '\nfrontmatter: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
