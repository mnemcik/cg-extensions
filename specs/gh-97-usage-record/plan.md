# Plan — #97

Three pull requests, each on its own branch from `main` after the one before has merged. The first carries this folder. The
first two say `Refs #97`, the third `Fixes #97`. Each updates the extension's README and CHANGELOG and bumps its version.

## PR 1: one session's figures (`cg-usage` 0.1.0)

Useful by itself: any session can see what it used.

1. `cg-usage/bin/cg-usage` (Python, standard library): the log reader (R1–R9) and the price table (P1–P3), with the prices
   checked against the price list on that day.
2. `cg usage session` (S1–S5).
3. `tests/run.sh` with made-up logs, a CI job on macOS and Linux, a row in the repository's README.
4. The check of criterion 14, by someone who may read the logs.
5. After the merge: the registry entry, as a pull request there.

## PR 2: the record and the report (0.2.0)

1. `cg usage collect` (K1–K6, K8).
2. The SessionStart hook (K7).
3. `cg usage` (U1–U6), and the check of criterion 15.

## PR 3: figures at the end of a session (0.3.0)

1. The CLAUDE.md section and the note (W1–W3).
2. One real `/wrap` with it, and the result in the pull request.

After the third merge, mnemcik/consigliere#349, mnemcik/consigliere#350 and mnemcik/claude-marketplace#76 get a comment that
names the command they can use.
