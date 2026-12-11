#!/usr/bin/env bash
# list.sh
# Lists every worktree of the app: folder, branch, clean/dirty,
# ahead/behind relative to the base branch and, when gh is available, PR state.
# Exit: 0 ok, 1 error.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

[ "$#" -eq 0 ] || die "usage: list.sh"

resolve_context
BASE="$(base_branch)"
BASE_REF="$(base_ref "$BASE" 2>/dev/null || true)"

info "App: $APP   Base: ${BASE_REF:-$BASE (not found)}   Main repo: $MAIN_REPO"
info ""

FMT='%-45s %-30s %-7s %-12s %s\n'
# shellcheck disable=SC2059
printf "$FMT" "FOLDER" "BRANCH" "STATE" "AHEAD/BEHIND" "PR"

print_row() {
  local path="$1" branch="$2" label state="clean" ab="-" pr="-" counts
  if [ "$path" = "$MAIN_REPO" ]; then
    label="$APP (main repo)"
  elif [ "${path#"$WT_ROOT"/}" != "$path" ]; then
    label="${path#"$WT_ROOT"/}"
  else
    label="$path"
  fi
  if [ ! -d "$path" ]; then
    state="missing"
  elif is_dirty "$path"; then
    state="dirty"
  fi
  if [ -n "$branch" ] && [ -n "$BASE_REF" ] && [ -d "$path" ]; then
    # Output: "<behind> <ahead>" for BASE_REF...HEAD.
    counts="$(git -C "$path" rev-list --left-right --count "$BASE_REF...HEAD" 2>/dev/null || true)"
    if [ -n "$counts" ]; then
      ab="+${counts##*[[:space:]]} -${counts%%[[:space:]]*}"
    fi
  fi
  if [ -n "$branch" ] && [ "$branch" != "$BASE" ] && have gh; then
    pr="$(cd "$MAIN_REPO" && pr_state "$branch")"
    pr="${pr:-none}"
  fi
  # shellcheck disable=SC2059
  printf "$FMT" "$label" "${branch:-(detached)}" "$state" "$ab" "$pr"
}

# Parse `git worktree list --porcelain`: records separated by blank lines.
path="" branch=""
while IFS= read -r line; do
  case "$line" in
    "worktree "*) path="${line#worktree }"; branch="" ;;
    "branch refs/heads/"*) branch="${line#branch refs/heads/}" ;;
    "")
      [ -n "$path" ] && print_row "$path" "$branch"
      path="" branch=""
      ;;
  esac
done <<EOF
$(git -C "$MAIN_REPO" worktree list --porcelain)

EOF
if [ -n "$path" ]; then print_row "$path" "$branch"; fi

if ! have gh; then
  info ""
  info "(gh not found: PR state not shown)"
fi
