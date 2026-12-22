#!/usr/bin/env bash
# Shared helpers for the systemic-view skill scripts (refs.sh, show.sh).
#
# Both scripts are read-only: they never check out, pull, merge, commit or
# create worktrees. The only command that touches a repository is the
# `git fetch` in refs.sh, which updates remote-tracking refs only.
#
# Compatible with the bash 3.2 shipped on macOS and with Linux: no mapfile,
# no associative arrays, no GNU-only flags (no sed -i, grep -P, readlink -f,
# realpath, head -c on the output side).
#
# Exit code convention for every script:
#   0  ok
#   1  error
#   2  needs a decision from the user (the agent must stop and ask)

# No script reads stdin. Close it, so a redirection that Claude Code lets
# through without a prompt (e.g. `refs.sh app < <file in the working
# directory>`) cannot feed anything to git.
exec </dev/null

# Keep errexit inside $(...) on bash >= 4.4 (no-op on older bash).
shopt -s inherit_errexit 2>/dev/null || true

# Never let the user's environment redirect git to another repository, and
# never open an editor, pager or credential prompt.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR || true
export GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat PAGER=cat GIT_OPTIONAL_LOCKS=0

SV_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# ---------------------------------------------------------------- output ----

info() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

# die <message> [exit code, default 1]
die() {
  printf 'error: %s\n' "$1" >&2
  exit "${2:-1}"
}

# decision <message>: stop with exit 2 so the agent asks the user.
decision() {
  printf 'decision needed: %s\n' "$1" >&2
  exit 2
}

# ------------------------------------------------------------- app root ----

# resolve_app_root: sets APP_ROOT, the directory that holds the apps and
# .worktrees/. SYSTEMIC_APP_ROOT overrides it (used by the tests); otherwise
# the skill must be installed as <app-root>/.claude/skills/systemic-view.
resolve_app_root() {
  local skills claude
  if [ -n "${SYSTEMIC_APP_ROOT:-}" ]; then
    [ -d "$SYSTEMIC_APP_ROOT" ] || die "SYSTEMIC_APP_ROOT is not a directory: $SYSTEMIC_APP_ROOT"
    APP_ROOT="$(cd "$SYSTEMIC_APP_ROOT" && pwd -P)"
    return
  fi
  skills="$(dirname "$SV_SCRIPT_DIR")"
  claude="$(dirname "$skills")"
  if [ "$(basename "$skills")" = "skills" ] && [ "$(basename "$claude")" = ".claude" ]; then
    APP_ROOT="$(dirname "$claude")"
    return
  fi
  die "cannot find the app root: install the skill as <app-root>/.claude/skills/systemic-view (it is at $SV_SCRIPT_DIR)"
}

# ------------------------------------------------------------ validation ----

# validate_app <app>: <app> must be a folder directly under APP_ROOT that is
# the main checkout of a git repository. Sets APP, APP_DIR.
validate_app() {
  local app="$1" top
  [ -n "$app" ] || die "empty app name"
  case "$app" in
    -* | .* | */* | *'\'*) die "invalid app name '$app' (a folder name directly under $APP_ROOT)" ;;
  esac
  if ! printf '%s' "$app" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._-]*$'; then
    die "invalid app name '$app' (letters, digits, '.', '_' or '-')"
  fi
  [ -d "$APP_ROOT/$app" ] || die "app '$app' not found: $APP_ROOT/$app does not exist"
  APP_DIR="$(cd "$APP_ROOT/$app" && pwd -P)"
  [ -e "$APP_DIR/.git" ] || die "app '$app' is not a git repository (no $APP_DIR/.git)"
  top="$(git -C "$APP_DIR" rev-parse --show-toplevel 2>/dev/null)" ||
    die "app '$app' is not a git repository: $APP_DIR"
  top="$(cd "$top" && pwd -P)"
  [ "$top" = "$APP_DIR" ] || die "app '$app' is not the top of its git repository ($top)"
  APP="$app"
}

# validate_slug <slug>: kebab-case.
validate_slug() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$' ||
    die "invalid slug '$1' (kebab-case: lowercase letters, digits and '-')"
}

# ------------------------------------------------------------------- git ----

has_origin() { git -C "$APP_DIR" remote get-url origin >/dev/null 2>&1; }

ref_exists() { git -C "$APP_DIR" show-ref --verify --quiet "$1"; }

# base_branch: origin/HEAD, then "baseBranch" from <app>/.claude/worktree.json
# (the git-worktree config), then "main".
base_branch() {
  local b="" cfg="$APP_DIR/.claude/worktree.json"
  b="$(git -C "$APP_DIR" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$b" ]; then
    printf '%s\n' "${b#origin/}"
    return
  fi
  if [ -f "$cfg" ]; then
    b="$(sed -n 's/.*"baseBranch"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9._/-]*\)".*/\1/p' "$cfg" | head -n 1)"
  fi
  printf '%s\n' "${b:-main}"
}
