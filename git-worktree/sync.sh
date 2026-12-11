#!/usr/bin/env bash
# sync.sh                   (run inside a worktree)
# sync.sh <type>/<name>     (run from the main repo or anywhere in the app)
# Brings the current feature branch up to date with origin/<base>:
#   - branch never published  -> git rebase origin/<base>
#   - branch already published -> git merge origin/<base>  (never rebase it)
# Exit: 0 ok, 1 error, 2 dirty tree or conflict (left for the user to decide).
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
[ "$BRANCH" != "$BASE" ] || die "refusing to sync the base branch '$BASE'"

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

# Published = has an upstream, or the branch exists on origin.
PUBLISHED=0
if git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
  PUBLISHED=1
elif ref_exists "refs/remotes/origin/$BRANCH"; then
  PUBLISHED=1
fi

report_conflicts() {
  local op="$1" files
  files="$(git diff --name-only --diff-filter=U)"
  info "Conflicting files:"
  printf '%s\n' "$files" | sed 's/^/  /'
  decision "$op of '$BRANCH' onto $TARGET stopped on conflicts. Nothing was resolved. Resolve the files and run 'git $op --continue', or run 'git $op --abort' to go back."
}

if [ "$PUBLISHED" = 1 ]; then
  info "Branch '$BRANCH' is published: merging $TARGET (rebase is not allowed on published branches)"
  if ! git merge --no-edit "$TARGET"; then
    [ -n "$(git diff --name-only --diff-filter=U)" ] || die "git merge failed"
    report_conflicts merge
  fi
else
  info "Branch '$BRANCH' is not published: rebasing onto $TARGET"
  if ! git rebase "$TARGET"; then
    [ -n "$(git diff --name-only --diff-filter=U)" ] || die "git rebase failed"
    report_conflicts rebase
  fi
fi

counts="$(git rev-list --left-right --count "$TARGET...HEAD")"
info ""
info "Synced '$BRANCH' with $TARGET: ahead ${counts##*[[:space:]]}, behind ${counts%%[[:space:]]*}"
