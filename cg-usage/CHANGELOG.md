# Changelog

## 0.3.0

- **Added:** a `CLAUDE.md` section: at the end of a session, `/wrap` included, the agent runs `cg usage session` and puts its lines in the summary. It captures a draft insight only when there is a finding.
- **Added:** the note `notes/session-usage.md`: what the figures mean, and what usually helps for each finding.
- **Changed:** a session's file in the record counts as unreadable, and `cg usage` names it, when one of its lines has an empty value (null) for the project, area, agent, speed or one of the yes/no fields, or a project without an area or the other way round. Some of these could end `cg usage` with a Python error. The extension never writes such a line.

## 0.2.0

- **Added:** a record of what the workspace's sessions used, which stays when Claude Code deletes its logs: one line of numbers per request, never text from a session, on this machine and outside the repository.
- **Added:** `cg usage [--since] [--until] [--by project|area|role|item|model|day|config|session] [--json]`: cost, share, sessions, output, context and compactions over a period, and how much went to idle rewrites, short wakes, large context and text output.
- **Added:** `cg usage collect`, which brings the record up to date, and a SessionStart hook that starts it in the background once a day.
- **Fixed:** a request's time is that of its first line, also when that line has no tokens. It decides the request's project and the pause before it.
- **Changed:** `cg usage session` reads a session's logs from every project folder that has some, those of its subagents included.
- **Changed:** a line dated before 1970 or after the year 9892 counts as unreadable.

## 0.1.0

- **Added:** `cg usage session [<id>] [--json]`: what one Claude Code session used, read from its local logs. Cost at API prices by kind of token, how full its context got, an estimate of how its output splits into text and tool calls, and up to four findings (idle rewrites, short wakes, large context, text output). Subagents are included. Read-only, no network; requires cg 2.2.0 and Python 3.9; macOS and Linux.
