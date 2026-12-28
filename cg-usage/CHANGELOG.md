# Changelog

## 0.1.0

- **Added:** `cg usage session [<id>] [--json]`: what one Claude Code session used, read from its local logs. Cost at API prices by kind of token, how full its context got, an estimate of how its output splits into text and tool calls, and up to four findings (idle rewrites, short wakes, large context, text output). Subagents are included. Read-only, no network; requires cg 2.2.0 and Python 3.9; macOS and Linux.
