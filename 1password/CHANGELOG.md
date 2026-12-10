# Changelog

All notable changes to this extension are documented here. The format is based
on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Planned

- `cg 1password get|whoami|item` — a thin `cg-1password` binary wrapping the `op`
  CLI, declared under `commands` (manifest v2).

## [0.3.0] - 2026-12-10

### Added

- The note's new section *Secrets inside commands*: check an `op read` before using the value (a locked 1Password or an unanswered prompt gives an empty value, not an error, in a pipeline); keep secrets off the command line and out of the transcript (stdin, `op run`, process substitution); `op read -n` for byte-exact values; `--account` when several accounts are signed in; print names, never values to be masked; what to do when Claude Code's auto mode blocks a secret-store write.
- The `CLAUDE.md` section's trigger also names running or writing a command that uses a secret.

### Changed

- Manifest version 2: needs cg 2.0 or later.
- One hook wrapper, `hooks/ssh-auth-hint.sh`, registered for `PostToolUse` and `PostToolUseFailure` with matcher `Bash`, so Claude Code starts it only after Bash calls. `hooks/ssh-auth-hint-on-failure.sh` is gone.
- The note's banner says what `cg extension update` does with a copy you edited (keeps it; raises it when the extension changed the note too) instead of saying update overwrites it.
- The note's row in the workspace notes index carries a one-line description.

### Upgrade note

Update cg to 2.0 or later first, then run `cg extension update 1password`. It removes `.claude/hooks/1password-ssh-auth-hint-on-failure.sh` and its `settings.json` entry. If you edited your copy of the note, it is kept and, since this version changes the note, raised as pending at the next session start (`cg extension diff`, `cg extension resolve`). Restart running Claude sessions so they pick up the hook change.

## [0.2.0] - 2026-10-14

### Added

- `hooks` → `PostToolUse` and `PostToolUseFailure`: `hooks/ssh-auth-hint.sh` (and the identical `hooks/ssh-auth-hint-on-failure.sh`). After a Bash command whose output shows git or ssh failing to authenticate (`Permission denied (publickey)`, `agent refused operation`, `fatal: Authentication failed for`, `fatal: could not read Username for`), it adds the 1Password remedy to Claude's context as `additionalContext`. The remedy no longer depends on Claude classifying the failure as credential-related and loading the note. On any other output it exits after one `grep`; without `jq` it does nothing.
- `tests/run.sh`: fixture hook payloads (matches, near-misses, malformed input, no `jq`, a 3 MB output), run in CI on macOS (bash 3.2), Ubuntu and Windows Git Bash.

### Changed

- The note's SSH section now tells the three causes of `Permission denied (publickey)` apart (app not running: `Connection refused`; locked: `The agent has no identities`; key in a non-default vault: keys listed but refused) and gives the literal `SSH_AUTH_SOCK=… ssh-add -l` probe for macOS and Linux, plus the Windows named pipe.
- The `CLAUDE.md` section's trigger now includes a git fetch/push/clone failing with an SSH authentication error.

### Upgrade note

Run `cg extension update 1password`, then restart running Claude sessions to be sure they pick up the new hooks.

## [0.1.1] - 2026-10-05

### Added

- The note now opens with YAML frontmatter (`title`, `category`, `tags`). Its tags include `ai-instructions`, the tag cg uses to mark notes that govern how Claude behaves, so the note can be found and reviewed with the rest of them.

## [0.1.0] - 2026-06-15

### Added

- Initial release. Content-only extension contributing:
  - `claude-md-sections` → `credentials-1password`: a pointer-style rule block
    that surfaces 1Password whenever credentials enter a session.
  - `notes` → `notes/credentials-1password-policy.md`: full credential-handling
    mechanics (JIT `op` retrieval, `op://` referencing + syntax limits, the
    Claude-Code-`op://`-resolution gotcha, alternatives, item creation, and
    1Password SSH-agent git auth).
