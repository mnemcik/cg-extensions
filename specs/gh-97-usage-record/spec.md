# Spec — #97: a record of what each session used

Size **L**, three pull requests ([plan.md](plan.md)). Reasons and related issues: [analysis.md](analysis.md). Written
against `main` @ `ff7b7ed`.

A new extension, `cg-usage`, with the command `cg usage`. It reads Claude Code's local logs, keeps numbers per session after
the logs are gone, and shows where the tokens went.

## Terms

- **Logs:** `${CLAUDE_CONFIG_DIR:-~/.claude}/projects`: a session's `<id>.jsonl` and the logs below `<id>/subagents/`. The
  format is internal to Claude Code (checked on 2.1.358).
- **Request:** one call to the model, by its message id. Lines with the same id are one request: its tokens come from the
  last line, its text and tool calls from all of them. Claude Code's own `<synthetic>` messages and lines without tokens are
  none.
- **Size** of a request: input + cache writes + cache reads.
- **Cost:** what the request would cost at API prices, in dollars. It is a measure, not a bill.
- **The workspace:** the main checkout of the workspace that serves the command (`CG_EXTENSION_WORKSPACE`, else the current
  directory's, recognised by its `.cg.json`, else `CG_WORKSPACE`). A command run in a linked worktree uses the main
  checkout's record.

## What is read (PR 1)

- **R1** Per session: id, name, role (the agent it runs as), and the config folder. The name is one that a person or a
  launcher set, never a title made from the conversation.
- **R2** Per request: time, model, speed (standard or fast), main session or subagent type, and tokens by kind: input, cache
  write for 5 minutes, cache write for 1 hour, cache read, output, and thinking as a part of output.
- **R3** Per request, the characters of text and of tool calls. Output that isn't thinking is divided by them. That is an
  estimate and is labelled so.
- **R4** Context, of the main session only: the size of the first and the largest request, and the compactions. **Large
  context** is the part of a request's cache read that lies above 200,000 tokens of size.
- **R5** An **idle rewrite** is a request of the main session, more than 55 minutes after the one before, that writes over
  40,000 tokens and reads less than 30% of its size from the cache. It costs what its cache write costs. This is
  `pr-usage`'s rule with one difference: a request right after a compaction doesn't count.
- **R6** A turn starts at a user line that isn't a tool result, skill text or marked as meta. A user line that Claude Code
  marks as a compaction summary (`isCompactSummary` is `true`) doesn't start a turn either. The requests after it belong to
  the turn before. A turn is a **wake** when it starts with a task notification or carries a message from another session or
  agent; the markers are those in `pr-usage`. A **short wake** has at most five requests of the main session. It costs
  those, without the subagents it started.
- **R7** Project and area come from the `cg session set-context` calls in the log that succeeded. A call counts only when
  the command stands at the start of a shell command (not inside quotes or a here-document) and its values are valid cg
  names. A request belongs to the latest call before it; requests before the first call belong to the first. Subagents
  follow the time of their requests. Without any call the project is `(none)`.
- **R8** Item: from a line `item: <url>` of the first message, only in a session that runs as an agent, and only when it is
  `https://<host>/<owner>/<repo>/issues|pull/<number>`. Anything else, a query or a user name in it included, is left out.
- **R9** A line that can't be parsed or has fields of the wrong type is skipped and counted. A log that can't be opened is
  counted. Links are not followed.

## `cg usage session` (PR 1)

- **S1** `cg usage session [<id>]` shows one session, by default the current one (`CG_SESSION_ID`, else
  `CLAUDE_CODE_SESSION_ID`). It reads the log directly, so it needs no record and writes nothing. In a session that was
  resumed into a new log, it includes the requests copied from the earlier one; the help and the README say so.
- **S2** It prints at most three lines of figures, then the findings:

  ```text
  fix-login · reviewer · web-shop · 2h10m · $14.20
  cost: cache write 41%, cache read 35%, output 24% (thinking 9%, text 4%, tool calls 11%, estimated) · subagents 30%
  context: first request 37k, largest 212k, compactions 0
  finding: 2 idle rewrites, $2.60 (18%)
  ```
- **S3** A finding is named when it is at least 15% of the session's cost and at least $1: idle rewrites, short wakes, large
  context, text output. The thresholds are fixed.
- **S4** `--json` prints the same figures with their tokens by kind.
- **S5** An unknown id, or no current session, is an error that says so, with exit code 1.

## Prices (PR 1)

- **P1** A table in the extension gives the prices per model id, with the date it was checked and the source. It can hold a
  price for fast mode and one for requests above a size, since both exist. Paid tools such as web search aren't included.
- **P2** Only tokens are stored. Cost is computed when it is shown, so a corrected price also corrects the past.
- **P3** A model that isn't in the table has no cost. Its tokens are shown, and the output names the model and says that the
  total leaves it out. No price is guessed.

## The record (PR 2)

- **K1** One file per session: a line with R1, R8 and `"schema": 1`, then **one line of numbers per request**: R2, R3,
  project, area, and a short hash of its id. **Each line stands on its own.** What depends on other requests is worked out
  from the whole log and stored in it, for requests of the main session: whether it is the log's first, the time since the
  one before, whether it follows a compaction, its turn, whether that is a wake, and how many requests of
  the main session the turn has. Compactions are counted from these lines, so one with no request after it isn't. Costs and
  findings are computed from the lines when they are shown, so a period, a price or a threshold can change later. At the
  measured 88,000 requests a month this is roughly 15 MB before compression; the files are compressed with gzip.
- **K2** It holds no text of a session: only numbers, times, ids, cg names, model and agent names, the session's name, the
  config folder and the item's URL.
- **K3** The files are in `${XDG_STATE_HOME:-~/.local/state}/cg-usage/<folder name>-<hash of the main checkout's path>/`.
  Folders are created `700`, files `600`. Nothing is committed.
- **K4** `cg usage collect` reads the logs of the workspace's sessions that are new or have changed, and brings their
  files up to date, each written atomically. A request in a readable log of its own session is worked out again and
  replaces its line, so a `set-context` or a last line that came later counts. One that is in no such log any more keeps
  its line. When the session's main log is gone, its first line and all its recorded requests stay as they are, and only
  new requests are added, with the project and area of the recorded request nearest in time, or of a `set-context` in a
  log that is left when that came later: the latest one before the request counts, unless a recorded request with a
  project lies between the two. Recorded requests without a project are passed over. The same goes when one of several
  main logs is gone or was replaced by a shorter one, also for recorded requests that are still in a log; only a
  `set-context` that came later still gives a project and an area to one that had none. A new request in a turn that has
  a recorded request joins that turn, whose recorded lines don't change; any other new turn comes after all recorded
  ones. The pause of a new request counts from the request before it, recorded or new. Running it again changes nothing.
  Two runs at once: the second ends without doing anything. Nothing deletes records; the README says how.
- **K5** A session is the workspace's when it started in or below the main checkout, one of its worktrees, or a folder with
  cg's name for this workspace's worktrees (`<prefix>--<slug>`, `worktree.prefix` included), since they are removed later.
  Such a folder that still exists and belongs to another repository doesn't count. Other sessions are only counted.
- **K6** A request is in one session's file only. One that another session's file already holds isn't written again. Within
  one run, the sessions with the older last request go first, since a resumed session outlasts the one it continues. So a
  resumed session has no first request of its own, while its first new request still knows how long the pause before it was.
- **K7** A SessionStart hook (`startup`) starts `cg usage collect --due` in the background. It collects only when the last
  complete run **for this config folder** is more than a day old and the last attempt more than an hour; otherwise it ends at
  once, without reading a log or writing anything. The hook prints nothing, adds under 100 ms to the start, and never fails it.
- **K8** A run that fails doesn't count as complete. `cg usage` shows, per config folder, when the last complete run was,
  and how many logs and lines couldn't be read.

## `cg usage` (PR 2)

- **U1** `cg usage [--since <date>] [--until <date>] [--by project|area|role|item|model|day|config|session]` collects first,
  then prints one table. Default: the last 7 days, by project. Dates are local days, both included.
- **U2** Each row: cost, share, sessions, output share, median first and largest request, compactions. Sorted by cost, days
  by date. A session with two projects or days counts in both rows, each with its own requests; its first request counts
  only in the row that holds it.
- **U3** Below the table: the four figures of S3 as shares of the whole, without thresholds, and the cost without a project.
- **U4** When the record can't be written (in a sandbox, for example) or while another collection runs, it shows what is
  stored and says so. A record folder that is a link, belongs to another user, or can't be checked or closed to others, or is
  in a place where another user could replace it, is refused: `cg usage` ends with an error and shows nothing from it. One that others can only read is still shown.
- **U5** `--json` prints the same rows with their tokens by kind.
- **U6** Control and invisible characters in names print as `?`.

## In the workspace's sessions (PR 3)

- **W1** A CLAUDE.md section of at most 60 words: at the end of a session, `/wrap` included, run `cg usage session`, put its
  lines in the summary, and capture a draft insight only when it names a finding. If the command fails, say so and go on.
- **W2** A note explains the figures and what usually helps for each finding.
- **W3** The wrap skill isn't changed.

## Requirements and limits

- macOS and Linux; `python3` 3.9 or later, standard library only; cg 2.2 or later. No network access.
- One machine, and the config folder a command runs under. Records from several config folders land in the same place, and
  `--by config` tells them apart.
- Not included: the 5-hour and weekly meters, sessions of other agents, sessions started outside the workspace.

## Acceptance criteria

Each is a test on made-up logs, unless it says otherwise.

1. A request spread over three lines counts once, with the last line's tokens and the text and tool calls of all three. A
   `<synthetic>` message counts nowhere.
2. `set-context` for A, then B: requests go to A and B by time, those before the first call to A. A failed call, one in
   quotes or a here-document, and one with an invalid name change nothing (R7).
3. A subagent's requests appear under its type and the right project (R2, R7).
4. Each of S3's findings shows at its threshold and not just below it. An idle gap right after a compaction isn't one (R5).
5. An unknown model shows tokens, no cost, and the sentence of P3.
6. A broken line, a wrong type, an unreadable log and a linked log are skipped, and counted where R9 says so.
7. No text from a log's messages, commands or results appears in the output or the record, shown with marker strings in all
   of them. The exceptions are the values K2 names; an item URL with a user name or a query is left out (R8).
8. `collect` twice gives identical files. After the logs are deleted, `cg usage` prints the same table. When only a
   subagent's log is deleted and the main log grows, the old requests stay and the new ones are added; when only the main
   log is deleted, a subagent's requests keep their project. After a first run without a project, a `set-context` in the log
   gives the earlier requests their project in the next (K4).
9. A resumed session's repeated requests count once, with the first log present and deleted, and so does a compaction before
   the resume. A resume after a long pause shows as an idle rewrite in `cg usage` too (K6).
10. A session from a removed worktree is included; one from a neighbouring repository, also one named like a worktree, isn't
    (K5). A command run in a linked worktree uses the same record as the main checkout.
11. The hook returns within 100 ms with 1,000 logs waiting, and collects nothing within a day of a complete run (K7). A
    complete run for one config folder doesn't stop the one for another. After a failed run it waits an hour.
12. With a read-only record, `cg usage` exits 0 with the stored table and the sentence of U4.
13. Changing a price changes the cost of a stored session (P2). A fast request and one above a size limit get their own
    price.
14. By hand, in PR 1: on real logs of one workspace, how many sessions have a project (R7), as numbers only. Under 70%, the
    author asks before PR 2.
15. By hand, in PR 2: a week's total is within 2% of an independent sum of the same logs.
16. A session that runs over midnight is split between the two days, and `--since` leaves out the requests before it (U1).
    Its first request counts on the first day only, and an idle rewrite just after midnight is still found (K1).
