#!/usr/bin/env bash
# Tests for the systemic-view skill.
#
# Builds, in a fresh temporary directory, an app root with three small git
# apps cloned from bare "origin" remotes:
#   api     a worktree .worktrees/api/feat-orders-v2 (branch feat/orders-v2)
#   web     a branch feat/old-idea with no worktree, a binary and a big file
#   worker  its origin is one commit ahead (the main checkout is behind);
#           no reference to the change
#   shop    unlisted, calls the endpoint "/v2/orders" in code (plus hits in
#           vendor/, a lockfile, a binary file, a test and a long line)
#   billing unlisted, mentions "/v2/orders" only in its CHANGELOG
# plus a folder that is not a git repository. Your global git config is not
# used. Then checks refs.sh, show.sh, that no script changes any repository,
# the shared frontmatter check, and the document templates.
#
# The temporary directory is left in place (the skill never uses rm -rf);
# its path is printed at the end. Usage: bash tests/run.sh
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d "${TMPDIR:-/tmp}/sv-test.XXXXXX")"
T="$(cd "$T" && pwd -P)"

# --- isolated git config --------------------------------------------------------
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$T/gitconfig"
git config --global user.name "Test"
git config --global user.email "test@example.invalid"
git config --global init.defaultBranch main
git config --global advice.detachedHead false
unset GIT_DIR GIT_WORK_TREE SYSTEMIC_SHOW_MAX_BYTES SYSTEMIC_SHOW_MAX_ENTRIES || true

# --- assertion helpers ------------------------------------------------------------
PASS=0
FAIL=0
OUT="$T/out"
RC=0

ok() { PASS=$((PASS + 1)); printf 'ok     - %s\n' "$1"; }
not_ok() {
  FAIL=$((FAIL + 1))
  printf 'NOT OK - %s\n' "$1"
  sed 's/^/         | /' "$OUT" 2>/dev/null | head -n 40 || true
}

# run <script> [args...]: run a skill script from $T with the fixture app
# root; stdin carries a marker the scripts must never pass on. Sets RC, OUT.
run() {
  local script="$1"
  shift
  set +e
  (cd "$T" && SYSTEMIC_APP_ROOT="$ROOT" bash "$SKILL_DIR/$script" "$@") <"$T/stdin.txt" >"$OUT" 2>&1
  RC=$?
  set -e
}

expect_rc() {
  if [ "$RC" -eq "$1" ]; then ok "$2 (exit $RC)"; else not_ok "$2 (expected exit $1, got $RC)"; fi
}
check() {
  local desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else not_ok "$desc"; fi
}
out_has() { grep -q -- "$1" "$OUT"; }
out_lacks() { ! grep -q -- "$1" "$OUT"; }
section() { printf '\n## %s\n' "$1"; }

# --- fixture ----------------------------------------------------------------------
ROOT="$T/root"
REMOTES="$T/remotes"
mkdir -p "$ROOT" "$REMOTES"
printf 'INJECTED-STDIN\n' >"$T/stdin.txt"

# new_app <name>: bare origin + seed commit + clone at $ROOT/<name>.
new_app() {
  local name="$1" seed="$T/seed-$1"
  git init -q --bare "$REMOTES/$name.git"
  git init -q "$seed"
  mkdir -p "$seed/src"
  printf '# %s\n' "$name" >"$seed/README.md"
  printf 'export const name = "%s";\n' "$name" >"$seed/src/index.ts"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m "init $name"
  git -C "$seed" remote add origin "$REMOTES/$name.git"
  git -C "$seed" push -q origin main
  git -C "$REMOTES/$name.git" symbolic-ref HEAD refs/heads/main
  git clone -q "$REMOTES/$name.git" "$ROOT/$name"
}

new_app api
new_app web
new_app worker

# api: a worktree with a committed change, in the git-worktree layout.
git -C "$ROOT/api" worktree add -q --no-track -b feat/orders-v2 "$ROOT/.worktrees/api/feat-orders-v2" main
printf 'export type Order = { id: string; total: number };\n' >"$ROOT/.worktrees/api/feat-orders-v2/src/order.ts"
git -C "$ROOT/.worktrees/api/feat-orders-v2" add -A
git -C "$ROOT/.worktrees/api/feat-orders-v2" commit -q -m "orders v2 type"

# web: a branch without a worktree, pushed; a binary file and a big file on main.
git -C "$ROOT/web" branch -q feat/old-idea main
git -C "$ROOT/web" checkout -q feat/old-idea
printf 'only on the branch\n' >"$ROOT/web/src/idea.ts"
git -C "$ROOT/web" add -A
git -C "$ROOT/web" commit -q -m "old idea"
git -C "$ROOT/web" push -q origin feat/old-idea
git -C "$ROOT/web" checkout -q main
printf 'PNG\000\001\002binary' >"$ROOT/web/logo.png"
awk 'BEGIN { for (i = 0; i < 3000; i++) print "line " i " of a big generated file" }' >"$ROOT/web/big.txt"
mkdir -p "$ROOT/web/many"
i=0
while [ "$i" -lt 30 ]; do
  printf '%s\n' "$i" >"$ROOT/web/many/f$i.txt"
  i=$((i + 1))
done
git -C "$ROOT/web" add -A
git -C "$ROOT/web" commit -q -m "assets"
git -C "$ROOT/web" push -q origin main

# worker: origin gets a commit the main checkout does not have.
git clone -q "$REMOTES/worker.git" "$T/worker-other"
printf 'retry = 3\n' >"$T/worker-other/config.toml"
git -C "$T/worker-other" add -A
git -C "$T/worker-other" commit -q -m "upstream change"
git -C "$T/worker-other" push -q origin main
# Fetch now, so the fetch inside refs.sh has nothing new to bring and the
# before/after comparison below covers every ref.
git -C "$ROOT/worker" fetch -q origin

# shop: references the endpoint in code; noise that must be excluded.
new_app shop
S="$ROOT/shop"
mkdir -p "$S/src" "$S/vendor/lib" "$S/test" "$S/dist"
printf 'const url = "/v2/orders";\nexport const apixv2 = 1;\n' >"$S/src/client.ts"
printf 'it("calls /v2/orders", () => {});\n' >"$S/test/client.test.ts"
printf 'fetch("/v2/orders")\n' >"$S/vendor/lib/copy.js"
printf 'fetch("/v2/orders")\n' >"$S/dist/bundle.js"
printf '{ "resolved": "/v2/orders" }\n' >"$S/package-lock.json"
printf 'BIN\000/v2/orders\000\n' >"$S/blob.bin"
awk 'BEGIN { s = "const longLine = \"/v2/orders"; for (i = 0; i < 40; i++) s = s "-padding"; print s "\";" }' >"$S/src/long.ts"
# Credential files tracked by mistake, with a fake secret next to the key.
printf 'ORDERS_API_KEY=FAKE_SECRET_VALUE_123  # /v2/orders\n' >"$S/.env"
mkdir -p "$S/deploy"
printf -- '-----BEGIN PRIVATE KEY----- FAKE_SECRET_VALUE_123 /v2/orders\n' >"$S/deploy/client.pem"
printf 'export const names = 1;\nconst price = "$9.99 each";\nconst q = "it'"'"'s quoted";\n' >"$S/src/misc.ts"
git -C "$S" add -A
git -C "$S" commit -q -m "shop client"
git -C "$S" push -q origin main

# billing: mentions the endpoint only in a changelog.
new_app billing
printf '# Changelog\n\n- 1.2.0: stopped calling /v2/orders\n' >"$ROOT/billing/CHANGELOG.md"
git -C "$ROOT/billing" add -A
git -C "$ROOT/billing" commit -q -m "changelog"
git -C "$ROOT/billing" push -q origin main

mkdir -p "$ROOT/notgit"
printf 'x\n' >"$ROOT/notgit/file.txt"

# snapshot <file>: status, refs, HEAD and worktrees of every repository.
snapshot() {
  local app
  for app in api web worker shop billing; do
    printf '== %s\n' "$app"
    git -C "$ROOT/$app" symbolic-ref -q HEAD || true
    git -C "$ROOT/$app" rev-parse HEAD
    git -C "$ROOT/$app" status --porcelain=v1 --untracked-files=all
    git -C "$ROOT/$app" for-each-ref --format='%(refname) %(objectname)'
    git -C "$ROOT/$app" worktree list --porcelain
    git -C "$ROOT/$app" stash list
  done
  git -C "$ROOT/.worktrees/api/feat-orders-v2" status --porcelain=v1 --untracked-files=all
  find "$ROOT" -path '*/.git' -prune -o -print | LC_ALL=C sort
}
snapshot >"$T/before.txt"

# ==================================================================================
section "refs.sh"

run refs.sh api orders-v2
expect_rc 0 "refs.sh api (up to date, on base)"
check "  ...app root" out_has "App root: $ROOT"
check "  ...base branch" out_has "Base branch: main"
check "  ...origin fetched" out_has "Origin: fetched"
check "  ...ahead/behind" out_has "origin: ahead 0, behind 0 (vs origin/main)"
check "  ...main checkout clean" out_has "tree:   clean"
check "  ...worktree listed with branch and state" \
  grep -qE "^  $ROOT/.worktrees/api/feat-orders-v2	feat/orders-v2	clean	[0-9a-f]{40}$" "$OUT"
check "  ...local branch with its worktree" \
  grep -qE "^  feat/orders-v2	[0-9a-f]+	[0-9-]+	worktree: $ROOT/.worktrees/api/feat-orders-v2$" "$OUT"
check "  ...newest local branch first" \
  sh -c "grep -A1 '^Local branches' '$OUT' | tail -n 1 | grep -q 'feat/orders-v2'"
check "  ...WIP flagged for the slug (branch)" out_has "branch: feat/orders-v2"
check "  ...WIP flagged for the slug (worktree folder)" out_has "worktree folder: $ROOT/.worktrees/api/feat-orders-v2"
check "  ...WIP line" out_has "WIP: work named 'orders-v2'"
check "  ...output folder absent" out_has "Output folder: $ROOT/.systemic/orders-v2 (absent)"
check "  ...no decision" out_lacks "decision needed"

run refs.sh web
expect_rc 0 "refs.sh web (no slug)"
check "  ...branch without worktree" \
  grep -qE "^  feat/old-idea	[0-9a-f]+	[0-9-]+	no worktree$" "$OUT"
check "  ...remote branch listed" grep -qE "^  origin/feat/old-idea	" "$OUT"
check "  ...origin/HEAD not listed as a branch" out_lacks "origin/HEAD"
check "  ...no worktrees" sh -c "grep -A1 '^Worktrees' '$OUT' | grep -q '(none)'"
check "  ...no slug section" out_lacks "Work in progress"

run refs.sh web other-thing
expect_rc 0 "refs.sh web with a slug that has no work"
check "  ...no WIP" sh -c "grep -A1 '^Work in progress' '$OUT' | grep -q '(none)'"

run refs.sh worker
expect_rc 2 "refs.sh worker (main checkout behind origin)"
check "  ...behind count" out_has "origin: ahead 0, behind 1 (vs origin/main)"
check "  ...BEHIND flag" out_has "BEHIND: the main checkout is 1 commit(s) behind origin/main"
check "  ...decision asks before pulling" out_has "decision needed: main checkout of 'worker' is 1 commit(s) behind"
check "  ...the report is printed before the decision" out_has "Remote branches"

mkdir -p "$ROOT/.systemic/taken"
run refs.sh api taken
expect_rc 2 "refs.sh with an existing output folder"
check "  ...EXISTS" out_has "Output folder: $ROOT/.systemic/taken (EXISTS)"
check "  ...asks update or new slug" out_has "decision needed: .*update those documents, or pick a new slug"
rmdir "$ROOT/.systemic/taken" "$ROOT/.systemic"

run refs.sh nope
expect_rc 1 "refs.sh on a nonexistent app"
check "  ...error" out_has "error: app 'nope' not found"
run refs.sh notgit
expect_rc 1 "refs.sh on a folder that is not a git repo"
check "  ...error" out_has "is not a git repository"
run refs.sh ../api
expect_rc 1 "refs.sh with a path as app"
run refs.sh -x
expect_rc 1 "refs.sh with an option-like app"
run refs.sh .worktrees
expect_rc 1 "refs.sh on .worktrees"
run refs.sh api 'Bad_Slug'
expect_rc 1 "refs.sh with a slug that is not kebab-case"
run refs.sh
expect_rc 1 "refs.sh without arguments"
check "  ...usage" out_has "usage: refs.sh <app> \[<slug>\]"

# A main checkout off its base branch.
git -C "$ROOT/web" checkout -q feat/old-idea
run refs.sh web
expect_rc 2 "refs.sh when the main checkout is not on the base branch"
check "  ...decision" out_has "is on 'feat/old-idea', not on the base branch 'main'"
git -C "$ROOT/web" checkout -q main

# ==================================================================================
section "show.sh"

run show.sh api main src/index.ts
expect_rc 0 "show.sh a file on main"
check "  ...header with the full commit SHA" \
  grep -qE "^==> app=api ref=main commit=[0-9a-f]{40} path=src/index.ts \(file, [0-9]+ bytes\)$" "$OUT"
check "  ...content" out_has 'export const name = "api";'

run show.sh api feat/orders-v2 src/order.ts
expect_rc 0 "show.sh a file in a worktree's branch"
check "  ...content" out_has "export type Order"

run show.sh web feat/old-idea src/idea.ts
expect_rc 0 "show.sh a file in a branch without worktree"
check "  ...content" out_has "only on the branch"

run show.sh web origin/feat/old-idea ./src/idea.ts
expect_rc 0 "show.sh a remote branch, path with ./"

run show.sh web main src/
expect_rc 0 "show.sh lists a directory"
check "  ...directory header" out_has "path=src (directory, 1 entries)"
check "  ...ls-tree entry" grep -qE "	index.ts$" "$OUT"
run show.sh web main .
expect_rc 0 "show.sh lists the top folder"
check "  ...entries" out_has "README.md"

run show.sh web main src/idea.ts
expect_rc 1 "show.sh a path that does not exist at the ref"
check "  ...error" out_has "not found at main"

run show.sh web main logo.png
expect_rc 2 "show.sh refuses a binary file"
check "  ...message" out_has "binary file"
check "  ...content not printed" out_lacks "PNG"

run show.sh web main big.txt
expect_rc 0 "show.sh a file under the default limit"
SYSTEMIC_SHOW_MAX_BYTES=1000
export SYSTEMIC_SHOW_MAX_BYTES
run show.sh web main big.txt
expect_rc 2 "show.sh refuses a file over the limit"
check "  ...message" out_has "over the 1000-byte limit"
check "  ...content not printed" out_lacks "line 0 of a big"
unset SYSTEMIC_SHOW_MAX_BYTES
SYSTEMIC_SHOW_MAX_ENTRIES=10
export SYSTEMIC_SHOW_MAX_ENTRIES
run show.sh web main many
expect_rc 2 "show.sh cuts a listing over the limit"
check "  ...cut message" out_has "listing cut at 10 of 30 entries"
check "  ...10 entries printed" sh -c "[ \"\$(grep -c '	many/\\|	f[0-9]*.txt' '$OUT')\" -eq 10 ]"
unset SYSTEMIC_SHOW_MAX_ENTRIES

run show.sh api --output=/tmp/sv-injected src/index.ts
expect_rc 1 "show.sh refuses --output=... as ref"
check "  ...nothing written" test ! -e /tmp/sv-injected
run show.sh api -p src/index.ts
expect_rc 1 "show.sh refuses an option-like ref"
run show.sh api main ../web/src/index.ts
expect_rc 1 "show.sh refuses '..' in the path"
run show.sh api main src/../../web
expect_rc 1 "show.sh refuses '..' inside the path"
run show.sh api main /etc/passwd
expect_rc 1 "show.sh refuses an absolute path"
run show.sh api main --name-only
expect_rc 1 "show.sh refuses an option-like path"
run show.sh api main ':(glob)*'
expect_rc 1 "show.sh refuses pathspec magic"
run show.sh api no-such-branch src/index.ts
expect_rc 1 "show.sh refuses an unknown ref"
check "  ...error" out_has "unknown ref 'no-such-branch'"
run show.sh api 'main:src/index.ts' src/index.ts
expect_rc 1 "show.sh refuses a ref that is not a commit"
run show.sh api main
expect_rc 1 "show.sh with a missing argument"
run show.sh notgit main file.txt
expect_rc 1 "show.sh on a folder that is not a git repo"
run show.sh nope main README.md
expect_rc 1 "show.sh on a nonexistent app"

# ==================================================================================
section "discover.sh"

run discover.sh --skip=api --skip=web "/v2/orders"
expect_rc 0 "discover.sh over the unlisted apps"
check "  ...listed apps skipped as already analyzed" \
  sh -c "grep -q '^    api: already analyzed' '$OUT' && grep -q '^    web: already analyzed' '$OUT'"
check "  ...non-git folder skipped" out_has "^    notgit: not a git repository"
check "  ...hidden folders skipped" out_has "^    .worktrees: worktrees folder"
check "  ...scanned apps listed" out_has "scanned (3): billing shop worker"
check "  ...base ref and SHA per app" grep -qE "^== shop   base: main @ [0-9a-f]{40} \(local branch\)$" "$OUT"
check "  ...shop: hits in code (likely)" \
  sh -c "sed -n '/^== shop/,/^== /p' '$OUT' | grep -q 'src/client.ts:1: const url = \"/v2/orders\";   \[code\]'"
check "  ...shop: kinds summary" sh -c "sed -n '/^== shop/,/^== /p' '$OUT' | grep -q 'hits: 5   (code 2, secret 2, test 1)'"
check "  ...credential files: never their content" out_lacks "FAKE_SECRET_VALUE_123"
check "  ...credential file: path, line and marker" \
  out_has "^    .env:1: \[content hidden: credential file\]   \[secret\]$"
check "  ...normal code hit still shows its content" out_has 'src/client.ts:1: const url = "/v2/orders";'
check "  ...billing: only a changelog hit (noise)" \
  sh -c "sed -n '/^== billing/,/^== /p' '$OUT' | grep -q 'hits: 1   (docs 1)' && sed -n '/^== billing/,/^== /p' '$OUT' | grep -q 'CHANGELOG.md:3: .*\[docs\]'"
check "  ...worker: no hits (absent)" out_has "with no hits: worker"
check "  ...vendor/ excluded" out_lacks "vendor/"
check "  ...dist/ excluded" out_lacks "dist/"
check "  ...lockfile excluded" out_lacks "package-lock.json"
check "  ...binary file skipped" out_lacks "blob.bin"
check "  ...long sample line cut to 160 characters" \
  sh -c "grep 'src/long.ts' '$OUT' | grep -q -- '-pad\.\.\.   \[code\]' && [ \"\$(grep 'src/long.ts' '$OUT' | wc -c)\" -lt 220 ]"
check "  ...limits stated" out_has "No hits is not proof of not affected"
check "  ...freshness of an up-to-date app" \
  out_has "^  freshness: behind 0, ahead 0 of origin/main (last fetch, not refreshed now)$"
check "  ...freshness of an app whose local base is behind origin" \
  sh -c "sed -n '/^== worker/,/^== /p' '$OUT' | grep -q '^  freshness: behind 1, ahead 0 of origin/main (last fetch, not refreshed now)$'"
check "  ...stale apps in the summary" out_has "^  stale (local base behind origin): worker   "
cp "$OUT" "$T/discover-1.txt"
run discover.sh --skip=api --skip=web "/v2/orders"
check "  ...same output on a second run" diff "$T/discover-1.txt" "$OUT"

run discover.sh --skip=api --skip=web --skip=billing --skip=worker "FAKE_SECRET_VALUE_123"
expect_rc 0 "discover.sh with the secret value itself as the key"
check "  ...counted, never printed outside the key line" \
  sh -c "grep -q 'hits: 2   (secret 2)' '$OUT' && [ \"\$(grep -c FAKE_SECRET_VALUE_123 '$OUT')\" -eq 2 ]"

run discover.sh --skip=api --skip=web "api.v2"
expect_rc 0 "discover.sh with a regex-looking key"
check "  ...'api.v2' does not match 'apixv2'" out_has "with no hits: billing shop worker"
run discover.sh --skip=api --skip=web 'names*'
check "  ...'*' is literal" out_has "with no hits: billing shop worker"
run discover.sh --skip=api --skip=web '$9.99 each' "it's quoted"
expect_rc 0 "discover.sh with \$, quotes and spaces in keys"
check "  ...found literally" sh -c "grep -q 'misc.ts:2:' '$OUT' && grep -q 'misc.ts:3:' '$OUT'"
run discover.sh --skip=api --skip=web '$(touch /tmp/sv-discover-injected)' '`touch /tmp/sv-discover-injected`'
expect_rc 0 "discover.sh with command substitution text as keys"
check "  ...searched as data, nothing ran" test ! -e /tmp/sv-discover-injected

run discover.sh --skip=api --skip=web "export const name"
expect_rc 0 "discover.sh with a key found everywhere"
check "  ...flagged generic" out_has 'apps with hits: 3   generic: hits in 3 of 3 apps'
run discover.sh --skip=api --skip=web "/v2/orders" "export const name"
check "  ...only the generic key is flagged" out_has '"/v2/orders"   apps with hits: 2$'

run discover.sh "abc"
expect_rc 1 "discover.sh refuses a key under 4 characters"
run discover.sh "$(awk 'BEGIN { for (i = 0; i < 201; i++) printf "x" }')"
expect_rc 1 "discover.sh refuses a key over 200 characters"
run discover.sh "$(printf 'two\nlines')"
expect_rc 1 "discover.sh refuses a multi-line key"
run discover.sh "--output=x"
expect_rc 1 "discover.sh refuses --output=x as a key"
run discover.sh -e "/v2/orders"
expect_rc 1 "discover.sh refuses -e as a key"
run discover.sh "12345"
expect_rc 1 "discover.sh refuses a key of only digits"
run discover.sh "Status"
expect_rc 1 "discover.sh refuses a common word"
run discover.sh k001 k002 k003 k004 k005 k006 k007 k008 k009 k010 k011 k012 k013 k014 k015 k016
expect_rc 1 "discover.sh refuses more than 15 keys"
run discover.sh
expect_rc 1 "discover.sh without keys"
run discover.sh --skip=../x "/v2/orders"
expect_rc 1 "discover.sh refuses a bad --skip name"

SYSTEMIC_DISCOVER_MAX_LINES=12
export SYSTEMIC_DISCOVER_MAX_LINES
run discover.sh "/v2/orders"
expect_rc 2 "discover.sh cuts the total output"
check "  ...cut message" out_has "output cut at 12 of"
check "  ...12 lines before the message" sh -c "[ \"\$(grep -vc '^decision needed' '$OUT')\" -eq 12 ]"
unset SYSTEMIC_DISCOVER_MAX_LINES

# ==================================================================================
section "install layout and stdin"

# Without SYSTEMIC_APP_ROOT the app root comes from the install path
# <app-root>/.claude/skills/systemic-view.
mkdir -p "$ROOT/.claude/skills"
cp -Rp "$SKILL_DIR" "$ROOT/.claude/skills/"
set +e
(cd "$T" && bash "$ROOT/.claude/skills/systemic-view/show.sh" api main README.md) >"$OUT" 2>&1
RC=$?
set -e
expect_rc 0 "installed copy finds the app root from its path"
check "  ...content" out_has "# api"
set +e
(cd "$T" && bash "$SKILL_DIR/refs.sh" api) >"$OUT" 2>&1
RC=$?
set -e
expect_rc 1 "a copy outside .claude/skills without SYSTEMIC_APP_ROOT"
check "  ...error" out_has "cannot find the app root"

# A git wrapper that records its stdin: the scripts must not pass theirs on.
REAL_GIT="$(command -v git)"
mkdir -p "$T/stub"
cat >"$T/stub/git" <<EOF
#!/usr/bin/env bash
printf 'stdin=%s\n' "\$(cat | head -n 1)" >>"$T/git-stdin.log"
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$T/stub/git"
: >"$T/git-stdin.log"
PATH="$T/stub:$PATH" run refs.sh api orders-v2
PATH="$T/stub:$PATH" run show.sh api main src/index.ts
PATH="$T/stub:$PATH" run discover.sh "/v2/orders"
check "git was called through the wrapper" grep -q '^stdin=' "$T/git-stdin.log"
check "stdin is closed before git runs (lib.sh: exec </dev/null)" \
  sh -c "! grep -q INJECTED-STDIN '$T/git-stdin.log'"

# ==================================================================================
section "no script changed any repository"
snapshot >"$T/after.txt"
# The installed copy under .claude/ was added by this test, on purpose.
grep -v "^$ROOT/.claude" "$T/after.txt" >"$T/after-filtered.txt"
if diff -u "$T/before.txt" "$T/after-filtered.txt" >"$OUT" 2>&1; then
  ok "status, HEAD, refs, worktrees and files are unchanged"
else
  not_ok "status, HEAD, refs, worktrees and files are unchanged"
fi

# ==================================================================================
section "static checks"
check "no --force, reset --hard, rm -rf or eval in scripts" \
  sh -c "! grep -hE -- '--force|reset --hard|rm -rf|(^|[^a-z_])eval ' '$SKILL_DIR'/*.sh | grep -vE '^[[:space:]]*#'"
check "no checkout, worktree add, pull, merge, commit, push in scripts" \
  sh -c "! grep -hE 'git( -C \"[^\"]*\")? (checkout|worktree add|pull|merge|commit|push|reset|stash|switch|restore|rm|mv|tag|update-ref|config|gc)( |\$)' '$SKILL_DIR'/*.sh | grep -vE '^[[:space:]]*#'"
check "every script sources lib.sh" \
  sh -c "for f in refs show discover; do grep -q 'lib.sh\"\$' '$SKILL_DIR/'\$f.sh || exit 1; done"
check "every script uses set -euo pipefail" \
  sh -c "for f in refs show discover; do grep -q '^set -euo pipefail' '$SKILL_DIR/'\$f.sh || exit 1; done"
check "lib.sh closes stdin" grep -q '^exec </dev/null' "$SKILL_DIR/lib.sh"
check "subagent-prompt.md forbids copying credential values" \
  grep -q 'Never copy a credential value into the report' "$SKILL_DIR/subagent-prompt.md"
check "subagent-prompt.md says .env files exist in checkouts and worktrees" \
  grep -q 'contain git-ignored `.env` files' "$SKILL_DIR/subagent-prompt.md"
for flag in "--exclude='.env*'" "--exclude='*.pem'" "--exclude='*.key'" "--exclude='id_rsa*'" \
  "--exclude='credentials*'" "--exclude-dir=node_modules" "--exclude-dir=.git" \
  "-not -name '.env*'" "-not -name '*.pem'" "-not -path '*/node_modules/*'"; do
  check "subagent-prompt.md search forms keep $flag" grep -qF -- "$flag" "$SKILL_DIR/subagent-prompt.md"
done
check "both templates say credential values never appear" \
  sh -c "grep -q 'Credential values .* never appear in' '$SKILL_DIR/templates/app.md' && grep -q 'Credential values .* never appear in' '$SKILL_DIR/templates/00-systemic.md'"
check "SKILL.md redacts credentials before writing" grep -q 'replace each with `\[redacted\]`' "$SKILL_DIR/SKILL.md"
check "SKILL.md re-invokes the skill in later turns (the grant is per turn)" \
  grep -q 'invoke this skill again with the Skill tool' "$SKILL_DIR/SKILL.md"

SHARED="$SKILL_DIR/../tests/frontmatter.sh"
if [ -f "$SHARED" ]; then
  check "frontmatter and allowed-tools checks (tests/frontmatter.sh)" \
    sh -c "bash '$SHARED' '$SKILL_DIR' >'$T/frontmatter.log' 2>&1"
else
  not_ok "shared tests/frontmatter.sh found (run the tests from the ai-flow repository)"
fi
if [ -f "$SKILL_DIR/tests/templates.sh" ]; then
  check "document templates (tests/templates.sh)" \
    sh -c "bash '$SKILL_DIR/tests/templates.sh' >'$T/templates.log' 2>&1"
fi

# ==================================================================================
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
printf 'temp dir (not deleted): %s\n' "$T"
[ "$FAIL" -eq 0 ]
