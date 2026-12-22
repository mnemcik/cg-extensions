---
title: "Credentials & Secrets — 1Password in the Loop"
category: process
tags: [credentials, 1password, security, ai-instructions]
---

# Credentials & Secrets — 1Password in the Loop

> Shipped by the [`1password`](https://github.com/mnemcik/cg-extensions/tree/main/1password) Consigliere extension. This copy is yours to edit: `cg extension update 1password` keeps your changes, and when the extension changed the note too, it leaves your copy as it is and raises the file at the next session start (`cg extension diff`, `cg extension resolve`).

## When to load this note

Any session that designs for, reviews, or touches a credential — API tokens, session cookies, webhook secrets, service accounts, DB passwords, signing keys — plus any security analysis or threat model involving credential handling, any command or script it runs or writes that uses a secret (reading it with `op`, passing it to a tool, checking or comparing it), and any git fetch/push/clone that fails with an SSH authentication error (`Permission denied (publickey)`).

The one-line rule in `CLAUDE.md` ensures Claude surfaces 1Password whenever credentials appear; this note carries the full mechanics for retrieval, referencing, and escalation.

## Context

**1Password is the authoritative credential store for this workspace.** This extension assumes the 1Password app and CLI (`op`) are installed and signed in, and that 1Password is the preferred tool for API tokens, session cookies, service credentials, and any other secret material. Verify `op` is configured (`op whoami`) before relying on it — do not assume.

## Rules

1. **Always surface 1Password when credentials enter the conversation** — as the chosen store or as an explicit "considered and rejected because X". Never silently skip it.
2. **Retrieve secrets just-in-time via `op`.** Prefer `op run --env-file=...` to scope secrets to a single invocation; `op read "op://<vault>/<item>/<field>"` for one-off reads. Never cache retrieved secrets to disk, env files, or shell history.
3. **Reference secrets by `op://` path in committed code.** Templates and `.env.template` files may contain `op://` references; they must never contain the literal secret. Gitignore any `.secrets/` or similar working directories.
4. **If 1Password doesn't fit**, name the chosen alternative (OS keychain, hardware key, platform-managed secret) and the reason. Do not silently drop to a weaker option like a plaintext file or an env var with a real value.
5. **Ask the user to create the 1Password item** — suggest the vault, item name, and field schema explicitly (e.g., "Private vault → '<Service> Session' → concealed fields `token`, `cookie`") rather than guessing.

## `op://` reference syntax

`op://` paths are parsed strictly: vault / item / field segments accept alphanumerics plus `-` and `_` only. Characters like `(`, `)`, and `%` are rejected by the parser — rename items or use the item's UUID instead of a display name containing them.

## Claude Code does not natively resolve `op://`

Claude Code does **not** expand `op://` references inside `settings.json` or MCP `env` blocks — they are passed through literally. To inject a real secret, wrap the launch in `op run --env-file=...` (or `op read` at startup) so `op` resolves the reference before the process sees the environment; don't expect the harness to do it.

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

## Git / SSH authentication via the 1Password agent

If you authenticate git over SSH using 1Password's SSH agent, the private keys live in 1Password, not on disk; `~/.ssh/*.pub` are only public references the config uses to select which agent identity to offer.

- **If your `~/.ssh/config` already routes hosts through the 1Password agent socket, do not rewrite it.** The documented pattern points `IdentityAgent` (or `IdentityFile` at the matching `.pub`) at the 1Password agent socket. Do **not** "fix" it to use on-disk private keys or a different agent.
- **Failure mode:** a `fetch`/`push`/`clone` that fails with `Permission denied (publickey)` means the 1Password agent offered no usable key. ssh does not say why. There are three causes, and a probe of the agent socket tells them apart.
- **Probe the agent socket directly** (it lists public keys only, never private material). Query the 1Password socket explicitly rather than whatever `SSH_AUTH_SOCK` happens to be set to:
  - macOS: `SSH_AUTH_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock" ssh-add -l`
  - Linux: `SSH_AUTH_SOCK="$HOME/.1password/agent.sock" ssh-add -l`
  - Windows: `ssh-add -l` (1Password listens on the `\\.\pipe\openssh-ssh-agent` named pipe; there is no socket to set)
- **Read the probe result:**

  | Probe says | Cause | Remedy |
  |---|---|---|
  | `Connection refused`, `No such file or directory`, or `Error connecting to agent` | **1Password is not running** (the app was quit, so nothing is serving the socket) | Ask the user to start 1Password. To keep the agent alive when the window closes, enable "Keep 1Password in the menu bar" (macOS), "…in the notification area" (Windows) or "…in the system tray" (Linux). |
  | `The agent has no identities` | Usually **1Password is locked**, or Settings → Developer → "Use the SSH agent" is off: the agent answers but serves no keys | Ask the user to unlock 1Password (and enable the SSH agent setting if it is off). A locked 1Password can also show an unlock prompt on the user's screen; if nobody answers, ssh fails with `agent refused operation`. |
  | Keys are listed, but the host still refuses | **The key this host needs is in a non-default vault.** Without a config file the agent serves only SSH keys in the default Personal, Private or Employee vault | Ask the user to add the vault to `~/.config/1Password/ssh/agent.toml` (Windows: `%LOCALAPPDATA%\1Password\config\ssh\agent.toml`) as `[[ssh-keys]]` / `vault = "<name>"`. If the file is new, lock and unlock 1Password once so it is picked up. Don't edit their config yourself. If the key is in a served vault, it is not registered on the host account. |

- **Remedy: get the agent serving the key, then retry the same command.** Do **not** route around it — no switching the remote to HTTPS, no on-disk key, no skipping/deferring the push, and do **not** branch off stale local state to dodge a failing fetch. The only correct fix is getting the 1Password agent available.
- **Verify end to end:** `ssh -T git@<host>` should print a successful-authentication greeting.
- **This extension also ships a hook.** After every Bash command, `.claude/hooks/1password-ssh-auth-hint.sh` (registered for commands that succeed and for commands that fail) looks for git or ssh authentication errors in the output (`Permission denied (publickey)`, `agent refused operation`, `fatal: Authentication failed for`, `fatal: could not read Username for`) and adds the remedy above to Claude's context. The guidance therefore arrives even when this note was not loaded.

Sources: [1Password SSH agent](https://www.1password.dev/ssh/agent/), [Get started](https://www.1password.dev/ssh/get-started/) (socket paths, keeping the app running, unlock prompt), [agent config file](https://www.1password.dev/ssh/agent/config/) (default vaults, `agent.toml`), [`op read`](https://www.1password.dev/cli/reference/commands/read/), [`op run`](https://www.1password.dev/cli/reference/commands/run/), [multiple accounts](https://www.1password.dev/cli/use-multiple-accounts/), [Claude Code auto mode defaults](https://code.claude.com/docs/en/permission-modes#what-the-classifier-blocks-by-default).
