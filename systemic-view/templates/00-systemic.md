# {{title}}: systemic view

Slug: `{{slug}}` · Date: {{date}} · App root: `{{app_root}}`

Statements carry `verified` (with evidence), `inferred` or `unknown`.
Credential values (keys, tokens, passwords, private keys) never appear in
this document: only `file:line` and "contains a credential".

## Change summary

{{3 to 6 lines: what changes and why}}

## Apps analyzed

| App | How it was included | Sources (ref @ SHA) |
|---|---|---|
| {{app}} | listed by the user / found by discovery, confirmed by the user | {{ref @ sha}} |

Not analyzed: {{apps the user declined, apps that failed preflight, or "none"}}.
Nothing in this document describes an app that is not in the table above.

## Discovery

- Keys searched: {{`key` - source (seed / app:file:line)}}
- Apps scanned: {{app (base ref @ SHA)}}
- Apps skipped: {{app: reason}}
- Candidates:

| App | Class | Reason | Key + evidence | User decision |
|---|---|---|---|---|
| {{app}} | likely / possible / noise | {{why}} | {{`key` at path:line}} | included / declined |

Limit: this is a fixed-string search of each app's base branch. References
built at runtime, through reflection, from config composed at runtime, or in
repositories outside the app root are not detected, and "no hits" is not
proof of "not affected".

## Cross-app contracts

| Producer → consumer | Contract | Change | Compatibility | Evidence |
|---|---|---|---|---|
| {{a → b}} | {{endpoint / event / schema}} | {{what changes}} | {{backward-compatible? how}} | {{app:file:line, verified/inferred}} |

Mismatches found: {{list, or "none"}}

## Execution order

1. {{app}}: {{step}} (why first)
2. {{app}}: {{step}}

## Cross-app risks

- {{risk}} ({{verified/inferred}}): {{mitigation}}

## Open questions

- {{question}} (who can answer)

## Per-app files

Each file is self-contained: hand only that file to the session in the
app's worktree.

- [app-{{name}}.md](app-{{name}}.md): {{one line}}
