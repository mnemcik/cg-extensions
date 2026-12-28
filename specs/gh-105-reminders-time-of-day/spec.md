# Spec — #105: reminders with a time of day, and series that end

Size **M** (plan: [plan.md](plan.md)). Reasons and related issues: [analysis.md](analysis.md). Written against `main` @
`076eb6e` (`reminders` 0.3.1).

A reminder can carry a time (`--time 19:00`), which shows wherever the reminder shows and brings a push of its own when
that time comes. A recurring reminder can have an end (`--until 2026-12-13`, `--count 7`).

## Compatibility

- **C1** `schema` stays `1`. Every file that is valid today stays valid, means the same, and is never rewritten for this.
  In a workspace that uses neither feature, output for the user doesn't change, with one exception: a `cg remind notify` after the day's notice now reads the
  landed state to look for prompts, so it can report invalid files or a missing landed branch again. The notify payload
  gains fields (D6).
- **C2** A version before this one refuses a file that uses either feature, as it does any invalid file: reading commands
  leave it out and count it in "N invalid reminder(s) skipped", and its lint refuses a commit that stages it. It never
  shows such a reminder with the time or the end missing. The README says so. The workspace's `.cg.json` records the
  version of its extensions, so a machine reads the new files once it has restored the recorded version.
- **C3** The notify interface stays version 1, and its text gets wider: besides the day's notice there can be prompts, which
  carry only some of the reminders due, several times a day (D6 marks them). Only a workspace with timed reminders sends
  any. The notifier here shows them as they are; one written elsewhere that expects a single payload a day would have to
  look at `kind`. The README's paragraphs on the payload, its `title` and `items`, and "Once a day" are rewritten to say so.

## Series that end (PR 1, `reminders` 0.4.0)

- **U1** The rule subset gets one optional last part, `UNTIL=YYYYMMDD`, after `FREQ`, `INTERVAL` and the `BY` part. It is
  the last day the series may fall on. The schema and `cg remind` accept the same values in a file: a year from 0001,
  month 01-12, day 01-31. A day the month doesn't have is refused when typed; in a file it reads as the end of that month.
- **U2** `add` and `edit` take `--until <date>` (any date form `--due` takes) or `--count N` (1-999), not both. In `add`
  they need a rule. `--rrule` accepts `UNTIL=YYYYMMDD` or `COUNT=N` in any place, not both; with one of them, `--until`
  and `--count` are refused. An `UNTIL` with a time is refused.
- **U3** `COUNT` is never stored. It is turned into the `UNTIL` of the Nth occurrence. The first is the due date the command
  sets, else the current one (for a snoozed one its original date), and the rule gives the rest. When the rule has fewer
  than N, it is refused. With `repeat-from: completion` a count is refused, since the dates aren't known ahead; `--until`
  works.
- **U4** `edit --until` or `--count` without a new rule changes only the end of the rule there is, and is refused on a reminder
  without one; `--until ""` removes the end. `edit` with a new rule (`--every`, `--rrule`) replaces the whole rule, its
  end included, as it replaces the rest.
- **U5** An end before the first occurrence, as U3 names it, is refused by `add` and `edit` when the command sets the rule,
  its end or the due date.
- **U6** `done` when no later occurrence is left up to the end completes the reminder: `status: completed`, `completed`
  and `last-done` the done date; `rrule` and `dtstart` stay, and `due` is the occurrence's own date (a snoozed one gets its
  original date back, and `recurrence-id` goes, as on every `done`). It prints `done <id>; the series has ended`, and
  History says the same. This also holds for `repeat-from: completion` when the next date would be after the end.
- **U7** So `status: completed` is allowed with an `rrule` that has `UNTIL`, and stays refused with one that hasn't. An ended
  series isn't reopened: on a completed one `edit` refuses a new due date, rule, end, `--dtstart`, `--repeat-from` and
  `--no-rrule`, and says to add a new reminder.
- **U8** The last occurrence, when missed, stays open and overdue until it is done or cancelled, like any other.
  Snoozing may move it past the end.
- **U9** `show` lists only occurrences up to the end, and says `none, the series ends on <date>` when there are none.
  Lists keep `[repeats]`.

## Time of day (PR 2, `reminders` 0.5.0)

- **T1** A new optional field, `due-time: "HH:MM"` (00:00-23:59, two digits each), only allowed with `due`. It is always
  written in double quotes, and a bare one is refused, as the file format refuses any bare value with a colon: some YAML
  readers take `19:00` for a number. It is the local time of the machine that reads it. A recurring reminder has the same
  time on every occurrence.
- **T2** `add` and `edit` take `--time HH:MM`; `7:30` is stored as `07:30`. `edit --time ""` removes the time. `done`,
  `snooze` and `cancel` keep it.
- **T3** `list`, `today` and the session agenda show the time in front of the summary (`due today    19:00 Evening
  reading`). Lines of reminders without a time are the same byte for byte.
- **T4** Within a day, reminders without a time come first, then by time, then by id; also in `--json` and with `--by`.
- **T5** Views don't look at the clock. Whether a reminder is due or overdue depends on its day alone, as today.
- **T6** `list --json` and `today --json` give `due-time` when it is set. The prompt of `cg remind start` gets a line
  `time: 19:00`.
- **T7** History names the time where it names a due date that `add` or `edit` set, and `edit` names a changed time.
- **T8** `done` without `--date` on a timed series counted from the schedule, when the occurrence's own date
  (`recurrence-id`, else `due`) is before today, doesn't skip today's occurrence while its time hasn't come. Last night's
  reading ticked at 08:00 makes tonight's the next one, and doesn't end a series whose last reading is tonight. Ticking
  today's own occurrence before its time moves on to the next, as now, and so does `--date`. `repeat-from: completion` keeps its rule, the done date plus the interval. `CG_REMIND_NOW=HH:MM`
  replaces the clock, as `CG_REMIND_TODAY` does the day; anything else in it is an error. A series without a time
  keeps today's rule (what was missed up to the done date is skipped); the README names `--date` for ticking an earlier day.
- **T9** Until PR 3, `cg remind notify` sends timed reminders as it does others, without their time.

## Delivery at the time (PR 3, `reminders` 0.6.0, `notifier` 0.1.1)

- **D1** `cg remind notify` keeps sending the day's notice first, once a day. It contains every reminder due, timed ones
  included, with the time in front of the summary in `text`, and sorts as in T4.
- **D2** When the notice of today was already sent, a run sends a **prompt**: one payload with the open reminders that have
  their time today, whose time has come, and that weren't prompted for that time today. A reminder has its time today when
  - it is due today, or
  - it is an overdue series counted from the schedule, and its rule has an occurrence today, up to its end. So a day that
    nobody ticked doesn't silence the days after it.

  A one-off that is overdue, and a series with `repeat-from: completion` that is overdue, get no prompt; they are in the
  day's notice. When there is nothing to prompt, it prints `already sent for <date>` as now. A run makes at most one
  delivery. A reminder that lands after its time on its day is prompted by the next run.
- **D3** When the day's notice is sent for today, the reminders D2 would prompt at that moment count as prompted by it. So a
  run that sends the notice at 08:00 doesn't push the reminder for 07:30 a second time. A notice for another day
  (`--date tomorrow` in the evening) covers none: that day's prompts still come.
- **D4** What was prompted is recorded in `<git common dir>/cg-reminders/prompted-<date>`, one line per reminder and time,
  added to and never replaced (`--force` too). A reminder moved to a later time the same day is prompted again.
  - Before anything is sent, the file must be a regular file of the user's own that can be read and written, or not be
    there and be created; a link or anything else is an error, and nothing is sent.
  - It is written after a successful delivery, before `notified-<date>` for a day's notice. A failed delivery records
    nothing, exits 1 as now, and the next run sends again.
  - If writing it fails after the delivery, the run says so and exits 1. After a day's notice, `notified-<date>` is still
    written, so the notice itself doesn't repeat.
  - Files of days more than 31 days back are removed with the `notified-` ones.
- **D5** A prompt is only ever sent for today. `--date` with another day sends that day's notice alone, and `--force`
  sends the day's notice again, as now. A time missed on its day (the machine was off) isn't sent later.
- **D6** The payload gets `"kind": "day"` or `"prompt"`, and each item `"time": "19:00"` or `null`. A prompt's `title` is
  `1 reminder at 19:00`, or `2 reminders, 19:00 to 19:30` when their times differ; its `text` has one line per item, the
  time, the summary and the project or areas. With `--counts`, no time is given away: `title` is `N reminder(s) now`,
  `text` is `N due`, and there are no items. An item's `due` and `overdue_days` are the reminder's own, as in the day's
  notice. The run prints `sent a prompt for <date> to <notifier> (<title>)`.
- **D7** Like the day's notice, a prompt is built from the landed state only: a reminder ticked off and landed before its
  time isn't sent.
- **D8** The clock is read once per run, together with the day (T8). A run that `cg notify run` started just before midnight
  and that asks after it sends no prompt.
- **D9** No change to the notifier's code or its default schedule. A prompt comes with the first run after its time, so
  with the hourly examples up to an hour late, and never for a time after the last run. Its README says this, and that
  prompts need `reminders` 0.6.0, and shows the change for a run every 5 minutes from 07:00 to 23:55: for systemd
  `OnCalendar=*-*-* 07..23:00/5`; for launchd, which has no ranges, twelve entries with only a minute, and a command that
  does nothing before 07:00. It says what to change in the monitoring, and why a schedule shouldn't start at midnight:
  the first run of the day sends the day's notice.

## Not in this item

- Several times in one reminder, time zones, snoozing by hours, and an end time or a duration.
- A mark in the views for a time that has passed; lapsing (#115), seasons (#118), advance notice (#117).
- A scheduler of its own: `reminders` still starts nothing.

## Acceptance criteria

1. Every fixture and test of 0.3.1 passes, except where a test names the refused rule parts in a message, or compares a
   whole notify payload (C1). A `COUNT` in a file stays invalid.
2. The published schema and `cg remind lint` agree on new valid and invalid fixtures for `UNTIL` and `due-time` (U1, U7,
   T1).
3. "Daily for 7 days" from a given day gives the same rule by `--count 7` and by `--until`; ticking each day completes
   it on the seventh; ticking late skips and still ends (U2, U3, U6).
4. Weekly, monthly and yearly rules with an end stop at it, including an end between two occurrences and one that falls
   on an occurrence; `repeat-from: completion` ends too (U3, U6, U9).
5. Every refusal in U2-U5 and U7 writes nothing and names the reason; `edit` keeps, changes and removes an end (U4).
6. A morning and an evening reminder on one day are two lines in time order in `list`, `today`, the agenda and `--json`
   (T3, T4, T6); without times the output is identical to 0.3.1 (C1, T3). `done` in the morning on yesterday's evening
   reminder leaves today's, also on the last day of a series, and when yesterday's was snoozed to today (T8).
7. Against a fake notifier: the day's notice, then one prompt per time as the clock moves; nothing twice; nothing for a
   time covered by the notice; again after a failed delivery; none for an overdue one-off, or for one done or snoozed and
   landed. A daily one last ticked days ago is still prompted today, and not after its end. A notice sent the evening
   before for tomorrow leaves tomorrow's prompts. A record that is a link or can't be written stops the run before it
   sends (D1-D8).
8. `notifier` 0.1.0's `cg notify send` delivers a prompt payload to both destinations (C3, D9).
9. All of it on macOS (bash 3.2, BSD tools) and Linux (bash 5, GNU tools, mawk).
