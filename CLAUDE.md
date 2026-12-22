# Skills repository: agent procedure

This repository holds personal Claude Code skills. Skills never live inside the
app repositories: they are copied into place on request ("cherry-pick").
There is no manual index. The skills are the folders that contain a `SKILL.md`.

## Layout this procedure assumes

```
<top directory>/
├── .claude/skills/            ← skills with scope: root
├── app_1/                     ← git repo
│   └── .claude/skills/        ← skills with scope: app
├── app_2/
├── .worktrees/<app>/<type>-<name>/
└── .systemic/<slug>/          ← documents written by systemic-view
```

## Skill folder conventions

- `<skill>/SKILL.md`: the frontmatter has only keys Claude Code knows
  (`name`, `description`, and optional ones such as `allowed-tools`). Never put
  custom keys such as `scope` there: a skill with unknown keys may not be
  detected.
- `<skill>/ai-flow.json`: this repository's metadata, e.g.
  `{ "scope": "root" }`. `scope` is `root` or `app`.
- `<skill>/defaults/` (optional): the skill's default per-app config. Paths
  are relative to the app root. For example,
  `git-worktree/defaults/.claude/worktree.json` installs as
  `<app>/.claude/worktree.json`.
- `<skill>/tests/` (optional): run with `bash <skill>/tests/run.sh`.
- `<skill>/tests/permissions.txt` (required when the skill has
  `allowed-tools`): `allow <command>` / `deny <command>` lines checked by
  the shared `tests/frontmatter.sh`.

## List skills

When asked to list the skills (or "what skills are there"):

1. Find every `*/SKILL.md` one level below the repository root.
2. Read the YAML frontmatter of each one (`name`, `description`) and the
   `scope` from `<skill>/ai-flow.json`.
3. Show a table:

| name | scope | description |
|---|---|---|

Show a missing `scope` (or a missing `ai-flow.json`) as `?` and flag it.
Also flag a `scope` key found in the SKILL.md frontmatter: it must move to
`ai-flow.json`.

## Install (cherry-pick)

When asked to install skills X, Y, ... for app Z:

1. **Ask for what is missing.** If the top directory or the target app were
   not given, ask for them. Do not guess. Check that `<top>/<Z>` exists and is a
   git repository. Check that each requested skill folder exists here.
2. **Pick the destination from `scope` in `<skill>/ai-flow.json`**:
   - `scope: root` → `<top>/.claude/skills/<skill>/`
   - `scope: app`  → `<top>/<Z>/.claude/skills/<skill>/`
   - missing or other value → stop and ask.
3. **Copy, never symlink.** Copy the whole skill folder and keep file modes:
   `mkdir -p "<dest parent>" && cp -Rp "<repo>/<skill>" "<dest parent>/"`.
4. **Never overwrite without asking.** If the destination folder already
   exists, do not copy. Show `diff -ru "<dest>" "<repo>/<skill>"`, then ask
   whether to replace it. If it is identical, say so and skip it. Even when
   replacing, never use `rm -rf`. Copy changed and new files over the old
   ones, then list any files that exist only at the destination and ask
   before touching them.
5. **Per-app config.** For each file under `<skill>/defaults/`, create
   `<top>/<Z>/<same relative path>` **only if it does not exist** (a skill
   with `scope: root` still gets its config in app Z). If it exists, leave it
   alone and say so. Do not commit it. Mention whether the app's
   `.gitignore` covers it.
6. **Report** a table with skill, scope, copied to, and the config created or
   kept. For root skills, remind the user: Claude Code only loads project
   skills from the directory it was started in, so start sessions in the app
   or a worktree with `claude --add-dir <top>` (see README).

## Adding or changing a skill here

- One folder per skill, with `SKILL.md` (frontmatter with Claude Code keys
  only) and `ai-flow.json` with the `scope`.
- Keep the logic in scripts (bash, `set -euo pipefail`, macOS and Linux
  compatible). SKILL.md only orchestrates.
- Scripts never use `--force`, `git reset --hard`, `rm -rf` or `eval`.
- `allowed-tools` pre-approves only non-destructive scripts, by their
  `${CLAUDE_SKILL_DIR}` path. Never `Bash(bash *)` or `Bash(cd *)`.
  Destructive actions live in their own script, left out of `allowed-tools`,
  so Claude Code prompts before they run.
- Scripts source a shared `lib.sh` that closes stdin (`exec </dev/null`).
- Run `bash tests/run-all.sh` before committing: the shared frontmatter
  check for every skill, then each skill's `tests/run.sh`.
- Write everything in English.
