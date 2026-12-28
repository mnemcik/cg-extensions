# Analysis — #105: reminders with a time of day, and series that end

Issue: https://github.com/mnemcik/cg-extensions/issues/105 (Feature, High, M). Written 2026-12-28 against `main` @ `076eb6e`
(`reminders` 0.3.1, `notifier` 0.1.0).

## Problem

A reminder has a day and nothing finer. A reading that counts only before dinner, or "lights out by 23:15", can't be
written down as one, and nothing prompts it when its time comes. So such follow-ups live in a second system that has
times. Separately, a recurring reminder can't end: "daily for 7 days" has to be cancelled by hand.

## What is there today

- `due` is a date; every comparison, sort and overdue count works on whole days (`bin/cg-remind`: `LIST_PROG`,
  `due_rows`, `NOTIFY_PROG`).
- `rrule` is a checked subset of iCalendar `RRULE`. `UNTIL` and `COUNT` are refused, and a recurring reminder can never
  become `completed`.
- `cg remind notify` sends the day's list once a day and records `notified-<date>`. The notifier's scheduler calls it
  every hour from 07:00 to 21:00; every run after the first finds the day already sent. **So a time alone would reach
  nobody at that time:** the runs are there, but the sender has nothing to say.
- `cg notify send` accepts any `cg-notify` version 1 payload and shows its `title` and `text`. A second kind of message
  needs no change in the notifier's code, nor in its Home Assistant example.
- An unknown field, or an `rrule` outside the subset, makes a file invalid: views skip it and say so.

## Related issues

Searched 2026-12-28: the titles of all open issues and of those closed since 2026-09-29 in cg-extensions, consigliere,
cg-extensions-registry and claude-marketplace, a text search there for "reminder", "time of day", "rrule", "notifier"
and "UNTIL", and the links to and from this issue. No other tracker was searched. No duplicate.

| Issue | In common | What happens to it |
|---|---|---|
| #115, a routine's missed day shows as overdue | It asks for an end date for a series; most clock-bound reminders are routines | The end date is solved here. Lapsing stays there; it is decided here that a passed time doesn't make a reminder overdue on its own day, so #115 can define lapsing by the day |
| #117, advance notice before a deadline | Also adds a date rule to a reminder and more than one notice for it | Stays. Its advance periods are in days, and don't depend on a time. A timed prompt goes out only on a day the reminder falls on |
| #118, a series limited to a season | Also extends the recurrence rule | Stays. `UNTIL` ends a series for good; a season comes back. The rule's order leaves room for another part |
| #116, the agenda is hard to scan | Same lines | Stays. The time goes in front of the summary; lines without a time don't change |
| #82 (closed), phone delivery | Its spec says clock-bound reminders need more than one delivery a day, "a change of the interface first" | That change is made here, as an addition to version 1 |
| #96, two overlapping `notify` runs can both send | More frequent runs, more chances to overlap | Stays. The shipped schedulers never overlap runs |
| #122, notifier follow-ups | Same extension | Stays, not touched |
| #120, tool failures that read as success | Same script | Stays. New code here fails closed |
| #104, planning a week and a day | Would read times as data | Stays. `list --json` gives it the time |
| #113, #85, #89, #90 | Same script, other behaviour | Stay, nothing decided for them |
| https://github.com/mnemcik/consigliere/issues/138 (closed) | Origin. There the owner said that "in general a scope of one day should suffice" | This item adds the exception; a reminder without a time works as before |

## Decisions

1. **A time is a field of its own,** `due-time: 19:00`, next to `due`. Making `due` a date with a time would change what
   every reader of `due` gets, and would need a time in `dtstart` and in each occurrence. A series has one time.
2. **Two prompts a day are two reminders.** One reminder with a list of times would need a separate "done" for each time.
3. **Times are local** to the machine that reads them, with no time zone ("floating" in iCalendar). "19:00 before dinner"
   moves with the owner. A server that sends must have the owner's time zone; the hours of its timer already depend on it.
4. **Overdue stays a matter of days.** At 20:00 a reminder for 19:00 is still "due today". Only delivery
   looks at the clock, and `done` on a series whose current occurrence is from an earlier day.
5. **The end of a series is stored as `UNTIL`, a date, inside `rrule`.** A count is turned into that date when it is
   entered. A stored `COUNT` would be ambiguous here, because missed occurrences are skipped, not made up.
6. **Delivery at the time is part of this item.** Without it the evening reading still isn't prompted, which is the first
   complaint of the issue.

## Size and split

M, in three small pull requests: the end of a series; the time in the store and the views; delivery at the time.
