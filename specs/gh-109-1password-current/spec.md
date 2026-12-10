# Spec — #109 + #108: 1password 0.3.0

Size **M** (plan: [plan.md](plan.md)). Analysis: [analysis.md](analysis.md). Files as on cg-extensions `main` @
`1fe901a`; all paths below are under `1password/` unless they start with `specs/`.

## Changes

### Manifest (`cg-extension.json`)

- **C1** `"manifest": 2`, `"version": "0.3.0"`. No `requires` (a v2 manifest implies cg 2.0, which has every
  mechanism used here). `name` and `description` unchanged.
- **C2** `hooks` becomes exactly two entries, both with `"wrapper": "hooks/ssh-auth-hint.sh"`,
  `"command": "1password ssh-auth-hint"` and `"matcher": "Bash"`: first `"event": "PostToolUse"`, then
  `"event": "PostToolUseFailure"`. No `if`.
- **C3** The `notes` entry gains `"index"` with the text of **D1**. `src`/`dest` unchanged.
- **C4** Nothing else in the manifest changes.

### Hook

- **H1** `hooks/ssh-auth-hint-on-failure.sh` is deleted.
- **H2** `hooks/ssh-auth-hint.sh` changes only in its header comment: it says the one file is registered for both
  events (`PostToolUse` for a command that exited 0, `PostToolUseFailure` for one that didn't) with matcher `Bash`,
  and that the script still checks `tool_name` itself because cg doesn't check the matcher and a hand edit to
  `settings.json` can drop it. The sentences about two identical files, "cg registers each wrapper under exactly one
  event" and "cg registers hooks with an empty matcher" go. The script's code and both hint texts are unchanged.

### Tests (`tests/run.sh`)

- **T1** The two-wrapper checks go (byte-identical, failure wrapper executable, the `hook2` variable).
- **T2** New manifest checks (needing `jq`, which the suite already needs): manifest version 2; exactly two `hooks`
  entries, events `PostToolUse` and `PostToolUseFailure`, each with wrapper `hooks/ssh-auth-hint.sh` and matcher
  `Bash`; every `wrapper` file exists and is executable; no other file in `hooks/`.
- **T3** All existing payload cases stay and pass unchanged (the `PostToolUseFailure` cases now run the one wrapper).

### Note (`notes/credentials-1password-policy.md`)

- **N1** The banner (the `>` line under the title) becomes **D2**.
- **N2** *When to load this note* also names running or writing a command or script that uses a secret (reading it
  with `op`, passing it to a tool, checking or comparing it).
- **N3** A new section **D3** goes after *Claude Code does not natively resolve `op://`* and before *Git / SSH
  authentication via the 1Password agent*.
- **N4** The last bullet of the SSH section (*This extension also ships a hook.*) says: after every Bash command,
  `.claude/hooks/1password-ssh-auth-hint.sh` (registered for commands that succeed and for commands that fail) looks
  for …; the rest of the bullet unchanged. No `-on-failure` twin is named.
- **N5** Nothing else in the note changes (frontmatter, Rules 1–5, the `op://` sections, the SSH diagnosis table,
  Sources), apart from adding the D3 sources to *Sources*.

### CLAUDE.md fragment (`fragments/credentials-1password.md`)

- **F1** The trigger list gains "runs or writes a command that uses a secret" after "When a session touches a
  credential (…)", and the parenthetical list of what the note holds gains "handling a secret inside a command". No
  other change.

### README, CHANGELOG

- **R1** `README.md`: *What it contributes* `hooks` row names one wrapper, `.claude/hooks/1password-ssh-auth-hint.sh`,
  registered for `PostToolUse` and `PostToolUseFailure` with matcher `Bash`; the `notes` row adds secrets inside
  commands (empty reads, argv, newline, accounts, masking, auto mode). *The SSH-auth hint hook* section: the
  paragraph on two identical files and the "cg registers hooks without a matcher" bullet are replaced by: one file,
  two entries, matcher `Bash`, so it starts only after Bash calls; it still filters `tool_name` itself. *Install* /
  *Requirements* say cg 2.0 or later (manifest v2); a workspace on cg 1.x stays on 0.2.0.
- **R2** `CHANGELOG.md`: a `## [0.3.0] - <implementation day>` entry. *Changed*: manifest v2 (needs cg 2.0+); one
  hook wrapper for both events, matcher `Bash`; the note's banner says what update does with an edited copy; the
  note has an index description. *Added*: the note's *Secrets inside commands* section (#108); the CLAUDE.md trigger
  names commands that use a secret. *Upgrade note*: update cg to 2.0 or later first; `cg extension update 1password`
  removes `.claude/hooks/1password-ssh-auth-hint-on-failure.sh` and its `settings.json` entry; a copy of the note you
  edited is kept and, since this version changes the note, raised as pending at the next session start
  (`cg extension diff` / `cg extension resolve`); restart running Claude sessions.
- **R3** `CHANGELOG.md` *[Unreleased] → Planned*: "contributed as a `subcommands` entry" becomes "declared under
  `commands` (manifest v2)".
- **R4** Repo root `README.md` *Extensions* row for 1password: "a `PostToolUse` hook" becomes "a Bash-only
  `PostToolUse`/`PostToolUseFailure` hook" and the row adds "and how to handle a secret inside a command". No other
  row changes.

### Delivery

- **P1** One cg-extensions PR with this folder (`analysis.md`, `spec.md`, `plan.md`), `Fixes #109` and `Fixes #108`.
- **P2** After it merges, one cg-extensions-registry PR: 1password `latestVersion` `0.2.0` → `0.3.0`, description
  gains " (cg 2.0+)" (Q4). It says `Fixes mnemcik/cg-extensions#109` per the registry README (Q3).

## Definitions

**D1 — index text:**
`how to handle credentials: 1Password retrieval, op:// references, secrets inside commands, SSH-agent failures`

**D2 — banner:**

> Shipped by the [`1password`](https://github.com/mnemcik/cg-extensions/tree/main/1password) Consigliere extension. This copy is yours to edit: `cg extension update 1password` keeps your changes, and when the extension changed the note too, it leaves your copy as it is and raises the file at the next session start (`cg extension diff`, `cg extension resolve`).

**D3 — new section** (headings and rule order fixed; sentence wording may be tightened in the PR without changing a
rule):

~~~~markdown
## Secrets inside commands

A secret that reaches a command can fail silently or leak. Every command or script that uses one follows these rules.

- **Check the read before using it.** When 1Password is locked or its approval prompt goes unanswered, `op read` writes an error to stderr and nothing to stdout. In a pipeline (`op read … | tool`) the status is the last command's, so the run carries on with an empty value. Read into a variable first and stop when the read fails or is empty:

  ```bash
  token=$(op read -n "op://<vault>/<item>/<field>") || { echo "op read failed" >&2; exit 1; }
  [ -n "$token" ] || { echo "empty secret" >&2; exit 1; }
  ```

  Inside a function, use `return 1` instead of `exit 1`, and declare the variable on its own line first (`local token`): `local token=$(…)` returns the status of `local`, which hides a failed read.

  A 401 or 403 from a service right after a read means the read may have failed: check it before concluding anything, and never treat it as "not found" or "already gone".
- **Keep secrets off the command line.** Arguments are visible to other processes (`ps`), `sudo` logs the full command line to the system log, shell tracing (`set -x`, `bash -x`) prints expanded values, and the command Claude runs is stored in the session transcript. Hand a secret over on stdin (`printf '%s' "$token" | tool --password-stdin`; `printf` is a shell builtin, so the value never becomes an argument), or as an environment variable scoped to one process by `op run`. A tool that reads a secret only from a file path gets bash process substitution, `<(printf '%s' "$token")`: a pipe, so nothing is written to disk (rule 2). It suits a tool that reads the file once; on Windows only tools built for Git Bash (MSYS) can open the path. Never write a secret's value literally into a command, and don't trace a script that holds one.
- **`op read` ends its output with a newline.** Use `op read -n` (`--no-newline`) whenever the value is compared, hashed or written somewhere byte for byte; otherwise every comparison fails and looks like a wrong secret.
- **Name the account when more than one is signed in.** An `op://` reference has no account part. Without `--account <shorthand, sign-in address or ID>` (or `OP_ACCOUNT`), `op` uses the most recently signed-in account or stops with "multiple accounts found". With several accounts, pass `--account` on every call.
- **Don't print a secret to hide it afterwards.** Masking output with a pattern misses some format sooner or later. When inspecting a config or an environment that holds secrets, print the names only (keys, variable names); check a value inside the command and report only the result. `op run` masks the values it injected in its subprocess's stdout and stderr, nothing else.
- **Expect auto mode to stop secret-store writes.** Claude Code's auto mode blocks writing to a secret manager (`op item create`, `op item edit`, …) and printing a live credential into the transcript or a file by default; an approval for other remote writes doesn't cover them. When one is blocked, don't retry it in another form. Ask the user to create or change the item in the 1Password app (rule 5), or give them the command to run in a terminal outside Claude Code, or to approve that one action explicitly. Don't suggest running it through the `!` prefix when the command or its output holds a secret value: shell mode adds both to the session transcript.
~~~~

Sources added to *Sources* (N5): [`op read`](https://www.1password.dev/cli/reference/commands/read/),
[`op run`](https://www.1password.dev/cli/reference/commands/run/),
[multiple accounts](https://www.1password.dev/cli/use-multiple-accounts/),
[Claude Code auto mode defaults](https://code.claude.com/docs/en/permission-modes#what-the-classifier-blocks-by-default).

## Acceptance criteria

- **A1** `tests/run.sh` passes on macOS `/bin/bash` 3.2, Ubuntu bash 5 and Windows Git Bash (the existing
  `onepassword-tests` CI job); the `manifests` job validates the v2 manifest.
- **A2** In a container with cg **2.0.0** (the release binary) and a temp workspace (`cg init`): a local clone of
  this repo serves as the source, its default branch at `main` @ `1fe901a`; `cg extension install <clone> --path
  1password` installs 0.2.0; the clone's `main` is then force-moved to the PR head (`git branch -f main <head>`) and `cg extension update
  1password` runs. That leaves `.claude/hooks/1password-ssh-auth-hint.sh` only (no
  `-on-failure` file) and `settings.json` with exactly two 1password groups, `PostToolUse` and `PostToolUseFailure`,
  each matcher `Bash`, pointing at that wrapper. A fresh install of this branch gives the same result, and the notes
  index row carries D1.
- **A3** In the same workspace, a note edited after installing 0.2.0 is not overwritten by the update and shows in
  `cg extension pending`.
- **A4** `grep` over `1password/` outside `CHANGELOG.md` finds no `on-failure`, no "exactly one event", no "without a
  matcher", no "overwrites it" and no `subcommands`; in `CHANGELOG.md`, `subcommands` appears only in past entries.
- **A5** Nothing in the diff names a private workspace, person, host or path.

## Questions (for the agreement)

- **Q1** Manifest v2 means cg 1.x workspaces stay on 0.2.0. **Proposed:** accept (same as every v2 extension).
- **Q2** Version **0.3.0** (minor: new manifest version and new guidance). **Proposed:** 0.3.0.
- **Q3** Closing lines. The repo rule has the cg-extensions PR say `Fixes #NNN`, so #109 and #108 close when it
  merges, before the registry offers 0.3.0 by name; the registry README has its PR say `Fixes
  mnemcik/cg-extensions#NNN` too, which then closes nothing. **Proposed:** as agreed for #31: the cg-extensions PR
  says `Fixes #109` and `Fixes #108`, the registry PR says `Fixes mnemcik/cg-extensions#109` and is merged right
  after it.
- **Q4** Registry description gains " (cg 2.0+)", as the other v2 entries. **Proposed:** yes.
- **Q5** D3's auto-mode bullet uses the documented wording ("writing to a secret manager") rather than the issue's
  "Secret-Store Writes" label, which the Claude Code docs don't name. **Proposed:** documented wording.
