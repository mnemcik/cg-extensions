# Changelog

## 0.8.0

- **Added:** the workspace's own kinds of deadline: an optional file `reminders/kinds`, edited by hand, with one `<kind>: <periods>` per line (`passport: 7m,1m`), and `--kind <kind>` in `cg remind add` and `edit`, which sets the notice to the periods of that kind. They are copied, so a later change of the file changes no existing reminder. `cg remind lint` checks the file; the pre-commit check doesn't.

## 0.7.0

- **Added:** a notice before a deadline: `--notice 7m,1m` in `cg remind add` and `edit` (`edit --notice ""` removes it), stored as `notice`. `due` stays the real deadline; the reminder shows from the longest period before it, as `due in Nd`, every day until it is done or snoozed, in `today`, the session agenda (counted apart, `2 coming up`) and the day's notification. `list` shows `[shows from <date>]` while it is quiet, and `--json` gives `notice`, `snoozed-until` and `shows_from`.
- **Added:** `cg remind snooze <id> --next` hides such a reminder until its next notice, or its due date. Any snooze of a reminder with a notice is stored as `snoozed-until` and leaves `due` alone; without a notice, snooze moves `due` as before.
- **Changed:** the notify payload, still version 1: in a workspace that uses `--notice`, the day's notice also has reminders whose `due` is after `date`, with `due_in_days`. A notifier written elsewhere that calls every item with `overdue_days` 0 "due today" has to look at it.
- **Changed:** when a reminder was changed in the landed state, the refusal of `done`, `snooze`, `edit` and `cancel` leaves out a date that isn't exactly one real date there, and the snooze date together with the due date.
- **Compatibility:** existing reminders are unaffected. A version before 0.7.0 treats a reminder with a notice as invalid: it leaves it out, says so (the session agenda only when something else is due), and refuses to commit it.

## 0.6.0

- **Added:** prompts at a time. Once today's notice was sent, `cg remind notify` sends the reminders whose time has come since, once per reminder and time and in one payload per run. An overdue series is prompted on each day its rule falls on; an overdue one-off, and a series with `repeat-from: completion` that is overdue, only come in the day's notice. What was prompted is recorded in `<git common dir>/cg-reminders/prompted-<date>`.
- **Changed:** the notify payload, still version 1, has `kind` (`day` or `prompt`) and a `time` for each item, and the day's `text` shows the time in front of the summary and sorts by it. A notifier written elsewhere that expects one payload a day has to look at `kind`. Only a workspace with a `due-time` gets prompts.
- **Changed:** a later run on the same day now reads the landed state, so it can report invalid files or a missing landed branch again.
- **Fixed:** when `awk` fails while a reminder is looked up, the command says so; before, it stopped without a message or said that no reminder matched. Error messages no longer need `awk`.
- **Changed:** a wrong `CG_REMIND_NOW` stops only `done` and `notify`, which use it.

## 0.5.0

- **Added:** a time of day for a reminder: `--time HH:MM` in `cg remind add` and `edit` (`edit --time ""` removes it), stored as `due-time: "HH:MM"`. `list`, `today` and the session agenda show it in front of the summary; within a day, reminders without a time come first, then by time. `list --json` and `today --json` give `due-time`, and the prompt of `cg remind start` a `time:` line. Whether a reminder is overdue still depends on its day alone, and `cg remind notify` doesn't use the time yet.
- **Added:** `cg remind done` on a missed occurrence of a series with a time leaves today's occurrence open while its time hasn't come (not with `repeat-from: completion`). Series without a time work as before. `CG_REMIND_NOW=HH:MM` sets the time it takes as now.
- **Fixed:** when `awk` fails while a rule or a date is computed, or while the file is read or its History line added, `add`, `edit`, `snooze`, `done` and `cancel` stop with that reason and write nothing. Such a failure could store a recurring reminder as a one-off, or drop the reminder's text and `x-` fields.
- **Compatibility:** existing reminders are unaffected. A version before 0.5.0 treats a reminder with a time as invalid: it leaves it out, says so, and refuses to commit it.

## 0.4.0

- **Added:** a recurring reminder can end: `--until <date>` (the last day it may fall on) or `--count N` (N occurrences from the due date on) in `cg remind add` and `edit`, and `UNTIL=YYYYMMDD` or `COUNT=N` in `--rrule`. The end is stored as `UNTIL` in `rrule`; a count is turned into that date. `edit --until ""` removes it.
- **Changed:** `cg remind done` on the last occurrence of such a series completes the reminder. An ended series can't be reopened. `cg remind show` lists occurrences only up to the end.
- **Compatibility:** existing reminders are unaffected. A version before 0.4.0 treats a reminder with an end as invalid: it leaves it out, says so, and refuses to commit it.

## 0.3.1

- **Fixed:** a failed read or sort in `cg remind list` (and `today --json`, which runs it) fails the command instead of printing `No reminders.`, an empty line or nothing with exit status 0; and a failure while the paths the session changed are collected fails every command that reads the view instead of silently leaving those changes out.

## 0.3.0

- **Added:** the notify interface: `cg remind notify [--date <date>] [--force] [--counts]` hands the due set of a day, read from the landed state only, to the installed notifier extension (the one declaring `cg notify send`) as a versioned JSON payload (`cg-notify` version 1) on stdin, waiting at most 60 seconds. Exit 0 from the notifier counts as delivered and is recorded once per day and machine under the git directory; any other result records nothing, so the next run sends again. With no notifier installed it prints `no notifier installed` and exits 0; a notifier that is declared but can't run is an error. A notifier that runs past the limit or is stopped before it finishes is stopped with its process group (`SIGTERM`, then `SIGKILL`) and not counted as delivered; an interrupt during the send does the same and exits 130, 129 or 143. The record lives in `<git common dir>/cg-reminders`, which is kept at mode 700 and refused when it isn't the user's own or stays writable by group or others. The contract is published in the README ("Notify interface").

## 0.2.0

- **Added:** the session agenda: a `SessionStart` hook (`matcher: startup`) that shows what is due today and overdue, up to 10 lines, at the start of every new Claude Code session, and gives the same list to the agent as data; nothing when nothing is due; `CG_REMIND_SESSION=off` turns it off.
- **Added:** `cg remind today [--json]`: the due set of today, overdue first.
- **Added:** `cg remind start <id> [--print] [-- <agent args>…]`: from a terminal, opens a new agent session for one reminder through `cg start` in the main worktree; without a terminal it prints the command to run instead. It refuses a reminder that hasn't reached the main worktree's view.
- **Changed:** text values also refuse the line and paragraph separators U+2028 and U+2029 (schema and `cg remind`), and terminal output shows them as `?`.
- **Fixed:** a list line over 8192 bytes (a very long slug) no longer makes mawk drop every reminder from `list`, and a failed read in `today` fails the command instead of reading as nothing due.

## 0.1.0

- **Added:** the reminder store: one file per reminder, `reminders/<id>.md`, with YAML frontmatter named after iCalendar `VTODO`, and the published schema `schema/reminder.schema.json` (schema `1`).
- **Added:** `cg remind add | done | snooze | cancel | edit`: every write is validated and refused, writing nothing, when the result would be invalid; files are replaced atomically and get a `## History` line. A write is refused when another session changed the same reminder and landed since this worktree started, or when the file changed while the command ran.
- **Added:** recurring reminders (`--every` or `--rrule`, a subset of iCalendar `RRULE`), counted from the schedule or from the completion date; snoozing a recurring reminder moves only the current occurrence.
- **Added:** `cg remind list | show`: views of the landed state with the session's own changes on top, with filters (`--project`, `--area`, `--status`, `--overdue`, `--due-before`, `--due-after`, `--recurring`, `--one-off`), grouping (`--by project|area|week`) and `--json`.
- **Added:** `cg remind lint` (every reminder file, plus warnings for dated prose in open `todo.md` lines) and `cg remind lint --staged`, run by a `pre-commit` git hook.
- **Added:** CLAUDE.md rule and workflow note.
