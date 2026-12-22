#!/usr/bin/env bash
# show.sh <app> <ref> <path>
#
# Read-only view of one app at a git ref, without checking anything out:
# - <path> is a file: prints it (`git cat-file blob`);
# - <path> is a directory, or `.` for the top: lists it (`git ls-tree`).
# The first line is a header with the app, ref, full commit SHA and path, to
# cite in the "Sources read" section.
#
# Validation: <app> is a folder directly under the app root that is a git
# repository; <ref> does not start with '-' and resolves with
# `git rev-parse --verify --quiet "<ref>^{commit}"`; <path> is relative, has
# no '..', does not start with '-' or ':' and has no control characters.
# Binary files and files over SYSTEMIC_SHOW_MAX_BYTES (default 262144) are
# refused; directory listings over SYSTEMIC_SHOW_MAX_ENTRIES (default 1000)
# are cut there.
#
# Never runs checkout, worktree add, pull, merge, or anything that writes.
#
# Exit: 0 ok; 1 error (bad argument, unknown ref or path);
#       2 refused or cut: binary file, file too large, listing truncated.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib.sh"

MAX_BYTES="${SYSTEMIC_SHOW_MAX_BYTES:-262144}"
MAX_ENTRIES="${SYSTEMIC_SHOW_MAX_ENTRIES:-1000}"
case "$MAX_BYTES$MAX_ENTRIES" in *[!0-9]*) die "SYSTEMIC_SHOW_MAX_BYTES/ENTRIES must be numbers" ;; esac

[ "$#" -eq 3 ] || die "usage: show.sh <app> <ref> <path>   (path '.' lists the top folder)"
REF="$2"
P="$3"

resolve_app_root
validate_app "$1"

# --- ref ------------------------------------------------------------------------
[ -n "$REF" ] || die "empty ref"
case "$REF" in -*) die "invalid ref '$REF' (must not start with '-')" ;; esac
case "$REF" in *[[:cntrl:]]*) die "invalid ref (control characters)" ;; esac
SHA="$(git -C "$APP_DIR" rev-parse --verify --quiet "$REF^{commit}" 2>/dev/null)" ||
  die "unknown ref '$REF' in '$APP' (not a commit)"

# --- path -----------------------------------------------------------------------
[ -n "$P" ] || die "empty path (use '.' for the top folder)"
case "$P" in
  /*) die "invalid path '$P' (must be relative to the app root)" ;;
  -*) die "invalid path '$P' (must not start with '-')" ;;
  :*) die "invalid path '$P' (must not start with ':')" ;;
  *..*) die "invalid path '$P' (must not contain '..')" ;;
  *[[:cntrl:]]*) die "invalid path (control characters)" ;;
esac
# Normalize: drop leading "./" and trailing "/"; "." is the top folder.
while :; do
  case "$P" in
    ./*) P="${P#./}" ;;
    */) P="${P%/}" ;;
    *) break ;;
  esac
done
[ "$P" != "." ] || P=""

# `<sha>:<path>` names an object by its literal path (no pathspec magic).
OBJ="$SHA:$P"
TYPE="$(git -C "$APP_DIR" cat-file -t "$OBJ" 2>/dev/null)" ||
  die "path '${P:-.}' not found at $REF ($SHA) in '$APP'"

HEADER="==> app=$APP ref=$REF commit=$SHA path=${P:-.}"

case "$TYPE" in
  tree)
    total="$(git -C "$APP_DIR" ls-tree "$OBJ" | wc -l | tr -d ' ')"
    info "$HEADER (directory, $total entries)"
    if [ "$total" -gt "$MAX_ENTRIES" ]; then
      # awk reads the whole listing, so git never gets SIGPIPE.
      git -C "$APP_DIR" ls-tree "$OBJ" | awk -v max="$MAX_ENTRIES" 'NR <= max'
      decision "listing cut at $MAX_ENTRIES of $total entries; list a subfolder instead"
    fi
    git -C "$APP_DIR" ls-tree "$OBJ"
    ;;
  blob)
    size="$(git -C "$APP_DIR" cat-file -s "$OBJ")"
    if [ "$size" -gt "$MAX_BYTES" ]; then
      info "$HEADER (file, $size bytes)"
      decision "file is $size bytes, over the $MAX_BYTES-byte limit; not printed. Read it in a worktree or the main checkout instead, if it is there"
    fi
    nul="$(git -C "$APP_DIR" cat-file blob "$OBJ" | LC_ALL=C tr -dc '\000' | wc -c | tr -d ' ')"
    if [ "$nul" -gt 0 ]; then
      info "$HEADER (file, $size bytes)"
      decision "binary file (contains NUL bytes); not printed"
    fi
    info "$HEADER (file, $size bytes)"
    git -C "$APP_DIR" cat-file blob "$OBJ"
    ;;
  commit)
    # A submodule entry.
    info "$HEADER (submodule at $(git -C "$APP_DIR" rev-parse "$OBJ"))"
    ;;
  *) die "unexpected object type '$TYPE' at '${P:-.}'" ;;
esac
