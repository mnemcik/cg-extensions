# Plan — #82: `notifier`

One milestone, one PR here (`Fixes #82`), then one registry PR. Spec: [spec.md](spec.md).

1. **Skeleton and settings** (E1–E3, S1–S6): manifest, `bin/cg-notify` with the settings reader and the one request
   function (N7) that every request uses. Permission checks with `find -prune -type f -user … ! -perm …`, which works
   the same on macOS and Linux. Tests A7, A8, A17, A18. Commit, push.
2. **`send`** (N1–N6): the payload is read once into a variable (`IFS= read -r -d ''`, which keeps the final newline)
   and checked with `jq`; the two destinations; the cut at whole lines counts bytes (`LC_ALL=C`). Tests A1–A5 and the
   second half of A6. Commit, push.
3. **`run`** (R1–R10): tests A6, A9–A11, A19. Long steps run as jobs of their own process group (`set -m`) with
   `wait`, because bash handles a signal only after a foreground command ends and a plain background command ignores
   `SIGINT`. The signal handler sends the group `SIGTERM`, waits until the whole group is gone (not only its first
   process: cg ends before what it started), at most 10 seconds and then `SIGKILL`, and cleans up. The fast-forward is
   the exception: the handler waits for it and sends it nothing. Nothing tries to reach the process group `cg remind
   notify` keeps for its sender. Commit, push.
4. **`--pull`** (P1–P6): `git clone --shared --no-checkout` into `mktemp -d`, a detached checkout of the fetched
   commit, `cg init --force` with its output shown only on failure, then `git merge --ff-only`. The landing branch is
   read with `jq`. Tests A12–A16 with a local extension repository and separate configuration folders for the
   "development" and "trigger" machines. An unreachable repository must be tested with a version committed after the
   last fetch: the store's mirror may already hold an earlier one. Commit, push.
5. **CI**: a `notifier-tests` job (macOS, Ubuntu; `permissions: contents: read`). The step that installs the pinned cg
   moves from the `reminders-tests` job to a local composite action both jobs use, so the pinned sums stay in one
   place; pins and version unchanged.
6. **Docs and examples** (O1–O9), CHANGELOG, root README row; A21, A22 by hand. Commit, push.
7. **Own review** with `independent-review`, security lens included (network, credentials, code pulled and run
   unattended), until a round is clean; CI green on the branch.
8. **PR**, carried to the merge. Then the registry entry (`cg/notifier`) as its own PR in the registry.

Risks:
- **`cg init --force` changes** in a later cg and stops restoring, or writes outside its folder. A13 catches it for
  the pinned cg only; on the trigger machine it shows as failed runs and a missing heartbeat.
- **The pinned cg in CI is 2.0.0**, users run a current one. A13 and A14 are also run once by hand with the latest
  release, and the PR says so.
- **Tests that wait** (time limits, signals) are the slow ones: short limits, and independent groups run in parallel.
