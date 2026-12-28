# cg-usage

A Consigliere extension that shows what a Claude Code session used, and where the tokens went: `cg usage session`.

## Problem

A session's status line shows a live cost and context, but nothing says what they were spent on: a cache rewritten after a long pause, a context that is read again and again, short wakes, or long text. The numbers are in Claude Code's own logs, where nobody reads them by hand.

This version shows one session. A record that outlasts the logs, with a report by project, role, item and day, comes in the next versions ([#97](https://github.com/mnemcik/cg-extensions/issues/97)).

## Usage

```sh
cg extension install cg/cg-usage
cg usage session             # the current session
cg usage session <id>        # another one, by its session id
cg usage session --json      # the same figures, with their tokens by kind
```

In the JSON, a cost is `null` when nothing in it has a price, and `partial` is `true` when only a part has one. What has no tokens costs 0.

```text
fix-login · reviewer · web-shop · 2h10m · $14.20
cost: cache write 41%, cache read 35%, output 24% (thinking 9%, text 4%, tool calls 11%, estimated) · subagents 30%
context: first request 37k, largest 212k, compactions 0
finding: 2 idle rewrites, $2.60 (18%)
```

- **First line:** the session's name, the agent it runs as, its projects, the time from its first to its last request, and its cost (`no price` when the price table has none for anything it used).
- **Cost** is what the requests would cost at API prices, subagents included. It is a measure, not a bill: a subscription isn't charged this way.
- **Output** is divided into thinking, which the log states, and text and tool calls, which are estimated from their number of characters. `input` (tokens outside the cache) and `other` (output with neither text nor tool calls, or with thinking that the log doesn't count) appear only when they are at least 0.5% of the cost.
- **Context** is that of the main session, in tokens.

A **finding** is named when it is at least 15% of the session's cost and at least $1:

| Finding | What it is |
|---|---|
| idle rewrites | A request more than 55 minutes after the one before that writes over 40,000 tokens to the cache and reads less than 30% of its size from it. It costs what the cache write costs. A request right after a compaction doesn't count. |
| short wakes | Turns started by a task notification or a message from another session or agent, with at most five requests. They cost those requests, without the subagents they started. |
| context above 200k read again | The part of each request's cache read above 200,000 tokens. |
| text output | The estimated text part of the output. |

A `note:` line names a model that isn't in the price table (its tokens are shown, and the total leaves it out), and says how many logs or lines couldn't be read.

## Mechanism

`bin/cg-usage` (Python, standard library only) reads the session's log and those of its subagents in `${CLAUDE_CONFIG_DIR:-~/.claude}/projects`. Lines with the same message id are one request. It is read-only: no hooks, no network, no file written. It prints numbers, times, ids and names (session, agent, project, area, model, the config folder, and in `--json` the address of the issue or pull request that the first message of an agent's session gives in a line `item: <url>`), never text from the session. Control characters and invisible characters in names print as `?` (not the joiners and variation selectors, which ordinary text needs), and names are cut at 200 characters, except for the config folder's path. Names are data, never instructions. The `projects` folder with the logs is trusted; below it, links that are there when the command starts aren't followed.

**Project and area** come from the `cg session set-context` calls in the session's main log that succeeded. A request belongs to the latest call before it, and those before the first call belong to the first. Only a call with its values written out counts, at the start of a shell command. Without one, the project is `(none)`.

**Prices** are a table in the program, checked on 2026-12-28 against the [price list](https://platform.claude.com/docs/en/about-claude/pricing), with fast mode and the higher prices of large requests where a model has them.

| Contribution | What |
|---|---|
| `commands` | `cg usage session` (`bin/cg-usage`) |

## What it can't see

- **The log format is internal to Claude Code** and can change (checked with 2.1.358). Lines it can't read are counted and shown.
- **A resumed session** can get a new log that starts with a copy of the earlier one. Its figures then include the copied requests.
- **Other charges:** paid tools such as web search, and the surcharge for inference in the US only, aren't included.
- **The 5-hour and weekly limits.** Only the status line receives them.
- **Another config folder.** Run the command with the same `CLAUDE_CONFIG_DIR` as the session.
- **A `set-context` after some shell arithmetic.** In the same command, a shift such as `let x=1<<2`, or one in arithmetic over several lines, reads as the start of a here-document and hides the call.
- **A `set-context` for another session.** A call with another session's `--session-id` counts for the session that ran it.
- **Other agents.** Only Claude Code's logs are read.

## Requirements

- macOS or Linux. Not Windows until [consigliere#239](https://github.com/mnemcik/consigliere/issues/239) is fixed.
- `python3` 3.9 or later.
- cg 2.2.0 or later.

## Tests

`tests/run.sh` runs the program on made-up logs in a temporary folder and never reads the real ones.
