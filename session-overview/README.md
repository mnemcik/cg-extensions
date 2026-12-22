# session-overview

A Consigliere extension that shows, in one list, which of the workspace's AI sessions are working, which are waiting on you, and which are done: `cg overview`.

## Problem

With several sessions running in parallel (terminal tabs, tmux windows, background agents), there is no single place that says which of them needs you. A session can sit at a permission prompt for an hour while you look at another one. cg knows which sessions claimed which project (`cg active`), and Claude Code knows whether each of its sessions is busy, idle or waiting on the user (`claude agents`), but neither shows both.

## Mechanism

`cg overview` runs, once per draw:

- `cg active --all --json` in the workspace (with `CG_WORKSPACE` removed, so it always reads this workspace's session badges): every badge, with its project, area, worktree, age and state (`live`, `stale`, `paused`).
- `git worktree list` in the workspace: the main checkout and its linked worktrees.
- `claude agents --json --all`: Claude Code's own status of each session (`busy`, `waiting` with what it waits for, `idle`; for background sessions `working`, `blocked`, `done`, `failed`, `stopped`). Only the documented fields are read.

It joins the two on the session ID and groups sessions by who acts next:

| Group | What it holds |
|---|---|
| **Waiting on you** | interactive sessions with `waiting` (with the reason: `permission prompt`, `input needed`, `dialog open`, …), background sessions `blocked` |
| **Turn ended** | interactive sessions `idle`, background sessions `done` |
| **Working** | interactive sessions `busy`, background sessions `working`; a status it doesn't know is shown here as `status unknown`, never as idle |
| **Ended** | background sessions `failed` or `stopped` |
| **Claim only** | a live badge with no Claude Code session behind it (the session is gone, or runs under another config folder); with `--stale` also badges outside their window |
| **Paused** | projects paused with `/wrap pause`; a paused badge whose session is still open also shows in that session's group, marked `paused` |

Each row shows the session's name (or the start of its ID), its project and area, its worktree or directory, and details such as the waiting reason, the age of a claim, `background`, `stale`, `paused` and `this session`. Paths under your home directory print with `~`; control characters in any value print as `?`, and so do the invisible characters that reorder or hide text (Unicode's default-ignorable characters, such as zero-width spaces, bidi marks, embeddings, overrides and isolates, Hangul fillers and tag characters, plus line and paragraph separators and a few other format characters; the list is `INVISIBLE` in `bin/cg-overview`). Kept, because ordinary text needs them: the zero-width joiner and non-joiner, the variation selectors and the Mongolian free variation selectors. Tag characters are replaced, as they can hide whole strings, so the subdivision flags built from them (England, Scotland, Wales) print as a black flag and `?`s.

Sessions are listed when they hold one of this workspace's badges, or when their directory is in the workspace or one of its worktrees. The last line counts the others; `--everywhere` lists them too.

It is read-only: no hooks, no CLAUDE.md section, no notes, and it writes no file of its own outside its temp directory, which it removes when it exits, also on Ctrl-C, TERM, HUP, QUIT or a closed output pipe (`cg overview | head`, which ends it quietly); other fatal signals, SIGKILL among them, leave it.

| Contribution | What |
|---|---|
| `commands` | `cg overview` (`bin/cg-overview`, bash and `jq`) |

## Usage

```sh
cg extension install cg/session-overview
cg overview                  # one list, then exit
cg overview --watch          # redraw every 5 s until Ctrl-C; waiting rows show how long they have waited
cg overview --watch 10       # every 10 s (2-3600)
cg overview --stale          # also badges outside their window that no session holds
cg overview --everywhere     # also Claude Code sessions outside this workspace
```

When Claude Code's status can't be read (`claude` not on `PATH`, the call fails or takes more than 10 s, or prints something other than a JSON array), the first line says `agent status unavailable: <reason>` and the claims are listed in **Agent status unknown** instead. Reading the badges (`cg active`) has the same 10 s limit; past it the draw fails with `cg overview: cg active --all --json timed out after 10 s`. In watch mode a failed draw shows its message and the next draw tries again. Resolving the workspace's worktrees and the sessions' directories has the same 10 s limit, so a directory on a stale network mount can't hang a draw; past it, or when git can't list the worktrees of a workspace with its own `.git`, only the main checkout counts (worktrees) or the directories are compared as Claude Code reports them (session directories), and a line says `some paths could not be resolved (worktrees or session directories): sessions there may be missing` (not with `--everywhere`, which lists every session anyway, nor when the agent status is unavailable, where the rows don't depend on paths). A session hidden only by that keeps its waiting time in watch mode.

## What it can't see

- **Another Claude Code config folder.** `claude agents` lists only the sessions of the caller's config folder (`CLAUDE_CONFIG_DIR`). Run `cg overview` with the same `CLAUDE_CONFIG_DIR` as the sessions you want to see; a session under another folder shows as **Claim only** when it has a live badge (with `--stale` also a stale one), in **Paused** when its project is paused, and not at all otherwise. There is no merging across folders.
- **Background shells.** Claude Code reports a session as `busy` while a background shell it started keeps running, also after the turn has ended, so such a session is in **Working** until the shell finishes.
- **The folder trust prompt.** A session stopped at Claude Code's folder trust prompt isn't listed by `claude agents` and has no badge yet, so it isn't shown. Sessions in a folder you already trust don't get the prompt.
- **A waiting time in a one-shot run.** Claude Code gives no time at which a session started waiting, so only `--watch` shows how long, counted from the first draw that saw it waiting. A session with neither a session ID nor a background ID shows no waiting time.
- **Other agents.** Only Claude Code sessions are read.

## Requirements

- macOS or Linux. Not Windows until [consigliere#239](https://github.com/mnemcik/consigliere/issues/239) is fixed.
- `bash` (3.2 or later), `jq`, `git`.
- Claude Code with `claude agents --json` (checked with 2.1.335).
- cg 2.2.0 or later (`cg active --all`); the manifest declares it, so an older cg refuses to install the extension. Run through the `$PATH` fallback with an older cg, `cg overview` says it needs cg 2.2.0.

## Tests

`tests/run.sh` runs `cg-overview` against fake `cg` and `claude` executables on `PATH` that print fixture JSON, in a scratch git workspace with a linked worktree, a sibling directory and another repo. It checks the group of every documented status and state, unknown and missing statuses, background sessions, claims (live, stale, `--stale`), paused entries with and without a badge, which sessions are kept (subdirectories, linked worktrees, symlinked paths, a sibling whose name starts with the workspace's, another repo, `--everywhere`), labels, `this session`, control, bidi and other invisible characters (in rows, badge fields and cg's own error message; joiners and variation selectors kept), an unreadable agent status (missing, failing, non-JSON, not one array, timed out, also when it ignores SIGTERM or leaves a child process running; claude's own exit status 124 isn't reported as a timeout; no failed call leaves a file behind in watch mode; the caller's saved stderr doesn't reach claude), malformed badge records, a list that can't be written to the temp directory, also cut short without an error from jq (one-shot reports it on stderr, watch mode shows the message in place of the list, and nothing of the partial list is shown), a waiting record cut short the same way (not kept), an old cg, a cg that hangs (the time limit) and other cg failures, the workspace root chosen with and without `CG_EXTENSION_WORKSPACE` and `CG_WORKSPACE`, argument errors (each `--watch` operand checked), and watch mode: waiting times that grow and restart, the default interval, a failing draw that doesn't stop it, Ctrl-C exiting 0, SIGQUIT and a closed output pipe (also with SIGPIPE ignored) removing the temp directory, another write error being reported, and a second Ctrl-C during the cleanup still stopping a call that ignores SIGTERM and removing the temp directory. `CG_OVERVIEW_AGENT_TIMEOUT` shortens the 10 s limit for the timeout tests only (read as decimal, so `08` is 8 s).
