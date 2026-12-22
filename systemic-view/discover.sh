#!/usr/bin/env bash
# discover.sh [--skip=<app>]... <key>...
#
# Read-only search for apps that were not listed but probably reference the
# change. Scans every folder directly under the app root that is a git
# repository, except the apps named with --skip=<app> (the ones already
# analyzed). For each app, searches the tracked files of its base branch at
# one commit, without checking anything out:
#
#   git grep -n -I -F --no-color -e <key> <commit> -- . <excludes>
#
# Fixed strings only (-F): a key is data, never a regex and never shell.
# Binary files are skipped (-I). Excluded by pathspec: lockfiles, *.min.*,
# source maps, dist/, build/, vendor/, node_modules/, snapshot folders and
# files, and generated protobuf code. Tests and docs are kept, and each hit
# says what kind of file it is: code, config, secret, test, docs (incl.
# changelogs). `secret` is a credential-like file (.env*, *.pem, *.key,
# *.p12, *.pfx, id_rsa* and other ssh keys, credentials*, *secret*): a
# tracked one is a mistake in that repo, so its path, line and hit count
# are printed but its content never is ("[content hidden: credential file]").
#
# Base ref per app: the local base branch (the main checkout's), else
# origin/<base>. The commit SHA searched is printed, then the freshness of
# the local base against refs/remotes/origin/<base> as of the last fetch
# (`behind N, ahead M`); apps behind are listed as stale in the summary.
# Never fetches: the user updates those checkouts.
#
# Keys (exit 1 on violation): 1 to 15 per call; 4 to 200 characters; no
# control characters (newline, tab, NUL); not starting with '-'; not only
# digits; not a common word (see COMMON_WORDS). Duplicates are dropped.
# A key with hits in at least 3 scanned apps and in 75% or more of them is
# flagged `generic`.
#
# Output: deterministic (apps sorted, keys in the given order, samples
# sorted by kind, path and line), at most 3 sample lines per app and key,
# each cut to 160 characters, and at most SYSTEMIC_DISCOVER_MAX_LINES lines
# in total (default 400).
#
# Never writes anything, never fetches, never changes any repository.
#
# Exit: 0 ok; 1 error (bad key or option, no app root);
#       2 the output was cut at the total limit (search fewer keys).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

# Byte-wise sorting and matching, the same on every machine.
export LC_ALL=C

MAX_KEYS=15
MAX_SAMPLES=3
MAX_LINE=160
MAX_LINES="${SYSTEMIC_DISCOVER_MAX_LINES:-400}"
case "$MAX_LINES" in '' | *[!0-9]*) die "SYSTEMIC_DISCOVER_MAX_LINES must be a number" ;; esac

# Too common to mean anything as a search key (compared lowercased).
COMMON_WORDS=" true false null none nil undefined user users data name names type types value values status state test tests item items list error errors result results request response message messages config index main string number object array text date time info code json http https file files path default return const function class import export public private static void self this async await event events model models service services client server "

# --- arguments ----------------------------------------------------------------------
SKIPS=" "
KEYS=()
for arg in "$@"; do
  case "$arg" in
    --skip=*)
      app="${arg#--skip=}"
      printf '%s' "$app" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._-]*$' ||
        die "invalid --skip app name '$app'"
      SKIPS="$SKIPS$app "
      ;;
    -*) die "invalid key '$arg': must not start with '-' (only --skip=<app> is an option)" ;;
    *) KEYS+=("$arg") ;;
  esac
done
[ "${#KEYS[@]}" -ge 1 ] || die "usage: discover.sh [--skip=<app>]... <key>...   (1 to $MAX_KEYS keys)"
[ "${#KEYS[@]}" -le "$MAX_KEYS" ] || die "too many keys: ${#KEYS[@]} (at most $MAX_KEYS per call)"

UNIQUE=()
for k in "${KEYS[@]}"; do
  case "$k" in *[[:cntrl:]]*) die "invalid key: control characters (newline, tab, NUL) are not allowed" ;; esac
  len="${#k}"
  [ "$len" -ge 4 ] || die "invalid key '$k': at least 4 characters"
  [ "$len" -le 200 ] || die "invalid key: over 200 characters"
  case "$k" in *[!0-9]*) ;; *) die "invalid key '$k': only digits" ;; esac
  lower="$(printf '%s' "$k" | tr '[:upper:]' '[:lower:]')"
  case "$COMMON_WORDS" in *" $lower "*) die "invalid key '$k': a common word, too generic to search" ;; esac
  dup=0
  for u in ${UNIQUE[@]+"${UNIQUE[@]}"}; do
    [ "$u" != "$k" ] || dup=1
  done
  [ "$dup" = 1 ] || UNIQUE+=("$k")
done
KEYS=("${UNIQUE[@]}")

resolve_app_root

# Excluded from the search (git pathspec magic, glob semantics).
EXCLUDES=(
  ':(glob,exclude)**/dist/**' ':(glob,exclude)**/build/**'
  ':(glob,exclude)**/vendor/**' ':(glob,exclude)**/node_modules/**'
  ':(glob,exclude)**/*.min.*' ':(glob,exclude)**/*.map'
  ':(glob,exclude)**/package-lock.json' ':(glob,exclude)**/npm-shrinkwrap.json'
  ':(glob,exclude)**/yarn.lock' ':(glob,exclude)**/pnpm-lock.yaml'
  ':(glob,exclude)**/bun.lock' ':(glob,exclude)**/bun.lockb'
  ':(glob,exclude)**/Cargo.lock' ':(glob,exclude)**/Gemfile.lock'
  ':(glob,exclude)**/poetry.lock' ':(glob,exclude)**/uv.lock'
  ':(glob,exclude)**/Pipfile.lock' ':(glob,exclude)**/composer.lock'
  ':(glob,exclude)**/go.sum' ':(glob,exclude)**/mix.lock'
  ':(glob,exclude)**/__snapshots__/**' ':(glob,exclude)**/*.snap'
  ':(glob,exclude)**/*.pb.go' ':(glob,exclude)**/*_pb2.py'
  ':(glob,exclude)**/*_pb2_grpc.py'
)

# --- collect apps ---------------------------------------------------------------------
SCANNED=()
SKIPPED=""
skip_line() { SKIPPED="$SKIPPED    $1: $2
"; }

for dir in "$APP_ROOT"/* "$APP_ROOT"/.*; do
  entry="${dir##*/}"
  case "$entry" in . | .. | '*' | '.*') continue ;; esac
  [ -d "$dir" ] || continue
  case "$entry" in
    .worktrees) skip_line "$entry" "worktrees folder"; continue ;;
    .systemic) skip_line "$entry" "systemic-view output folder"; continue ;;
    .*) skip_line "$entry" "hidden folder"; continue ;;
  esac
  case "$SKIPS" in *" $entry "*) skip_line "$entry" "already analyzed"; continue ;; esac
  if ! printf '%s' "$entry" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._-]*$'; then
    skip_line "$entry" "folder name not supported"
    continue
  fi
  if [ ! -e "$dir/.git" ] ||
    [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)" != "$(cd "$dir" && pwd -P)" ]; then
    skip_line "$entry" "not a git repository"
    continue
  fi
  SCANNED+=("$entry")
done

# kind_awk: reads "path<TAB>line<TAB>content", prints
# "prio<TAB>kind<TAB>path<TAB>line<TAB>content".
KIND_AWK='
BEGIN { FS = "\t"; OFS = "\t" }
{
  path = $1; line = $2
  content = $0; sub(/^[^\t]*\t[^\t]*\t/, "", content)
  p = tolower(path); n = split(p, parts, "/"); base = parts[n]
  kind = "code"; prio = 1
  # Credential files first: their content is dropped here, so it never
  # reaches the sort, the samples or the output.
  if (base ~ /^\.env/ || base ~ /\.(pem|key|p12|pfx)$/ || base ~ /^id_(rsa|dsa|ecdsa|ed25519)/ ||
      base ~ /^credentials/ || base ~ /secret/) {
    kind = "secret"; prio = 3; content = "[content hidden: credential file]"
  }
  else if (base ~ /^(changelog|changes|history|news|releases?)([._-]|$)/ || p ~ /(^|\/)docs?\// ||
      base ~ /\.(md|mdx|rst|adoc|txt)$/) { kind = "docs"; prio = 5 }
  else if (p ~ /(^|\/)(tests?|__tests__|specs?|e2e|fixtures?)\// || base ~ /([._-]test|[._-]spec)\.[a-z0-9]+$/ ||
      base ~ /^test_.*\.py$/ || base ~ /test\.(java|kt|scala|cs)$/) { kind = "test"; prio = 4 }
  else if (base ~ /\.(json|ya?ml|toml|ini|cfg|conf|properties|xml)$/ ||
      base ~ /^(dockerfile|docker-compose.*|makefile)$/ || p ~ /(^|\/)\.github\//) { kind = "config"; prio = 2 }
  print prio, kind, path, line, content
}'

# --- search ---------------------------------------------------------------------------
REPORT=""
emit() { REPORT="$REPORT$1
"; }

ZERO=""
STALE=""
APPS_WITH_HITS=() # per key index: number of apps with hits
for key in "${KEYS[@]}"; do
  APPS_WITH_HITS+=(0)
done

for app in ${SCANNED[@]+"${SCANNED[@]}"}; do
  APP_DIR="$APP_ROOT/$app"
  BASE="$(base_branch)"
  if ref_exists "refs/heads/$BASE"; then
    REF="$BASE"
    REF_NOTE="local branch"
  elif ref_exists "refs/remotes/origin/$BASE"; then
    REF="origin/$BASE"
    REF_NOTE="remote-tracking, no local '$BASE'"
  else
    emit "== $app   base: $BASE (not found; not searched)"
    ZERO="$ZERO $app(no-base)"
    continue
  fi
  case "$REF" in
    origin/*) SHA="$(git -C "$APP_DIR" rev-parse --verify --quiet "refs/remotes/$REF^{commit}")" ;;
    *) SHA="$(git -C "$APP_DIR" rev-parse --verify --quiet "refs/heads/$REF^{commit}")" ;;
  esac
  emit "== $app   base: $REF @ $SHA ($REF_NOTE)"
  # Freshness against the last fetch only: this script never fetches.
  if [ "$REF" = "origin/$BASE" ]; then
    emit "  freshness: searched origin/$BASE itself (last fetch, not refreshed now)"
  elif ref_exists "refs/remotes/origin/$BASE"; then
    # Output: "<ahead> <behind>" for local...origin.
    counts="$(git -C "$APP_DIR" rev-list --left-right --count "refs/heads/$BASE...refs/remotes/origin/$BASE")"
    ahead="${counts%%[[:space:]]*}"
    behind="${counts##*[[:space:]]}"
    emit "  freshness: behind $behind, ahead $ahead of origin/$BASE (last fetch, not refreshed now)"
    [ "$behind" -eq 0 ] || STALE="$STALE $app"
  else
    emit "  freshness: no origin/$BASE ref"
  fi
  app_hits=0
  k_i=0
  for key in "${KEYS[@]}"; do
    rows="$(
      git -C "$APP_DIR" grep -n -I -F --null --no-color -e "$key" "$SHA" -- . "${EXCLUDES[@]}" 2>/dev/null |
        tr '\000' '\t' | sed "s/^$SHA://" | awk "$KIND_AWK" |
        sort -t "$(printf '\t')" -k1,1n -k3,3 -k4,4n || true
    )"
    if [ -n "$rows" ]; then
      count="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
      kinds="$(printf '%s\n' "$rows" | awk -F '\t' '{ c[$2]++ } END {
        s = ""; split("code config secret test docs", order, " ")
        for (i = 1; i <= 5; i++) if (c[order[i]]) s = s (s == "" ? "" : ", ") order[i] " " c[order[i]]
        print s }')"
      emit "  key \"$key\"   hits: $count   ($kinds)"
      emit "$(printf '%s\n' "$rows" | head -n "$MAX_SAMPLES" | awk -F '\t' -v max="$MAX_LINE" '{
        content = $0; sub(/^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t/, "", content)
        gsub(/\t/, " ", content); sub(/^ +/, "", content)
        if (length(content) > max) content = substr(content, 1, max) "..."
        printf "    %s:%s: %s   [%s]\n", $3, $4, content, $2 }')"
      app_hits=$((app_hits + 1))
      APPS_WITH_HITS[$k_i]=$((APPS_WITH_HITS[$k_i] + 1))
    fi
    k_i=$((k_i + 1))
  done
  if [ "$app_hits" -eq 0 ]; then
    emit "  (no hits)"
    ZERO="$ZERO $app"
  fi
done

# --- output ---------------------------------------------------------------------------
N_SCANNED="${#SCANNED[@]}"
HEADER="App root: $APP_ROOT
Keys (${#KEYS[@]}, fixed strings):"
k_i=0
for key in "${KEYS[@]}"; do
  n="${APPS_WITH_HITS[$k_i]}"
  flag=""
  if [ "$N_SCANNED" -ge 3 ] && [ $((n * 4)) -ge $((N_SCANNED * 3)) ]; then
    flag="   generic: hits in $n of $N_SCANNED apps, weak evidence"
  fi
  HEADER="$HEADER
  \"$key\"   apps with hits: $n$flag"
  k_i=$((k_i + 1))
done
SUMMARY="Summary:
  scanned ($N_SCANNED): ${SCANNED[*]:-(none)}
  with no hits:${ZERO:- (none)}"
if [ -n "$STALE" ]; then
  SUMMARY="$SUMMARY
  stale (local base behind origin):$STALE   (their hits, or no hits, may be outdated)"
fi
SUMMARY="$SUMMARY
  skipped:"
if [ -n "$SKIPPED" ]; then
  SUMMARY="$SUMMARY
${SKIPPED%
}"
else
  SUMMARY="$SUMMARY (none)"
fi
SUMMARY="$SUMMARY
Limits: fixed-string search of tracked files on each app's base branch only;
  references built at runtime, through reflection or composed config, and
  repos outside the app root are not found. No hits is not proof of not affected."

ALL="$HEADER

$SUMMARY

${REPORT%
}"
total="$(printf '%s\n' "$ALL" | wc -l | tr -d ' ')"
if [ "$total" -gt "$MAX_LINES" ]; then
  printf '%s\n' "$ALL" | awk -v max="$MAX_LINES" 'NR <= max'
  decision "output cut at $MAX_LINES of $total lines; search fewer or more specific keys"
fi
printf '%s\n' "$ALL"
