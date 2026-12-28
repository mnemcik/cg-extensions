# Spec — #117: advance notice before a deadline

Size **M** (plan: [plan.md](plan.md)). Reasons and related issues: [analysis.md](analysis.md). Written against `main` @
`87467be` (`reminders` 0.6.0).

`due` is the real deadline. A reminder can say how long before it to start showing (`--notice 7m,1m`). It then shows as
`due in 211d` until it is done or snoozed, and it is overdue only after the deadline.

## Compatibility

- **C1** `schema` stays `1`. Every file that is valid today stays valid, means the same and is never rewritten for this. In
  a workspace without `notice`, no output changes. One exception, agreed on
  [PR 133](https://github.com/mnemcik/cg-extensions/pull/133#issuecomment-8160418747): in the refusal for a reminder that
  changed in the landed state, a landed date that isn't exactly one real date is left out.
- **C2** A version before this one treats a file with `notice` as invalid: views leave it out and count it as skipped, and
  its lint refuses a commit that stages it. The session agenda is silent about it when nothing else is due. The README says
  to update every machine first, and why.
- **C3** The notify interface stays version 1. The day's notice can now hold reminders whose `due` is later than `date`,
  only in a workspace that uses `notice`. The README's contract is changed to say so. The catch: a notifier written
  elsewhere that calls every item with `overdue_days` 0 "due today" would be wrong about these. The one here shows `text`.

## Notice (PR 1, `reminders` 0.7.0)

### Stored

- **N1** `notice`: one or more periods separated by commas, each a whole number 1-999 and `d`, `w`, `m` or `y`
  (`7m,1m`), written bare and in the order given; a repeated one does no harm. It needs `due`.
- **N2** `snoozed-until`: a date, set by `cg remind` only, and only allowed with `notice`. `recurrence-id` isn't allowed with
  `notice`: `due` never moves for a snooze, so there is no other date to remember.
- **N3** A **notice day** is `due` minus one period. Months and years keep the day of the month, or take the month's last
  day when it has no such day. Nothing is earlier than 0001-01-01.
- **N4** The reminder **shows from** its earliest notice day, or from `snoozed-until` when that is later. A reminder
  without `notice` shows from `due`, as now.

### Commands

- **N5** `add` and `edit` take `--notice <periods>`. `edit --notice ""` removes it, and `snoozed-until` with it. A new
  `--notice` or `--due` in `edit` also removes `snoozed-until`, since that answered an earlier notice. Adding a notice to a
  series that is snoozed without one drops `recurrence-id`. With `--due` in the same command, that date counts and the old
  snooze is gone. Without it, the date in `recurrence-id` goes back into `due`, and the date it was snoozed to becomes
  `snoozed-until` when that is after both the restored `due` and today.
- **N6** `snooze` on a reminder with `notice` sets `snoozed-until` and never changes `due` or `recurrence-id`. `--to` and
  `--days` work as now, also past the deadline; the output names the deadline: `snoozed <id> until 2031-10-30; due
  2031-11-30`.
- **N7** `snooze --next` hides it until the next notice day after today, or until `due` when no notice day is left. It is
  refused when `due` isn't after today, when the reminder doesn't show yet, and on one without `notice`. It can't be combined with `--to` or `--days`.
- **N8** A snooze to a day that isn't after the earliest notice day is refused, because the reminder doesn't show before
  that day anyway; the message names it.
- **N9** `done` finishes the item whenever it is ticked, and no later notice comes. A one-off is completed. A series moves
  `due` to its next occurrence by today's rules, and its notice counts from there. `done` and `cancel` remove
  `snoozed-until`.
- **N10** A notice longer than the time between two occurrences isn't refused. When the next occurrence's notice has already
  begun as this one is ticked, it shows at once, with its own deadline, and `snooze --next` quiets it like any other.
- **N11** History names a notice that was set or removed, and a snooze as `snoozed until <date>`.

### Views

- **N12** `today`, the session agenda and `today --json` hold every open reminder that shows on that day: shows-from is on
  or before it. So one snoozed past its deadline is left out until its day.
- **N13** From the day it shows until its deadline, the state column says `due in Nd`; before that it is empty, as for any
  later reminder. On the deadline and after it, it says `due today` and `overdue Nd`, as now. The date in front is always the deadline. The order stays
  by deadline, so notices come after what is due.
- **N14** The agenda's heading counts them apart: `Reminders for 2031-05-01: 3 due (1 overdue), 2 coming up`, or `… 2 coming
  up` when nothing is due. The text for the agent says "due by <date> or coming up".
- **N15** `list` keeps listing every open reminder by its deadline, and its filters keep comparing the deadline. One with
  `notice` that doesn't show yet ends with `[shows from <date>]`, before the id.
- **N16** `--json` gives `notice` and `snoozed-until` where they are set, and `shows_from` for an open reminder with `notice`.
  The prompt of `cg remind start` gets a line `notice: 7m,1m`, and names `snooze --next` next to `--to` while the
  deadline is ahead. The refusal of a write to a reminder that changed in the landed state names its snooze date there.

### Notification

- **N17** The day's notice holds what shows on its day, by the same rule as `today`. `title` is `3 reminders for <date> (1
  overdue, 2 coming up)`; each part is left out when it is zero. In `text` such a line starts with `due in Nd`. With
  `--counts`, `text` for that same notice is `1 due, 1 overdue, 2 coming up`: `N due` counts the overdue ones too, as now,
  and not the coming ones. Parts that are zero are left out (`2 coming up`). A notice that nobody has answered is in every day's notice, like an overdue reminder.
- **N18** Each item of such a reminder has `"due_in_days": N`; items due or overdue don't have the field. `overdue_days` is
  0 for it.
- **N19** A prompt at a time never goes out for a reminder before its deadline, nor for one snoozed past the day. One whose
  deadline has come and that was snoozed until today is prompted today, as a snoozed reminder without `notice` is.

## Kinds (PR 2, `reminders` 0.8.0)

- **K1** `reminders/kinds` is an optional text file of the workspace, edited by hand: one `<kind>: <periods>` per line, with
  blank lines and lines starting with `#` ignored. A kind is a slug.
- **K2** `add` and `edit` take `--kind <kind>`, which sets `notice` to the periods of that kind. Together with `--notice`
  it is refused. The kind itself isn't stored, so a later change of the file changes no existing reminder.
- **K3** An unknown kind is refused, and the message lists the kinds there are and names the file. So is any `--kind` while
  the file is a link, not a regular file, unreadable, or has a wrong or repeated line; the message names the line.
- **K4** The file is read from the work tree that `cg remind` writes to. `cg remind lint` checks it; `lint --staged`
  doesn't, because a wrong line can't damage a reminder.
- **K5** The note shows an example (passport `7m,1m`, vehicle inspection `2m,2w`, API key `2w,3d`) and tells an agent to use
  `--kind` for a document, contract or credential, and to propose a line for the file when the kind is missing.

## Not in this item

- Notice in hours, or at a time of day.
- Changing existing reminders. The README shows how to move an early `due` to the real deadline: for a one-off, `edit <id>
  --due <deadline> --notice 7m`. For a series, cancel it and add it again with the deadline and the notice, because its
  rule, its start and its end all hold the early dates.
- Lapsing (#115), seasons (#118), the layout of the agenda (#116).

## Acceptance criteria

1. The whole test suite of 0.6.0 passes unchanged, and output without `notice` is the same byte for byte (C1), except
   for C1's exception: the one line that expects a landed date broken by hand changes, and for every valid reminder the
   message stays the same.
2. The published schema and `cg remind lint` agree on new valid and invalid fixtures for `notice` and `snoozed-until`.
3. With `--due 2031-11-30 --notice 7m,1m`: nothing on 2031-04-29; `due in 214d` on 2031-04-30; after `snooze --next`,
   nothing until 2031-10-30, then `due in 31d`; `due today` on the day and `overdue 1d` after it. `due` never changes
   (N3, N4, N7, N12, N13).
4. Month ends, leap days, a year back and an early year give the days N3 names.
5. `today`, `today --json`, the agenda and the day's notice hold the same reminders on each day of criterion 3 (N12, N17).
6. A yearly series with `2m`: ticked early it moves on by one year and is quiet until two months before, also with
   `repeat-from: completion`; a monthly one with `2m`, ticked on its deadline, shows its next occurrence at once (N9, N10). A snoozed series that
   gets a notice has its own date back, and ticking it gives the occurrence after that one (N5).
7. Every refusal writes nothing and names its reason (N1, N7, N8, K2, K3).
8. A reminder with a time and a notice is prompted on its deadline, on no day before, and on the day a snooze past the
   deadline ends (N19).
9. The notifier delivers a day's notice with a coming reminder to both destinations unchanged, and its sign of life
   counts the same number of reminders.
10. All of it on macOS (bash 3.2, BSD tools) and Linux (bash 5, GNU tools, mawk).
