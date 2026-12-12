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
   allowed-tools: Bash(bash *)        # optional
   ---
   ```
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
/git-worktree finish feat/login       # push + PR; after merge, confirm removal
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
