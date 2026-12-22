#!/usr/bin/env bash
# refs.sh <app> [<slug>]
#
# Read-only preflight of one app for the systemic-view skill. Prints:
# - the app root, the app's main checkout, its base branch;
# - `git fetch origin` (remote-tracking refs only), then the main checkout's
#   branch, clean/dirty state, HEAD commit and ahead/behind origin/<base>;
# - the app's worktrees (path, branch, clean/dirty, commit);
# - local and remote branches, newest first, capped;
# - with <slug>: worktrees or branches named */<slug> (work in progress) and
#   whether <app-root>/.systemic/<slug>/ already exists.
#
# Never checks out, pulls, merges, commits or creates anything.
#
# Exit: 0 ok; 1 error (unknown app, not a git repository, bad argument);
#       2 decision needed: the main checkout is behind origin, is not on the
#       base branch, or <app-root>/.systemic/<slug>/ already exists. The full
#       report is printed first, then one `decision needed:` line per issue.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

MAX_BRANCHES=20

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || die "usage: refs.sh <app> [<slug>]"
resolve_app_root
validate_app "$1"
SLUG="${2:-}"
[ -z "$SLUG" ] || validate_slug "$SLUG"

DECISIONS=""
add_decision() { DECISIONS="$DECISIONS$1
"; }

BASE="$(base_branch)"
WT_ROOT="$APP_ROOT/.worktrees/$APP"

info "App: $APP"
info "App root: $APP_ROOT"
info "Main checkout: $APP_DIR"
info "Base branch: $BASE"

# ------------------------------------------------------------------ fetch ----
if has_origin; then
  if git -C "$APP_DIR" fetch --quiet --no-recurse-submodules origin 2>/dev/null; then
    info "Origin: fetched ($(date -u '+%Y-%m-%dT%H:%M:%SZ'))"
  else
    info "Origin: fetch FAILED, remote-tracking refs may be stale"
    warn "git fetch origin failed in $APP_DIR; ahead/behind and remote branches may be stale"
  fi
else
  info "Origin: none (local branches only)"
fi

# ---------------------------------------------------------- main checkout ----
HEAD_BRANCH="$(git -C "$APP_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
HEAD_SHA="$(git -C "$APP_DIR" rev-parse --verify --quiet HEAD 2>/dev/null || true)"
if [ -n "$(git -C "$APP_DIR" status --porcelain 2>/dev/null)" ]; then
  STATE="dirty"
else
  STATE="clean"
fi
AB="n/a"
BEHIND=0
AHEAD=0
if [ -n "$HEAD_SHA" ] && ref_exists "refs/remotes/origin/$BASE"; then
  # Output: "<ahead> <behind>" for HEAD...origin/<base>.
  counts="$(git -C "$APP_DIR" rev-list --left-right --count "HEAD...refs/remotes/origin/$BASE")"
  AHEAD="${counts%%[[:space:]]*}"
  BEHIND="${counts##*[[:space:]]}"
  AB="ahead $AHEAD, behind $BEHIND (vs origin/$BASE)"
fi
info ""
info "Main checkout state:"
info "  branch: ${HEAD_BRANCH:-(detached HEAD)}"
info "  commit: ${HEAD_SHA:-(none)}"
info "  tree:   $STATE"
info "  origin: $AB"

if [ "$HEAD_BRANCH" != "$BASE" ]; then
  add_decision "main checkout of '$APP' is on '${HEAD_BRANCH:-detached HEAD}', not on the base branch '$BASE'. Ask the user to switch it back; the skill never switches branches."
fi
if [ "$BEHIND" -gt 0 ]; then
  info "  BEHIND: the main checkout is $BEHIND commit(s) behind origin/$BASE"
  add_decision "main checkout of '$APP' is $BEHIND commit(s) behind origin/$BASE. Ask the user whether they want to update it first (a fast-forward pull, done by them) or to analyze the current checkout as is (origin/$BASE can still be read with show.sh)."
fi
if [ "$AHEAD" -gt 0 ]; then
  warn "main checkout of '$APP' has $AHEAD local commit(s) that are not on origin/$BASE"
fi
if [ "$STATE" = "dirty" ]; then
  warn "main checkout of '$APP' has uncommitted changes; files read there may not match any commit"
fi

# -------------------------------------------------------------- worktrees ----
info ""
info "Worktrees (under $WT_ROOT/):"
n_wt=0
print_wt() {
  local path="$1" branch="$2" sha="$3" state="clean" where
  [ -n "$path" ] || return 0
  [ "$path" != "$APP_DIR" ] || return 0
  if [ ! -d "$path" ]; then
    state="missing"
  elif [ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]; then
    state="dirty"
  fi
  case "$path" in
    "$WT_ROOT"/*) where="" ;;
    *) where="  (outside $WT_ROOT)" ;;
  esac
  printf '  %s\t%s\t%s\t%s%s\n' "$path" "${branch:-(detached)}" "$state" "${sha:-?}" "$where"
  n_wt=$((n_wt + 1))
}
path="" branch="" sha=""
while IFS= read -r line; do
  case "$line" in
    "worktree "*) path="${line#worktree }"; branch=""; sha="" ;;
    "HEAD "*) sha="${line#HEAD }" ;;
    "branch refs/heads/"*) branch="${line#branch refs/heads/}" ;;
    "")
      print_wt "$path" "$branch" "$sha"
      path="" branch="" sha=""
      ;;
  esac
done <<EOF
$(git -C "$APP_DIR" worktree list --porcelain)

EOF
print_wt "$path" "$branch" "$sha"
[ "$n_wt" -gt 0 ] || info "  (none)"

# --------------------------------------------------------------- branches ----
list_refs() { # list_refs <ref prefix> <label>
  local total
  total="$(git -C "$APP_DIR" for-each-ref --format='%(refname)' "$1" | grep -cv '/HEAD$' || true)"
  info ""
  info "$2 (newest first, $total total, showing at most $MAX_BRANCHES):"
  if [ "$total" -eq 0 ]; then
    info "  (none)"
    return
  fi
  git -C "$APP_DIR" for-each-ref --sort=-committerdate \
    --format='%(refname:short)%09%(objectname:short)%09%(committerdate:short)%09%(worktreepath)' "$1" |
    grep -v '^origin/HEAD	' | grep -v '^origin	' | head -n "$MAX_BRANCHES" |
    while IFS='	' read -r name sha date wt; do
      if [ -n "$wt" ]; then
        printf '  %s\t%s\t%s\tworktree: %s\n' "$name" "$sha" "$date" "$wt"
      elif [ "$1" = "refs/heads/" ]; then
        printf '  %s\t%s\t%s\tno worktree\n' "$name" "$sha" "$date"
      else
        printf '  %s\t%s\t%s\n' "$name" "$sha" "$date"
      fi
    done
}
list_refs "refs/heads/" "Local branches"
list_refs "refs/remotes/origin/" "Remote branches"

# ------------------------------------------------------------------- slug ----
if [ -n "$SLUG" ]; then
  info ""
  info "Work in progress for '$SLUG':"
  # Branch names are matched with grep: the slug is validated kebab-case.
  wip="$(git -C "$APP_DIR" for-each-ref --format='%(refname:short)' refs/heads/ refs/remotes/origin/ |
    grep -E "(^|/)$SLUG\$" | sed 's/^/  branch: /' || true)"
  if [ -d "$WT_ROOT" ]; then
    for d in "$WT_ROOT"/*-"$SLUG"; do
      [ -d "$d" ] && wip="$wip
  worktree folder: $d"
    done
  fi
  wip="$(printf '%s\n' "$wip" | grep -v '^$' || true)"
  if [ -n "$wip" ]; then
    printf '%s\n' "$wip"
    info "  WIP: work named '$SLUG' already exists in '$APP'; read it and report it as work in progress"
  else
    info "  (none)"
  fi
  OUT_DIR="$APP_ROOT/.systemic/$SLUG"
  info ""
  if [ -e "$OUT_DIR" ]; then
    info "Output folder: $OUT_DIR (EXISTS)"
    add_decision "$OUT_DIR already exists. Ask the user: update those documents, or pick a new slug. Never overwrite silently."
  else
    info "Output folder: $OUT_DIR (absent)"
  fi
fi

if [ -n "$DECISIONS" ]; then
  info ""
  printf '%s' "$DECISIONS" | while IFS= read -r d; do
    [ -n "$d" ] && printf 'decision needed: %s\n' "$d" >&2
  done
  exit 2
fi
exit 0
