#!/usr/bin/env bash
# finish.sh                  (run inside the worktree)
# finish.sh <type>/<name>    (run from the main repo or anywhere in the app)
#   1. dirty tree                          -> exit 2
#   2. read the PR state and head with gh BEFORE pushing
#   3. PR merged, local HEAD == PR head    -> exit 2 asking for removal
#                                             confirmation (no push)
#      PR merged, local has other commits  -> exit 2 listing them (no push)
#      PR closed                           -> exit 2 (no push)
#   4. no PR or PR open: git push -u origin <branch>, create the PR if
#      needed, then exit 2 ("awaiting merge"). Nothing is removed.
#   Removal is a separate script, remove.sh, so that Claude Code always asks
#   for permission before it runs.
#
# Exit: 0 ok, 1 error, 2 needs a decision.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

usage() { die "usage: finish.sh [<type>/<name>]   (to remove a merged worktree: remove.sh <type>/<name>)"; }

# ------------------------------------------------------- publish + check ----

finish_here() {
  local branch title body count="" state url
  require_worktree
  branch="$(current_branch)"
  BASE="$(base_branch)"
  [ "$branch" != "$BASE" ] || die "refusing to finish the base branch '$BASE'"

  if is_dirty; then
    git status --short
    decision "working tree has uncommitted changes; commit or stash them first"
  fi

  has_origin || die "no 'origin' remote; cannot push"
  fetch_origin
  TARGET="$(base_ref "$BASE")"

  if ! have gh; then
    info "Pushing $branch to origin..."
    git push -u origin "$branch" || die "git push failed (if it was rejected, run sync first)"
    die "gh is not available: branch pushed, but the PR cannot be created or checked"
  fi

  # Check the PR before pushing: after a merge the host may have deleted the
  # head branch, and pushing again would re-create it.
  state="$(pr_state "$branch")"
  case "$state" in
    MERGED)
      check_head_matches_pr "$CUR_TOP" "$branch" "$(pr_head_oid "$branch")"
      merged_decision "$branch"
      ;;
    CLOSED)
      decision "PR for '$branch' was CLOSED without merging; nothing was pushed or removed"
      ;;
  esac

  # No PR yet, or an open one: push, then create the PR if needed.
  if [ -z "$state" ]; then
    count="$(git rev-list --count "$TARGET..HEAD")"
    [ "$count" -gt 0 ] ||
      decision "'$branch' has no commits ahead of $TARGET; there is nothing to push or open a PR for"
  fi

  info "Pushing $branch to origin..."
  git push -u origin "$branch" || die "git push failed (if it was rejected, run sync first)"

  if [ -z "$state" ]; then
    # Title: the commit subject when there is one commit, else the branch.
    if [ "$count" -eq 1 ]; then
      title="$(git log -1 --format=%s)"
    else
      title="${branch%%/*}: $(printf '%s' "${branch#*/}" | tr '_-' '  ')"
    fi
    body="$(printf '## Commits\n\n%s\n' "$(git log --reverse --format='- %s' "$TARGET..HEAD")")"
    info "Creating PR: $title"
    url="$(gh pr create --base "$BASE" --head "$branch" --title "$title" --body "$body")" ||
      die "gh pr create failed"
    info "PR: $url"
    state="$(pr_state "$branch")"
  fi

  decision "awaiting merge: PR for '$branch' is ${state:-OPEN}; nothing was removed. Run finish again after it is merged."
}

# merged_decision <branch>: PR merged and local HEAD == PR head. Ask for the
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
  decision "PR for '$branch' is MERGED and the local branch matches it (nothing was pushed). Removal needs explicit confirmation. After the user confirms, run from the main repo:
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
