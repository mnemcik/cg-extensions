# Changelog

## 0.1.0

- **Added:** the reminder store: one file per reminder, `reminders/<id>.md`, with YAML frontmatter named after iCalendar `VTODO`, and the published schema `schema/reminder.schema.json` (schema `1`).
- **Added:** `cg remind add | done | snooze | cancel | edit`: every write is validated and refused, writing nothing, when the result would be invalid; files are replaced atomically and get a `## History` line. A write is refused when another session changed the same reminder and landed since this worktree started, or when the file changed while the command ran.
- **Added:** recurring reminders (`--every` or `--rrule`, a subset of iCalendar `RRULE`), counted from the schedule or from the completion date; snoozing a recurring reminder moves only the current occurrence.
- **Added:** `cg remind list | show`: views of the landed state with the session's own changes on top, with filters (`--project`, `--area`, `--status`, `--overdue`, `--due-before`, `--due-after`, `--recurring`, `--one-off`), grouping (`--by project|area|week`) and `--json`.
- **Added:** `cg remind lint` (every reminder file, plus warnings for dated prose in open `todo.md` lines) and `cg remind lint --staged`, run by a `pre-commit` git hook.
- **Added:** CLAUDE.md rule and workflow note.
