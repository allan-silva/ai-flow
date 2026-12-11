#!/usr/bin/env bash
# new.sh <type>/<name>
# Creates <top>/.worktrees/<app>/<type>-<name> on a new branch <type>/<name>
# started from origin/<base>, copies env files, installs dependencies and
# opens the folder in VS Code.
# Exit: 0 ok, 1 error, 2 folder or branch already exists.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

[ "$#" -eq 1 ] || die "usage: new.sh <type>/<name>   (types: $GWT_TYPES)"

resolve_context
validate_branch_arg "$1"

# The main repo is a read-only reference: only `git pull --ff-only` on base.
refresh_main_repo

# --- refuse to overwrite anything -------------------------------------------
if [ -e "$WT_DIR" ]; then
  decision "folder already exists: $WT_DIR (nothing was changed)"
fi
if ref_exists "refs/heads/$WT_BRANCH"; then
  decision "local branch '$WT_BRANCH' already exists (nothing was changed)"
fi

if ref_exists "refs/remotes/origin/$WT_BRANCH"; then
  decision "branch '$WT_BRANCH' already exists on origin (nothing was changed)"
fi

START="$(base_ref "$BASE")"

# --- create the worktree (the main repo's checkout is never touched) --------
mkdir -p "$WT_ROOT"
# --no-track: the new branch must not adopt origin/<base> as its upstream,
# otherwise it would look "published" to sync.sh and finish.sh.
git -C "$MAIN_REPO" worktree add --quiet --no-track -b "$WT_BRANCH" "$WT_DIR" "$START" ||
  die "git worktree add failed"
info "Created worktree $WT_DIR from $START"

# --- copy local files ---------------------------------------------------------
copy_one() {
  local rel="$1"
  case "$rel" in
    /* | .. | ../* | */.. | */../*)
      warn "skipping unsafe path in config 'copy': $rel"
      return 0
      ;;
  esac
  if [ ! -f "$MAIN_REPO/$rel" ]; then
    warn "not found in main repo, not copied: $rel"
    return 0
  fi
  if [ -e "$WT_DIR/$rel" ]; then
    warn "already present in worktree, not overwritten: $rel"
    return 0
  fi
  mkdir -p "$(dirname "$WT_DIR/$rel")"
  cp -p "$MAIN_REPO/$rel" "$WT_DIR/$rel"
  info "Copied $rel"
}

COPY_LIST=""
if has_config; then
  info "Using config $(config_file)"
fi
if has_config && config_has copy; then
  COPY_LIST="$(config_get copy)"
else
  # No config, or no 'copy' key: copy git-ignored .env* files (at any depth
  # outside ignored dirs). An explicit "copy": [] copies nothing.
  COPY_LIST="$(git -C "$MAIN_REPO" ls-files --others --ignored --exclude-standard --directory |
    while IFS= read -r f; do
      case "$f" in */) continue ;; esac
      case "$(basename "$f")" in .env*) printf '%s\n' "$f" ;; esac
    done)"
fi
if [ -n "$COPY_LIST" ]; then
  while IFS= read -r rel; do
    [ -n "$rel" ] && copy_one "$rel"
  done <<EOF
$COPY_LIST
EOF
else
  info "No files to copy"
fi

# --- install dependencies -----------------------------------------------------
# INSTALL_KIND: "cmd" runs $INSTALL as a command; "venv" installs
# requirements.txt into a local .venv. Kept apart from INSTALL so a user
# config value can never be mistaken for the built-in venv flow.
INSTALL=""
INSTALL_KIND="cmd"
if has_config; then
  INSTALL="$(config_get install | head -n 1)"
fi
if [ -z "$INSTALL" ]; then
  if [ -f "$WT_DIR/pnpm-lock.yaml" ]; then INSTALL="pnpm install"
  elif [ -f "$WT_DIR/bun.lockb" ] || [ -f "$WT_DIR/bun.lock" ]; then INSTALL="bun install"
  elif [ -f "$WT_DIR/yarn.lock" ]; then INSTALL="yarn install"
  elif [ -f "$WT_DIR/package-lock.json" ]; then INSTALL="npm ci"
  elif [ -f "$WT_DIR/uv.lock" ]; then INSTALL="uv sync"
  elif [ -f "$WT_DIR/poetry.lock" ]; then INSTALL="poetry install"
  elif [ -f "$WT_DIR/requirements.txt" ]; then
    INSTALL="pip install -r requirements.txt (into .venv)"
    INSTALL_KIND="venv"
  fi
fi

INSTALL_STATUS="skipped"
if [ -z "$INSTALL" ]; then
  warn "no installer detected (no config 'install' and no known lockfile); skipping install"
elif [ "$INSTALL_KIND" = "venv" ]; then
  # requirements.txt: install into a local .venv, never into the system Python.
  if have python3; then
    info "Running: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
    if (cd "$WT_DIR" && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt); then
      INSTALL_STATUS="ok"
    else
      INSTALL_STATUS="failed"
    fi
  else
    warn "requirements.txt found but python3 is not available; skipping install"
  fi
else
  # The install command is split on whitespace and run without a shell:
  # no eval, no pipes, no '&&'.
  read -r -a INSTALL_CMD <<<"$INSTALL"
  if have "${INSTALL_CMD[0]}"; then
    info "Running: $INSTALL"
    if (cd "$WT_DIR" && "${INSTALL_CMD[@]}"); then
      INSTALL_STATUS="ok"
    else
      INSTALL_STATUS="failed"
    fi
  else
    warn "'${INSTALL_CMD[0]}' is not installed; skipping: $INSTALL"
  fi
fi
if [ "$INSTALL_STATUS" = "failed" ]; then
  warn "install command failed; the worktree was created anyway"
fi

# --- open the editor ------------------------------------------------------------
if have code; then
  code "$WT_DIR" >/dev/null 2>&1 || warn "'code $WT_DIR' failed"
else
  warn "'code' is not on PATH; open the folder manually"
fi

info ""
info "Worktree: $WT_DIR"
info "Branch:   $WT_BRANCH (from $START)"
info "Install:  $INSTALL_STATUS${INSTALL:+ ($INSTALL)}"
# Claude Code loads project skills only from the launch directory, so the
# root skills in <top>/.claude/skills need --add-dir (see README).
if [ -d "$TOP/.claude/skills" ]; then
  info "Next:     cd '$WT_DIR' && claude --add-dir '$TOP'"
else
  info "Next:     cd '$WT_DIR' && claude"
fi
# The branch has no upstream until the first push (--no-track above), so a
# bare `git push` needs -u once. Only a tip: the git config is never changed.
if [ "$(git -C "$MAIN_REPO" config --get push.autoSetupRemote || true)" != "true" ]; then
  info "Tip:      first push with 'git push -u origin $WT_BRANCH' (or: git config --global push.autoSetupRemote true)"
fi
