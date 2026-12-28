# Plan — #105

Three pull requests from this branch's spec, each on its own branch from `main` after the one before has merged. The first
carries this folder. PR 1 and 2 say `Refs #105`, since the issue stays open until the last; PR 3 says `Fixes #105`. Each bumps the manifest version and `VERSION`,
and updates the CHANGELOG, README, workflow note and `cg remind help`. After each merge, the registry entry's version is
updated by a pull request there, as for earlier releases.

## PR 1: series that end (`reminders` 0.4.0)

1. `rr_ok`, `rr_parse`, `canon` and `nextocc` know `UNTIL`; `canon` passes `COUNT` on for `add` and `edit` to resolve.
2. The validator and the schema: `UNTIL` in the rule, `completed` with it (U1, U7). Fixtures.
3. `--until` and `--count` in `add` and `edit`; the refusals (U2-U5).
4. `done` completes a series; `show` (U6, U9).

## PR 2: time of day (`reminders` 0.5.0)

1. `due-time` in the validator, the schema, the record passed between the steps, and the file writer. Fixtures.
2. `--time` in `add` and `edit`.
3. The clock in `done` (T8).
4. `list`, `today`, the agenda, `--json` and `cg remind start` (T3-T6). A comparison of the output without times against
   0.3.1.

## PR 3: delivery at the time (`reminders` 0.6.0, `notifier` 0.1.1)

1. The day's notice: times in `text`, `kind`, `time`, the order (D1, D6).
2. Prompts and their record (D2-D5, D7, D8).
3. The interface section of the README (C3); the notifier's README, the comments in its examples, and its line in the
   repository's README, which says "once a day" (D9).
4. A notifier test that sends a prompt payload.
