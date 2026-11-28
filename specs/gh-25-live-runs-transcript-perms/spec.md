# Spec — #25: live-runs refuses a log directory other users can write to

Size **S** (plan: none). Ships as **live-runs 0.2.1**. Analysis: [analysis.md](analysis.md); the owner's decisions
on it: https://github.com/mnemcik/cg-extensions/issues/25#issuecomment-7222939056 (1–5 as proposed). Line
references are to `main` at `45e7c6d` (`live-runs/bin/cg-live` is unchanged since the analysis).

## Terms

- **Log directory:** `$CG_LIVE_DIR`, or `~/.cache/cg-live` when it is unset (`cg-live:29`).
- **Physical path:** the path with every symlink resolved (`cd -P <path> && pwd -P`).
- **Writable by others:** the group-write or the other-write mode bit is set. ACLs are not inspected.
- **The tests used** (analysis, recommended option, step 3): ownership with `[ -O <path> ]` (the user) and
  `find <path> -prune -user 0` (root); mode bits with `find <path> -prune \( -perm -020 -o -perm -002 \)` and sticky
  with `find <path> -prune -perm -1000` (POSIX `-perm -mode`, the same on BSD and GNU), always on a physical path.
- **Safe ancestor:** a directory owned by the user or by root that is either not writable by others or sticky.
- **Safe log directory:** a directory owned by the user and not writable by others (sticky doesn't help here), all
  of whose ancestors on its physical path, up to and including `/`, are safe ancestors.
- **Refuse:** exit 2 with a message on stderr starting `cg live:`, before `claude` starts and before any log file or
  `latest.*` link is created or changed; nothing on stdout.

## Changes

### `cg live run`

- **S1 Check before create.** Before creating anything, `cg live run` takes the deepest part of the log directory's
  path that already exists, resolves it to its physical path and checks that path and every ancestor of it as safe
  ancestors. It refuses when any is not, or when that part exists but is not a directory.
- **S2 Create private.** When the log directory is missing, it is created with every missing component at mode `700`
  (`umask 077` for the `mkdir -p` only; today only the leaf gets `700`, `cg-live:53`). An existing directory's mode is
  never changed (as since `24f2868`). Failure to create refuses with "cannot create <dir>", as today.
- **S3 Resolve once.** The log directory is then resolved to its physical path once, and only that path is used from
  then on: the per-run files, the `latest.*` links and their targets, `CG_LIVE_CMD_LOG` passed to `cg-live-tee`, and
  `CG_LIVE_DIR` passed to the tmux viewer (`cg-live:55-60,66,82`).
- **S4 Check the resolved directory.** It refuses unless the physical path is a safe log directory.
- **S5 Fail closed.** A check that can't be completed refuses: the path can't be resolved, an ancestor can't be
  examined, or one of the `find` tests above exits non-zero. The message names the path and says the check could
  not be completed.
- **S6 No reuse of a name.** The per-run files are created with `noclobber` (`set -C`) in the subshell that creates
  them (`cg-live:58`), so an existing file of that name fails the run ("cannot write logs in <dir>", exit 2, before
  `claude` starts) instead of being truncated and reused. This failure is not a "refusal" in the sense above: when
  the `.cmd.log` name is the one that exists, the run's new, private `.events.jsonl` stays behind. The umask `claude`
  and its tools run with is unchanged.
- **S7 The refusal message** names the path that failed, as its physical path (the one checked; when S5 refuses
  because a path can't be resolved, the path as given that it tried to resolve: for S1, the deepest existing part of the log directory's path), and why (not the user's / writable by others / an ancestor
  not owned by the user or root / an ancestor writable by others and not sticky / not a directory / check not
  completed), and the fix:
  - for any path the user owns that is writable by others, the log directory or an ancestor: `chmod go-w <that
    path>` (this covers the default directory too, e.g. a group-writable `~/.cache` under `umask 002`);
  - otherwise (a path not owned by the user, or an ancestor owned by another user): use a directory of their own:
    unset `CG_LIVE_DIR` for the default `~/.cache/cg-live`, or create one with mode `700` (e.g.
    `mkdir -m 700 <dir>`), under ancestors that pass the check.

### `cg live watch`

- **S8** Without a file argument, `cg live watch` runs the S3–S5 checks on the log directory (no `mkdir`) before
  following `latest.*`, and follows them under the physical path; on failure it refuses as in S7. With a file
  argument it reads what it is given, unchanged.
- **S9** A missing log directory (no run yet) makes `cg live watch` without a file argument refuse with a message
  saying there is no log directory yet and to start a run first (Q1).

### Unchanged

- The default directory, file names and layout, the result JSON on stdout and the exit code of a run that starts,
  `cg live watch` options and output (except the refusals of S8 and S9), the tmux split behaviour, and
  `cg-live-tee`.

### Docs and version

- **S10** `live-runs/README.md` (the privacy bullet, line 40), `live-runs/notes/live-runs.md` (line 22) and the
  header comment of `bin/cg-live` (lines 22-24) say the log directory must be the user's and not writable by others,
  with no ancestor others can tamper with, that `cg live` refuses otherwise and why (the logs hold full transcripts),
  and that an existing directory's mode is never changed. The README usage line `cg live watch  # in another pane`
  (line 31) and the note say, per Q1's answer, that a watcher without a file needs an existing log directory (a run
  first). The README "Tests" paragraph (line 45) mentions the refusal tests. Other docs that would contradict this
  are brought in line.
- **S11** `live-runs/cg-extension.json` `version` `0.2.0` → `0.2.1`.
- **S12** `live-runs/CHANGELOG.md` gets a `## 0.2.1` entry: **Fixed (security):** a log directory other users can
  write to (or with such an ancestor) is refused, because another user could read the transcripts or redirect the
  viewer; what to do (the fix from S7); users who logged runs in such a directory should check and delete the old
  runs there; and, per Q1's answer, `cg live watch` without a file refuses until a run has created the log
  directory.
- **S13 Registry.** After this lands, `index.json` in `mnemcik/cg-extensions-registry` gets `live-runs`
  `latestVersion` `0.2.1` (description unchanged), in its own PR that says `Fixes mnemcik/cg-extensions#25` as the
  registry README requires (precedent: registry #28 for 0.2.0). It is opened after the cg-extensions PR and is not
  meant to merge before it, because `manifestUrl` reads the manifest on cg-extensions `main`.

## Acceptance criteria

Tests go in `live-runs/tests/run.sh` (run in CI on macOS and Ubuntu, `.github/workflows/validate.yml`), with the
fake `claude`, which records when it starts. "Refused" below means: exit 2, stderr has the path and the reason of
S7, the fake `claude` did not start, and no `*.events.jsonl`, `*.cmd.log` or `latest.*` exists in the directory
afterwards.

Refusal cases:

- **A1** A `777` log directory owned by the user is refused; the message has `chmod go-w`; its mode stays `777`.
- **A2** A `775` (group-writable) log directory is refused.
- **A3** A `700` log directory under a non-sticky `777` parent the user owns is refused; the message names the
  parent and has `chmod go-w <parent>`, with the parent as its physical path (`pwd -P`; on macOS the test
  directory is under `/var`, a symlink to `/private/var`).
- **A4** A missing log directory under a non-sticky `777` parent is refused before anything is created (the missing
  directory still doesn't exist afterwards).
- **A5** A log directory not owned by the user is refused with the "directory of their own" fix: a root-owned
  directory, `/` (skipped when the tests run as root).
- **A6** An existing path that is a file, not a directory, is refused.
- **A6a** With `CG_LIVE_DIR` unset and `HOME` pointing at a test directory whose `.cache` is `775`, the run is
  refused (default directory, unsafe ancestor) and the message has `chmod go-w <physical HOME>/.cache`, not "unset
  `CG_LIVE_DIR`".
- **A7** `cg live watch --once` without a file argument refuses a `777` log directory (exit 2, nothing printed on
  stdout) and a missing one (S9). Tested with `--once` so a missing check fails the test instead of hanging it.

Fail-closed cases:

- **A8** An existing log directory under a parent the user then sets to mode `000` is refused with S5's "could not
  be completed", exit 2, `claude` not started: following S1, the log directory can't be seen, the deepest existing
  part is the parent, and resolving it fails; the message names the parent (skipped when the tests run as root).
  The test restores the parent's
  mode before checking that no log file was left.
- **A9** With a `find` on `PATH` that exits 1, a run in an otherwise safe directory is refused with S5's "could not
  be completed", `claude` not started.

Defence in depth:

- **A10** A pre-existing file with the run's exact name is not reused: the run fails with exit 2 before `claude`
  starts, and the file's content and mode are unchanged. Tested only if practical without a test seam in `cg-live`
  (Q3); otherwise the PR says it is covered by review only.

Normal cases still working:

- **A11** The existing suite passes unchanged in meaning: a created log directory is `700`, log files `600`, an
  existing `755` directory keeps `755` and its files are `600`, the result JSON and exit code 3 of the fake run, the
  tmux split args (with the physical path in `CG_LIVE_DIR=`), `watch` output.
- **A12** A missing two-level log directory, created under `umask 002`, is `700` at both levels and the run works.
- **A13** A `700` log directory under a sticky `1777` parent works.
- **A14** A symlinked log directory (a link to a safe directory) works, and `latest.*` link targets and the
  viewer's `CG_LIVE_DIR` use the link's physical target, not the link.
- **A15** `cg live watch --once` without a file argument on a safe log directory shows the latest run, as today.

Version and docs:

- **A16** `live-runs/cg-extension.json` has `"version": "0.2.1"` and validates in CI; `CHANGELOG.md` has the S12
  entry at the top; README, note and header say what S10 says, and no live-runs doc still claims an existing
  directory of any mode is accepted.
- **A17** The registry PR changes only `live-runs`'s `latestVersion` to `0.2.1` and `index.json` validates against
  `schema/index.schema.json`.

Not tested (stated in the PR): an ancestor owned by another non-root user (needs a second uid; see Q2), ACLs, and
Windows (Git Bash / MSYS): whether the checks give a usable answer there was not verified; where they can't
complete, the run refuses (S5).

## Questions for the owner

- **Q1** What does `cg live watch` without a file argument do when the log directory doesn't exist yet? Today it
  waits for `latest.*` to appear. The check can't resolve a missing path, and waiting would follow a directory that
  is created later and never checked. **Proposed: refuse (S9)** with "no log directory yet; start a run first". The
  tmux viewer is unaffected: `cg live run` opens it after creating the directory. Alternative: check the deepest
  existing part, poll until the directory appears, then run the full check before following.
- **Q2** How is "an ancestor owned by another non-root user" tested? It needs a second uid, which CI doesn't have.
  **Proposed: not tested; stated in the PR**, and no test-only override (such as an environment variable that
  changes the uid the check compares with) in the security check. The directory-not-owned branch is tested with a
  root-owned directory (A5). Alternative: such an override, read only by the tests.
- **Q3** A10 (no reuse of an existing name) can't be triggered from outside without controlling the PID and the
  second. **Proposed: test it if a fake `date` on `PATH` and the run's PID make it practical, otherwise state that
  it is covered by review only;** no test seam added to `cg-live` for it. It is defence in depth behind the directory
  check (A1–A9).

## Review

**Review 1** — `spec.md` @ content hash `6c5d73c` (uncommitted) · 2026-11-28
- Reviewers: doc-reviewer (builder check, claim check, fidelity to the decisions, AC testability, hidden constraints, repo rules)
- Findings: 0 blocker, 4 should-fix, 3 nit → fixed: the fix named for an unsafe ancestor the user owns (incl. the default directory under a group-writable `~/.cache`, new A6a); the check's tools named; A7 with `--once`; the S9 refusal reflected in "Unchanged", docs and CHANGELOG; nits (A8 message, S6 leftover, README Tests paragraph); owner's: none; rejected: none
- Verified true: line citations in `cg-live`, README, note; registry rules and precedent (registry #28); repo author rules; no private data
- Not verified: Windows; GNU `find -perm -1000`

**Review 2** — same file @ `2a25599` (delta) · 2026-11-28
- Findings: 0 blocker, 1 should-fix, 1 nit → fixed: messages name the physical path, A3/A6a compare against `pwd -P` (macOS `/var` → `/private/var`); A8 restores the parent's mode before the leftover check
- Regression: round-1 findings resolved

**Review 3** — same file @ `9ce2ea4` (delta) · 2026-11-28
- Findings: 0 blocker, 1 should-fix, 1 nit → fixed: A8 expects S5's refusal, as S1's order implies (checked on macOS); S7 names the unresolved path as given
- Regression: round-2 findings resolved

**Review 4** — same file @ `f9fcc3e` (delta) · 2026-11-28
- Findings: 0 blocker, 0 should-fix, 1 nit → fixed: S7/A8 name the deepest existing part; **outcome: clean**
- Not verified (all rounds): Windows Git Bash behaviour; GNU `find -perm -1000`; the multi-user case (a second uid)
