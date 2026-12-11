---
name: git-worktree
description: Creates, lists, syncs, and finishes git worktrees per feature
disable-model-invocation: true
scope: root
---

# git-worktree

Invocation: `/git-worktree <action> [args]`. Arguments received: `$ARGUMENTS`

All git logic lives in the scripts next to this file. Your job is only to
pick the script, run it, interpret the exit code and present the output.
Do not run git commands that replace or extend what a script does.

## Dispatch

Take the first word of the arguments as the action. Run the script with
`bash`, passing the remaining arguments as separate, quoted arguments, from
the current directory unless stated otherwise:

| Action | Command | Where it may run |
|---|---|---|
| `new <type>/<name>` | `bash "${CLAUDE_SKILL_DIR}/new.sh" "<type>/<name>"` | main repo or any worktree |
| `list` | `bash "${CLAUDE_SKILL_DIR}/list.sh"` | main repo or any worktree |
| `sync` | `bash "${CLAUDE_SKILL_DIR}/sync.sh"` | inside a worktree |
| `finish` | `bash "${CLAUDE_SKILL_DIR}/finish.sh"` | inside a worktree |

`type` is one of `feat fix chore refactor docs test`. The name has no spaces
or slashes. If the action is missing or unknown, show this table and stop.

If the current directory is not inside the app (for example, the session was
started in the top directory), ask which app to use and run the script from
`<top>/<app>`, e.g. `cd "<top>/<app>" && bash "${CLAUDE_SKILL_DIR}/list.sh"`.

## Exit codes

- `0`: success. Summarize the output (for `new`: path, branch, install
  result, and the `Next:` line to copy, `cd <folder> && claude [--add-dir <top>]`). Report any `warning:` lines.
- `1`: error. Show the `error:` line and stop. Do not retry with other flags.
- `2`: a decision is needed. **Stop.** Explain the `decision needed:` message
  in plain words, then ask the user what to do. Do not fix it yourself.

## Per-action notes for exit code 2

- **new**: the folder or branch already exists, or the main repo is dirty, is
  not on the base branch, or has diverged from origin. Nothing was created.
  The main repo is a read-only reference: never commit, stash, reset, switch
  branches or merge there. The user fixes it.
- **sync**: on a conflict, list the conflicting files from the output. Do not
  resolve them unless the user asks. They can resolve and
  `git rebase --continue` / `git merge --continue`, or abort with
  `git rebase --abort` / `git merge --abort`. If the tree is dirty, ask
  whether to commit or stash first.
- **finish**:
  - "awaiting merge": report the PR state and that nothing was removed.
  - "MERGED ... needs explicit confirmation": ask the user to confirm that
    the worktree folder and the local branch can be removed. Only after a
    clear "yes", run the exact command the script printed. It changes to the
    main repo first, because a script cannot remove the directory it runs in:
    `cd '<main repo>' && bash '<skill dir>/finish.sh' --remove '<type>/<name>'`.
    Afterwards, tell the user that the folder this session was started in no
    longer exists, so they should exit and continue from the main repo.

## Rules

- Never pass `--force`, never run `git reset --hard` or `rm -rf`, never use
  `eval`.
- Never touch the base branch, and never change the main repo except for the
  `git pull --ff-only` the scripts already do.
- Run nothing for this skill unless the user invoked `/git-worktree`.

## Per-app config (optional)

`<app>/.claude/worktree.json`:

```json
{ "copy": [".env", ".env.local"], "install": "pnpm install", "baseBranch": "main" }
```

- `copy`: files relative to the main repo, copied into new worktrees (never
  overwritten). Without a config, git-ignored `.env*` files are copied.
- `install`: run in the new worktree. It is split on spaces and run without a
  shell, so pipes, `&&` and quotes are not supported. When it is empty or missing, the
  installer is detected from the lockfile: pnpm, bun, yarn, npm (`npm ci`),
  uv, poetry, or `requirements.txt` (into a local `.venv`).
- `baseBranch`: used only when `origin/HEAD` is not set. Default: `main`.
- Default values: `defaults/.claude/worktree.json` in this skill folder.
- The file is read with `jq`, or with `python3` when `jq` is missing. If
  neither is installed and the file exists, the scripts stop with an error.
