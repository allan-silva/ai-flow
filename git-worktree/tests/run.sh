#!/usr/bin/env bash
# Integration tests for the git-worktree skill.
#
# Builds, in a fresh temporary directory, a bare "origin" remote, the app
# clone (main repo), and a second clone ("other") used to push upstream
# changes. `code`, `pnpm`, `pip` and `gh` are replaced by stubs on PATH, so nothing
# is opened, installed or sent to GitHub. Your global git config is not used.
#
# The temporary directory is left in place (the skill never uses rm -rf);
# its path is printed at the end. Usage: bash tests/run.sh
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d "${TMPDIR:-/tmp}/gwt-test.XXXXXX")"
T="$(cd "$T" && pwd -P)"

# --- isolated git config --------------------------------------------------------
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$T/gitconfig"
git config --global user.name "Test"
git config --global user.email "test@example.invalid"
git config --global init.defaultBranch main
git config --global advice.detachedHead false
unset GIT_DIR GIT_WORK_TREE GWT_JSON_PARSER || true

# --- stubs ----------------------------------------------------------------------
STUB="$T/stubs"
export GH_STUB_DIR="$T/gh"
export STUB_LOG="$T/stub.log"
mkdir -p "$STUB" "$GH_STUB_DIR"
: >"$STUB_LOG"
printf 'INJECTED-STDIN\n' >"$T/stdin.txt"

cat >"$STUB/code" <<'EOF'
#!/usr/bin/env bash
printf 'code %s\n' "$*" >>"$STUB_LOG"
EOF
cat >"$STUB/pnpm" <<'EOF'
#!/usr/bin/env bash
printf 'pnpm %s | cwd=%s\n' "$*" "$(pwd -P)" >>"$STUB_LOG"
printf 'pnpm stdin=%s\n' "$(head -c 64 | tr -d '\n')" >>"$STUB_LOG"
EOF
cat >"$STUB/pip" <<'EOF'
#!/usr/bin/env bash
printf 'pip %s | cwd=%s\n' "$*" "$(pwd -P)" >>"$STUB_LOG"
EOF
# gh stub: per branch (/ -> _), $GH_STUB_DIR/<key> lists that branch's PRs,
# one "<state> <headRefOid>" line each, newest first. Set it with gh_set
# (one PR) and gh_add (one more, newer PR). `pr list` builds the JSON and
# applies --jq with the real jq. Every call is logged to calls.log.
cat >"$STUB/gh" <<'EOF'
#!/usr/bin/env bash
key() { printf '%s' "$1" | tr '/' '_'; }
printf '%s\n' "$*" >>"$GH_STUB_DIR/calls.log"
case "${1:-} ${2:-}" in
  "pr list")
    shift 2; head=""; expr=""
    while [ "$#" -gt 0 ]; do
      case "$1" in --head) head="$2"; shift ;; --jq) expr="$2"; shift ;; esac
      shift
    done
    f="$GH_STUB_DIR/$(key "$head")"
    json="[" sep=""
    if [ -f "$f" ]; then
      while read -r st oid; do
        json="$json$sep{\"state\":\"$st\",\"headRefOid\":\"$oid\"}"; sep=","
      done <"$f"
    fi
    json="$json]"
    if [ -n "$expr" ]; then printf '%s' "$json" | jq -r "$expr"; else printf '%s\n' "$json"; fi ;;
  "pr create")
    printf 'create %s\n' "$*" >>"$GH_STUB_DIR/create.log"
    echo "https://github.example/pr/1" ;;
  *) echo "gh stub: unsupported: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$STUB"/*
export PATH="$STUB:$PATH"

# --- assertion helpers ------------------------------------------------------------
PASS=0
FAIL=0
OUT="$T/out"
RC=0

ok() { PASS=$((PASS + 1)); printf 'ok     - %s\n' "$1"; }
not_ok() {
  FAIL=$((FAIL + 1))
  printf 'NOT OK - %s\n' "$1"
  sed 's/^/         | /' "$OUT" 2>/dev/null || true
}

# run <dir> <script> [args...]: run a skill script from <dir>; sets RC, OUT.
run() {
  local dir="$1" script="$2"
  shift 2
  set +e
  # stdin carries a marker: the scripts must never pass it on (lib.sh closes it).
  (cd "$dir" && bash "$SKILL_DIR/$script" "$@") <"$T/stdin.txt" >"$OUT" 2>&1
  RC=$?
  set -e
}

# expect_rc <code> <description>
expect_rc() {
  if [ "$RC" -eq "$1" ]; then ok "$2 (exit $RC)"; else not_ok "$2 (expected exit $1, got $RC)"; fi
}

# check <description> <command...>: passes when the command succeeds.
check() {
  local desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else not_ok "$desc"; fi
}
out_has() { grep -q -- "$1" "$OUT"; }
section() { printf '\n## %s\n' "$1"; }

# gh_set <branch> <state> [headRefOid]: the branch has exactly this one PR.
gh_set() {
  local k
  k="$(printf '%s' "$1" | tr '/' '_')"
  printf '%s %s\n' "$2" "${3:-}" >"$GH_STUB_DIR/$k"
}
# gh_add <branch> <state> [headRefOid]: add a newer PR for the same branch.
gh_add() {
  local k f
  k="$(printf '%s' "$1" | tr '/' '_')"
  f="$GH_STUB_DIR/$k"
  { printf '%s %s\n' "$2" "${3:-}"; cat "$f" 2>/dev/null || true; } >"$f.new"
  mv "$f.new" "$f"
}
no_pr_created() { ! grep -q "head $1" "$GH_STUB_DIR/create.log" 2>/dev/null; }
not_on_origin() { test -z "$(git -C "$REMOTE" branch --list "$1")"; }

# --- fixture ----------------------------------------------------------------------
# fixture <name>: sets REMOTE, TOP, APP (main repo), OTHER (second clone).
fixture() {
  local base="$T/$1" seed
  REMOTE="$base/remote.git"
  TOP="$base/top"
  APP="$TOP/app"
  OTHER="$base/other"
  seed="$base/seed"
  mkdir -p "$TOP"
  git init -q --bare "$REMOTE"
  git init -q "$seed"
  printf 'line1\nline2\nline3\n' >"$seed/file.txt"
  printf '# app\n' >"$seed/README.md"
  printf '.env\n.env.local\nnode_modules/\n.claude/\n' >"$seed/.gitignore"
  printf 'KEY=example\n' >"$seed/.env.example"
  printf 'lockfileVersion: 9\n' >"$seed/pnpm-lock.yaml"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m "initial"
  git -C "$seed" push -q "$REMOTE" main
  git clone -q "$REMOTE" "$APP"
  git clone -q "$REMOTE" "$OTHER"
  # Git-ignored local files that `new` should copy.
  printf 'SECRET=1\n' >"$APP/.env"
  printf 'LOCAL=1\n' >"$APP/.env.local"
  mkdir -p "$APP/packages/api"
  printf 'API=1\n' >"$APP/packages/api/.env"
}

# upstream_commit <file> <content> <message>: push a commit to origin/main.
upstream_commit() {
  printf '%s\n' "$2" >"$OTHER/$1"
  git -C "$OTHER" add -A
  git -C "$OTHER" commit -q -m "$3"
  git -C "$OTHER" push -q origin main
}

commit_in() { # commit_in <dir> <file> <content> <message>
  printf '%s\n' "$3" >"$1/$2"
  git -C "$1" add -A
  git -C "$1" commit -q -m "$4"
}

main_untouched() { # main repo still on main, no tracked changes
  [ "$(git -C "$APP" symbolic-ref --short HEAD)" = main ] &&
    [ -z "$(git -C "$APP" status --porcelain --untracked-files=no)" ]
}

# ==================================================================================
section "static safety checks"
# Ignores comment lines and messages that say "no --force". --force-with-lease
# (in push_branch only) is allowed; a plain --force is not.
check "no --force, reset --hard, rm -rf or eval in scripts" \
  sh -c "! grep -hE -- '--force([^-]|\$)|reset --hard|rm -rf|(^|[^a-z_])eval ' '$SKILL_DIR'/*.sh | grep -vE '^[[:space:]]*#|no --force'"
check "only lib.sh runs git push, and only inside push_branch" \
  sh -c "test \"\$(grep -lE '^[[:space:]]*git push' '$SKILL_DIR'/*.sh)\" = '$SKILL_DIR/lib.sh' && test \"\$(grep -cE '^[[:space:]]*git push' '$SKILL_DIR/lib.sh')\" = 2"
# Frontmatter keys and allowed-tools (issue #2, permission hardening).
check "frontmatter and allowed-tools checks (tests/frontmatter.sh)" \
  sh -c "bash '$SKILL_DIR/tests/frontmatter.sh' >'$T/frontmatter.log' 2>&1"

# ==================================================================================
section "new"
fixture new
WT="$TOP/.worktrees/app/feat-login"

run "$APP" new.sh feat/login
expect_rc 0 "new feat/login"
check "worktree created at <top>/.worktrees/app/feat-login" test -d "$WT"
check "branch feat/login checked out in the worktree" \
  test "$(git -C "$WT" symbolic-ref --short HEAD)" = feat/login
check "new branch has no upstream (not 'published')" \
  sh -c "! git -C '$WT' rev-parse --abbrev-ref '@{u}'"
check ".env copied" test -f "$WT/.env"
check ".env.local copied" test -f "$WT/.env.local"
check "nested packages/api/.env copied" test -f "$WT/packages/api/.env"
check "pnpm detected and run in the worktree" grep -q "pnpm install | cwd=$WT\$" "$STUB_LOG"
check "install command gets no stdin (a redirection is not passed on)" \
  sh -c "grep -q '^pnpm stdin=\$' '$STUB_LOG' && ! grep -q INJECTED-STDIN '$STUB_LOG'"
check "editor opened on the worktree" grep -q "code $WT\$" "$STUB_LOG"
check "prints the next command" out_has "cd '$WT' && claude\$"
mkdir -p "$TOP/.claude/skills"
run "$APP" new.sh test/add-dir
check "prints --add-dir <top> when root skills exist" \
  out_has "cd '$TOP/.worktrees/app/test-add-dir' && claude --add-dir '$TOP'"
check "main repo untouched (on main, clean)" main_untouched

run "$APP" new.sh feat/login
expect_rc 2 "new feat/login again: folder exists"

git -C "$APP" branch fix/existing
run "$APP" new.sh fix/existing
expect_rc 2 "new fix/existing: branch already exists"
check "no folder created for the existing branch" test ! -e "$TOP/.worktrees/app/fix-existing"

run "$APP" new.sh bogus/x
expect_rc 1 "invalid type rejected"
run "$APP" new.sh "feat/has space"
expect_rc 1 "name with space rejected"
run "$APP" new.sh feat
expect_rc 1 "missing <name> rejected"

run "$WT" new.sh chore/from-worktree
expect_rc 0 "new works when run from inside a worktree"
check "  ...and still creates it under <top>/.worktrees/app" test -d "$TOP/.worktrees/app/chore-from-worktree"

mkdir -p "$APP/.claude"
printf '{ "copy": [".env.local", "../escape"], "install": "pnpm install --frozen-lockfile", "baseBranch": "main" }\n' \
  >"$APP/.claude/worktree.json"
run "$APP" new.sh chore/cfg
expect_rc 0 "new with worktree.json (jq)"
check "config: .env.local copied" test -f "$TOP/.worktrees/app/chore-cfg/.env.local"
check "config: .env not copied (not listed)" test ! -e "$TOP/.worktrees/app/chore-cfg/.env"
check "config: unsafe path skipped" out_has "skipping unsafe path"
check "config: install command used" \
  grep -q "pnpm install --frozen-lockfile | cwd=$TOP/.worktrees/app/chore-cfg\$" "$STUB_LOG"

GWT_JSON_PARSER=python3 run "$APP" new.sh docs/cfg-py
expect_rc 0 "new with worktree.json (python3 fallback)"
check "python3 parser: .env.local copied, .env not" \
  sh -c "test -f '$TOP/.worktrees/app/docs-cfg-py/.env.local' && test ! -e '$TOP/.worktrees/app/docs-cfg-py/.env'"
printf '{ "install": "pnpm install" }\n' >"$APP/.claude/worktree.json"
for parser in jq python3; do
  GWT_JSON_PARSER="$parser" run "$APP" new.sh "test/nocopy-$parser"
  expect_rc 0 "config without 'copy' ($parser)"
  check "  ...falls back to copying the git-ignored .env" \
    test -f "$TOP/.worktrees/app/test-nocopy-$parser/.env"
done
printf '{ "copy": [] }\n' >"$APP/.claude/worktree.json"
run "$APP" new.sh test/emptycopy
check "config with \"copy\": [] copies nothing" test ! -e "$TOP/.worktrees/app/test-emptycopy/.env"
printf '{ "install": "pip install -r requirements.txt (into .venv)" }\n' >"$APP/.claude/worktree.json"
run "$APP" new.sh test/sentinel
check "config install text equal to the venv label is run as a command" \
  grep -qF "pip install -r requirements.txt (into .venv) | cwd=$TOP/.worktrees/app/test-sentinel" "$STUB_LOG"
check "  ...not as the built-in venv flow" sh -c "! grep -q 'python3 -m venv' '$OUT'"
rm "$APP/.claude/worktree.json"

run "$APP" new.sh test/tip-unset
check "push tip printed when push.autoSetupRemote is unset" \
  out_has "Tip:      first push with 'git push -u origin test/tip-unset'"
git config --global push.autoSetupRemote true
run "$APP" new.sh test/tip-set
check "push tip not printed when push.autoSetupRemote is true" sh -c "! grep -q 'Tip:' '$OUT'"
git config --global --unset push.autoSetupRemote

# ==================================================================================
section "main repo is read-only"
fixture guard

printf 'edited\n' >>"$APP/README.md"
run "$APP" new.sh feat/dirty-main
expect_rc 2 "new with dirty main repo"
check "nothing created (no folder, no branch)" \
  sh -c "test ! -e '$TOP/.worktrees/app/feat-dirty-main' && ! git -C '$APP' show-ref --verify --quiet refs/heads/feat/dirty-main"
git -C "$APP" checkout -q -- README.md

git -C "$APP" switch -q -c other-branch
run "$APP" new.sh feat/off-base
expect_rc 2 "new with main repo off the base branch"
git -C "$APP" switch -q main

upstream_commit up.txt "from upstream" "upstream change"
run "$APP" new.sh feat/ff
expect_rc 0 "new fast-forwards the main repo"
check "main repo is now at origin/main" \
  test "$(git -C "$APP" rev-parse HEAD)" = "$(git -C "$APP" rev-parse origin/main)"
check "new worktree contains the upstream change" test -f "$TOP/.worktrees/app/feat-ff/up.txt"

printf 'edited\n' >>"$APP/README.md"
run "$TOP/.worktrees/app/feat-ff" sync.sh
expect_rc 2 "sync with dirty main repo"
git -C "$APP" checkout -q -- README.md

commit_in "$APP" local.txt "local only" "local commit on main"
upstream_commit up2.txt "more upstream" "upstream change 2"
LOCAL_HEAD="$(git -C "$APP" rev-parse HEAD)"
run "$APP" new.sh feat/diverged
expect_rc 2 "new with main repo diverged from origin"
check "diverged main repo left as it was" test "$(git -C "$APP" rev-parse HEAD)" = "$LOCAL_HEAD"
check "nothing created for feat/diverged" test ! -e "$TOP/.worktrees/app/feat-diverged"

# ==================================================================================
section "list"
fixture list
run "$APP" new.sh feat/clean
run "$APP" new.sh feat/dirty
printf 'wip\n' >"$TOP/.worktrees/app/feat-dirty/wip.txt"
commit_in "$TOP/.worktrees/app/feat-clean" a.txt "a" "add a"
gh_set feat/clean OPEN
run "$APP" list.sh
expect_rc 0 "list"
check "main repo listed" out_has "app (main repo)"
check "feat-clean shown clean, 1 ahead, PR OPEN" grep -Eq '^feat-clean +feat/clean +clean +\+1 -0 +OPEN' "$OUT"
check "feat-dirty shown dirty, no PR" grep -Eq '^feat-dirty +feat/dirty +dirty +\+0 -0 +none' "$OUT"
run "$TOP/.worktrees/app/feat-dirty" list.sh
expect_rc 0 "list from inside a worktree"
check "  ...shows the same worktrees" grep -Eq '^feat-clean ' "$OUT"

# ==================================================================================
section "sync"
fixture sync
WT="$TOP/.worktrees/app/feat-rb"
run "$APP" new.sh feat/rb
commit_in "$WT" a.txt "a" "feature a"
upstream_commit b.txt "b" "upstream b"
run "$WT" sync.sh
expect_rc 0 "sync on an unpublished branch"
check "used rebase" out_has "Rebasing 'feat/rb' onto origin/main"
check "history is linear (no merge commits)" test -z "$(git -C "$WT" rev-list --merges origin/main..HEAD)"
check "origin/main is an ancestor of HEAD" git -C "$WT" merge-base --is-ancestor origin/main HEAD
check "main repo fast-forwarded too" \
  test "$(git -C "$APP" rev-parse HEAD)" = "$(git -C "$APP" rev-parse origin/main)"
check "unpublished branch is not pushed" not_on_origin feat/rb

# Published branch: rebase (never merge), then --force-with-lease.
WT="$TOP/.worktrees/app/feat-pub"
run "$APP" new.sh feat/pub
commit_in "$WT" p.txt "p" "feature p"
git -C "$WT" push -q -u origin feat/pub
OLD="$(git -C "$WT" rev-parse HEAD)"
upstream_commit c.txt "c" "upstream c"
run "$WT" sync.sh
expect_rc 0 "sync on a published branch"
check "  ...used rebase, not merge" sh -c "grep -q \"Rebasing 'feat/pub' onto origin/main\" '$OUT' && ! grep -qi merging '$OUT'"
check "  ...no merge commits" test -z "$(git -C "$WT" rev-list --merges origin/main..HEAD)"
check "  ...origin/main is an ancestor of HEAD" git -C "$WT" merge-base --is-ancestor origin/main HEAD
check "  ...commit rewritten (rebased)" test "$(git -C "$WT" rev-parse HEAD)" != "$OLD"
check "  ...pushed with --force-with-lease" out_has "Pushing 'feat/pub' with --force-with-lease (origin/feat/pub expected at $OLD)"
check "  ...origin/feat/pub is the rebased HEAD" \
  test "$(git -C "$REMOTE" rev-parse refs/heads/feat/pub)" = "$(git -C "$WT" rev-parse HEAD)"
run "$WT" sync.sh
expect_rc 0 "sync again with nothing new"
check "  ...nothing pushed" out_has "already up to date: nothing pushed"

# origin/<branch> has a commit the local branch never had: stop.
git -C "$OTHER" fetch -q origin
git -C "$OTHER" switch -q -c feat/pub origin/feat/pub
commit_in "$OTHER" remote-only.txt "r" "pushed from elsewhere"
git -C "$OTHER" push -q origin feat/pub
git -C "$OTHER" switch -q main
REMOTE_PUB="$(git -C "$REMOTE" rev-parse refs/heads/feat/pub)"
LOCAL_PUB="$(git -C "$WT" rev-parse HEAD)"
upstream_commit c2.txt "c2" "upstream c2"
run "$WT" sync.sh
expect_rc 2 "sync when origin/<branch> has commits missing locally"
check "  ...lists the missing commit" out_has "pushed from elsewhere"
check "  ...local branch not rebased" test "$(git -C "$WT" rev-parse HEAD)" = "$LOCAL_PUB"
check "  ...origin/feat/pub not overwritten" test "$(git -C "$REMOTE" rev-parse refs/heads/feat/pub)" = "$REMOTE_PUB"
git -C "$WT" pull -q --rebase origin feat/pub
run "$WT" sync.sh
expect_rc 0 "sync after pulling the remote commit"
check "  ...the remote commit is still on origin/feat/pub (rebased)" \
  sh -c "git -C '$REMOTE' log --format=%s refs/heads/feat/pub | grep -q 'pushed from elsewhere'"

# Published branch, conflict, `git rebase --continue`, then sync pushes.
WT="$TOP/.worktrees/app/fix-pubconf"
run "$APP" new.sh fix/pubconf
commit_in "$WT" file.txt "feature line" "feature edits file.txt (published)"
git -C "$WT" push -q -u origin fix/pubconf
PUB_OLD="$(git -C "$WT" rev-parse HEAD)"
upstream_commit file.txt "upstream line 2" "upstream edits file.txt again"
run "$WT" sync.sh
expect_rc 2 "sync of a published branch with a conflict"
check "  ...nothing pushed yet" test "$(git -C "$REMOTE" rev-parse refs/heads/fix/pubconf)" = "$PUB_OLD"
printf 'resolved\n' >"$WT/file.txt"
git -C "$WT" add file.txt
GIT_EDITOR=true git -C "$WT" rebase --continue >/dev/null 2>&1
run "$WT" sync.sh
expect_rc 0 "sync after 'git rebase --continue' (reflog shows the old tip)"
check "  ...pushed the resolved branch" \
  test "$(git -C "$REMOTE" rev-parse refs/heads/fix/pubconf)" = "$(git -C "$WT" rev-parse HEAD)"

# push_branch never pushes the base branch.
for b in main master; do
  set +e
  (cd "$WT" && bash -c '. "$1/lib.sh"; resolve_context; push_branch "$2"' _ "$SKILL_DIR" "$b") >"$OUT" 2>&1
  RC=$?
  set -e
  expect_rc 1 "push_branch refuses '$b'"
  check "  ...says it never pushes to the base" out_has "never push to the base branch"
done
MAIN_REMOTE="$(git -C "$REMOTE" rev-parse refs/heads/main)"
check "  ...origin/main unchanged" test "$(git -C "$OTHER" rev-parse origin/main)" = "$MAIN_REMOTE"

WT="$TOP/.worktrees/app/fix-conf"
run "$APP" new.sh fix/conf
commit_in "$WT" file.txt "feature line" "feature edits file.txt"
upstream_commit file.txt "upstream line" "upstream edits file.txt"
run "$WT" sync.sh
expect_rc 2 "sync with a conflict"
check "conflicting file listed" grep -q '^  file.txt$' "$OUT"
check "conflict left unresolved (rebase in progress)" test -d "$(git -C "$WT" rev-parse --git-path rebase-merge)"
git -C "$WT" rebase --abort

printf 'dirty\n' >"$WT/dirty.txt"
run "$WT" sync.sh
expect_rc 2 "sync with a dirty worktree"
rm "$WT/dirty.txt"

run "$APP" sync.sh
expect_rc 1 "sync without argument refused in the main repo"
check "  ...with the existing message" out_has "run this inside a worktree"

# Control from the main repo: sync/finish <type>/<name>.
run "$APP" new.sh feat/root-rb
commit_in "$TOP/.worktrees/app/feat-root-rb" r.txt "r" "root rebase feature"
upstream_commit d.txt "d" "upstream d"
run "$APP" sync.sh feat/root-rb
expect_rc 0 "sync feat/root-rb from the main repo (unpublished)"
check "  ...used rebase" out_has "Rebasing 'feat/root-rb' onto origin/main"
check "  ...rebased onto the new origin/main" \
  git -C "$TOP/.worktrees/app/feat-root-rb" merge-base --is-ancestor origin/main HEAD
check "  ...main repo untouched (on main, clean)" main_untouched

git -C "$TOP/.worktrees/app/feat-root-rb" push -q -u origin feat/root-rb
upstream_commit e.txt "e" "upstream e"
run "$APP" sync.sh feat/root-rb
expect_rc 0 "sync feat/root-rb from the main repo (published)"
check "  ...used rebase" out_has "Rebasing 'feat/root-rb' onto origin/main"
check "  ...pushed with --force-with-lease" out_has "with --force-with-lease"
check "  ...main repo untouched (on main, clean)" main_untouched

run "$APP" sync.sh feat/nope
expect_rc 1 "sync of an unknown branch"
run "$APP" sync.sh bogus/x
expect_rc 1 "sync with an invalid argument"

# ==================================================================================
section "finish"
fixture finish
WT="$TOP/.worktrees/app/feat-done"
run "$APP" new.sh feat/done
commit_in "$WT" d.txt "done" "Add done feature"

printf 'wip\n' >"$WT/wip.txt"
run "$WT" finish.sh
expect_rc 2 "finish with a dirty tree"
check "nothing pushed" test -z "$(git -C "$REMOTE" branch --list feat/done)"
rm "$WT/wip.txt"

run "$WT" finish.sh
expect_rc 2 "finish with no PR"
check "  ...says no PR found and that it never pushes" out_has "no PR found for 'feat/done'.*never pushes or opens PRs"
check "  ...nothing pushed" not_on_origin feat/done
check "  ...no PR created" no_pr_created feat/done
check "  ...worktree kept" test -d "$WT"

# The user pushes and opens the PR themselves.
git -C "$WT" push -q -u origin feat/done
gh_set feat/done OPEN "$(git -C "$WT" rev-parse HEAD)"
commit_in "$WT" d2.txt "d2" "local commit not pushed"
run "$WT" finish.sh
expect_rc 2 "finish with PR OPEN"
check "  ...reports awaiting merge" out_has "awaiting merge"
check "  ...local commit not pushed" \
  test "$(git -C "$REMOTE" rev-parse refs/heads/feat/done)" = "$(git -C "$WT" rev-parse HEAD~1)"
check "  ...no PR created" no_pr_created feat/done
git -C "$WT" push -q origin feat/done

gh_set feat/done CLOSED "$(git -C "$WT" rev-parse HEAD)"
run "$WT" finish.sh
expect_rc 2 "finish with PR CLOSED"
check "  ...reports CLOSED, nothing pushed" out_has "CLOSED without merging; nothing was pushed"

# Simulate the merge on the host: PR MERGED at the pushed head, and the
# head branch auto-deleted on origin.
gh_set feat/done MERGED "$(git -C "$WT" rev-parse HEAD)"
git -C "$REMOTE" branch -q -D feat/done
run "$WT" finish.sh
expect_rc 2 "finish with PR merged asks for confirmation"
check "prints the removal command" out_has "remove.sh' 'feat/done'"
check "worktree still kept" test -d "$WT"
check "merged + deleted remote branch is NOT re-created" not_on_origin feat/done

# Issue #7: a newer duplicate PR (closed, or open) for the same head.
gh_add feat/done CLOSED "$(git -C "$WT" rev-parse HEAD)"
run "$WT" finish.sh
expect_rc 2 "finish: merged PR plus a newer CLOSED duplicate"
check "  ...still sees the MERGED PR" out_has "is MERGED"
gh_add feat/done OPEN "$(git -C "$WT" rev-parse HEAD)"
run "$WT" finish.sh
expect_rc 2 "finish: an OPEN PR wins over MERGED and CLOSED"
check "  ...awaiting merge" out_has "awaiting merge"
gh_set feat/done MERGED "$(git -C "$WT" rev-parse HEAD)"
check "pr lookup uses gh pr list --state all, not gh pr view" \
  sh -c "grep -q '^pr list --head feat/done --state all' '$GH_STUB_DIR/calls.log' && ! grep -q '^pr view' '$GH_STUB_DIR/calls.log'"

# Local branch behind the merged PR head: nothing to lose, removal allowed.
WTB="$TOP/.worktrees/app/feat-behind"
run "$APP" new.sh feat/behind
commit_in "$WTB" b1.txt "b1" "behind 1"
BEHIND_LOCAL="$(git -C "$WTB" rev-parse HEAD)"
commit_in "$WTB" b2.txt "b2" "behind 2"
git -C "$WTB" push -q origin feat/behind
gh_set feat/behind MERGED "$(git -C "$WTB" rev-parse HEAD)"
git -C "$WTB" switch -q --detach
git -C "$APP" branch -q -f feat/behind "$BEHIND_LOCAL"
git -C "$WTB" switch -q feat/behind
git -C "$REMOTE" branch -q -D feat/behind
run "$WTB" finish.sh
expect_rc 2 "finish: local branch behind the merged PR head"
check "  ...says it is behind and asks for removal" \
  sh -c "grep -q 'is behind the merged PR head' '$OUT' && grep -q \"remove.sh' 'feat/behind'\" '$OUT'"
run "$APP" remove.sh feat/behind
expect_rc 0 "  ...remove.sh accepts a branch behind the merged head"
check "  ...worktree removed" test ! -e "$WTB"

# No gh: stop, never push.
WTG="$TOP/.worktrees/app/feat-nogh"
run "$APP" new.sh feat/nogh
commit_in "$WTG" g.txt "g" "no gh"
mkdir -p "$T/nogh"
for tool in git bash sh dirname basename grep sed tr head cat jq mktemp env; do
  p="$(command -v "$tool" || true)"; [ -n "$p" ] && ln -sf "$p" "$T/nogh/$tool"
done
set +e
(cd "$WTG" && PATH="$T/nogh" bash "$SKILL_DIR/finish.sh") <"$T/stdin.txt" >"$OUT" 2>&1
RC=$?
set -e
expect_rc 1 "finish without gh"
check "  ...error says gh is missing" out_has "gh is not available"
check "  ...nothing pushed" not_on_origin feat/nogh

WT2="$TOP/.worktrees/app/feat-extra"
run "$APP" new.sh feat/extra
commit_in "$WT2" e.txt "e" "extra feature"
gh_set feat/extra MERGED "$(git -C "$WT2" rev-parse HEAD)"
commit_in "$WT2" e2.txt "e2" "commit after the merge"
run "$WT2" finish.sh
expect_rc 2 "finish: PR merged but local has an extra commit"
check "  ...lists the extra commit" out_has "commit after the merge"
check "  ...nothing pushed" not_on_origin feat/extra
check "  ...no PR created" no_pr_created feat/extra

run "$WT" remove.sh feat/done
expect_rc 2 "remove.sh from inside the worktree is refused"
check "  ...tells to return to the main repo" out_has "Return to the main repo"
check "  ...worktree still kept" test -d "$WT"

run "$APP" new.sh feat/open
commit_in "$TOP/.worktrees/app/feat-open" o.txt "o" "open feature"
gh_set feat/open OPEN "$(git -C "$TOP/.worktrees/app/feat-open" rev-parse HEAD)"
run "$APP" remove.sh feat/open
expect_rc 2 "remove.sh refused when the PR is not merged"
check "  ...worktree kept" test -d "$TOP/.worktrees/app/feat-open"

# Item 2: a commit made after the merge must block the removal.
commit_in "$WT" late.txt "late" "late commit after merge"
LATE="$(git -C "$WT" rev-parse HEAD)"
run "$APP" remove.sh feat/done
expect_rc 2 "remove.sh with a local commit after the PR head"
check "  ...lists the unpushed commit" out_has "late commit after merge"
check "  ...worktree kept" test -d "$WT"
check "  ...branch kept, commit still reachable" \
  test "$(git -C "$APP" rev-parse refs/heads/feat/done)" = "$LATE"
gh_set feat/done MERGED "$LATE" # pretend the PR head includes it

# Item 3: ignored files. node_modules/ and a copied .env do not block.
mkdir -p "$WT/node_modules/pkg"
printf 'x\n' >"$WT/node_modules/pkg/index.js"
printf 'db\n' >"$WT/local.db"
printf 'local.db\n' >>"$WT/.gitignore"
git -C "$WT" commit -q -am "ignore local.db"
gh_set feat/done MERGED "$(git -C "$WT" rev-parse HEAD)"
run "$APP" remove.sh feat/done
expect_rc 2 "remove.sh with an unexpected ignored file"
check "  ...lists local.db" grep -q '^  local.db$' "$OUT"
check "  ...does not list node_modules or .env" sh -c "! grep -Eq '^  (node_modules/|\.env)' '$OUT'"
check "  ...worktree kept" test -f "$WT/local.db"
run "$WT" finish.sh
expect_rc 2 "finish confirmation mentions the ignored file"
check "  ...warning about --discard-ignored" out_has "unless --discard-ignored"

run "$APP" remove.sh feat/done --discard-ignored
expect_rc 0 "remove.sh after merge with --discard-ignored, from the main repo"
check "worktree folder removed" test ! -e "$WT"
check "local branch deleted (with -D: not merged locally)" \
  sh -c "! git -C '$APP' show-ref --verify --quiet refs/heads/feat/done"
check "worktree no longer registered" sh -c "! git -C '$APP' worktree list | grep -q feat-done"
check "main repo untouched (on main, clean)" main_untouched

# Expected ignored entries only (node_modules/ + copied .env): no block.
WT3="$TOP/.worktrees/app/feat-plain"
run "$APP" new.sh feat/plain
commit_in "$WT3" p.txt "p" "plain feature"
mkdir -p "$WT3/node_modules/pkg"
printf 'x\n' >"$WT3/node_modules/pkg/index.js"
gh_set feat/plain MERGED "$(git -C "$WT3" rev-parse HEAD)"
check "  (fixture: worktree has .env and node_modules/)" sh -c "test -f '$WT3/.env' && test -d '$WT3/node_modules'"
run "$APP" remove.sh feat/plain
expect_rc 0 "remove.sh with only node_modules/ and copied .env ignored"
check "  ...worktree removed" test ! -e "$WT3"

# finish <type>/<name> from the main repo.
WT4="$TOP/.worktrees/app/feat-root-fin"
run "$APP" new.sh feat/root-fin
commit_in "$WT4" f.txt "f" "Root finish feature"
run "$APP" finish.sh feat/root-fin
expect_rc 2 "finish feat/root-fin from the main repo (no PR)"
check "  ...no PR found" out_has "no PR found"
check "  ...nothing pushed" not_on_origin feat/root-fin
check "  ...no PR created" no_pr_created feat/root-fin
gh_set feat/root-fin MERGED "$(git -C "$WT4" rev-parse HEAD)"
run "$APP" finish.sh feat/root-fin
expect_rc 2 "finish feat/root-fin after merge asks for confirmation"
run "$APP" remove.sh feat/root-fin
expect_rc 0 "  ...then remove.sh from the main repo"
check "  ...worktree removed" test ! -e "$WT4"
run "$APP" finish.sh feat/nope
expect_rc 1 "finish of an unknown branch"

run "$APP" finish.sh --remove feat/root-fin
expect_rc 1 "finish.sh --remove is no longer accepted"
check "  ...usage error points to remove.sh" out_has "usage: finish.sh .*remove.sh <type>/<name>"
run "$APP" remove.sh
expect_rc 1 "remove.sh without arguments"
check "  ...usage error" out_has "usage: remove.sh"
run "$APP" remove.sh feat/x --force
expect_rc 1 "remove.sh with an unknown option"

run "$APP" new.sh chore/empty
run "$TOP/.worktrees/app/chore-empty" finish.sh
expect_rc 2 "finish with no commits ahead"
check "  ...no PR created" no_pr_created chore/empty
check "gh pr create never called" test ! -e "$GH_STUB_DIR/create.log"

# ==================================================================================
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
printf 'temp dir (not deleted): %s\n' "$T"
[ "$FAIL" -eq 0 ]
