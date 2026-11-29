# Live Headless Runs (`cg live`)

**Category:** workflow
**Tags:** `claude-code`, `headless`, `monitoring`
**Source:** the `live-runs` cg extension

Load when starting, watching or debugging a headless `claude -p` run.

## Commands

- `cg live run <label> <claude args…>`: `claude -p --output-format stream-json --verbose <claude args…>`, with `</dev/null`, so pass the prompt as an argument (stdin doesn't reach claude). Do not pass `--output-format` yourself. stdout is the final `result` event as one JSON object (as `--output-format json`), the exit code is claude's. Read `.result`, `.session_id` (for `--resume`) and `.total_cost_usd` from it as before.
- `cg live watch [--events | --cmds] [--once] [--until-pane ID] [file]`: follow the latest run, or the given `*.events.jsonl` / `*.cmd.log`. Without a file it needs an existing log directory that passes the check below (start a run first). `WATCH_LINES=40` shows more of each tool result, `WATCH_THINKING=1` shows thinking.

## From another repo

`cg live` is a command of the workspace's extension, so cg finds it from the workspace. To start a run from a repo outside the workspace (a checkout the session works in), the session must be started with `cg` (or `cg start`): with cg 2.0+ the session then carries its workspace (`CG_WORKSPACE`), and `cg live run …` works from any directory. The run starts in the current directory, so `claude -p` works in that repo. In a session started without `cg`, `cg live` is an unknown command outside the workspace.

## Files

`$CG_LIVE_DIR` (default `~/.cache/cg-live/`) keeps every run: `<stamp>-<label>.events.jsonl` (one event per line, `_ts` added), `<stamp>-<label>.cmd.log` (each shell command with a header, its output, its exit code), and `latest.*` symlinks to the newest run. The stamp includes the process ID, so two runs in the same second don't collide.

The logs hold **full transcripts and the output of every command** (anything the agent read or printed, secrets included). They are created private (files `600`; a directory cg live creates is `700` at every level) and **nothing removes them**: delete old runs yourself.

So the log directory must be **yours and not writable by group or others**, and every directory above it **owned by you or root and not writable by others unless sticky** (like `/tmp`). Otherwise another local user could read the logs or point `latest.*` elsewhere, and `cg live run` / `cg live watch` refuse (exit 2) before writing or reading anything, naming the directory and the fix: `chmod go-w <dir>` for a directory of yours, otherwise a directory of your own (unset `CG_LIVE_DIR` for the default, or `mkdir -m 700 <dir>`). A check that can't be completed refuses too. An existing directory's mode is never changed. Mode bits only: ACLs are not inspected.

## Environment

| Variable | Effect |
|---|---|
| `CG_LIVE_DIR` | where runs are logged |
| `CG_LIVE_NO_WATCH=1` | no tmux split and no hint |
| `CG_LIVE_CLAUDE` | the claude binary to run (tests) |

## Gotchas

- **Don't pipe commands through `| tail -N` or `| head`** in a run's prompt or let the agent do it on its own: `tail` holds all output back until the command ends, so nothing streams, and the agent loses the lines it cut (e.g. which tests were skipped). Say "run commands without `| tail` / `| head`; the output is logged anyway" in stage prompts.
- **The split opens once per tmux window**, marked with the pane option `@cg_live_watch`; closing the viewer (Ctrl+C) lets the next run open a new one. Ctrl+C in the viewer stops watching, not the run. The viewer exits by itself when the pane that started it closes (`--until-pane`), so quitting the agent also ends the tmux session.
- **Opening the viewer after a run started** replays the events first, then the command log, so on a replay the two are not interleaved in time order. Live, they are.
- **The shell prefix sees more than Bash tool calls**: hooks, the status line and stdio MCP startup go through it too, untouched; only Bash tool calls (`… && eval <cmd> < /dev/null && pwd -P >| <file>`, the shape Claude Code 2.1 sends) are logged. A newer Claude Code that changes that shape would run fine but log nothing.
