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
#
# finish.sh --remove <type>/<name> [--discard-ignored]
#   (from the main repo, after the user explicitly confirmed the removal)
#   5. re-checks: clean tree, PR merged, HEAD == PR head, no unexpected
#      git-ignored files (unless --discard-ignored); then git worktree remove
#      (no --force), git branch -D <branch>, git worktree prune.
#
# Exit: 0 ok, 1 error, 2 needs a decision.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

usage() { die "usage: finish.sh [<type>/<name>]
       finish.sh --remove <type>/<name> [--discard-ignored]   (from the main repo, after confirmation)"; }

# ------------------------------------------------------------- removal ----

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
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/finish.sh' --remove '$WT_BRANCH'"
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
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/finish.sh' --remove '$WT_BRANCH' --discard-ignored"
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
WARNING: the worktree has the git-ignored files listed above (besides node_modules/, .venv/ and the copied env files); they would be deleted. --remove stops on them unless --discard-ignored is added, which needs its own confirmation."
  fi
  decision "PR for '$branch' is MERGED and the local branch matches it (nothing was pushed). Removal needs explicit confirmation. After the user confirms, run from the main repo:
  cd '$MAIN_REPO' && bash '$GWT_SCRIPT_DIR/finish.sh' --remove '$branch'
This removes $CUR_TOP (git worktree remove, no --force), deletes the local branch with -D and prunes.$note"
}

# ------------------------------------------------------------------ main ----

resolve_context
case "$#:${1:-}" in
  0:) ;;
  1:-*) usage ;;
  1:*) enter_worktree "$1" ;;
  2:--remove) remove_worktree "$2"; exit 0 ;;
  3:--remove)
    [ "$3" = "--discard-ignored" ] || usage
    remove_worktree "$2" 1
    exit 0
    ;;
  *) usage ;;
esac

finish_here
