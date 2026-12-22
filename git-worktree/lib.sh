#!/usr/bin/env bash
# Shared helpers for the git-worktree skill scripts.
#
# Sourced by new.sh, list.sh, sync.sh, finish.sh and remove.sh. Compatible with the
# bash 3.2 shipped on macOS and with Linux: no mapfile, no associative
# arrays, no GNU-only flags (no sed -i, grep -P, readlink -f, realpath).
#
# Exit code convention for every script:
#   0  ok
#   1  error
#   2  needs a decision from the user (the agent must stop and ask)

# The directory holding the scripts (used to print follow-up commands).
GWT_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

GWT_TYPES="feat fix chore refactor docs test"

# No script reads stdin. Close it, so a redirection that Claude Code lets
# through without a prompt (e.g. `new.sh feat/x < <file in the working
# directory>`) cannot feed answers to git, gh or the install command.
exec </dev/null

# Keep errexit inside $(...) on bash >= 4.4 (no-op on older bash).
shopt -s inherit_errexit 2>/dev/null || true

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

have() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------- context (paths) ----

# resolve_context: sets
#   MAIN_REPO  absolute path of the main repository (the non-worktree checkout)
#   APP        folder name of the main repository
#   TOP        parent directory of the main repository ("top directory")
#   WT_ROOT    $TOP/.worktrees/$APP
#   CUR_TOP    toplevel of the checkout the command runs in (main or worktree)
# Works from the main repository or from inside any of its worktrees.
resolve_context() {
  local common
  common="$(git rev-parse --git-common-dir 2>/dev/null)" ||
    die "not inside a git repository"
  # --git-common-dir may be relative (".git") when run from the main repo.
  common="$(cd "$common" && pwd -P)" || die "cannot resolve git common dir"
  if [ "$(git --git-dir="$common" rev-parse --is-bare-repository)" = "true" ]; then
    die "bare repositories are not supported (main checkout expected at <app>/.git)"
  fi
  [ "$(basename "$common")" = ".git" ] ||
    die "unexpected git common dir: $common (expected <app>/.git)"
  MAIN_REPO="$(dirname "$common")"
  APP="$(basename "$MAIN_REPO")"
  TOP="$(dirname "$MAIN_REPO")"
  WT_ROOT="$TOP/.worktrees/$APP"
  CUR_TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || CUR_TOP=""
  if [ -n "$CUR_TOP" ]; then
    CUR_TOP="$(cd "$CUR_TOP" && pwd -P)"
  fi
}

# in_main_repo: true when the current checkout is the main repository.
in_main_repo() { [ "$CUR_TOP" = "$MAIN_REPO" ]; }

# require_worktree: abort unless running inside a linked worktree.
require_worktree() {
  [ -n "$CUR_TOP" ] || die "not inside a working tree"
  if in_main_repo; then
    die "run this inside a worktree, not in the main repo ($MAIN_REPO)"
  fi
}

# current_branch: prints the checked-out branch, fails when detached.
current_branch() {
  local b
  b="$(git symbolic-ref --quiet --short HEAD)" ||
    die "HEAD is detached; check out a feature branch first"
  printf '%s\n' "$b"
}

# is_dirty [dir]: true when the tree has staged, unstaged or untracked changes.
is_dirty() {
  [ -n "$(git -C "${1:-.}" status --porcelain 2>/dev/null)" ]
}

# --------------------------------------------------------------- config ----

# Per-app config lives at <app>/.claude/worktree.json (main repo).
config_file() { printf '%s\n' "$MAIN_REPO/.claude/worktree.json"; }

has_config() { [ -f "$(config_file)" ]; }

# json_parser: prints "jq" or "python3". GWT_JSON_PARSER forces one
# (used by the tests to exercise the python3 fallback).
json_parser() {
  if [ -n "${GWT_JSON_PARSER:-}" ]; then
    printf '%s\n' "$GWT_JSON_PARSER"
  elif have jq; then
    echo jq
  elif have python3; then
    echo python3
  else
    die "$(config_file) exists but neither jq nor python3 is available to read it"
  fi
}

# config_has <key>: true when the config exists and has the key (even when
# its value is empty, e.g. "copy": []).
config_has() {
  local key="$1" file parser
  has_config || return 1
  file="$(config_file)"
  parser="$(json_parser)" || exit 1
  case "$parser" in
    jq) [ "$(jq -r --arg k "$key" 'type == "object" and has($k)' "$file")" = "true" ] ;;
    python3)
      python3 -c '
import json, sys
with open(sys.argv[1]) as fh:
    data = json.load(fh)
sys.exit(0 if isinstance(data, dict) and sys.argv[2] in data else 1)
' "$file" "$key"
      ;;
    *) die "unknown JSON parser: $parser" ;;
  esac
}

# config_get <key>: prints a string value, or one line per element when the
# value is an array. Prints nothing when there is no config or no such key.
config_get() {
  local key="$1" file parser
  has_config || return 0
  file="$(config_file)"
  parser="$(json_parser)" || exit 1
  case "$parser" in
    jq)
      jq -r --arg k "$key" \
        '.[$k] // empty | if type == "array" then .[] else . end' "$file" ||
        die "cannot parse $file"
      ;;
    python3)
      python3 -c '
import json, sys
with open(sys.argv[1]) as fh:
    data = json.load(fh)
value = data.get(sys.argv[2]) if isinstance(data, dict) else None
if isinstance(value, list):
    for item in value:
        print(item)
elif value is not None:
    print(value)
' "$file" "$key" || die "cannot parse $file"
      ;;
    *) die "unknown JSON parser: $parser" ;;
  esac
}

# --------------------------------------------------------------- remote ----

has_origin() { git -C "$MAIN_REPO" remote get-url origin >/dev/null 2>&1; }

ref_exists() { git -C "$MAIN_REPO" show-ref --verify --quiet "$1"; }

# base_branch: origin/HEAD, then "baseBranch" from the config, then "main".
base_branch() {
  local b
  b="$(git -C "$MAIN_REPO" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$b" ]; then
    printf '%s\n' "${b#origin/}"
    return
  fi
  b="$(config_get baseBranch | head -n 1)"
  printf '%s\n' "${b:-main}"
}

# base_ref <base>: the ref to compare/sync against: origin/<base> when it
# exists, else the local <base> (with a warning).
base_ref() {
  local base="$1"
  if ref_exists "refs/remotes/origin/$base"; then
    printf 'origin/%s\n' "$base"
  elif ref_exists "refs/heads/$base"; then
    warn "origin/$base not found; using local branch '$base'"
    printf '%s\n' "$base"
  else
    die "base branch '$base' not found (neither origin/$base nor local)"
  fi
}

# fetch_origin: fetch when a remote exists; warn otherwise.
fetch_origin() {
  if has_origin; then
    info "Fetching origin..."
    git -C "$MAIN_REPO" fetch --quiet origin || die "git fetch origin failed"
  else
    warn "no 'origin' remote; working from local branches only"
  fi
}

# ----------------------------------------------------------------- push ----

# push_branch <branch> [<lease sha>]: the ONLY place where the scripts push.
# Refuses main, master and the base branch. Without a lease it is a plain
# push; with one it is `--force-with-lease=refs/heads/<branch>:<sha>`, which
# git rejects unless origin's branch is still exactly <sha>. Never --force.
push_branch() {
  local branch="$1" lease="${2:-}" base
  base="$(base_branch)"
  case "$branch" in
    "" | main | master | "$base") die "refusing to push '${branch:-<empty>}': never push to the base branch" ;;
  esac
  git check-ref-format --branch "$branch" >/dev/null 2>&1 ||
    die "refusing to push '$branch': not a valid branch name"
  if [ -n "$lease" ]; then
    git push --quiet -u --force-with-lease="refs/heads/$branch:$lease" \
      origin "refs/heads/$branch:refs/heads/$branch"
  else
    git push --quiet -u origin "refs/heads/$branch:refs/heads/$branch"
  fi
}

# ------------------------------------------------- main repo (read-only) ----

# refresh_main_repo: the main repo is a read-only reference. The only change
# ever made to it is `git pull --ff-only` on the base branch. Exits 2 (never
# fixes anything) when it has local changes to tracked files, is not on the
# base branch, or cannot fast-forward. Without an 'origin' remote it only
# checks and warns. Sets BASE.
refresh_main_repo() {
  local head
  BASE="$(base_branch)"
  head="$(git -C "$MAIN_REPO" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  if [ "$head" != "$BASE" ]; then
    decision "main repo $MAIN_REPO is on '${head:-detached HEAD}', not on the base branch '$BASE'. It must stay on '$BASE'; switch it back yourself. Nothing was changed."
  fi
  if [ -n "$(git -C "$MAIN_REPO" status --porcelain --untracked-files=no)" ]; then
    git -C "$MAIN_REPO" status --short --untracked-files=no >&2
    decision "main repo $MAIN_REPO has local changes. It is a read-only reference; move these changes elsewhere yourself. Nothing was changed."
  fi
  if ! has_origin; then
    warn "no 'origin' remote; main repo not pulled, working from local branches only"
    return 0
  fi
  info "Updating main repo ($BASE) with git pull --ff-only..."
  git -C "$MAIN_REPO" fetch --quiet origin || die "git fetch origin failed"
  if ref_exists "refs/remotes/origin/$BASE" &&
    ! git -C "$MAIN_REPO" merge-base --is-ancestor HEAD "origin/$BASE"; then
    decision "main repo '$BASE' has diverged from origin/$BASE (local commits not on origin) and cannot fast-forward. Fix it yourself. Nothing was changed."
  fi
  git -C "$MAIN_REPO" pull --quiet --ff-only origin "$BASE" ||
    decision "git pull --ff-only failed in $MAIN_REPO. Fix it yourself. Nothing else was changed."
}

# --------------------------------------------------------- validation ----

# validate_branch_arg <type>/<name>: sets WT_TYPE, WT_NAME, WT_BRANCH, WT_DIR.
validate_branch_arg() {
  local arg="$1" type name t ok=0
  case "$arg" in
    */*) ;;
    *) die "expected <type>/<name>, got '$arg' (types: $GWT_TYPES)" ;;
  esac
  type="${arg%%/*}"
  name="${arg#*/}"
  for t in $GWT_TYPES; do
    [ "$t" = "$type" ] && ok=1
  done
  [ "$ok" = 1 ] || die "invalid type '$type' (allowed: $GWT_TYPES)"
  # Name: letters, digits, dot, underscore, dash. No spaces, no slashes.
  if ! printf '%s' "$name" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
    die "invalid name '$name' (use letters, digits, '.', '_' or '-'; no spaces or slashes)"
  fi
  git check-ref-format --branch "$type/$name" >/dev/null 2>&1 ||
    die "'$type/$name' is not a valid git branch name"
  WT_TYPE="$type"
  WT_NAME="$name"
  WT_BRANCH="$type/$name"
  WT_DIR="$WT_ROOT/$type-$name"
}

# worktree_path_for_branch <branch>: prints the worktree path that has the
# branch checked out, or nothing.
worktree_path_for_branch() {
  local want="refs/heads/$1" line path=""
  git -C "$MAIN_REPO" worktree list --porcelain | while IFS= read -r line; do
    case "$line" in
      "worktree "*) path="${line#worktree }" ;;
      "branch "*)
        if [ "${line#branch }" = "$want" ]; then
          printf '%s\n' "$path"
        fi
        ;;
    esac
  done
}

# --------------------------------------------------------------- github ----

# pr_state <branch>: prints OPEN, CLOSED, MERGED, or nothing when there is no
# PR (or gh is unavailable). Run from inside the repository.
pr_state() { have gh || return 0; pr_pick "$1" state; }

# pr_head_oid <branch>: prints the PR's head commit (headRefOid), or nothing
# when there is no PR or gh is unavailable. Run from inside the repository.
pr_head_oid() { have gh || return 0; pr_pick "$1" headRefOid; }

# pr_pick <branch> <field>: prints <field> of the PR chosen among ALL PRs
# whose head is <branch>: OPEN first, then MERGED, then CLOSED (newest first
# within each state). `gh pr view <branch>` is not used: it only sees the
# most recent PR, and is unreliable once the head branch was deleted.
pr_pick() {
  gh pr list --head "$1" --state all --limit 50 --json state,headRefOid \
    --jq "(map(select(.state==\"OPEN\")) + map(select(.state==\"MERGED\")) + map(select(.state==\"CLOSED\")))[0].$2 // empty" \
    2>/dev/null || true
}

# commits_not_in <oid> [dir]: prints `git log --oneline <oid>..HEAD` for the
# checkout in dir, fetching <oid> from origin first when it is not local.
# Fails when the commit cannot be found.
commits_not_in() {
  local oid="$1" dir="${2:-.}"
  if ! git -C "$dir" cat-file -e "$oid^{commit}" 2>/dev/null; then
    git -C "$dir" fetch --quiet origin "$oid" 2>/dev/null || true
  fi
  git -C "$dir" cat-file -e "$oid^{commit}" 2>/dev/null || return 1
  git -C "$dir" log --oneline "$oid..HEAD"
}

# check_head_matches_pr <dir> <branch> <oid>: returns when the worktree HEAD
# is the PR head or an ancestor of it (nothing would be lost); otherwise
# exits 2 listing what would be lost.
check_head_matches_pr() {
  local dir="$1" branch="$2" oid="$3" head extra
  [ -n "$oid" ] ||
    decision "could not read the PR head commit for '$branch' from gh; cannot prove no commits would be lost. Nothing was removed or pushed."
  head="$(git -C "$dir" rev-parse HEAD)"
  [ "$head" != "$oid" ] || return 0
  if ! extra="$(commits_not_in "$oid" "$dir")"; then
    decision "local '$branch' (${head}) differs from the merged PR head ($oid), and that commit is not available locally to compare. Nothing was removed or pushed."
  fi
  if [ -n "$extra" ]; then
    info "Commits in local '$branch' that are not in the merged PR:"
    printf '%s\n' "$extra" | sed 's/^/  /'
    decision "the PR for '$branch' is merged, but the local branch has commits that are not in it. Nothing was pushed, no PR was created, nothing was removed. Open a new branch/PR for them, or discard them yourself."
  fi
  # Behind the merged head: every local commit is in the merged PR, so
  # removing the branch loses nothing.
  info "Local '$branch' ($head) is behind the merged PR head ($oid); all its commits are in the merged PR."
}

# ---------------------------------------------------------- ignored files ----

# unexpected_ignored <dir>: prints git-ignored paths in the worktree that
# `git worktree remove` would delete and that are not expected: anything
# except node_modules/, .venv/ and the files new.sh copies (config 'copy'
# list, or .env* when the config has no 'copy' key).
unexpected_ignored() {
  local dir="$1" copy_list="" use_env=1 entry path base
  if has_config && config_has copy; then
    copy_list="$(config_get copy)"
    use_env=0
  fi
  # --ignored=matching + -uall: list each ignored path itself (plain
  # --ignored would collapse "packages/" when it only holds an ignored .env),
  # while an ignored directory such as node_modules/ stays one entry.
  git -C "$dir" status --porcelain --ignored=matching --untracked-files=all -z | while IFS= read -r -d '' entry; do
    case "$entry" in "!! "*) ;; *) continue ;; esac
    path="${entry#!! }"
    base="$(basename "$path")"
    case "$base" in node_modules | .venv) continue ;; esac
    if [ "$use_env" = 1 ]; then
      case "$path" in */) ;; *) case "$base" in .env*) continue ;; esac ;; esac
    elif [ -n "$copy_list" ] && printf '%s\n' "$copy_list" | grep -Fxq -- "$path"; then
      continue
    fi
    printf '%s\n' "$path"
  done
}

# ------------------------------------------------------ select a worktree ----

# enter_worktree <type>/<name>: cd into the worktree of that branch and
# re-resolve the context, so a command can be run from the main repo.
enter_worktree() {
  local path
  validate_branch_arg "$1"
  ref_exists "refs/heads/$WT_BRANCH" || die "unknown branch '$WT_BRANCH'"
  path="$(worktree_path_for_branch "$WT_BRANCH")"
  [ -n "$path" ] || die "no worktree has branch '$WT_BRANCH' checked out"
  [ "$path" != "$MAIN_REPO" ] || die "'$WT_BRANCH' is checked out in the main repo, not in a worktree"
  [ -d "$path" ] || die "worktree folder for '$WT_BRANCH' is missing: $path"
  cd "$path"
  resolve_context
}
