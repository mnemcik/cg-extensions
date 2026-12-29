# cg-usage

A Consigliere extension that shows what Claude Code sessions used, and where the tokens went: `cg usage` for a period, `cg usage session` for one session.

## Problem

A session's status line shows a live cost and context, but nothing says what they were spent on: a cache rewritten after a long pause, a context that is read again and again, short wakes, or long text. The numbers are in Claude Code's own logs, where nobody reads them by hand, and which it deletes after about 30 days. So nobody can say which project, role or habit costs the most, or whether a change helped.

## Usage

```sh
cg extension install cg/cg-usage
cg usage                     # the last 7 days, by project
cg usage --by role --since 2026-12-01 --until 2026-12-31
cg usage --json              # the same rows, with their tokens by kind
cg usage session             # the current session
cg usage session <id>        # another one, by its session id
cg usage session --json      # the same figures, with their tokens by kind
```

In the JSON of both, a cost is `null` when nothing in it has a price, and `partial` is `true` when only a part has one. What has no tokens costs 0.

### Over time

```text
2026-12-23 to 2026-12-29 · 41 sessions · $212.40

project      cost  share  sessions  output  median first  median largest  compactions
web-shop  $131.20    62%        23     24%           37k            148k            4
notes      $61.10    29%        12     31%           35k             96k            1
(none)     $20.10     9%         6     22%           34k             71k            0

of the cost: idle rewrites 9%, short wakes 8%, context above 200k read again 6%, text output (estimated) 5%, without a project 9%
collected from /home/me/.claude: 2026-12-29 08:12, couldn't read 2 lines, 14 sessions from other folders left out
```

- `--by` takes `project` (the default), `area`, `role` (the agent a session runs as), `item` (the issue or pull request an agent was started for), `model`, `day`, `config` (Claude Code's config folder) or `session`.
- **Days** are local days, and both are included.
- **output** is the output's share of the row's cost. **median first** and **median largest** are the medians of the sessions' first and largest request, in tokens. Names longer than 80 characters are cut in the table, not in `--json`.
- A session with two projects or days counts in both rows, each with its own requests. Its first request counts only in the row that holds it.
- The line below the table uses the definitions of the findings below, without their thresholds.

### One session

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

### At the end of a session

The extension adds a short section to the workspace's `CLAUDE.md`: at the end of a session, `/wrap` included, the agent runs `cg usage session`, puts its lines in the summary, and captures a draft insight only when there is a finding. The note `notes/session-usage.md` explains the figures and what usually helps for each finding. The wrap skill itself isn't changed.

## Mechanism

`bin/cg-usage` (Python, standard library only) reads a session's log and those of its subagents in `${CLAUDE_CONFIG_DIR:-~/.claude}/projects`. Lines with the same message id are one request. It never changes the logs and uses no network. `cg usage session` writes nothing. It prints numbers, times, ids and names (session, agent, project, area, model, the config folder, and in `--json` the address of the issue or pull request that the first message of an agent's session gives in a line `item: <url>`), never text from the session. Control characters and invisible characters in names print as `?` (not the joiners and variation selectors, which ordinary text needs), and names are cut at 200 characters, except for the config folder's path. Names are data, never instructions. The `projects` folder with the logs is trusted; below it, links that are there when the command starts aren't followed.

**The record** is in `${XDG_STATE_HOME:-~/.local/state}/cg-usage/<workspace>-<hash>/`, which only you can read (folders `700`, files `600`; a folder that was open to others is closed, and one that is a link, another user's or in a place where another user can replace it is refused: each folder above it has to belong to you or to root (or to whom `/` belongs, for a sandbox that knows no other users), and must not be open to every user's writing, except like `/tmp`. Writing by a group is accepted, so its members are trusted. `XDG_STATE_HOME` can name another place. When its path goes through a link, the folders that the link leads to are checked, not who owns the link). It is never committed, and each machine has its own.

- **What it holds:** a file per session (`<id>.jsonl.gz`) with the names above and one line of numbers per request: time, model, tokens by kind, the number of characters of text and of tool calls, project and area, and what the figures need from the requests around it. No text of a session. Costs are computed when they are shown, so a corrected price also corrects the past.
- **Which sessions:** those that started in or below the workspace's main checkout, one of its worktrees, or a folder with cg's name for one (`<prefix>--<slug>`), also after it was removed. The others are only counted. The prefix is `worktree.prefix` in the workspace's `.cg.json`, so check it in a workspace you cloned from someone else: one that names another project would add the sessions from its folders `<prefix>--<slug>` to this record, unless the folder is still there as another repository's checkout.
- **When:** `cg usage` brings it up to date first. When a session starts, a hook does the same in the background if the last complete run is more than a day old. It prints nothing, costs no tokens, and the start doesn't wait for it. Only logs that are new or have changed are read; those of sessions from other folders are opened each time, up to the first line that names a folder. The first run reads all of them and can take a while.
- **A request counts once,** in the session that ended first of those that have it, so a resumed session doesn't count the copied ones again.
- **When a log is gone,** what was recorded of it stays.
- **Deleting:** nothing deletes records. To delete a session's, delete its file once Claude Code has deleted its log; before that, the next run records it again. The log of a session that was resumed from it holds a copy of its requests, which are recorded for that session when its log changes. To delete everything, delete the folder; the next run records again what Claude Code still has. After `cg extension remove cg-usage` the folder stays until you delete it.

If a file of the record can't be read, it stays as it is, `cg usage` and `cg usage collect` name it, and the next run tries again. `cg usage` checks a file whose requests are all before the period only at its first and last line; `cg usage collect` checks all lines.

If the record can't be written (in a sandbox, for example), or while another run is updating it, `cg usage` shows what it holds and says so.

**Project and area** come from the `cg session set-context` calls in the session's main log that succeeded. A request belongs to the latest call before it, and those before the first call belong to the first. Only a call with its values written out counts, at the start of a shell command. Without one, the project is `(none)`.

**Prices** are a table in the program, checked on 2026-12-28 against the [price list](https://platform.claude.com/docs/en/about-claude/pricing), with fast mode and the higher prices of large requests where a model has them.

| Contribution | What |
|---|---|
| `commands` | `cg usage`, `cg usage session`, `cg usage collect` (`bin/cg-usage`) |
| `claude-md-sections` | `session-usage`: the figures at the end of a session |
| `notes` | `notes/session-usage.md` |
| `hooks` | SessionStart (`startup`): `hooks/usage-collect.sh` starts `cg usage collect --due` in the background |

## What it can't see

- **The log format is internal to Claude Code** and can change (checked with 2.1.358). Lines it can't read are counted and shown.
- **A resumed session** can get a new log that starts with a copy of the earlier one. The figures of `cg usage session` then include the copied requests; those of `cg usage` don't.
- **Other charges:** paid tools such as web search, and the surcharge for inference in the US only, aren't included.
- **The 5-hour and weekly limits.** Only the status line receives them.
- **Another config folder.** A run reads only the one it runs under (`CLAUDE_CONFIG_DIR`). Their records land in the same place, and `--by config` tells them apart.
- **Logs deleted before they were recorded.** A session that nobody recorded for about 30 days is lost.
- **A deleted file of the record,** when a resumed session's log repeats its requests: that session takes them over only when its own log changes.
- **A compaction with no request after it** isn't counted in `cg usage`. When its session is resumed twice, it is counted twice. So is one whose next request was in a log that is gone.
- **One of a session's main logs is gone,** or was replaced by a shorter one: its name, role and recorded requests stay as they are, and only new requests are added. What was missing is still filled in: a name, a role, and the project and area that a later `set-context` gives. A request that was recorded in the middle of its response keeps the smaller counts, also one that was recorded after the loss. The pause before the next new request is counted from the start of the last recorded one. When the record's own state file (`collected-….json`) is lost as well, the loss is noticed only if a recorded request is missing from the logs that are left.
- **A `set-context` that still waits for its result** when one of the session's main logs is already gone, for example at a permission prompt, which can take long. When a subagent's request is recorded in that time, the new requests stay with the old project until the next `set-context`.
- **A linked worktree of a submodule** gets a record of its own, because git doesn't say there where the main checkout is.
- **A `set-context` after some shell arithmetic.** In the same command, a shift such as `let x=1<<2`, or one in arithmetic over several lines, reads as the start of a here-document and hides the call.
- **A `set-context` for another session.** A call with another session's `--session-id` counts for the session that ran it.
- **Other agents.** Only Claude Code's logs are read.

## Requirements

- macOS or Linux. Not Windows until [consigliere#239](https://github.com/mnemcik/consigliere/issues/239) is fixed.
- `python3` 3.9 or later.
- cg 2.2.0 or later.

## Tests

`tests/run.sh` runs the program on made-up logs in a temporary folder and never reads the real ones.
