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
maintain.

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
5. Run the tests and commit.

## git-worktree: driving it from the main repo, or with plain git

Everything can be controlled from the main repo (`<top>/<app>`):

```
/git-worktree new feat/login          # creates <top>/.worktrees/<app>/feat-login
/git-worktree list
/git-worktree sync feat/login         # rebase (unpublished) or merge (published)
/git-worktree finish feat/login       # push + PR; after merge, prints the remove command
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
- `tests/frontmatter.sh` fails if `allowed-tools` gets wider again.

Verified with Claude Code 2.1.346 in `default` mode, in a throwaway project:
`new`, `list`, `sync` and `finish` ran without a prompt; `remove.sh`,
`bash -c "echo test"`, `list.sh && touch <file>` all needed permission.

**Other permission modes** (from the Claude Code permission docs). The
protection above only holds in modes that prompt:

| Mode | `remove.sh`, `bash -c`, unlisted commands |
|---|---|
| `default` | prompt |
| `acceptEdits` | prompt (it auto-approves file edits and `mkdir`, `touch`, `rm`, `rmdir`, `mv`, `cp`, `sed` on paths inside the working directories, not `bash <script>`) |
| `plan` | prompt; where auto mode is available, commands the classifier approves can run without one |
| `auto` | **no prompt**: a background classifier reviews each command and blocks the ones it finds risky. Commands from `allowed-tools` can also be blocked. After 3 blocks in a row or 20 in total, it goes back to prompting |
| `dontAsk` | denied without a prompt (only allow rules and read-only commands run) |
| `bypassPermissions` | **no prompt**: everything runs; allow rules have no effect |

In `auto` and `bypassPermissions`, `remove.sh` can run without your
explicit "yes" at the prompt. Its own checks still apply: clean tree, PR
merged, local branch equal to the PR head, no unexpected git-ignored files
(no `--force`). To keep the prompt in those sessions, you can add an ask
rule to your settings: `"permissions": { "ask": ["Bash(bash *remove.sh*)"] }`.
The docs say ask rules resolve before the auto mode classifier and are one
of the exceptions in `bypassPermissions`. This was not verified here: only
`default` mode was tested. The mode table comes from the docs, not from
tests.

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
