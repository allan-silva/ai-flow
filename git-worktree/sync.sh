#!/usr/bin/env bash
# sync.sh                   (run inside a worktree)
# sync.sh <type>/<name>     (run from the main repo or anywhere in the app)
# Brings the current feature branch up to date with origin/<base>, always by
# `git rebase origin/<base>` (never merge):
#   - branch not on origin -> rebase only; nothing is pushed
#   - branch on origin     -> before the rebase, stop (exit 2) if origin has
#     commits the local branch never had; then rebase and push with
#     --force-with-lease=refs/heads/<branch>:<origin tip seen before the
#     rebase>. Never a plain --force, never a push to the base branch.
# Exit: 0 ok, 1 error, 2 dirty tree, remote commits missing locally, or
# conflict (left for the user to decide).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

[ "$#" -le 1 ] || die "usage: sync.sh [<type>/<name>]"

resolve_context
if [ "$#" -eq 1 ]; then
  enter_worktree "$1"
fi
require_worktree
BRANCH="$(current_branch)"

# The main repo is a read-only reference: only `git pull --ff-only` on base.
# This also fetches origin.
refresh_main_repo
case "$BRANCH" in
  main | master | "$BASE") die "refusing to sync the base branch '$BRANCH'" ;;
esac

if [ -d "$(git rev-parse --git-path rebase-merge)" ] ||
  [ -d "$(git rev-parse --git-path rebase-apply)" ] ||
  [ -f "$(git rev-parse --git-path MERGE_HEAD)" ]; then
  decision "a rebase or merge is already in progress in $CUR_TOP; finish it or abort it first"
fi
if is_dirty; then
  git status --short
  decision "working tree has uncommitted changes; commit or stash them before syncing"
fi

TARGET="$(base_ref "$BASE")"

# Published = the branch exists on origin (fetched by refresh_main_repo).
REMOTE_TIP=""
if ref_exists "refs/remotes/origin/$BRANCH"; then
  REMOTE_TIP="$(git rev-parse "refs/remotes/origin/$BRANCH")"
fi

# seen_locally <sha>: true when <sha> is in HEAD, or was in a past tip of
# the local branch (its reflog). Then a force push loses nothing this
# checkout never had (same idea as git's --force-if-includes). This covers
# a branch rebased earlier, e.g. after a conflict and `git rebase --continue`.
seen_locally() {
  local sha="$1" c
  git merge-base --is-ancestor "$sha" HEAD && return 0
  for c in $(git log -g --format=%H "refs/heads/$BRANCH" 2>/dev/null); do
    git merge-base --is-ancestor "$sha" "$c" 2>/dev/null && return 0
  done
  return 1
}

# missing_from_local: origin/<branch> commits a force push would delete:
# not in HEAD (also not as an equivalent patch), not in the base, not merges.
missing_from_local() {
  local c
  git rev-list --cherry-pick --right-only --no-merges "HEAD...$REMOTE_TIP" | while IFS= read -r c; do
    git merge-base --is-ancestor "$c" "$TARGET" || git log -1 --format='%h %s' "$c"
  done
}

if [ -n "$REMOTE_TIP" ] && ! seen_locally "$REMOTE_TIP"; then
  missing="$(missing_from_local)"
  if [ -n "$missing" ]; then
    info "Commits on origin/$BRANCH that are missing in the local branch:"
    printf '%s\n' "$missing" | sed 's/^/  /'
    decision "origin/$BRANCH has commits that the local '$BRANCH' does not have; a force push would delete them. Nothing was rebased or pushed. Bring them into the local branch first (for example 'git pull --rebase'), then sync again."
  fi
fi

report_conflicts() {
  local files
  files="$(git diff --name-only --diff-filter=U)"
  info "Conflicting files:"
  printf '%s\n' "$files" | sed 's/^/  /'
  decision "rebase of '$BRANCH' onto $TARGET stopped on conflicts. Nothing was resolved or pushed. Resolve the files and run 'git rebase --continue' (then sync again to push), or run 'git rebase --abort' to go back."
}

info "Rebasing '$BRANCH' onto $TARGET"
if ! git rebase "$TARGET"; then
  [ -n "$(git diff --name-only --diff-filter=U)" ] || die "git rebase failed"
  report_conflicts
fi

counts="$(git rev-list --left-right --count "$TARGET...HEAD")"
info ""
info "Synced '$BRANCH' with $TARGET: ahead ${counts##*[[:space:]]}, behind ${counts%%[[:space:]]*}"

if [ -z "$REMOTE_TIP" ]; then
  info "'$BRANCH' is not on origin: nothing pushed."
elif [ "$(git rev-parse HEAD)" = "$REMOTE_TIP" ]; then
  info "origin/$BRANCH is already up to date: nothing pushed."
else
  info "Pushing '$BRANCH' with --force-with-lease (origin/$BRANCH expected at ${REMOTE_TIP})..."
  push_branch "$BRANCH" "$REMOTE_TIP" ||
    die "push rejected: origin/$BRANCH changed since it was fetched, so nothing was overwritten. The local branch is rebased; run sync again."
  info "Pushed '$BRANCH' to origin."
fi
