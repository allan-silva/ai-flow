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

cat >"$STUB/code" <<'EOF'
#!/usr/bin/env bash
printf 'code %s\n' "$*" >>"$STUB_LOG"
EOF
cat >"$STUB/pnpm" <<'EOF'
#!/usr/bin/env bash
printf 'pnpm %s | cwd=%s\n' "$*" "$(pwd -P)" >>"$STUB_LOG"
EOF
cat >"$STUB/pip" <<'EOF'
#!/usr/bin/env bash
printf 'pip %s | cwd=%s\n' "$*" "$(pwd -P)" >>"$STUB_LOG"
EOF
# gh stub: per branch (/ -> _), $GH_STUB_DIR/<key> holds the PR state and
# $GH_STUB_DIR/<key>.oid its headRefOid. Set them with gh_set in the tests.
cat >"$STUB/gh" <<'EOF'
#!/usr/bin/env bash
key() { printf '%s' "$1" | tr '/' '_'; }
case "${1:-} ${2:-}" in
  "pr view")
    f="$GH_STUB_DIR/$(key "$3")"
    [ -f "$f" ] || { echo "no pull requests found for branch \"$3\"" >&2; exit 1; }
    field=""
    shift 3
    while [ "$#" -gt 0 ]; do
      case "$1" in --json) field="$2"; shift ;; esac
      shift
    done
    case "$field" in
      state) cat "$f" ;;
      headRefOid) cat "$f.oid" 2>/dev/null || true ;;
      *) echo "gh stub: unsupported --json $field" >&2; exit 1 ;;
    esac ;;
  "pr create")
    shift 2; head=""; title=""
    while [ "$#" -gt 0 ]; do
      case "$1" in --head) head="$2"; shift ;; --title) title="$2"; shift ;; esac
      shift
    done
    echo OPEN >"$GH_STUB_DIR/$(key "$head")"
    git rev-parse "$head" >"$GH_STUB_DIR/$(key "$head").oid"
    printf 'create head=%s title=%s\n' "$head" "$title" >>"$GH_STUB_DIR/create.log"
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
  (cd "$dir" && bash "$SKILL_DIR/$script" "$@") >"$OUT" 2>&1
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

# gh_set <branch> <state> [headRefOid]: configure the gh stub.
gh_set() {
  local k
  k="$(printf '%s' "$1" | tr '/' '_')"
  echo "$2" >"$GH_STUB_DIR/$k"
  if [ "$#" -ge 3 ]; then echo "$3" >"$GH_STUB_DIR/$k.oid"; fi
}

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
# Ignores comment lines and messages that say "no --force".
check "no --force, reset --hard, rm -rf or eval in scripts" \
  sh -c "! grep -hE -- '--force|reset --hard|rm -rf|(^|[^a-z_])eval ' '$SKILL_DIR'/*.sh | grep -vE '^[[:space:]]*#|no --force'"
# Claude Code may not detect a skill whose frontmatter has unknown keys (issue #2).
check "SKILL.md frontmatter uses only Claude Code keys" \
  sh -c "! awk 'NR==1&&/^---\$/{f=1;next} f&&/^---\$/{exit} f' '$SKILL_DIR/SKILL.md' |
    grep -E '^[A-Za-z_-]+:' | cut -d: -f1 |
    grep -vxE 'name|description|allowed-tools|disallowed-tools|disable-model-invocation|user-invocable|argument-hint|arguments|context|agent|paths|model'"
check "SKILL.md frontmatter has no disable-model-invocation" \
  sh -c "! grep -q '^disable-model-invocation:' '$SKILL_DIR/SKILL.md'"
check "ai-flow.json declares scope root" \
  grep -qE '\"scope\"[[:space:]]*:[[:space:]]*\"root\"' "$SKILL_DIR/ai-flow.json"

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
check "used rebase" out_has "rebasing onto origin/main"
check "history is linear (no merge commits)" test -z "$(git -C "$WT" rev-list --merges origin/main..HEAD)"
check "origin/main is an ancestor of HEAD" git -C "$WT" merge-base --is-ancestor origin/main HEAD
check "main repo fast-forwarded too" \
  test "$(git -C "$APP" rev-parse HEAD)" = "$(git -C "$APP" rev-parse origin/main)"

WT="$TOP/.worktrees/app/feat-pub"
run "$APP" new.sh feat/pub
commit_in "$WT" p.txt "p" "feature p"
git -C "$WT" push -q -u origin feat/pub
OLD="$(git -C "$WT" rev-parse HEAD)"
upstream_commit c.txt "c" "upstream c"
run "$WT" sync.sh
expect_rc 0 "sync on a published branch"
check "used merge" out_has "merging origin/main"
check "HEAD is a merge commit" test "$(git -C "$WT" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" = 3
check "published commit not rewritten" git -C "$WT" merge-base --is-ancestor "$OLD" HEAD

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
check "  ...used rebase" out_has "rebasing onto origin/main"
check "  ...rebased onto the new origin/main" \
  git -C "$TOP/.worktrees/app/feat-root-rb" merge-base --is-ancestor origin/main HEAD
check "  ...main repo untouched (on main, clean)" main_untouched

git -C "$TOP/.worktrees/app/feat-root-rb" push -q -u origin feat/root-rb
upstream_commit e.txt "e" "upstream e"
run "$APP" sync.sh feat/root-rb
expect_rc 0 "sync feat/root-rb from the main repo (published)"
check "  ...used merge" out_has "merging origin/main"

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
expect_rc 2 "finish with PR not merged"
check "reports awaiting merge" out_has "awaiting merge"
check "branch pushed to origin" test -n "$(git -C "$REMOTE" branch --list feat/done)"
check "upstream set" test "$(git -C "$WT" rev-parse --abbrev-ref '@{u}')" = origin/feat/done
check "PR created with the commit subject as title" \
  grep -q "create head=feat/done title=Add done feature" "$GH_STUB_DIR/create.log"
check "worktree kept" test -d "$WT"

# Simulate the merge on the host: PR MERGED at the pushed head, and the
# head branch auto-deleted on origin.
gh_set feat/done MERGED "$(git -C "$WT" rev-parse HEAD)"
git -C "$REMOTE" branch -q -D feat/done
run "$WT" finish.sh
expect_rc 2 "finish with PR merged asks for confirmation"
check "prints the removal command" out_has "remove.sh' 'feat/done'"
check "worktree still kept" test -d "$WT"
check "merged + deleted remote branch is NOT re-created" test -z "$(git -C "$REMOTE" branch --list feat/done)"

WT2="$TOP/.worktrees/app/feat-extra"
run "$APP" new.sh feat/extra
commit_in "$WT2" e.txt "e" "extra feature"
gh_set feat/extra MERGED "$(git -C "$WT2" rev-parse HEAD)"
commit_in "$WT2" e2.txt "e2" "commit after the merge"
run "$WT2" finish.sh
expect_rc 2 "finish: PR merged but local has an extra commit"
check "  ...lists the extra commit" out_has "commit after the merge"
check "  ...nothing pushed" test -z "$(git -C "$REMOTE" branch --list feat/extra)"
check "  ...no PR created" sh -c "! grep -q 'head=feat/extra' '$GH_STUB_DIR/create.log'"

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
expect_rc 2 "finish feat/root-fin from the main repo"
check "  ...awaiting merge" out_has "awaiting merge"
check "  ...branch pushed" test -n "$(git -C "$REMOTE" branch --list feat/root-fin)"
check "  ...PR created" grep -q "head=feat/root-fin" "$GH_STUB_DIR/create.log"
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
check "  ...no PR created" sh -c "! grep -q 'head=chore/empty' '$GH_STUB_DIR/create.log'"

# ==================================================================================
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
printf 'temp dir (not deleted): %s\n' "$T"
[ "$FAIL" -eq 0 ]
