# Analysis — #97: a record of what each session used

Written against `main` @ `ff7b7ed`, 2026-12-28. Size **L**, three pull requests ([plan.md](plan.md)).

## Problem

Nobody can see what a workspace's sessions used, what they were for, and where the tokens went, unless someone rebuilds it
by hand from Claude Code's logs. Those logs are deleted after 30 days by default (`cleanupPeriodDays`), so older periods
can't be compared at all.

## What exists

| Fact | Source |
|---|---|
| The logs hold every request with its token kinds (input, cache write by lifetime, cache read, output with its thinking part), the session's name and role, subagents and compactions | The look-back comments on #97; the thinking part from this session's own log (Claude Code 2.1.358) |
| One request can span several log lines, and a resumed session's new log can repeat earlier requests (1.9% of cost) | Comment on #97 |
| **What a session was for can be read back too.** `cg session set-context --area … --project …` is a command in the log, with its result. A comment on the issue says the logs don't hold this | Tested on one session's log: role, area and project came back right |
| The badge file can't serve as the source: cg deletes it when a session ends cleanly | consigliere `internal/session/end.go` |
| A text search for the command isn't enough: the test script, whose source mentions it, matched itself | The same test |
| `pr-usage` in claude-marketplace reads the same logs, for the PR flow's three roles only, and keeps nothing | `plugins/pr-workflow/bin/pr-usage`, `lib/usage.jq` |
| The weekly limit follows API prices, with cache reads at 0.05 of the input price for Opus 5.5 and 5.6 | Correction comments on #97 and mnemcik/claude-marketplace#89 |

The 30 days come from a message in the installed Claude Code 2.1.358.

**Not checked:** Claude Code's documentation pages (the author's sandbox doesn't reach them); how often sessions in general
run `set-context` in a readable form, since only this session's log was opened. PR 1 measures the second before PR 2 builds
on it.

## Options

**Recommended: a new extension, `cg-usage`, that reads the logs and keeps numbers.** No work during a session: a daily
collection in the background, started by a SessionStart hook, adds one line of numbers per request to a file per session. A missed day
costs nothing, because the logs stay for weeks.

- *Why not extend `session-overview`:* it shows live sessions, writes nothing and has no hooks, by design. A record needs
  storage and a hook, so everyone who wants the overview would get both.
- *Why not extend `pr-usage`:* it belongs to the PR flow and its questions (review rounds, room after the start). Most
  sessions here aren't part of the flow. It stays as it is; its rules for turns and idle rewrites are reused, with one difference (R5).
- *Why the name:* cg's own extensions get names that start with `cg-` (mnemcik/consigliere#440), so this one needs no rename
  later.

**Why a line per request and not totals per session:** totals can't be split by day, project or price later, and once the logs
are deleted nothing repairs that. A price has already been corrected once on this issue.

**If too few sessions have a project** (criterion 14): the collection could also read the badge of a session that is still
open, or ended with unsaved work, since cg keeps those.

**Runner-up: hooks that write as the session runs** (`Stop`, `SessionEnd`). They run in every session and on every turn, and
a session that is killed leaves a hole. It would win if the logs lost their token lines.

**Not proposed: a status-line recorder.** Only the status line receives the 5-hour and weekly meters, and an extension can't
add to it yet (mnemcik/consigliere#352). Cost at API prices stands in for the weekly share.

## Related issues

Searched 2026-12-28 in cg-extensions, consigliere, cg-extensions-registry and claude-marketplace: the titles of all open
issues and of those closed since 2026-09-29, a text search over all issues (token, usage, context, cache, cost, status line,
transcript, stop hook, efficiency, session record), and the links between them. No other tracker was searched.

| Issue | In common | What happens to it |
|---|---|---|
| mnemcik/consigliere#349 regular how-we-work review | Needs these numbers as an input | Its own item; reads `cg usage --json` |
| mnemcik/consigliere#350 model and effort per kind of task | Needs cost per role and model to compare | Its own item; `--by model` and `--by role` give it |
| mnemcik/consigliere#418 sessions outlive their work | Re-reading a large context is one of the figures | Its own item; the record measures a change |
| #119 idle sessions lose their cache | Idle rewrites are one of the figures | Its own item; the record measures a change |
| mnemcik/consigliere#263 what context a session loads | Also about context, but by file | Its own item; here only the size of the first request |
| mnemcik/consigliere#352 extensions on the status line | The only way to the limit meters | Its own item; the meters wait for it |
| mnemcik/consigliere#361 exit criteria for wrap phases | Also changes `/wrap` | Its own item; nothing here changes the wrap skill |
| mnemcik/consigliere#267 insight drafts pile up | One more draft per session would add to it | Its own item; the reason for decision 2 |
| mnemcik/consigliere#204 a missed `set-context` is silent | Such a session has no project here either | Its own item; the report shows how much has no project |
| mnemcik/consigliere#440 names of cg's own extensions | The name | Its own item; followed |
| mnemcik/claude-marketplace#89 cost of the PR flow (closed) | `pr-usage`, the prices | Outcome kept |
| mnemcik/claude-marketplace#76 review of a finished batch | Needs cost per item | Its own item; `--by item` gives it |
| mnemcik/claude-marketplace#88, #54, #115 there: rotation, interruptions, review rounds | Their effect shows as cost | Their own items, unchanged |

## Decisions for the owner

1. **A new extension?** Yes, `cg-usage`.
2. **What `/wrap` does with it.** Figures in every wrap's summary, and a draft insight only when a finding is named. The
   request was an insight at every wrap; the figures of every session are kept in the record anyway, and a draft without a
   finding would only add to the pile (mnemcik/consigliere#267).
3. **Where the record lives.** Per machine, outside the repository. It isn't committed, so two machines have two records.
4. **The limit meters.** Left out until an extension can add to the status line.
