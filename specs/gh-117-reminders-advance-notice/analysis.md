# Analysis — #117: advance notice before a deadline

Issue: https://github.com/mnemcik/cg-extensions/issues/117 (Feature, Medium, M). Written 2026-12-28 against `main` @
`87467be` (`reminders` 0.6.0, `notifier` 0.1.1).

## Problem

A reminder has one date, and it does two jobs: the day something is due, and the day it starts to show. For a passport
that expires in November and has to be started in April these differ. Today the April date goes into `due`, so the real
deadline survives only as text, "overdue" starts seven months early, there is one nudge instead of several, and every
session works out the lead time again.

## What is there today

- `due` decides everything: `today`, the session agenda and `cg remind notify` take what has `due` on or before the day
  (`due_rows`, `NOTIFY_PROG`), and overdue is counted from it.
- `snooze` moves `due`. On a series it keeps the original date in `recurrence-id`, so the series doesn't shift. On a
  one-off the original date stays only as a History line. **So a snooze today would destroy the very deadline this item wants to keep.**
- The notifier counts `cg remind today --json` for its sign of life and sends what `cg remind notify` gives it. Both
  have to include the same reminders, or a monitor warns about a push that never came.
- An unknown field makes a file invalid: an older version leaves the reminder out and says so.

## The owner's direction: confirmed, with two additions

Storing the real deadline plus one or more advance periods, with defaults per kind that one reminder can override, fits
the data and the commands. `due` becomes the real deadline and keeps its name; every reader of `due` then gets the right
date, and overdue is right without a change. Two things the direction leaves open need a rule:

1. **What ends a notice.** If it only showed on its day, a day without a session would lose it. If it showed until the
   deadline, a passport would sit in every agenda for seven months. So it shows until it is answered: `done` when it is
   finished, or `snooze --next`, which hides it until the next notice.
2. **Snoozing must not move the deadline.** For a reminder with notice, a snooze is stored as a date of its own.

## Decisions

| | Decision | Alternative not taken |
|---|---|---|
| 1 | `due` is the deadline; the new field `notice: 7m,1m` holds the periods | A second date field for the deadline: every reader of `due` would keep the wrong date |
| 2 | Periods in days, weeks, months and years, counted back from `due` | Stored notice dates: wrong after the next occurrence of a series or a changed deadline |
| 3 | A notice shows every day until it is answered | Only on its day (lost on a day without a session), or always (noise for months) |
| 4 | A snooze with notice is stored in `snoozed-until` and leaves `due` alone | Moving `due`, as without notice |
| 3a | An unanswered notice is also in every day's push to the phone, like an overdue reminder | A push only on the notice days: a day the sender is off would lose it, and the number in the sign of life would no longer match what was sent |
| 5 | One reminder, one `done`: it finishes the item, later notices included | A tick per notice, which would mean "seen", not "done" |
| 6 | Kinds live in a file of the workspace, `reminders/kinds`; `--kind` copies the periods into the reminder | Looking the kind up at each read: a renamed or removed kind would silently take the notice away from existing reminders, and every view would need a second file from the landed state |
| 7 | No kinds are shipped, only an example in the note | A built-in list: lead times differ by country and by person |

## Related issues

Searched 2026-12-28: the titles of all open issues and of those closed since 2026-09-29 in cg-extensions, consigliere,
cg-extensions-registry and claude-marketplace, a text search there for "reminder", "notice", "deadline", "expiry" and
"lead time", and the links to and from this issue. No other tracker was searched. No duplicate.

| Issue | In common | What happens to it |
|---|---|---|
| #105 (closed), time of day and end | It decided that lead times are in days and that a prompt goes out only on a day the reminder falls on | Followed: a notice never brings a prompt; the time stays with the deadline |
| #115, a routine's missed day shows as overdue | Also changes when a reminder shows | Stays. Decided here: "does it show" and "is it overdue" are two separate questions, and overdue is counted from `due` alone, so lapsing can change the second without the first |
| #116, the agenda is hard to scan | Same lines; notices are a third group next to overdue and today | Stays. Notices come last and have their own count in the heading, so a later layout can group them |
| #118, a series limited to a season | Also about when a series shows | Stays. A season is part of the rule; notice is counted back from whatever date the rule gives |
| #82 (closed), phone delivery | Notices reach the phone through it | The day's notice now carries them; the interface stays version 1 |
| #122, notifier follow-ups | The sign of life counts `today`, the notice what `notify` sends | Stays. Both get the same new reminders here |
| #113, removing a project or a mistake | Same script | Stays. The new `edit --notice ""` clears a field, the way it could clear a project |
| #120, tool failures that read as success | Same script | Stays. New code here fails the command |
| #104, planning a week and a day | Would read deadlines as data | Stays. `list --json` gives it the deadline and the day it shows |
| #96, #85, #89, #90 | Same script, other behaviour | Stay, nothing decided for them |
| https://github.com/mnemcik/consigliere/issues/138 (closed) | Origin of the extension | Nothing |

## Size and split

M, in two pull requests: the notice itself, in the store, the views and the notification; then the kinds.
