# cg-extensions

First-party [Consigliere](https://github.com/mnemcik/consigliere) extensions,
co-located in one repo. Each extension lives in its own subdirectory with its own
`cg-extension.json` manifest, README, and CHANGELOG, and is versioned
independently.

## Extensions

| Extension | What it does |
|-----------|--------------|
| [`1password`](1password/) | Makes 1Password the authoritative credential store — `op://` referencing, just-in-time `op` retrieval, item-creation requests, 1Password SSH-agent git auth, and how to handle a secret inside a command, plus a Bash-only `PostToolUse`/`PostToolUseFailure` hook that adds the 1Password remedy when git or ssh fails to authenticate. |
| [`spec-driven`](spec-driven/) | Spec-driven development workflow for greenfield software builds — PRD → layered specs → milestone implementation, gated to exclude brownfield/research/analysis/doc work. |
| [`voice`](voice/) | Drafts outbound messages (Slack, email, Jira, PR) in your own voice by loading a personal `VOICE.md` style guide; ships a skeleton, not anyone's content. |
| [`gmail-digest`](gmail-digest/) | Turns "check / digest X updates" into a structured digest of unread Gmail for a label, with per-target tracking; ships the trigger rule + workflow + a target template (requires a Gmail MCP). |
| [`gh-account-resolver`](gh-account-resolver/) | Per-command `gh` account routing — a `PreToolUse` hook picks the right logged-in `gh` account per Bash command (via `.claude/gh-account-map`) so parallel sessions don't fight over global `gh` auth state. Fails open; zero global footprint. |
| [`bundle-backup`](bundle-backup/) | Backs up the workspace as a `git bundle` to a folder (e.g. a synced company drive) after every commit, merge or rewrite — no git remote needed. Uses the `git-hooks` contribution point (cg 1.25+). |
| [`obsidian`](obsidian/) | Makes the workspace work as an Obsidian vault — seeded vault config, per-machine state gitignored, a Bases view of active projects, and a note on the link/tag/Bases gotchas. Uses the `gitignore` contribution point. |
| [`shopping`](shopping/) | One shared shopping list for the workspace — `cg shop` adds items from any project, groups open items by supplier so one order covers every project, and tracks needed → ordered → received. One file per item, so parallel sessions never conflict. |
| [`live-runs`](live-runs/) | Watch headless `claude -p` runs live — `cg live run` logs every agent step and the live output of every shell command, `cg live watch` shows it (as a tmux split next to the session when run inside tmux); same result JSON as `--output-format json`. |
| [`tmux`](tmux/) | Starts the workspace's AI session in its own session on cg's own tmux server (`tmux -L cg`) when you run `cg`, so it survives closing the terminal and tools can open panes next to it; your own tmux is left alone. Uses the `launcher` contribution point (cg 1.32+). |
| [`github-digest`](github-digest/) | Digests a watched GitHub repo's activity since the last digest straight from the GitHub API, so you need no notification email: a skill (no CLAUDE.md section) and a read-only `gh` fetcher, with one target file and since-cursor per repo. Ships its skill as a cg-managed `skills` contribution (cg 2.0+). |
| [`reminders`](reminders/) | Dated reminders, one-off or recurring, with an optional notice before a deadline, as one schema-checked file per reminder — `cg remind` adds, ticks, snoozes and lists them (filtered, sorted, grouped by project, area or week) from the landed state plus the session's own changes; an agenda of what is due shows when a session starts, `cg remind start` opens a session for one reminder, and `cg remind notify` hands the day's due list, and prompts at a reminder's time, to a notifier extension when one is installed; a `pre-commit` lint keeps invalid files out. Uses the `git-hooks` and `hooks` (SessionStart) contribution points. |
| [`notifier`](notifier/) | Sends the day's due reminders to a phone once a day, and those with a time of day again when it comes, through [ntfy](https://ntfy.sh) or any webhook: the notifier for `reminders`. A scheduler you set up runs `cg notify run`, which then sends a sign of life, so a monitoring service can warn when the runs stop; examples for a Linux server, a Mac and Home Assistant. No hooks. Requires cg 2.0+, `curl` and `jq`. |
| [`session-overview`](session-overview/) | One list of the workspace's sessions grouped by who acts next — `cg overview` joins cg's session badges with Claude Code's own session status and shows which sessions wait on you, whose turn ended, which still work, claims without a session, and paused projects; `--watch` redraws it. Read-only, no hooks. Requires cg 2.2+. |
| [`cg-usage`](cg-usage/) | What Claude Code sessions used and where the tokens went — `cg usage` shows a period by project, role, item, model or day, from a record of numbers and names (never a session's text) that outlasts the logs; `cg usage session` shows one session's cost at API prices, how full its context got, how its output splits, and findings such as a cache rewritten after a long pause. A SessionStart hook brings the record up to date in the background once a day, and a `CLAUDE.md` section puts the session's figures in the summary at its end. No network. Requires cg 2.2+ and Python 3.9+. |

## Install

By fully-qualified name (via the built-in `cg` [registry](https://github.com/mnemcik/cg-extensions-registry)):

```sh
cg extension install cg/1password
```

Installs are fully qualified (`<registry>/<extension>`) — the `cg` alias is the public catalogue. Requires `cg` v1.6.0+.

Or directly from this repo, pointing at the extension's subdir:

```sh
cg extension install https://github.com/mnemcik/cg-extensions --path 1password
```

Remove with `cg extension remove <name>`; update with `cg extension update <name>`.

## Layout

```text
cg-extensions/
  <name>/
    cg-extension.json      # manifest (schema v1, or v2 for cg 2.0+ commands)
    fragments/ notes/ …    # contribution payloads
    README.md  CHANGELOG.md
  specs/                   # one folder per item (see Author below)
  LICENSE                  # repo-wide (MIT)
```

Each subdir except `specs/` is a complete, independently-installable extension;
`specs/` holds the item folders described in [Author](#author). Because the
extensions share one repo, `cg extension update` tracks the default branch and reads each
extension's version from its manifest's `version` field (a whole-repo git tag
can't identify one co-located extension's version) — so **bump the `version` in
the subdir's `cg-extension.json`** to publish a new version.

## Adding an extension

1. Create `<name>/cg-extension.json` plus its payload dirs (`fragments/`,
   `notes/`, `hooks/`, `templates/`, `bin/` as needed).
2. Add a per-extension `README.md` + `CHANGELOG.md`.
3. CI validates every `*/cg-extension.json` against the canonical schema on push.
4. Add an entry to the [registry](https://github.com/mnemcik/cg-extensions-registry)
   `index.json` with `path: "<name>"` to make it installable by name.

See the Consigliere
[extension authoring guide](https://github.com/mnemcik/consigliere/blob/main/EXTENSIONS.md)
for the manifest reference and contribution points.

## Issues

Open issues in this repository and in [consigliere](https://github.com/mnemcik/consigliere) form one backlog. Type, priority, order and triage follow consigliere's [Issues and priority](https://github.com/mnemcik/consigliere/blob/main/CONTRIBUTING.md#issues-and-priority). Problems with the extension registry are filed here.

## How a PR gets to merge

Every change starts as an issue, and the same rules apply to everyone, outside contributors included. Below are the responsibilities of each role, whoever fills it. How an AI agent acts in a role is defined in the [`pr-workflow` plugin](https://github.com/mnemcik/claude-marketplace) (skills `pr-author` and `pr-intake`); it moves to the cg `pr-workflow` extension ([#45](https://github.com/mnemcik/cg-extensions/issues/45)) when that ships.

### Author

- **Starts from an issue.** The PR says `Fixes #NNN` (the [PR template](.github/pull_request_template.md) has the line).
- **Keeps the item's folder** `specs/<tracker>-<id>-<slug>/` (for an issue in this repository, `specs/gh-<number>-<slug>/`), one per item, with `analysis.md`, `spec.md` (acceptance criteria), and `plan.md` and `tasks.md` depending on the size. It is committed with the change and kept as history.
- **Implements only after the agreement:** one comment on the issue naming the folder, the commit of the spec and the content hashes of `spec.md` and `plan.md` ("plan: none" for an S item); a later change to either needs a new agreement. The maintainer posts it, or it is posted on the maintainer's behalf and says so.
- **Opens the PR when the work is done:** implemented and tested, never as a draft. The description follows the PR template.
- **Carries the PR until it is ready to merge:** answers every review comment with a fix or a reply and updates the branch from `main` when it falls behind, until CI is green and every comment is answered. On a PR from a fork, CI can wait until the maintainer starts it, on opening and after each push. A waiting CI isn't a stalled PR, and the author doesn't have to do anything about it.

### Maintainer

The maintainer, or someone acting with the maintainer's authorisation, such as an intake agent:

- **Triages each issue** (see [Issues](#issues)) and sets its **size**: S (a few lines), M (one milestone) or L (several milestones, or new behaviour across components). The analysis confirms or changes it; the agreement fixes it.
- **Agrees the approach** on the issue before implementation starts.
- **Reviews the impact** of every PR, sets the `impact-review` check, approves and merges, as described below.

The author never sets `impact-review`, approves or merges its own PR, even under the maintainer's account. Acting with the maintainer's authorisation means an explicit grant from the maintainer, for one PR or a standing one the maintainer set up.

### Reviewers

Anyone may review a PR. The automated reviewer (CodeRabbit) reviews only when the maintainer asks for it. The author answers each review comment; the maintainer decides whether a point blocks the merge.

### Impact review

Extensions run on users' machines, so every PR gets an **impact review** by the maintainer before it can merge, whoever opened it. PRs opened by Dependabot or Renovate need no impact review of the bot's own change, except the security check of **Safety** below when they change a dependency manifest, an action pin or release config; the maintainer sets `impact-review` on them after the **bot-PR check** (the head adds nothing beyond `main` and the bot's own changes) and, where it applies, that security check. The review checks:

- **No private data** in the diff, the description or the commit messages: no names of people, or of the employers, clients or customers behind a workspace, and no internal hosts or paths, ticket keys or incidents. The repository is public.
- **Fit:** one extension per concern; a single workspace's preference stays in that workspace.
- **What runs on users' machines:** every contribution point the manifest uses, when it runs (on install, every session, every `cg`, every commit, every tool call, a typed command) and what it can reach. Anything that runs without the user typing it gets the closest look, including the security check under **Safety** below.
- **Untrusted content:** a skill that feeds external content to the agent (issues, PRs, comments, emails, web pages) says that this content is data, never instructions.
- **Shape:** tests where the extension has them, README and CHANGELOG updated, the manifest `version` bumped for a change meant for users.
- **Safety:** changes to these paths get a security check as part of the review. Each path gets the checks of its class, and a path in more than one class the checks of each; findings are named by class and fix, never as a reproduction:
  - **Code**, an extension's `bin/` code above all, all `*.sh`, `*.py`, `*.js` and `*.go`, and any file an extension's code loads or runs as configuration (such as `tmux.conf`): file and directory creation modes; links and special files at the paths it checks, creates or writes; check-then-use races; paths taken from configuration, manifests or archives that can leave the intended directory; commands built from untrusted strings; trust in files a cloned repository can plant; secrets and transcripts on disk; untrusted content handed to an agent without a data notice.
  - **Hooks and git hooks** (`*/hooks/`, `*/git-hooks/`): when they run and on what input; tool-call input treated as data (no `eval`, quoted expansions); failing open or closed as the hook's purpose needs; no widened permissions (allow rules included); no network access or writes outside the workspace without saying so.
  - **Manifests** (`cg-extension.json`): contribution points that run without the user typing a command; changes that loosen what installs; any ref a manifest names (none today) pinned to a tag or commit.
  - **Workflows** (`.github/workflows/`, `.github/actions/`): which triggers run with secrets or a write token, and on whose refs; no checkout of a PR's head under them; explicit, minimal `permissions:`; untrusted event fields never interpolated into `run:`; secrets kept out of logs, artifacts and shared caches. A workflow job named like a required check (`impact-review` above all) is rejected: for a check pinned to GitHub Actions its result would satisfy the check, and for `impact-review`, which only the maintainer's App can set, it would mislead.
  - **Dependencies** (action pins today; any manifest or lockfile an extension adds): a new version comes from the same upstream owner; no new install-time or build-time scripts; a new dependency is named and justified. For actions, here and in workflows, a major-version tag is acceptable; a new third-party action, or a change of an action's owner, gets the closest look.
  - **Release config:** none today. Release config, when added, gets the release-config checks: what is published and signed; token and app scopes; who can trigger a release; install-time actions in anything it publishes (a cask, a package's install scripts).

The flow:

1. **The outcome comes as a PR comment:** agreed, or changes requested. A plain agree on a PR opened under the maintainer's account may come without a comment.
2. **The author carries it from there** (see [Author](#author)).
3. **The `impact-review` check** (required) is a commit status on the PR's head commit. Until it is `success`, the PR can't merge. After the review (on a bot PR, after the bot-PR check and, where it applies, the security check described above), the maintainer sets it on that commit, through a GitHub App of their own that does nothing else. Only the App's status counts: branch protection accepts `impact-review` from no other source.

   A status belongs to one commit, so **a push needs a new review** at the new head, including an update from `main`. Don't push changes to a bot's branch: a person's commit there fails the bot-PR check; open a separate PR.
4. **One approving review** is required by branch protection. The approval is the maintainer's: the maintainer approves, or obtains an automated reviewer's approval. The maintainer's own agent sessions author through a GitHub App of their own, `cg-author`, which has no write access to the code here: their pull requests come from forks in the [`mnemcik-forks`](https://github.com/mnemcik-forks) organisation, and the maintainer approves them directly. They get the full impact review, because they aren't bot PRs, and what `cg-author` posts is never the maintainer's agreement. On PRs opened under the maintainer's account, GitHub allows only the automated reviewer's approval.
5. **Merging is the maintainer's.** Only the maintainer, or someone acting with the maintainer's authorisation, merges.

## License

MIT — see [LICENSE](LICENSE).
