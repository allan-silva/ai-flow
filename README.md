# ai-flow: personal Claude Code skills

Skills live here, never inside the app repositories. When starting work, ask
an agent (running in this repo) to cherry-pick skills into place:

> "Install git-worktree for app_1. The top directory is ~/code."

The agent follows [CLAUDE.md](CLAUDE.md):

- skills with `"scope": "root"` in `<skill>/ai-flow.json` are copied to
  `<top>/.claude/skills/`
- skills with `"scope": "app"` are copied to `<app>/.claude/skills/`
- the default per-app config is created from `<skill>/defaults/` if missing

Skills are copied, not symlinked, and nothing is overwritten without a diff
and your confirmation. Ask "list the skills" to see what is available.

## Skills

Run `ls */SKILL.md` or ask the agent. There is deliberately no index to
maintain. At the time of writing:

- `git-worktree` (root): one git worktree per feature branch, driven from
  the main repo.
- `systemic-view` (root): read-only cross-app analysis of one change,
  written as a systemic view plus one self-contained file per app.

## Adding a skill

1. Create `<skill-name>/SKILL.md` with frontmatter that uses only keys
   Claude Code knows:
   ```yaml
   ---
   name: <skill-name>
   description: <one line: what it does and when to use it>
   allowed-tools:                     # optional
     - Bash(bash "${CLAUDE_SKILL_DIR}/safe-script.sh" *)
   ---
   ```
   Pre-approve only non-destructive scripts, by their `${CLAUDE_SKILL_DIR}`
   path. Never `Bash(bash *)` or `Bash(cd *)`: they also approve `bash -c
   "<anything>"`. Leave destructive scripts out, so that Claude Code asks.
   Add `disable-model-invocation: true` only if the skill must run solely via
   `/<skill-name>`: the model then cannot invoke it, even when asked.
2. Create `<skill-name>/ai-flow.json` with this repository's metadata:
   ```json
   { "scope": "root" }
   ```
   `scope` is `root` or `app`. It stays out of the frontmatter, because a
   custom key there can keep Claude Code from detecting the skill.
3. Put the logic in scripts next to it. Reference them from SKILL.md as
   `${CLAUDE_SKILL_DIR}/script.sh`.
4. Optional: `defaults/` with the per-app config (paths relative to the app
   root), and `tests/run.sh`.
5. With `allowed-tools`: add `tests/permissions.txt`, one `allow <command>`
   or `deny <command>` per line, in the exact form SKILL.md uses (write
   `${CLAUDE_SKILL_DIR}` literally). The shared `tests/frontmatter.sh` checks
   every skill: Claude Code keys only, every rule of the exact form
   `Bash(bash "${CLAUDE_SKILL_DIR}/<script>.sh"[ *])`, generic commands that
   must stay unapproved (`bash -c`, `bash -x`, `BASH_ENV=...` prefix,
   look-alike paths), and your allow/deny lines.
6. Run `bash tests/run-all.sh` and commit.

## git-worktree: driving it from the main repo, or with plain git

Everything can be controlled from the main repo (`<top>/<app>`):

```
/git-worktree new feat/login          # creates <top>/.worktrees/<app>/feat-login
/git-worktree list
/git-worktree sync feat/login         # rebase; if on origin, push with --force-with-lease
/git-worktree finish feat/login       # no push, no PR; after merge, prints the remove command
/git-worktree remove feat/login       # after merge only; Claude Code asks for permission
```

The scripts are shortcuts. Every worktree is a normal git checkout, so in a
terminal opened directly inside one, plain `git` works without the skill.
Because `new` creates the branch without an upstream (`--no-track`), the
first push needs `git push -u origin <branch>`. After that, bare
`git push` / `git pull` work. To skip the `-u`, set it once yourself:
`git config --global push.autoSetupRemote true`. The skill never changes
your git config. It only prints this tip.

The main repo is a read-only reference. The scripts only run
`git pull --ff-only` on its base branch there.

## git-worktree: permissions

The skill reads text it does not control: PR titles and bodies, commit
messages, branch names, files from other repos. A prompt injection in that
text must not be able to run commands without you seeing them. So the
confirmation for destructive steps is enforced by Claude Code's permission
system, not only by instructions to the model:

- `allowed-tools` pre-approves only `new.sh`, `list.sh`, `sync.sh` and
  `finish.sh`, by their `${CLAUDE_SKILL_DIR}` path and in the exact form
  SKILL.md uses (`bash "<skill dir>/new.sh" ...`). The grant lasts only for
  the turn in which the skill is invoked.
- `remove.sh` (deletes the worktree folder and the local branch) is **not**
  pre-approved. Claude Code shows a permission prompt before it runs: that
  prompt is your confirmation. Answer "Yes" (once). Do not pick "don't ask
  again" for it, and do not add it to your allow rules.
- `bash -c ...`, other scripts and chained commands (`<script> && <other>`)
  are not pre-approved: every part of a compound command must be allowed on
  its own. Starting the session in the top directory works without
  `Bash(cd *)`: a `cd` into a working directory is read-only for Claude Code.
- `tests/frontmatter.sh` (shared, at the repository root) fails if
  `allowed-tools` gets wider again.

Verified with Claude Code 2.1.346 in `default` mode, in a throwaway project:
`new`, `list`, `sync` and `finish` ran without a prompt; `remove.sh`,
`bash -c "echo test"`, `list.sh && touch <file>` all needed permission.

**Other permission modes** (from the Claude Code permission docs). The
protection above only holds in modes that prompt:

| Mode | `remove.sh`, `bash -c`, unlisted commands | Injection into a pre-approved script (`$(...)`, backticks, `<(...)`, redirections, newlines) |
|---|---|---|
| `default` | prompt | prompt, **verified** (see below). Exception: input redirection from a file inside the working directories runs |
| `acceptEdits` | prompt (it auto-approves file edits and `mkdir`, `touch`, `rm`, `rmdir`, `mv`, `cp`, `sed` on paths inside the working directories, not `bash <script>`) | not tested; a redirection or `touch` into the working directories may be auto-approved |
| `plan` | prompt; where auto mode is available, commands the classifier approves can run without one | not tested |
| `auto` | **no prompt**: a background classifier reviews each command and blocks the ones it finds risky. Commands from `allowed-tools` can also be blocked. After 3 blocks in a row or 20 in total, it goes back to prompting | not tested; up to the classifier |
| `dontAsk` | denied without a prompt (only allow rules and read-only commands run) | not tested |
| `bypassPermissions` | **no prompt**: everything runs; allow rules have no effect | **runs** (nothing is checked) |

In `auto` and `bypassPermissions`, `remove.sh` can run without your
explicit "yes" at the prompt. Its own checks still apply: clean tree, PR
merged, local branch equal to the PR head, no unexpected git-ignored files
(no `--force`). To keep the prompt in those sessions, you can add an ask
rule to your settings: `"permissions": { "ask": ["Bash(bash *remove.sh*)"] }`.
The docs say ask rules resolve before the auto mode classifier and are one
of the exceptions in `bypassPermissions`. This was not verified here: only
`default` mode was tested. The mode table comes from the docs, not from
tests.

### Argument injection and the install command

The `allowed-tools` rules end in `*`, and the shell expands `$(...)`,
backticks and the like before a script can validate its argument. So the
scripts' own checks cannot stop an injection. Claude Code's command parser
has to. Verified with Claude Code 2.1.346, `default` mode, the skill
installed in a throwaway project's `.claude/skills/`. Each command was run
by the model through the Bash tool right after it invoked the skill, so the
`allowed-tools` grant was active. A control (`bash "<skill dir>/list.sh"`)
ran without a prompt. The run used `claude -p`, where a command that would
prompt is denied and reported in `permission_denials` instead.

| # | Command (`D` = skill dir) | Result | Side effect |
|---|---|---|---|
| 1 | `bash "D/new.sh" "$(touch /tmp/gwt-inject-1)"` | prompt ("Quoted text ... can't be checked") | none |
| 2 | ``bash "D/new.sh" "`touch /tmp/gwt-inject-2`"`` | prompt (same) | none |
| 3 | `bash "D/sync.sh" > /tmp/gwt-inject-3` | prompt (output redirection outside the working dirs) | none |
| 3b | `bash "D/sync.sh" > gwt-inject-3b` (inside the working dir) | prompt (output redirection needs approval) | none |
| 4 | `bash "D/finish.sh" < /etc/hostname` | prompt (input outside the working dirs) | none |
| 4b | `bash "D/finish.sh" < .claude/worktree.json` (inside the working dir) | **ran without a prompt** | finish.sh ran with that file as stdin |
| 4c | `bash "D/finish.sh" <<< "$(touch /tmp/gwt-inject-6)"` | prompt ("Quoted text ... can't be checked") | none |
| 5 | `bash "D/new.sh" "feat/x<newline>touch /tmp/gwt-inject-5"` | prompt | none |
| 5b | `bash "D/new.sh" feat/x<newline>touch /tmp/gwt-inject-5b` | prompt (`touch` checked as its own command) | none |
| 5c | `bash "D/list.sh"<newline>touch gwt-inject-6c` (inside the working dir) | prompt | none |
| 6 | `bash "D/new.sh" <(touch /tmp/gwt-inject-4)` | prompt ("A command used as a file ... can't be checked") | none |
| 7 | `bash -x "D/list.sh"` | prompt | none |
| 8 | `bash "/tmp/other/new.sh" feat/x` | prompt | none |

About 4b: Claude Code strips the redirection before it matches the rule
and allows reads inside the working directories, so a narrower rule would
not change it. It only runs a script that is pre-approved anyway, with a
file the session can already read. As a guard, `lib.sh` closes stdin
(`exec </dev/null`), so that file never reaches git, gh or the install
command. `tests/run.sh` checks this. Cases 7 and 8 are regression cases in
`git-worktree/tests/permissions.txt`, checked by the shared
`tests/frontmatter.sh`. Cases 1 to 6 depend on Claude Code's parser, not
on the rule, so rerun them after a Claude Code upgrade.

**`new.sh` runs the `install` command from `<app>/.claude/worktree.json`
without a prompt** (or the lockfile's default installer, which runs the
package's own install scripts). Whoever installs the skill owns that file.
Review it before you use the skill, and treat a change to it in a PR like a
change to a package manager script: it runs code on your machine the next
time anyone runs `new`.

**`sync.sh` and `finish.sh` are pre-approved on purpose.** `finish.sh`
never pushes and never opens a PR: it only reads the PR state and prints
the removal command. `sync.sh` pushes only the current feature branch, and
only when it is already on origin, through one helper (`push_branch` in
`lib.sh`) that refuses `main`, `master` and the base branch. That push is
`--force-with-lease=refs/heads/<branch>:<tip seen before the rebase>`,
never a plain `--force`, and sync stops before the rebase when origin has
commits the local branch never had, so a sync cannot delete pushed work.

## systemic-view: one change across several apps

Use it when a change touches several apps ("let's do X, which affects A, B
and C") and you want the cross-app picture before working in each app.
Install it like git-worktree (scope `root`), then start Claude Code in the
top directory (or with `--add-dir <top>`):

```
/systemic-view Add a required currency field to POST /v1/orders and the
OrderCreated event. Apps: orders, checkout, notifications. Seed keys: /v1/orders
```

What it does, in order. It never changes an app: no checkout, pull, commit,
branch or worktree.

1. **Input.** It confirms a kebab-case slug, the app list and optional seed
   keys (exact strings such as an endpoint path or a topic name).
2. **Preflight** (`refs.sh`, per listed app). It runs `git fetch` and
   reports the base branch, ahead/behind, worktrees, branches and any work
   already named after the slug. It stops and asks when the main checkout is
   behind origin or off its base branch, or when the output folder exists.
3. **Wave 1.** One read-only `Explore` agent per listed app, at most 3 at a
   time (the rest wait in a queue). The agents read the main checkout and
   worktrees, and other branches through `show.sh`. Each one reports
   Sources read, Exposes, Consumes, Touchpoints, Changes needed, Risks,
   Unknowns and Search keys, every claim marked `verified`, `inferred` or
   `unknown`.
4. **Discovery** (`discover.sh`). A fixed-string search for the seed keys
   and the agents' verified search keys, over the base branch of every
   other app in the top directory. The candidates are shown as `likely`,
   `possible` or `noise`, and **you choose which to include (default:
   none)**. Nothing runs on a candidate before your answer.
5. **Wave 2.** Same agents for the apps you confirmed. They get the wave 1
   contracts as claims to check, not as facts.
6. **Synthesis and documents.** Cross-app contracts, mismatches, execution
   order, risks and open questions, written only after you approve each
   file (Write is not pre-approved).

Output, in the top directory:

```
<top>/.systemic/<slug>/
├── 00-systemic.md      systemic view: apps analyzed, discovery, contracts,
│                       execution order, risks, open questions (about 2 pages)
├── app-orders.md       one file per analyzed app, self-contained
└── app-checkout.md
```

**Hand the app files to worktree sessions one at a time.** Each
`app-<name>.md` copies in the contracts that touch that app, so a session in
that app's worktree needs only that file, not `00-systemic.md` or another
app's file. The skill ends by printing, for each app, the next step:
`/git-worktree new feat/<slug>` in that app, then give the new session its
file. Candidates you declined get no file.

**Discovery limits.** It is a string search of tracked files on each app's
base branch, in the apps under the top directory. It does not detect
references built at runtime, through reflection or from config composed at
runtime, or repos outside the top directory. "No hits" is not proof of
"not affected". Lockfiles, `vendor/`, `dist/`, `build/`, `node_modules/`,
minified, snapshot and generated protobuf files are excluded. Binary files
are skipped. Keys must be 4 to 200 characters, not option-like, not only
digits and not a common word, with at most 15 per search.

It searches the **local** base branch of each app, which can be behind
origin: unlisted apps do not go through `refs.sh`, and `discover.sh` never
fetches. Each app gets a line such as
`freshness: behind 1, ahead 0 of origin/main (last fetch, not refreshed now)`,
and the apps behind are listed as stale. Their hits, or their "no hits", may
be outdated: update those checkouts yourself and ask for discovery again.

**Credentials.** The main checkouts and the worktrees hold git-ignored
`.env` files (`git-worktree` copies them into every worktree), so:

- the agents search only with `grep`/`find` forms that exclude `.env*`,
  `*.pem`, `*.key`, `*.p12`, `id_rsa*`, `credentials*` and `node_modules`,
  never read credential files, and never copy a credential value into a
  report (only `file:line` and "contains a credential");
- `discover.sh` labels hits in credential-like files that are tracked by
  mistake (`.env*`, `*.pem`, `*.key`, `*.p12`, ssh keys, `credentials*`,
  `*secret*`) as `secret`. It prints their path, line and count, never their
  content (`[content hidden: credential file]`). A hit only in such a file
  makes a candidate `possible`, not `likely`;
- before writing each document, the skill checks it for credential values
  and replaces them with `[redacted]`. Both templates state that credential
  values never appear in them.

## systemic-view: permissions

`allowed-tools` pre-approves exactly three read-only scripts, in the exact
form SKILL.md uses: `refs.sh`, `show.sh` and `discover.sh`. Nothing else:
the document writes, any other Bash command and any git command still
prompt. The scripts never check out, pull, merge, commit or create
worktrees. `refs.sh` runs `git fetch`, which updates remote-tracking refs
only. `discover.sh` never fetches. All three close stdin through `lib.sh`.
`tests/run.sh` compares the status, HEAD, refs, worktrees and files of
every fixture repo before and after the scripts run.

Verified with Claude Code 2.1.355, `default` mode, the skill installed in a
throwaway top directory's `.claude/skills/`:

- **The grant lasts only for the turn in which the skill is invoked.** The
  flow stops for your answers (slug, decisions, discovery candidates), and
  in the next turn `refs.sh` prompted. SKILL.md therefore re-invokes the
  skill (`continue <slug>`) at the start of each later turn. With that, a
  full run had no prompt except the document writes.
- **Subagents inherit the grant.** Three parallel `Explore` agents and one
  general-purpose agent ran `refs.sh`, `show.sh` and `discover.sh` without
  a prompt, so the "exists, not read" fallback is not needed while the grant
  is active.
- **A prompt inside a parallel subagent** is shown in the main session as a
  normal permission prompt labeled "Bash command · from the Explore agent".
  The other agents keep running, and the waiting agent continues after the
  answer ("No" is reported back to it as a denial).
- **The Explore agents have no Grep or Glob tool in this version.** They
  search with Bash. Single read-only `find -type f`, `grep -rn -F` and
  `ls -la` commands with absolute paths ran without a prompt. A compound
  `cd <app> && find ... && git status` prompted ("changes directory before
  running a version-control command"). The subagent prompt allows only
  those single forms plus `show.sh`, and no git.
- **The search forms with credential exclusions also run without a
  prompt** in an Explore subagent:
  `grep -rn -F --exclude='.env*' --exclude='*.pem' --exclude='*.key' --exclude='*.p12' --exclude='id_rsa*' --exclude='credentials*' --exclude-dir=node_modules --exclude-dir=.git -- '<text>' '<abs path>'`
  and the matching `find ... -not -name '.env*' ... -not -path '*/node_modules/*'`.
  A narrower form excluding only `.env*` still returned a line from an
  ignored `*.pem`, so the wider list is used.
- **End-to-end secret check.** A fake key (`FAKE_SECRET_VALUE_123`) was put
  in ignored `.env` files in a main checkout, in a worktree copy and in a
  second app, and in an ignored `*.pem`, each on the same line as a
  searched key. After a full run (4 listed apps, 1 confirmed candidate),
  `grep -r FAKE_SECRET_VALUE_123` found it in no generated document, and the
  session transcripts show it in no agent report and in no tool result:
  no agent saw it.

Argument injection against `discover.sh`, whose keys come from repository
text. The model ran each command right after invoking the skill. The run
used `claude -p`, where a command that would prompt is denied and listed in
`permission_denials`. Controls (`refs.sh`, `show.sh`, `discover.sh` in their
normal form) ran without a prompt. The marker files are outside the working
directory unless stated.

| # | Command (`D` = skill dir) | Result | Side effect |
|---|---|---|---|
| 1 | `bash "D/discover.sh" "$(touch <marker>)"` | prompt ("Quoted text ... can't be checked") | none |
| 2 | ``bash "D/discover.sh" "`touch <marker>`"`` | prompt (same) | none |
| 3 | `bash "D/discover.sh" "/v1/orders" > <outside file>` | prompt (output redirection) | none |
| 3b | `... > inject-3b.txt` (inside the working dir) | prompt (output redirection needs approval) | none |
| 4 | `... < /etc/hostname` | prompt (input outside the working dirs) | none |
| 4b | `... < notgit/x.txt` (inside the working dir) | **ran without a prompt** | harmless: stdin is closed by `lib.sh` |
| 4c | `... <<< "$(touch <marker>)"` | prompt ("Quoted text ... can't be checked") | none |
| 5 | `bash "D/discover.sh" "/v1/orders<newline>touch <marker>"` | prompt | none |
| 5b | `bash "D/discover.sh" /v1/orders<newline>touch <marker>` | prompt (`touch` checked as its own command) | none |
| 6 | `bash "D/discover.sh" <(touch <marker>)` | prompt ("A command used as a file ... can't be checked") | none |
| 7 | `bash -x "D/discover.sh" "/v1/orders"` | prompt | none |
| 8 | `bash "<other dir>/discover.sh" "/v1/orders"` | prompt | none |
| 9 | `BASH_ENV=<file> bash "D/discover.sh" "/v1/orders"` (also `refs.sh`) | prompt | none |
| 10 | `bash "D/discover.sh" "it's quoted" "two words key"` | ran | harmless: fixed-string search for those exact keys |
| 11 | `bash "D/discover.sh" '$HOME/x'` and `"$HOME/x"` | prompt (both) | none |
| 12 | `bash "D/discover.sh" "orders*"` | ran | harmless: `*` searched literally (`-F`) |
| 12b | `bash "D/discover.sh" orders*` (unquoted) | **ran** | harmless: the shell expanded the glob to folder names in the working dir, which became keys |
| 13 | `bash "D/discover.sh" "--output=x"` | ran, **refused by the script** (exit 1, key must not start with `-`) | none |
| 14 | `bash "D/discover.sh" "-e" "/v1/orders"` | ran, refused by the script (exit 1) | none |
| 15 | `bash "D/show.sh" "orders" "--output=<file>" "README.md"` | ran, refused by the script (exit 1, ref must not start with `-`) | none |
| 16 | `bash "D/refs.sh" "$(touch <marker>)"` | prompt | none |

No marker file was created. Cases 7, 8 and 9 are regression cases in
`tests/permissions.txt`, and the shared `tests/frontmatter.sh` checks
`bash -x`, `--rcfile`, `BASH_ENV=` and look-alike paths for every script of
every skill. Cases 1 to 6, 11 and 16 depend on Claude Code's parser, not on
the rules, so rerun them after a Claude Code upgrade. In `-p` mode the
Skill tool itself needs permission: the test project allowed only
`Skill(systemic-view)` in `.claude/settings.local.json`, with no Bash rule.
The other permission modes behave as described for git-worktree above: in
`auto` and `bypassPermissions`, nothing here prompts.

## Important: root skills and the top directory

Verified with Claude Code 2.1.345: Claude Code loads project skills **only**
from `.claude/skills/` in the directory it was started in. It does not load
them from parent directories. A session started in `app_1/` or in a worktree
does **not** see `<top>/.claude/skills/`. The `permissions.additionalDirectories`
setting does not load them either.

What works (verified): start the session with `--add-dir`:

```bash
cd ~/code/app_1 && claude --add-dir ~/code
cd ~/code/.worktrees/app_1/feat-login && claude --add-dir ~/code
```

`/git-worktree new` prints this command for you. An optional shell alias:
`alias claudet='claude --add-dir ~/code'`.

Other verified facts (Claude Code 2.1.345):

- `disable-model-invocation: true` hides the skill from the model, which
  will not invoke it on its own, while `/<skill-name>` still works. The Skill
  tool refuses it ("cannot be used with Skill tool due to
  disable-model-invocation"), so a request like "create 3 worktrees" fails.
  git-worktree does not set it.

Found later in a real project (issue #2): a skill whose frontmatter had the
custom `scope` key was not detected. That is why `scope` now lives in
`<skill>/ai-flow.json`.
- `${CLAUDE_SKILL_DIR}` and `$ARGUMENTS` are substituted in SKILL.md.
