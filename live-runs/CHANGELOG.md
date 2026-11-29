# Changelog

## 0.2.1

- **Fixed (security):** `cg live run` refuses a log directory that group or others can write to, or one with a directory above it that isn't owned by you or root, or that others can write to without the sticky bit (as `/tmp` has). In such a directory another local user could read the transcripts and command output or point `latest.*` at another file. The refusal (exit 2, before `claude` starts, nothing written) names the directory and the fix: `chmod go-w <dir>` for a directory of yours, otherwise a directory of your own (unset `CG_LIVE_DIR` for the default `~/.cache/cg-live/`, or `mkdir -m 700 <dir>`). A check that can't be completed refuses too. If you logged runs in such a directory, check it and delete the old runs there.
- **Changed:** `cg live watch` without a file runs the same check, and refuses when the log directory doesn't exist yet (start a run first; the tmux split is unaffected). A log directory cg live creates is `700` at every level; an existing entry with a run's name (a file, FIFO or symlink, e.g. left from when the directory was shared) is never reused, a path containing a newline is refused, and so is an entry at `latest.events.jsonl` / `latest.cmd.log` that isn't a symlink (delete it to continue).

## 0.2.0

- **Changed (breaking): requires cg 2.0.** The manifest is v2 and declares its commands (`live`, `live run`, `live watch`) with `commands` instead of `subcommands`; cg 1.x refuses to install it. Update cg on every machine that shares the workspace first (`cg update upgrade`, or `brew upgrade --cask cg` for a Homebrew install), then run `cg extension update` and commit.

## 0.1.1

- **Docs:** the note says how to run `cg live` from a repo outside the workspace: the session must be started with `cg`, so it carries its workspace (cg 2.0+).
- **Fixed:** the usage message lists `cg live watch --until-pane ID`.

## 0.1.0

- **Added:** `cg live run <label> <claude args…>`: runs `claude -p` with `stream-json` events and every shell command's output logged live under `~/.cache/cg-live/`; prints the same result JSON as `--output-format json` and passes claude's exit code on. Inside tmux it opens the viewer as a split, once per window.
- **Added:** `cg live watch [--events | --cmds] [--once] [file]`: follows the latest run (and newer ones) with the agent's text, tool calls, results, live command output and the final turns / time / cost.
- **Added:** the viewer exits when the pane that started it closes; logs are private (`700`/`600`) and named with the process ID; the tmux split passes its command as arguments.
- **Added:** CLAUDE.md rule (start headless runs with `cg live run`; no `| tail` / `| head` in them) and the `notes/live-runs.md` note.
