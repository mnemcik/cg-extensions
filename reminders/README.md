# reminders

A Consigliere extension for dated reminders, one-off and recurring. Each reminder is one structured file in the workspace, every write is checked against a published schema, and `cg remind` lists, filters, sorts and groups them.

## Problem

A workspace has no notion of a due date. Date-bound follow-ups end up as prose in a project's `todo.md` ("delete the copy on or after 2026-12-10"), where nothing can list what is due this week or overdue without guessing, and a recurring duty has nowhere to live at all. Follow-ups get forgotten.

## Mechanism

Each reminder is one markdown file, `reminders/<id>.md` at the root of the workspace's work tree ([where](#where-reminders-go)), with its fields in YAML frontmatter named after iCalendar `VTODO` (`summary`, `due`, `status`, `rrule`, `dtstart`, …; the full list is in the [schema](schema/reminder.schema.json) and the [workflow note](notes/reminders-workflow.md)). The id is `<created date>-<slug of the summary>-<6 random hex digits>`, for example `2026-12-02-renew-the-domain-3fa91c`; any unique prefix works on the command line.

- **Schema-enforced.** Every write goes through `cg remind`, which validates the result and writes nothing when it is invalid, naming the field and the rule. A `pre-commit` hook runs `cg remind lint --staged`, so a hand edit with a broken field doesn't reach a commit where cg's git hooks run; reading commands skip any invalid file that gets in anyway, and say so.
- **One file per reminder, in git.** A new reminder is a new file with a random part in its name, and a change edits only that reminder's file, so parallel sessions in separate worktrees land without conflicts (the test suite checks this). Reminders travel with the workspace and show in its history.
- **Views are computed, not stored.** `cg remind list` reads the **landed state** (the landing branch from `.cg.json` `worktree`, read through git with one batch read, never checked out) with **this session's own changes on top**, so a reminder ticked in this session, or in another session that has landed, no longer shows as due. It never fetches.
- **An agenda when a session starts.** A `SessionStart` hook shows what is due today and overdue (up to 10 lines) at the start of every new Claude Code session, and gives the same list to the agent as data it acts on only when asked. Nothing due, nothing shown. `CG_REMIND_SESSION=off` turns it off, for example for headless runs.
- **A session per reminder.** `cg remind start <id>`, run in a terminal, opens a new agent session for one reminder through `cg start` (and the installed launcher, if any), in the workspace's main worktree, with a prompt built from the reminder.
- **Notifications outside a session, through another extension.** `cg/reminders` has no phone, email or push delivery of its own. `cg remind notify` hands the day's due list to a **notifier extension** when one is installed (any extension declaring `cg notify send`) and does nothing when none is; the notifier brings its own trigger and delivery. The contract is the [Notify interface](#notify-interface) below.
- **Recurring reminders** carry an `rrule` (a subset of iCalendar `RRULE`: daily, weekly on given days, monthly on given days or ordinal weekdays, yearly, with an interval and an optional last day). Done moves the due date to the next occurrence, counted from the schedule or from the day it was done; on the last occurrence of a series that ends, it completes the reminder. Done skips what was missed up to the day it is done; to tick an earlier day's occurrence and keep today's, give that day (`cg remind done <id> --date <date>`).
- **A time of day** (`--time 19:00`) is optional. It is local to the machine that reads it, sorts the reminders of a day and is shown in front of the summary. A reminder is overdue from the next day on, not from its time. In a series with a time, ticking last night's occurrence in the morning leaves tonight's open (not when it is counted from the day it was done).
- **A notice before a deadline** (`--notice 7m,1m`) is optional. `due` stays the real deadline, and the reminder starts to show the longest of these periods before it, as `due in 214d`: in `today`, the session agenda and the day's notification. It shows **every day until it is answered**: `cg remind done <id>` when it is finished, or `cg remind snooze <id> --next`, which hides it until its next notice, or its due date when none is left. A snooze never moves the deadline of such a reminder, and it is overdue only after it. In a series, each occurrence gets the same notice.
- **Platform-neutral:** one bash script with POSIX tools and integer date arithmetic; no scheduler, no network, no OS-specific paths.

The extension contributes:

| Contribution | What | When it runs |
|---|---|---|
| `commands` | `cg remind`, `cg remind add`, `done`, `snooze`, `cancel`, `edit`, `list`, `show`, `today`, `start`, `notify`, `lint`, `session-start` (`bin/cg-remind`, a bash script) | When typed (`session-start` by the hook below; `notify` typically by a notifier's trigger) |
| `hooks` | `SessionStart` with `matcher: startup` (a new session, not a resumed, cleared or compacted one): `hooks/reminders-session.sh` runs `cg remind session-start` and shows the agenda; it exits 0 whatever happens and does nothing when `cg` is missing or `CG_REMIND_SESSION=off` | At the start of every new Claude Code session in the workspace |
| `git-hooks` | `pre-commit`: `git-hooks/lint.sh` runs `cg remind lint --staged` and refuses a commit that stages an invalid reminder; when `cg` is missing or `cg remind` can't run, the commit goes ahead with a warning | Every commit in the workspace (and its worktrees), once cg has approved the script |
| `claude-md-sections` | A short rule: a date-bound follow-up is a reminder, never a dated line in `todo.md`; writes go through `cg remind`; lint before landing | Loaded with `CLAUDE.md` |
| `notes` | `notes/reminders-workflow.md`: fields, commands, recurrence and snooze rules, how views are read, the session agenda and `cg remind start`, notifications through a notifier, moving dated todo lines | When an agent loads it |

## Usage

```sh
cg remind add "Renew the domain" --due 2027-01-15 --project website
cg remind add "Check the backups" --due +1w --area website --every month --day -1
cg remind add "Read the meter" --due 2026-12-07 --area home --every day --count 7   # or --until 2026-12-13
cg remind add "Evening reading" --due today --time 19:00 --project health --every day
cg remind add "Renew the passport" --due 2031-11-30 --project documents --notice 7m,1m
cg remind add "Renew the passport" --due 2031-11-30 --project documents --kind passport   # periods from reminders/kinds
cg remind list                     # open reminders, sorted by due date
cg remind list --overdue --by project
cg remind list --area car --due-before +2w --json
cg remind show <id>
cg remind today                    # overdue, due today, and what has a notice, in this order
cg remind start <id>               # a new agent session for one (in a terminal)
cg remind start <id> --print       # only the prompt it would use
cg remind notify                   # the day's due list, then prompts at their time, to the installed notifier, if any
cg remind done <id>
cg remind snooze <id> --days 3
cg remind snooze <id> --next       # with a notice: until the next one
cg remind cancel <id> --reason "no longer needed"
cg remind edit <id> --due 2027-02-01
cg remind lint
cg remind help
```

`cg remind` writes the files but does not commit them; commit them with the session's work. `CG_REMIND_TODAY=YYYY-MM-DD` sets the day it takes as today, and `CG_REMIND_NOW=HH:MM` the time it takes as now.

### A notice before a deadline

`--notice` takes one or more periods, each a number from 1 to 999 and `d`, `w`, `m` or `y`, separated by commas. Months and years keep the day of the month, or take the month's last day when it has no such day: one month before 31 March is 28 February.

```sh
cg remind add "Renew the passport" --due 2031-11-30 --project documents --notice 7m,1m
# 2031-04-30: due in 214d, and every day from then on
cg remind snooze <id> --next       # quiet until 2031-10-30
cg remind snooze <id> --days 5     # or for some days; the due date stays 2031-11-30
cg remind done <id>                # finished, whenever that is; no later notice comes
```

`cg remind list` shows every open reminder at its deadline, with `[shows from <date>]` while it is quiet; `--json` gives that day as `shows_from`. `cg remind edit <id> --notice <periods>` sets or changes the notice, and `--notice ""` removes it; a new notice or due date ends a snooze. A notice longer than the time between two occurrences of a series means that the next one can show as soon as this one is done.

**Kinds.** A workspace can keep its usual periods in `reminders/kinds`, a text file you edit by hand and commit like any other: one `<kind>: <periods>` per line, with a space after the colon. A kind starts with `a-z` or `0-9`, and can then also have `-`; blank lines and lines starting with `#` are ignored.

```text
# how long before the deadline to start
passport: 7m,1m
vehicle-inspection: 2m,2w
api-key: 2w,3d
```

`--kind passport` in `add` or `edit` then does what `--notice 7m,1m` does. The periods are copied and the kind isn't stored, so a later change of the file changes no existing reminder. An unknown kind is refused with the list of kinds there are, and so is every `--kind` while the file has a wrong or repeated line, or is a link; the message names the line. `cg remind` reads the file in the work tree it writes to, so a kind added in another session is there once that has landed and this work tree has it. `cg remind lint` checks the file; the `pre-commit` hook doesn't, because a wrong line can't damage a reminder.

**A reminder whose `due` was set early by hand** gets its real deadline back with one command: `cg remind edit <id> --due <deadline> --notice 7m`. For a recurring one, cancel it and add it again with the deadline and the notice, because its rule, its start and its end all hold the early dates.

### The session agenda

At the start of every new Claude Code session (not a resumed, cleared or compacted one), the hook prints the due set of today as cg's hooks do: a `systemMessage` the user sees, with a heading such as `Reminders for 2026-12-07: 3 due (1 overdue), 2 coming up`, up to 10 lines (`+N more: cg remind today` beyond that) and the hint `cg remind start <id> opens a session for one`; and the same list as `additionalContext` for the agent, marked as data from the workspace's files that it acts on only when the user asks. Coming up are those whose [notice](#a-notice-before-a-deadline) has begun and whose deadline is still ahead; they come last. There is no once-a-day marker: every new session with something due shows the list. It reads the same view as `cg remind list`, so a reminder landed on another machine shows once the landing branch has been fetched.

Headless runs (`claude -p`, orchestrated sessions) get the list in their context too, unless their environment sets `CG_REMIND_SESSION=off`; the hook can't tell them from an interactive session.

### Starting a session for a reminder

`cg remind start <id> [-- <agent args>…]` builds a prompt from the reminder (its id, due date and time, summary, project and areas, source and file, set off as data) asking the new session to work on it under the workspace's usual rules and to run `cg remind done <id>` when it is finished. With stdin and stdout on a terminal it changes to the main worktree (so a new session never inherits another session's worktree) and runs `cg start <agent args>… <prompt>`. Run without a terminal (from inside an agent session, for example) it starts nothing and prints `run in a terminal: cg remind start <id>` (with any agent arguments), so the agent can show the user the command. `--print` prints only the prompt. It refuses a reminder the main worktree's view doesn't have yet (one added in a session worktree and not landed, which the new session couldn't read), and a bare repository, which has no main worktree.

### Notifications

`cg remind notify [--date <date>] [--force] [--counts]` sends the due set of a day (default today; due that day, overdue, or with a [notice](#a-notice-before-a-deadline) that has begun), read from the **landed state only**, to the installed notifier extension, once a day per machine. Once today's was sent, a later run sends a **prompt** for the reminders with a time of day that has come since, each once. `--force` sends the day's list again; `--counts` sends counts without titles, ids or projects. A notice before a deadline that nobody has answered is in every day's list, as an overdue reminder is; `cg remind snooze <id> --next` quiets it until the next one, once that change has landed. With no notifier installed it prints `no notifier installed` and exits 0. It is meant to be run by the notifier's own trigger, often enough for the times you use; the [Notify interface](#notify-interface) section is the contract.

### Where reminders go

`cg remind` uses the `reminders/` folder at the top level of the git work tree of the first of these that applies, the order of cg's [Writers: where to write](https://github.com/mnemcik/consigliere/blob/main/docs/extensions.md#writers-where-to-write):

1. The session's worktree (`CG_SESSION_WORKTREE`), which cg sets when it serves `cg remind` from the session's workspace for a directory outside it.
2. The workspace that served the command (`CG_EXTENSION_WORKSPACE`), when the current directory is inside it.
3. Outside that workspace with no session worktree: reading commands read the workspace, and writes are refused, naming `cg worktree create <slug>` and `cg session set-context --worktree <path>`.
4. Otherwise (`bin/cg-remind` run directly): the current git work tree.

`cg remind lint --staged` always checks the index of the repository it runs in (the one being committed). A `reminders/` that is a symbolic link is refused, and a reminder file that is a symbolic link or special file is never read.

### The schema

[`schema/reminder.schema.json`](schema/reminder.schema.json) (JSON Schema 2020-12) is the published description of a reminder's frontmatter; `cg remind` implements the same rules itself, and the test suite checks that both accept and reject the same fixtures. The schema applies to the frontmatter read with **every scalar as its source text**: a bare token as written, a double-quoted string with its quotes removed and `\"` and `\\` decoded, and `areas` as an array of strings. A tool reading the files with a YAML library must load scalars as their source text (for example PyYAML's `BaseLoader`), not resolve types and convert back, which loses the original text (`007`, `1.10`, `on`).

The files use a flat subset of YAML: one `key: value` line per field; `summary`, `source` and `due-time` always double-quoted; `areas` a flow list (`[garden, car]`); no comments, block lists, multi-line values, single quotes or anchors. Every file in the subset is valid YAML; anything outside it is a lint error.

## Notify interface

The contract between `cg/reminders` (the sender) and a **notifier**: an extension that delivers the day's reminders, and prompts at their time, somewhere outside an agent session, such as a phone. `cg/reminders` owns this contract; notifiers implement it. This section is the reference.

**What a notifier is.** An installed extension (manifest v2) that declares the command `notify send`:

```json
{ "manifest": 2, "name": "my-notifier", "version": "0.1.0", "description": "…",
  "contributes": { "commands": [ { "command": "notify send", "binary": "my-notify" } ] } }
```

`cg remind notify` looks for it in `cg extension list --json`: the extension with a command entry `notify send`. cg's ownership check refuses a second extension declaring the same command, so a workspace has at most one notifier. When none is installed, `cg remind notify` prints `no notifier installed` and exits 0. When the notifier is declared but can't run (its command entry has `unverified` or `shadowedByBuiltin` set, or its extension entry `requirementUnmet`), when any extension's entry has `ledgerError` (cg then dispatches no extension command), or when `cg extension list --json` fails, it exits 1 naming the reason, so the notifier's trigger sees it.

**The call.** When something is due, `cg remind notify` runs `cg notify send` from the workspace root (the top level of the work tree `cg remind` reads, chosen as in [Where reminders go](#where-reminders-go)), with one JSON object and a newline on stdin. The notifier's stdout and stderr are passed on to `cg remind notify`'s stdout and stderr after it finishes, as data (control characters shown as `?`). It waits at most **60 seconds** for `cg notify send` to return; if it hasn't, its process group (cg and the notifier it started) gets `SIGTERM`, and `SIGKILL` if anything of it is still running 2 seconds later. A run that reached the limit is not a delivery, whatever the notifier exits with after `SIGTERM`, so a notifier that delivers right at the limit may deliver again on the next run. Processes a notifier leaves running after `cg notify send` returned before the limit are its own; when it returns right at the limit, what is left of its group is stopped the same way, and the run may or may not count as a delivery. Nothing due, and nothing to prompt: no call, exit 0. A run makes at most one call.

**The payload, version 1:**

```json
{
  "interface": "cg-notify", "version": 1, "sender": "reminders", "date": "2026-12-07",
  "kind": "day",
  "title": "2 reminders for 2026-12-07 (1 overdue)",
  "text": "overdue 2d  Delete the rollback copy  (project-a)\ndue today  19:00 Water the plants  (areas garden, home)",
  "items": [
    { "id": "2026-11-30-delete-the-rollback-copy-3fa91c", "summary": "Delete the rollback copy",
      "due": "2026-12-05", "time": null, "overdue_days": 2, "project": "project-a", "areas": [] },
    { "id": "2026-12-01-water-the-plants-08b2e4", "summary": "Water the plants",
      "due": "2026-12-07", "time": "19:00", "overdue_days": 0, "project": null, "areas": ["garden", "home"] }
  ],
  "detail": "titles"
}
```

| Field | Meaning |
|---|---|
| `interface`, `version` | `"cg-notify"`, `1` |
| `sender` | `"reminders"` |
| `date` | The day the due set is for, `YYYY-MM-DD` |
| `kind` | `"day"`: the notice of the day, with everything due. `"prompt"`: only the reminders whose time has come (below). A payload without it, from `reminders` before 0.6.0, is a day's notice |
| `title` | One line. Day: `N reminder(s) for <date>`, plus ` (K overdue)`, ` (M coming up)` or ` (K overdue, M coming up)` when any are; coming up means due after `date`. Prompt: `N reminder(s) at 19:00`, or `N reminders, 19:00 to 19:30` when their times differ; with `detail: counts`, `N reminder(s) now` |
| `text` | One line per item. Day: overdue first and oldest first, within a day those without a time first, then by time, and last those coming up: `overdue Nd`, `due today` or `due in Nd`, two spaces, the time and a space when it has one, the summary, and, when it has any, two spaces and `(project; areas a, b)`. Prompt: by time, and the line starts with the time. Lines are joined with `\n`. With `detail: counts`: `N due`, plus `, K overdue` and `, M coming up` in a day's notice; `N due` leaves out those coming up, and a part that is zero is left out |
| `items` | Only with `detail: titles`, in the order of `text`: `id`, `summary`, `due`, `time` (`"HH:MM"`, or `null`), `overdue_days` (0 when due on `date` or later), `due_in_days` (only when due after `date`: the days until then), `project` (a slug, or `null`), `areas` (an array of slugs, possibly empty) |
| `detail` | `"titles"`, or `"counts"` with `--counts`: then `title` and `text` give counts only and `items` is left out (ids carry a slug of the summary, and project names can be telling) |

Every reminder with `status: needs-action` and `due` on or before `date` is in the day's notice, so an overdue reminder is in every later day's notice until it is done, snoozed or cancelled. So is, from `reminders` 0.7.0 on, one whose notice before its deadline has begun, with a `due` after `date`: a notifier that writes its own text from `items` must not call every item with `overdue_days` 0 "due today". One that is snoozed with such a notice is left out until its day, also past its deadline. Invalid reminder files are left out, and `cg remind notify` says so on stderr. A notifier ignores fields it doesn't know; adding a field keeps `version` 1, and removing a field or changing its meaning raises it.

**The result.** Exit 0 from `cg notify send` means delivered. Any other exit, the time limit, or `cg notify send` being stopped before it finished (as when a notifier run from a terminal reads it, which stops a background job; its process group is then stopped as at the limit; with bash 5 this is seen at once; older bash, such as macOS's 3.2, may see it only at the time limit) means not delivered: `cg remind notify` exits 1 and records nothing, so the next run sends again.

**Prompts.** Besides the day's notice there can be prompts, several a day, which carry only some of the reminders due. A run for today whose notice was already sent sends one with the open reminders that have a `due-time`, whose time has come, and that weren't prompted for that time today. That is a reminder due today, or an overdue series counted from the schedule whose rule falls on today, up to its end; an overdue one-off or `repeat-from: completion` series is only in the day's notice, except on the day a snooze past its deadline ends. A reminder with a notice gets no prompt before its deadline. A prompt is only sent for today, and never later than its day. The day's notice for today counts as the prompt for every time that has already come; a notice for another day (`--date tomorrow`) doesn't. Only a workspace with a `due-time` in its reminders gets prompts.

What was prompted is recorded in `<git common dir>/cg-reminders/prompted-<date>`, one `<id> <time>` line each, after a successful delivery, so a reminder moved to a later time is prompted again. The file has to be a regular file of the user's own that can be read and written; otherwise nothing is sent and the run exits 1. When it can't be written after a delivery, the run says so and exits 1.

**Once a day.** The notice of a day goes out once. A delivered day is recorded as `<git common dir>/cg-reminders/notified-<date>` (per machine and repository, shared by its worktrees, never in a work tree). The `cg-reminders` folder is created mode 700; an existing one is used only when it is the user's own, and is set to mode 700 (on a filesystem that can't set it, it is used only when neither group nor others can write to it). A later run for the same day sends what there is to prompt, or prints `already sent for <date>` and sends nothing; with `--force` it sends the day's notice again. A run for a later day (`--date tomorrow`) is a delivery for that day too and is recorded as one; to look at a later day without sending, use `CG_REMIND_TODAY=<date> cg remind today`. Marks and prompt records of days more than 31 days before the earlier of that day and today are removed. A run interrupted (Ctrl-C, `SIGHUP`, `SIGTERM`) stops the notifier the same way (`SIGTERM`, then `SIGKILL` after up to 2 seconds) and records nothing.

**Landed state only.** The payload is built from the landed ref (the landing branch from `.cg.json` `worktree`, as for [views](#mechanism)), never from a session's unlanded changes. `cg remind notify` never fetches: a trigger that wants changes landed on another machine fetches first. With no landed ref at all it exits 1.

**Not in the contract** (the notifier's own): when and where `cg remind notify` runs (its trigger, on a machine whose landed ref is current), the push service and its credentials, and telling the owner when the trigger or delivery has stopped.

`cg remind notify` exits 0 when it sent, when nothing is due, when the day was already sent with nothing to prompt, and when no notifier is installed; 1 when the notifier failed, timed out, was stopped or can't run, or when the record of prompts can't be used or written; 2 on a usage error; 130, 129 or 143 when interrupted (`SIGINT`, `SIGHUP`, `SIGTERM`) while it waits for the notifier.

## Install

```sh
cg extension install cg/reminders
```

Until the extension is listed in the registry, install it from this repository:

```sh
cg extension install https://github.com/mnemcik/cg-extensions --path reminders
```

## Requirements and limits

- **cg 2.0 or later** (manifest v2 `commands` and hook `matcher`). The `pre-commit` hook needs cg's git hooks: git 2.31 or later, and no `core.hooksPath` (with it set, cg installs no hooks and warns).
- bash 3.2 or later, git, and POSIX `awk`, `sed`, `sort`, `od`, `cksum`, `find`. Tested on macOS (bash 3.2, BSD awk) and Linux (bash 5, GNU tools), and with mawk and gawk.
- **Windows is not supported yet:** cg can't start extension binaries there ([consigliere#239](https://github.com/mnemcik/consigliere/issues/239)); once it can, `cg remind` runs under Git Bash.
- No time zones: a time of day is local to the machine that reads it. Whether a reminder is due or overdue goes by the day.
- `cg remind notify` needs `cg` on `PATH` (it asks cg for the installed extensions and runs the notifier through it).
- A version before 0.4.0 treats a reminder whose series has an end as invalid, one before 0.5.0 a reminder with a time, and one before 0.7.0 a reminder with a notice: it leaves it out of every list, says so, and its lint refuses to commit it. The session agenda doesn't say so when nothing else is due, so a reminder can go missing without a word. Update the extension on every machine that uses the workspace before you use `--until`, `--count`, `--time` or `--notice`.
- A prompt comes with the first `cg remind notify` after its time, so how late it is depends on how often the notifier's trigger runs. A time that passed while no run came that day isn't sent later.

## Tests

```sh
reminders/tests/run.sh
```

The schema agreement check needs `python3` with `jsonschema`, the agenda and payload checks `python3`, the terminal path of `cg remind start` `script(1)`, and the notify checks against a fake notifier extension cg 2.0 or later on `PATH` (they install it into a scratch workspace, with cg's configuration in a temporary directory); without them, those checks are skipped and say so. `CG_REMIND_NOTIFY_TIMEOUT` (seconds) shortens the 60-second limit for the timeout test.
