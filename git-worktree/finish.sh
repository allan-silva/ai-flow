#!/usr/bin/env bash
# finish.sh                  (run inside the worktree)
# finish.sh <type>/<name>    (run from the main repo or anywhere in the app)
# Only cleans up merged work. It never pushes and never opens a PR.
#   1. dirty tree                                  -> exit 2
#   2. read the PR state and head with gh (all PRs of the branch: OPEN, then
#      MERGED, then CLOSED)
#   3. MERGED, local HEAD == PR head or behind it  -> exit 2 asking for
#                                                     removal confirmation
#      MERGED, local has commits not in the PR     -> exit 2 listing them
#      OPEN                                        -> exit 2 "awaiting merge"
#      CLOSED                                      -> exit 2
#      no PR                                       -> exit 2
#   Removal is a separate script, remove.sh, so that Claude Code always asks
#   for permission before it runs.
#
# Exit: 0 ok, 1 error, 2 needs a decision.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

usage() { die "usage: finish.sh [<type>/<name>]   (to remove a merged worktree: remove.sh <type>/<name>)"; }

# ------------------------------------------------------------- check ----

finish_here() {
  local branch state
  require_worktree
  branch="$(current_branch)"
  BASE="$(base_branch)"
  [ "$branch" != "$BASE" ] || die "refusing to finish the base branch '$BASE'"

  if is_dirty; then
    git status --short
    decision "working tree has uncommitted changes; commit or stash them first"
  fi

  have gh || die "gh is not available; cannot check the PR. Nothing was pushed or removed."
  fetch_origin

  state="$(pr_state "$branch")"
  case "$state" in
    MERGED)
      check_head_matches_pr "$CUR_TOP" "$branch" "$(pr_head_oid "$branch")"
      merged_decision "$branch"
      ;;
    OPEN)
      decision "awaiting merge: PR for '$branch' is OPEN; nothing was pushed or removed. Run finish again after it is merged."
      ;;
    CLOSED)
      decision "PR for '$branch' was CLOSED without merging; nothing was pushed or removed"
      ;;
    *)
      decision "no PR found for '$branch'; finish only cleans up merged work and never pushes or opens PRs. Nothing was pushed or removed."
      ;;
  esac
}

# merged_decision <branch>: PR merged, nothing local would be lost. Ask for the
# removal confirmation (exit 2) with the exact command to run.
merged_decision() {
  local branch="$1" ignored note=""
  ignored="$(unexpected_ignored "$CUR_TOP")"
  if [ -n "$ignored" ]; then
    info "Git-ignored files that removal would delete:"
    printf '%s\n' "$ignored" | sed 's/^/  /'
    note="
WARNING: the worktree has the git-ignored files listed above (besides node_modules/, .venv/ and the copied env files); they would be deleted. remove.sh stops on them unless --discard-ignored is added, which needs its own confirmation."
  fi
  decision "PR for '$branch' is MERGED and every local commit is in it (nothing was pushed). Removal needs explicit confirmation. After the user confirms, run from the main repo:
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/remove.sh' '$branch'
This removes $CUR_TOP (git worktree remove, no --force), deletes the local branch with -D and prunes.$note"
}

# ------------------------------------------------------------------ main ----

resolve_context
case "$#:${1:-}" in
  0:) ;;
  1:-*) usage ;;
  1:*) enter_worktree "$1" ;;
  *) usage ;;
esac

finish_here
