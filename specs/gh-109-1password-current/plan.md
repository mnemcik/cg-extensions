# Plan — #109 + #108: 1password 0.3.0

One milestone, one PR. Spec: [spec.md](spec.md).

1. **Manifest and hook** (C1–C4, H1–H2): edit `cg-extension.json`, delete `hooks/ssh-auth-hint-on-failure.sh`,
   rewrite the hook's header comment. Commit.
2. **Tests** (T1–T3): drop the twin checks, add the manifest checks; run `tests/run.sh` under bash 5 and
   `/bin/bash` 3.2 locally. Commit.
3. **Note and fragment** (N1–N5, F1): banner, *When to load*, the *Secrets inside commands* section, the hook
   bullet, sources; the fragment trigger. Commit.
4. **Docs** (R1–R4): extension README, CHANGELOG 0.3.0 entry and *Planned*, root README row. Commit.
5. **Checks**: A4 grep; A2/A3 install → update run with a released cg in a temp workspace and temp
   `XDG_CONFIG_HOME` (in a container where possible; never the real config folders or workspaces); A5 private-data
   read of the diff. Record the results for the PR description.
6. **Own review** with `independent-review` until a round is clean; push; CI green on the branch.
7. **Open the PR** (`Fixes #109`, `Fixes #108`); after it merges, the registry PR (P2).

Risks: the v2 manifest is refused by cg 1.x (accepted in Q1); an edited note copy becomes pending on update (by
design; said in the upgrade note).
