# Spec — #82: `notifier`, the first notifier for `cg/reminders`

Size **M** (plan: [plan.md](plan.md)). Analysis: [analysis.md](analysis.md), its six decisions confirmed in
https://github.com/mnemcik/cg-extensions/issues/82#issuecomment-7969281038. Written against `main` @ `45e190a`
(`reminders` 0.3.0) and cg 2.6.2. Where this spec and the analysis differ, this spec holds; the differences are in
[Check of the analysis](#check-of-the-analysis-2026-12-22).

A new extension, `notifier`, sends the day's due reminders to a phone once a day, through [ntfy](https://ntfy.sh) or
any webhook. A scheduler the user sets up runs `cg notify run` every hour of the day; the first run that succeeds
delivers, later ones find the day already sent. After every successful run it sends a sign of life, so a monitoring
service can warn when the runs stop.

## Check of the analysis (2026-12-22)

`main` has not changed since the analysis, and the Notify interface it builds on is the same. These points changed:

| # | The analysis said | Now | Why |
|---|---|---|---|
| D1 | After a pull, `cg init` restores a missing extension in the checkout, which must stay clean (an assumption to confirm) | The restore runs in a throwaway clone, **before** the checkout moves (P4–P6) | **The assumption is false** (cg 2.6.2, tried in a scratch workspace). In an existing workspace `cg init` does nothing; `cg init --force` restores, but rewrites cg's own files and always leaves `CLAUDE.cg-template.md` behind, so every later pull would refuse. Trees live in a store shared by the machine, so a restore in another clone serves the checkout too. Moving the checkout first would also be a trap: if the restore then failed, `cg notify` itself could be missing and no later run could repair it |
| D2 | Heartbeat fields `interface`, `version`, `date`, `due`, `exit`, `output` | Without `exit` and `output` | `exit` would always be 0. `output` would send a line of program output to a monitoring service that stores it, and nothing reads it |
| D3 | The body goes through a mode-600 temp file | No temp file: the body on `curl`'s stdin, URL and token on a second pipe (`-K`) | Tried with macOS's bash 3.2 and curl 8.14. The notifier itself writes nothing secret or private to disk (`cg remind notify` keeps its own scratch file, as today) |
| D4 | `--no-auto-update` on each cg call | `CONSIGLIERE_AUTO_UPDATE=0` in the environment | Also covers the cg calls `cg remind notify` makes itself |
| D5 | Needs bash and `curl` | Also `jq` | See Q2 |
| D6 | After a failed restore, nothing is sent | The notice is still sent, with the versions already there; the run counts as failed (R3) | cg restores all missing extensions or none, so one unreachable extension that has nothing to do with reminders would silence them. The list is current: the fetch came before. In a workspace that lands locally it isn't, so there nothing is sent |
| D7 | The server installs cg from the release tarball and runs `cg update upgrade` weekly | It installs cg with `install.sh`, which checks the same checksums (O4) | `cg update upgrade` replaces only a cg that `install.sh` installed. For any other it prints a hint and exits 0, so the weekly job would look healthy and never update |
| D8 | A bad setting shows when something is sent | `run` checks the settings first | Otherwise a wrong setup looks healthy until the first day something is due |

Also confirmed: a failed restore (extension repository unreachable, or a newer cg required) exits non-zero and removes
the trees it fetched, so the next run tries again; the restore works the same with cg 2.0.0. On ntfy, a message over
4,096 bytes becomes an attachment, headers may be UTF-8, and a user can be limited to publishing to one topic
(https://docs.ntfy.sh/publish/, https://docs.ntfy.sh/config/). Healthchecks accepts a POST with a body and stores it,
and answers 200 for an unknown check ID (https://healthchecks.io/docs/http_api/). All read 2026-12-22.

## Related issues

Searched 2026-12-22: open issues in the four repositories of the backlog, and issues closed since 2026-12-01 (in this
repository, the latest closed ones). None duplicates this item.

| Issue | Relation |
|---|---|
| https://github.com/mnemcik/consigliere/issues/138 (closed) | Origin: reminders without delivery, a notifier behind an interface |
| https://github.com/mnemcik/cg-extensions/issues/96 | Two overlapping `cg remind notify` runs can both send. Stays there; the shipped examples never overlap runs |
| https://github.com/mnemcik/cg-extensions/issues/91 (PR #121, open), https://github.com/mnemcik/cg-extensions/issues/120 | A failed read in `reminders` can look like success. `run` accepts the due count only as one JSON array, so an empty answer fails the run with or without that fix. No order needed |
| https://github.com/mnemcik/cg-extensions/issues/105, #115, #117, #118 | Time of day, routines, advance notice, seasons. They change what `reminders` puts in the payload; the notifier passes it on. Clock-bound reminders (#105) would need more than one delivery a day: a change of the interface first |
| https://github.com/mnemcik/cg-extensions/issues/104, #107 | Other content worth pushing (weekly preparation, morning news). The interface names its `sender`, so another sender could use the notifier later. Not in this item |
| https://github.com/mnemcik/consigliere/issues/440 | cg's own extensions get a claimed name prefix, not chosen yet. See Q3 |
| https://github.com/mnemcik/consigliere/issues/373, https://github.com/mnemcik/consigliere/issues/236, https://github.com/mnemcik/consigliere/issues/308 | An extension can't declare the interface it implements, the extension it needs (`reminders`), or its tools (`jq`, `curl`). The README states them; `run` fails with a clear message |
| https://github.com/mnemcik/consigliere/issues/306, https://github.com/mnemcik/consigliere/issues/281 | Limits of cg's restore and store. #306 doesn't bite here: the throwaway clone's files don't matter, only the tree. #281: old trees stay on the trigger machine |
| https://github.com/mnemcik/consigliere/issues/239, https://github.com/mnemcik/cg-extensions/issues/40 | Windows can't run extension commands yet, and platforms aren't declared anywhere. The README says macOS and Linux; Windows receives only |
| https://github.com/mnemcik/cg-extensions/issues/33, #114, #73, https://github.com/mnemcik/cg-extensions-registry/issues/40 | Who updates the registry and how. Until settled: a registry PR after the merge, as for `reminders` |

## The extension

- **E1** Folder `notifier/`: `cg-extension.json` (manifest 2, name `notifier`, version `0.1.0`, no `requires`),
  `bin/cg-notify` (bash 3.2 or later), `README.md`, `CHANGELOG.md`, `examples/`, `tests/run.sh`.
- **E2** It contributes exactly two commands, `notify send` and `notify run`, both served by `cg-notify`. No hook,
  CLAUDE.md section, note or skill: nothing runs unless the user types it or schedules it.
- **E3** Needs `cg` on `PATH`, `reminders` 0.3.0 or later in the same workspace, `git`, `curl` and `jq`. macOS and
  Linux.

## Settings

- **S1** Six settings, each from an environment variable, or else from a file in
  `${XDG_CONFIG_HOME:-~/.config}/cg-notifier/`:

  | Variable | File | Value |
  |---|---|---|
  | `CG_NOTIFIER_DESTINATION` | `destination` | `ntfy` or `webhook`. Required |
  | `CG_NOTIFIER_URL` | `url` | For `ntfy` the topic's URL (`https://ntfy.sh/<topic>`), for `webhook` the address to call. Required |
  | `CG_NOTIFIER_TOKEN` | `token` | Sent as `Authorization: Bearer <token>`. Optional |
  | `CG_NOTIFIER_DETAIL` | `detail` | `titles` (default) or `counts` |
  | `CG_NOTIFIER_HEARTBEAT_URL` | `heartbeat-url` | Where the sign of life goes. Optional |
  | `CG_NOTIFIER_FAILURE_URL` | `failure-url` | Where a failed run is reported. Optional |

- **S2** A variable that is set wins over the file, also when empty (empty means not configured). A file holds the
  value on one line; a final line ending is ignored, and more than one line is an error.
- **S3** The folder may be missing when variables give every required value. If it is there, it must be a real folder
  (no link), the user's own and not writable by group or others. A file must be a regular file (no link), the user's
  own, with no permission for group or others. Otherwise it is refused, not read.
- **S4** A URL must start with `http://` or `https://`. A URL or token with a space, a control character, `"` or `\`
  is refused, so a value can't add options to `curl`'s configuration; `curl` takes `[`, `]`, `{` and `}` literally
  (`--globoff`), so one URL is always one request.
- **S5** Settings are never read from the workspace, so a pulled commit can't redirect the notices.
- **S6** Every settings error names the setting, never its value.

## `cg notify send`

The notifier side of the [Notify interface](../../reminders/README.md#notify-interface).

- **N1** Reads stdin to its end. Anything but one JSON object with `interface` `cg-notify`, `version` 1 and text
  values in `date`, `title` and `text` is refused: exit 1, no request. Unknown fields are ignored.
- **N2** With `detail` set to `counts`, a payload whose own `detail` isn't `counts` is refused the same way, so titles
  can't leave even when `cg remind notify` is run by hand.
- **N3** `webhook`: one POST of the payload, byte for byte, as `application/json`.
- **N4** `ntfy`: one POST to the topic's URL with `X-Title` set to `title` (control characters as spaces, `"` and `\`
  escaped for `curl`) and `text` as the body.
- **N5** An `ntfy` body is at most 4,096 bytes. A longer `text` keeps as many whole lines from the start as fit
  together with a last line `+N more (cg remind today)`, N being the lines left out; overdue reminders come first in
  the payload, so they are kept first. When not even the first line fits, only that last line is sent.
- **N6** Exit 0 only on a 2xx answer. Any other answer (redirects aren't followed), a connection error, or 30 seconds
  without a finished answer: exit 1. stderr then says `HTTP <status>`, or what went wrong by `curl`'s exit code, never
  `curl`'s own message, which can name the host.
- **N7** Every request, those of `run` included: the URL and token reach `curl` only through a pipe, the body through
  stdin; the user's `.curlrc` is not read; only http and https; 30 seconds at most; the answer's body is discarded.
  Settings and payload never go through a here-document or here-string, which bash 3.2 writes to a temp file.

## `cg notify run [--pull]`

What the scheduler calls. It works in the workspace cg served it from (`CG_EXTENSION_WORKSPACE`), with `CG_WORKSPACE`
unset for the calls it makes, so no other workspace answers them.

- **R1** The day is fixed at the start (`CG_REMIND_TODAY` if set, else today) and passed to every `cg remind` call.
- **R2** Checks: `cg`, `git`, `curl`, `jq` present, settings valid. A failure here fails the run, also on a day with
  nothing due.
- **R3** With `--pull`, brings the checkout up to date (P1–P6). A refusal or a failed fetch fails the run and nothing
  is sent: an old list could name what is already done, and would use up the day's one notice. A failure **after** the
  fetch (P4 or P6) also fails the run, but R4 and R5 still happen, with the extension versions already there: `cg
  remind` reads the fetched `origin/<branch>`, so the list is current. The exception is a workspace that lands locally
  (`worktree.landingStrategy` `local`): there the list moves only with P6, so nothing is sent.
- **R4** Reads the number due: the length of the one JSON array `cg remind today --json` prints. A failure fails the
  run, but R5 still happens: the notice matters more than the count.
- **R5** Runs `cg remind notify`, with `--counts` when `detail` is `counts`, and passes its output on.
- **R6** The run **succeeded** when R2–R5 did, `cg remind notify` exited 0, and it didn't print the line `no notifier
  installed`.
- **R7** Succeeded, with a heartbeat URL: one POST of
  `{"interface":"cg-notify-heartbeat","version":1,"date":"<day>","due":<N>}` as `application/json`. Without a
  heartbeat URL: one line on stderr says that nobody will notice when the runs stop.
- **R8** Failed, with a failure URL that can be read: one POST with an empty body, on every failed run. Never a
  heartbeat, and nothing to the destination. A failure report that fails is itself reported on stderr.
- **R9** Exit 0 when the run succeeded and the heartbeat, if configured, got a 2xx; 1 otherwise; 2 on a usage error. A
  heartbeat that fails sends no failure report (the run itself worked; the monitor notices the missing heartbeat).
  When the `cg-notify` process of a run gets `SIGINT`, `SIGHUP` or `SIGTERM`, it starts no further step (heartbeat and
  failure report included), ends the step under way, removes the temp folder and exits 130, 129 or 143. Only the
  fast-forward (P6) is left to finish first: it is short and local, and cut off it could leave the checkout looking
  changed. A request already being sent may still arrive, and a notice may then come again with the next run: `cg
  remind notify` runs its sender in a process group of its own, so `run` can't promise more.
- **R10** All cg calls run with `CONSIGLIERE_AUTO_UPDATE=0`; nothing in a run waits for input (stdin is empty, git
  asks for no password, and ssh runs in batch mode unless `GIT_SSH_COMMAND`, `GIT_SSH` or `core.sshCommand` is set,
  which are kept).

### `--pull`

- **P1** Refused, naming the reason, unless: the checkout is on the landing branch (`worktree.landingBranch` in
  `.cg.json`, else `main`); it has no local change or untracked file; it has a remote `origin`; and it isn't a shallow
  clone. A landing branch name with anything but letters, digits, `.`, `_`, `/` and `-`, or starting with `-`, is
  refused, as `cg remind` does.
- **P2** Fetches the landing branch from `origin` into `refs/remotes/origin/<branch>`, by an explicit refspec: that is
  what `cg remind notify` reads, unless the workspace lands locally, when it reads the branch P6 moves. Already there:
  done. Not a fast-forward (local commits): refused.
- **P3** When `.cg.json` is the same in both commits, goes to P6.
- **P4** Otherwise it first makes sure this machine has the extension versions the new commit records: it clones the
  checkout locally into a new private temp folder, checks out the new commit there, and runs `cg init --force` in it.
  An entry without a recorded commit (from before cg's extension store) can't be restored this way, and `cg init`
  would quietly install its latest version. It is looked for before `cg init` runs: the run fails, naming it and `cg
  extension update <name>` as the fix, to run in a normal session.
- **P5** The temp folder is removed when the run ends, also on failure or on Ctrl-C, `SIGHUP` or `SIGTERM`. If P4
  fails, the checkout stays where it was, still working with its old versions, and the next run tries again.
- **P6** Fast-forwards the checkout.

A pull runs extension code the landing branch names, as every checkout of the workspace does. Who can push there can
run code on the trigger machine; the README says so.

## Documentation

- **O1** `README.md`: what it does; settings; both destinations; what each sends where (O3); the trigger; noticing
  failures; limits; trying it by piping a sample payload into `cg notify send`.
- **O2** `examples/`: systemd services and timers, a `launchd` plist, a Home Assistant automation. Placeholders only.
  The timers run hourly from 07:00 to 21:00 in the workspace's folder. Both set `PATH` (their default has no
  `~/.local/bin`) and `CONSIGLIERE_AUTO_UPDATE=0`. The systemd units are system units with `User=`, so nobody has to
  be logged in, and a run is stopped after 10 minutes. Paths in them are absolute placeholders: `~` isn't expanded
  there, and systemd's `%h` is root's home in a system unit. A second service and timer run the weekly `cg update
  upgrade`.
- **O3** Privacy, stated plainly: with `titles`, summaries and project names go to the destination; on ntfy.sh anyone
  who knows the topic name can read it, so it must be long and random, or protected by a token; on a self-hosted
  server an iPhone's wake-up carries only a message ID through the upstream; the heartbeat tells the monitoring
  service the day and the number due.
- **O4** Linux server: download cg's `install.sh`, read it, run it with its default folder (it checks the release's
  checksums; a cg under `/usr/local` counts as Homebrew's and isn't upgraded); clone with a read-only deploy key (a
  full clone); restore the extensions once the way P4 does (the exact commands); the timer with `--pull`; the weekly
  `cg update upgrade` timer, and the same command when a run says an extension needs a newer cg. An extension from a
  private repository needs credentials there too. Never pull by hand there: a run restores only what its own pull
  brings. After a hand pull, or if cg's extension store is lost, the restore commands are the repair. After a power
  loss, or when the service is stopped (reboot, time limit), in the middle of an update, runs may refuse because the
  checkout looks changed; the README gives the commands that remove a leftover git lock, once no git runs there, and
  reset the checkout to `origin/<branch>`, for a checkout nobody works in. A pulled commit that removes `notifier`
  ends the runs; the missing heartbeat shows it.
- **O5** Mac: the plist, without `--pull` when the workspace is worked on there. A laptop sets no failure URL, because
  it often wakes before the network is up.
- **O6** ntfy: subscribing on Android, iPhone, and macOS and Windows through the web app; self-hosted: `deny-all`, a
  user limited to publishing to the topic with its own token, `upstream-base-url` for iPhones.
- **O7** Noticing failures: with Healthchecks, the check's URL as heartbeat and `<URL>/fail` as failure URL, a cron
  schedule matching the timer, with grace time. With Home Assistant, one queued automation that tells push and
  heartbeat apart by `interface` and takes failures on a webhook ID of their own, remembers the last pushed day, and
  warns once a day when something was due and nothing was pushed. When to warn: a server after about 2 hours of
  silence within the day's window, a laptop after a whole day.
- **O8** Home Assistant answers 200 even for a wrong webhook ID, so a delivery there proves nothing; the "last pushed"
  check does.
- **O9** Root `README.md`: a table row for `notifier`. `reminders/` isn't changed.

## Acceptance criteria

`tests/run.sh` shows A1–A19, against a local HTTP listener, scratch repositories, a real cg and a temporary
configuration folder; a wrapper on `PATH` records `curl`'s arguments. It runs in CI on macOS and Ubuntu.

- **A1** WHEN `cg remind notify` runs with something due and destination `webhook`, THEN the listener gets one POST
  whose body equals the payload byte for byte, the command exits 0, and a second run sends nothing.
- **A2** WHEN the destination is `ntfy`, THEN one POST reaches the topic's path with the title in `X-Title`, the text
  as body, and the Bearer token when one is set (none otherwise).
- **A3** WHEN the text is longer than 4,096 bytes (also with multi-byte characters around the limit), THEN the body is
  at most 4,096 bytes, whole lines from the start, and its last line counts the lines left out. Text of exactly 4,096
  bytes is sent whole.
- **A4** WHEN the destination answers 302, 403 or 500, refuses the connection, or doesn't answer in time, THEN `send`
  exits 1 with the status or the reason on stderr and no host name, the day isn't recorded, and the next run sends.
  (The time limit can be shortened for tests.)
- **A5** WHEN stdin is empty, not JSON, two objects, another `interface`, or `version` 2, THEN `send` exits 1 without
  a request.
- **A6** WHEN `detail` is `counts`, THEN `run` delivers counts, no request holds a title, and `cg remind notify` by
  hand without `--counts` fails without a request.
- **A7** WHEN a required setting is missing, a value is invalid (S4), a file holds two lines, or a file or the folder
  fails S3 (each case), THEN `send` and `run` exit 1 without a request to the destination, naming the setting and not
  its value.
- **A8** WHEN any test has run, THEN no URL and no token appeared in a recorded `curl` argument or in any output, and
  no file with payload text was left. The script holds no here-document or here-string (checked in its source).
- **A9** WHEN a run succeeds (sent, already sent, or nothing due), THEN one heartbeat with exactly the four fields of
  R7 arrives, `due` is right, and `run` exits 0.
- **A10** WHEN `cg remind notify` fails, or prints `no notifier installed`, or a tool of R2 is missing (except
  `curl`), or a setting other than the failure URL is invalid, or the pull is refused or fails, or `today --json`
  fails or prints nothing, THEN no heartbeat is sent, one empty POST goes to the failure URL, and `run` exits 1. After
  a refused pull or a failed fetch nothing is sent to the destination; after a failed `today --json` the notice still
  is.
- **A11** WHEN the heartbeat fails, THEN `run` exits 1 and sends no failure report. WHEN no heartbeat URL is set, THEN
  `run` says so on stderr and exits by the run's result.
- **A12** WHEN `run --pull` runs behind `origin` with an unchanged `.cg.json`, THEN the checkout is fast-forwarded and
  the new reminders are in the notice.
- **A13** WHEN the pulled commit records a newer extension version this machine doesn't have, THEN after the run the
  checkout is at that commit, `git status` is clean, the new version runs, and no temp folder is left.
- **A14** WHEN that version can't be fetched, or needs a newer cg, THEN the checkout doesn't move and stays clean, the
  notice is sent once with the fetched reminders, the run exits 1 with a failure report and no heartbeat, and once the
  cause is gone the next run succeeds. In a workspace that lands locally, nothing is sent and the day isn't recorded.
  An entry without a recorded commit fails the run the same way, named together with its fix, and `cg init` isn't run.
- **A15** WHEN the checkout has a local change, an untracked file or a local commit, is on another branch, has no
  `origin`, is shallow, or names an invalid landing branch, THEN `run --pull` refuses, naming the reason, and the
  checkout doesn't change.
- **A16** WHEN the `cg-notify` process gets `SIGTERM`, or its process group `SIGINT`, during the restore, THEN it
  exits 143 or 130, no request is made, `cg init` has ended, the temp folder is gone and the checkout is unchanged.
  WHEN it gets `SIGTERM` while `cg remind notify` waits for a slow destination, THEN it exits 143 and sends no
  heartbeat and no failure report. WHEN it gets `SIGTERM` during the fast-forward (made slow by a `git` wrapper), THEN
  the fast-forward completes, `git status` is clean, it exits 143 and no request is made.
- **A17** WHEN the environment has a proxy-setting `.curlrc`, a `[`…`]` or `{`…`}` URL, or another workspace in
  `CG_WORKSPACE`, THEN `.curlrc` has no effect, exactly one request is made, and the run serves its own workspace.
- **A18** WHEN a variable is set but empty, THEN it overrides its file (no token sent, no heartbeat sent). WHEN
  `.cg.json` or a file in the workspace holds notifier settings, THEN they have no effect. WHEN `run` gets an unknown
  argument, THEN it exits 2.
- **A19** WHEN `run` calls cg or git, THEN `CONSIGLIERE_AUTO_UPDATE` is `0`, stdin is empty, git's prompt is off, and
  a `core.sshCommand`, `GIT_SSH_COMMAND` or `GIT_SSH` the user set is used unchanged (fake `cg` and `git` record it).
- **A20** The manifest declares exactly `notify send` and `notify run` and passes CI's `manifests` job;
  `reminders/tests/run.sh` passes and `reminders/` is unchanged.
- **A21** The README covers O1 and O3–O8, checked point by point in the PR.
- **A22** By hand before the PR: O4's steps in a fresh Linux container, from installing an older cg to a delivered
  notice, `cg update upgrade` really upgrading it; both systemd services started there as the unprivileged user;
  `plutil -lint` on the plist; the automation loaded in a Home Assistant container, where the push, heartbeat and
  failure requests each reach their own branch. The PR says what was not tried (a real phone, Healthchecks), unless
  the owner tries it.

## Out of scope

Installing or changing schedulers; several destinations at once; Apprise and other channels; Windows as the trigger
machine; delivery receipts; #96's lock; reminders that tick themselves off (decision 6); the extensions' name prefix.

## Questions for the owner

- **Q1** The restore in a throwaway clone (D1)? **Proposed: yes.** Decision 5 stays as agreed: the server pulls, and
  extension updates reach it. Only the way changes, because the assumed one doesn't work. The alternative is a new cg
  command that restores extensions without touching the workspace: cleaner, but it makes this item wait for a cg
  release. It can replace P4 later.
- **Q2** May the extension need `jq`? **Proposed: yes.** `live-runs`, `session-overview` and the `1password` hook
  already use it (`reminders` avoids it on purpose); recent macOS ships it and Linux distributions package it. Without
  it, the extension needs its own JSON reader in awk.
- **Q3** Name `notifier`, although https://github.com/mnemcik/consigliere/issues/440 will give cg's own extensions a
  prefix? **Proposed: yes, and rename it with the others there.** The prefix isn't chosen, and waiting for an L item
  would hold this one back. The command names don't depend on it.
- **Q4** When only the restore of extensions fails, still send the day's notice and count the run as failed (D6)?
  **Proposed: yes.** The analysis sent nothing then; the monitor still warns either way.
- **Q5** The heartbeat without `exit` and `output` (D2)? **Proposed: yes.**
