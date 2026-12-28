# Plan — #117

Two pull requests from this branch's spec, the second on its own branch from `main` after the first has merged. The first
carries this folder and says `Refs #117`; the second says `Fixes #117`. Each bumps the manifest version and `VERSION`, and
updates the CHANGELOG, README, workflow note and `cg remind help`. After each merge the registry entry's version is
updated by a pull request there.

## PR 1: notice (`reminders` 0.7.0)

1. `awk` library: the notice days and shows-from of a reminder, in one function that the views, the notification and the
   commands all use (N3, N4).
2. The two fields in the validator, the schema, the record passed between the steps and the file writer. Fixtures.
3. `--notice` in `add` and `edit`; `snooze` with `--next`; `done` and `cancel` (N5-N11).
4. `list`, `today`, the agenda, `--json`, `cg remind start` (N12-N16), with a comparison of the output without `notice`
   against 0.6.0.
5. The day's notice (N17-N19), the contract in the README, and a notifier test with such a payload.
6. Texts that would become wrong: "due today" in the notifier's usage text and its Home Assistant example, and its
   README's sentence on which overdue reminders get no prompt (`notifier` 0.1.2, no change in behaviour); and the README's advice to look at a later day with `list --due-before` (now `CG_REMIND_TODAY=<date> cg
   remind today`).

## PR 2: kinds (`reminders` 0.8.0)

1. The reader of `reminders/kinds`, `--kind` in `add` and `edit`, and the check in `lint` (K1-K4).
2. The note's example and rule (K5).
