# Analysis — #109 + #108: 1password brought up to current cg, and secrets inside commands

Issues: https://github.com/mnemcik/cg-extensions/issues/109 (mechanics) and
https://github.com/mnemcik/cg-extensions/issues/108 (note content), bundled by the owner into one PR and one
`1password` release (https://github.com/mnemcik/cg-extensions/issues/109#issuecomment-7589990187). #30 stays separate.
Size proposed: **M** (one milestone: manifest, hook, tests, note, docs, version; one registry PR after it).

Checked against cg-extensions `main` @ `1fe901a` (1password `0.2.0`, manifest v1) and consigliere `main` @ `76e8a29`
(cg 2.5.6; `docs/extensions.md`, `internal/extension/apply.go`, `CHANGELOG.md`).

## #109 — mechanics (validated)

Each point of the issue holds on current cg:

1. **Duplicate wrapper.** `1password/hooks/ssh-auth-hint.sh` and `ssh-auth-hint-on-failure.sh` are byte-identical
   (`tests/run.sh` checks it). The reason given in the hook header and README ("cg registers each wrapper under exactly
   one event") is no longer true: since cg 2.0.0 (consigliere #323, `5c4aa50`) one wrapper may carry several `hooks`
   entries; it is installed once and each entry gets its own matcher group (`docs/extensions.md`, *One wrapper,
   several entries*). cg refuses only two entries with the same event, matcher, `if` and wrapper.
2. **No matcher.** The manifest has no `matcher`, so Claude Code starts the hook after every tool call and the hook
   filters `tool_name == "Bash"` itself. Manifest v2 (cg 2.0+) writes `matcher` as Claude Code's own matcher-group
   field; `"Bash"` makes Claude Code start the hook only for Bash calls.
3. **Note banner.** The note says "`cg extension update 1password` overwrites it". Since cg 1.28.0 (#166, `c4f24cc`)
   a copied note is the user's: update leaves a changed copy alone, and if the extension changed it too, records it
   as pending and raises it at session start for `cg extension diff` / `cg extension resolve` (*Files you change*).
4. **Index row.** Since cg 1.29.0 (#175, `99714a7`) install writes a notes-index row per note; its description is
   the manifest entry's optional `index` field. 1password sets none, so the row is a bare link.
5. **CHANGELOG "Planned".** It says the future `cg 1password` command is "a `subcommands` entry". Since cg 2.0.0
   `subcommands` is ignored; commands are `contributes.commands` (manifest v2).

Further stale text found while checking (same cause, same fix): the extension README says "cg registers hooks
without a matcher" and explains the two files; the README *What it contributes* row names both wrappers; the note's
SSH section names the `-on-failure` twin.

**Upgrade path, verified in cg's code.** On update, `OrphanLedger` (`internal/extension/apply.go`) lists every hook
wrapper the old ledger has and the new manifest no longer ships; it is reversed after the new manifest applies
(wrapper file deleted, its `settings.json` registration removed). Before registering, install and update remove every
earlier registration of the extension's wrappers. So an update from 0.2.0 leaves one wrapper,
`.claude/hooks/1password-ssh-auth-hint.sh`, registered for both events with matcher `Bash`, and no `-on-failure`
file. The PR's test plan checks this end to end in a temp workspace.

**Cost of moving to v2.** cg 1.x refuses a v2 manifest. A workspace on cg 1.x keeps 0.2.0 (its update fails with
"unsupported manifest schema version"). That is the same trade every v2 extension made (live-runs, shopping,
github-digest, reminders; registry descriptions say "(cg 2.0+)"). Staying on v1 would keep the duplicate file and the
every-tool-call start, i.e. not fix #109.

## #108 — secrets inside a command (validated)

The note covers where secrets live and how to fetch them, not how a command should hold one. Each failure in the
issue has a general cause, checked against the 1Password CLI reference and Claude Code docs:

| Failure in #108 | Cause | What the note can say |
|---|---|---|
| Empty secret, no error | `op read … \| cmd`: when `op` fails (locked, approval unanswered) it writes to stderr only; the pipeline's status is `cmd`'s, so nothing stops | Read into a variable, stop on a non-zero status or an empty value, then use it. A 401/403 after a read is a read problem until shown otherwise, never "absent" |
| Secrets on argv end in logs | argv is visible to other processes (`ps`), `sudo` logs the full command line, shell tracing (`set -x`, `bash -x`) prints expanded values, and the command Claude runs is stored in the transcript | Pass secrets on stdin, through an environment variable scoped by `op run`, or, for a tool that only reads a path, through process substitution (a pipe; rule 2 forbids caching to disk, so not a file); never on argv, never literally in a command; no tracing in scripts that hold one |
| `op read` adds a newline | `op read` prints a newline after the secret; `-n` / `--no-newline` omits it ([op read](https://www.1password.dev/cli/reference/commands/read/)) | Use `op read -n` when the value is compared, hashed or written byte-exact |
| Several accounts | `op` picks the account from `--account` (shorthand, sign-in address, account ID or user ID) or `OP_ACCOUNT`; otherwise the most recently signed-in one ([multiple accounts](https://www.1password.dev/cli/use-multiple-accounts/), [global flags](https://www.1password.dev/cli/reference/)); an `op://` reference has no account part ([syntax](https://www.1password.dev/cli/secret-reference-syntax.md)). The issue reports `multiple accounts found` failures too | With more than one account signed in, pass `--account` (or set `OP_ACCOUNT`) on every call; an `op://` path doesn't choose it |
| Regex masking leaked a value | any pattern misses some format | Don't print values to then hide them: list names only (keys, variable names), check values inside the command by exit status. `op run` masks secrets it injected by default ([op run](https://www.1password.dev/cli/reference/commands/run/)); that covers only its own values |
| Auto mode blocks `op item create/edit` | Claude Code's auto-mode classifier blocks "Writing to a secret manager" and "Printing a live credential or token into the transcript or a file" by default ([permission modes](https://code.claude.com/docs/en/permission-modes#what-the-classifier-blocks-by-default)); a general approval for other remote writes isn't that approval | A blocked secret-store write is expected: don't retry it in another form; ask the user to create the item in the app (rule 5) or run the command in a terminal outside Claude Code; not through the `!` prefix when the command holds a value, since shell mode adds the command and its output to the transcript ([interactive mode](https://code.claude.com/docs/en/interactive-mode)) |

Not verifiable from docs: the exact "Secret-Store Writes" label in the issue; the note uses the documented wording
instead. The `authorization timeout` diagnosis itself (what the user should do) is #30's, not this note change's;
this change only makes the command stop on an empty read.

## Recommendation

One PR, `1password` **0.3.0** on manifest v2:

- one wrapper, two entries (`PostToolUse`, `PostToolUseFailure`), both `matcher: "Bash"`; the hook keeps its own
  `tool_name` check (cg doesn't check `matcher`, and a hand edit could drop it);
- note: new banner, `index` text, a new section *Secrets inside commands* (#108), the hook paragraph updated;
- CLAUDE.md fragment: its trigger also names running a command that uses a secret;
- README, CHANGELOG (0.3.0 entry, *Planned* reworded), tests;
- then a registry PR bumping `latestVersion` to `0.3.0` and adding "(cg 2.0+)" to the description.

**Alternatives considered.**

- *Stay on manifest v1, fix text only* (banner, index, CHANGELOG): keeps cg 1.x installs updating, but leaves the
  duplicate wrapper and the unfiltered hook, two of #109's four points. Rejected: the issue's reason for holding the
  install is that the extension doesn't match current mechanics.
- *Split #108 into its own PR*: the owner bundled them.
- *Banner pointing at a `.local.md` companion note*: cg defines `SKILL.local.md` for skills only; for notes it is
  one workspace's convention, so the banner states cg's actual behaviour and names no companion file.

## Open decisions

Listed with proposed answers in the proposed agreement on #109 (Q1–Q5).
