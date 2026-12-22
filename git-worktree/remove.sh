#!/usr/bin/env bash
# remove.sh <type>/<name> [--discard-ignored]
#   Run from the main repo, only after the user explicitly confirmed the
#   removal. This script is deliberately NOT pre-approved in SKILL.md
#   allowed-tools, so Claude Code asks for permission before it runs.
#   Re-checks: clean tree, PR merged, HEAD == PR head (or behind it), no unexpected
#   git-ignored files (unless --discard-ignored); then git worktree remove
#   (no --force), git branch -D <branch>, git worktree prune.
#
# Exit: 0 ok, 1 error, 2 needs a decision.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

usage() { die "usage: remove.sh <type>/<name> [--discard-ignored]   (from the main repo, after confirmation)"; }

remove_worktree() {
  local branch="$1" discard_ignored="${2:-0}" path cwd state ignored
  validate_branch_arg "$branch"
  BASE="$(base_branch)"
  [ "$WT_BRANCH" != "$BASE" ] || die "refusing to remove the base branch '$BASE'"

  path="$(worktree_path_for_branch "$WT_BRANCH")"
  [ -n "$path" ] || die "no worktree has branch '$WT_BRANCH' checked out"
  [ "$path" != "$MAIN_REPO" ] || die "'$WT_BRANCH' is checked out in the main repo; refusing"
  path="$(cd "$path" && pwd -P)"

  cwd="$(pwd -P)"
  case "$cwd/" in
    "$path"/*)
      decision "cannot remove the worktree this command runs in. Return to the main repo first:
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/remove.sh' '$WT_BRANCH'"
      ;;
  esac

  if is_dirty "$path"; then
    git -C "$path" status --short
    decision "worktree $path has uncommitted changes; nothing was removed"
  fi

  have gh || die "gh is not available; cannot confirm the PR is merged"
  state="$(cd "$MAIN_REPO" && pr_state "$WT_BRANCH")"
  [ "$state" = "MERGED" ] ||
    decision "PR for '$WT_BRANCH' is not merged (state: ${state:-no PR}); nothing was removed"

  # Commits made after the merge would be lost by branch -D.
  check_head_matches_pr "$path" "$WT_BRANCH" "$(cd "$MAIN_REPO" && pr_head_oid "$WT_BRANCH")"

  # git worktree remove also deletes git-ignored files (local DBs, notes).
  ignored="$(unexpected_ignored "$path")"
  if [ -n "$ignored" ] && [ "$discard_ignored" != 1 ]; then
    info "Git-ignored files that removal would delete:"
    printf '%s\n' "$ignored" | sed 's/^/  /'
    decision "worktree $path has git-ignored files besides node_modules/, .venv/ and the copied env files. Nothing was removed. Save them first, or, if the user confirms they can be deleted, re-run with --discard-ignored:
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/remove.sh' '$WT_BRANCH' --discard-ignored"
  fi

  git -C "$MAIN_REPO" worktree remove "$path" || die "git worktree remove failed"
  info "Removed worktree $path"
  # The PR is confirmed merged, but squash/rebase merges leave the branch
  # "unmerged" for git, so -d would fail: -D is intended here.
  git -C "$MAIN_REPO" branch -D "$WT_BRANCH" || die "could not delete branch '$WT_BRANCH'"
  git -C "$MAIN_REPO" worktree prune
  info "Deleted local branch $WT_BRANCH and pruned worktree metadata"
  info "Done."
}

# ------------------------------------------------------------------ main ----

resolve_context
case "$#:${1:-}:${2:-}" in
  1:-*) usage ;;
  1:*) remove_worktree "$1" ;;
  2:-*) usage ;;
  2:*:--discard-ignored) remove_worktree "$1" 1 ;;
  *) usage ;;
esac
