---
title: "Analysis — Phone notification for cg/reminders: a notifier behind the notify interface"
created: 2026-12-11
item: "https://github.com/mnemcik/cg-extensions/issues/82"
depth: full
change_size: M
verdict: proceed
---

# Analysis — Phone notification for cg/reminders: a notifier behind the notify interface

## Question

`cg/reminders` shows what is due only when an agent session starts. On a day the owner opens no session, nobody tells them what is due, and an overdue reminder waits for the next session. Since 0.3.0 the sender side of the delivery exists (`cg remind notify` and the published "Notify interface"), but no extension implements the notifier side, so `cg remind notify` prints `no notifier installed` in every workspace. This affects every workspace that keeps recurring or date-critical reminders (daily or weekly routines, deadlines) and wants them outside a session. The users differ in where they want the notice: an Android phone or an iPhone, a Mac or a Windows desktop, with or without a home-automation system, on a hosted service or one they run themselves.

This is a **"how" item**. The need was agreed when the issue was triaged (Feature, Medium, size M, approved by the owner in the issue's comments). What's open is how the first notifier works: which push channel, where its daily trigger runs, how a dead trigger is noticed, credentials and privacy (the issue's five open questions). Revised 2026-12-11 after the owner asked for a notifier that isn't tied to one push service and reaches iOS, macOS and Windows as well as Android (Q→A log): the first draft recommended a Home Assistant-only notifier.

## Current state (evidence)

**The sender side is done.** The notify contract is in `reminders/README.md:86–138` (0.3.0, merged as `78c5a07`; this branch is based on `45e190a`):
- A notifier is the one installed extension that declares the command `notify send`. cg's command ownership allows at most one per workspace (`reminders/README.md:97`).
- When something is due, `cg remind notify` runs `cg notify send` from the workspace root with one `cg-notify` v1 JSON object on stdin: `date`, `title`, `text`, `items`, `detail` (`reminders/README.md:99–128`). When nothing is due, **no call is made and the exit code is 0** (`reminders/README.md:99`).
- Exit 0 from the notifier means delivered. Anything else, or the 60 s limit, means not delivered, and nothing is recorded, so the next run sends again (`reminders/README.md:130`).
- A delivered day is recorded once per machine and repository (`notified-<date>` under the git common dir); a later run that day prints `already sent` (`reminders/README.md:132`).
- The payload is built from the **landed ref only**, and `cg remind notify` never fetches. A trigger on another machine has to fetch first (`reminders/README.md:134`).
- **Not in the contract, so it's the notifier's job:** when and where the trigger runs, the push service and its credentials, and telling the owner when the trigger or delivery has stopped (`reminders/README.md:136`).
- `--counts` sends counts only (no titles, no `items`) for privacy (`reminders/README.md:126`).

**Current behaviour:** with no notifier installed, `cg remind notify` → `no notifier installed`, exit 0 (`reminders/README.md:97`). Delivery outside a session doesn't exist.
**Expected behaviour:** an installed notifier and a daily trigger put the day's due list on the owner's phone once a day. A failed delivery is retried the same day, and a dead trigger is noticed.
**Unchanged:** `cg/reminders` itself (the contract, the payload, the once-a-day record, the session agenda). Workspaces without a notifier behave as today.

**Facts about the delivery channels** (load-bearing for the options):
- **Home Assistant webhook trigger:** no password, so the webhook ID is the secret; `local_only` defaults to `true` (accepts only LAN requests); POST and PUT are allowed by default (https://www.home-assistant.io/triggers/webhook/, read 2026-12-11). An automation on the webhook can call any `notify` service, such as the Companion app's push.
- **HA's webhook answer is almost always 200, verified:** HA answers `200 OK` so that nobody can find out whether a webhook ID exists, including for an **unknown ID** and for a **request from outside the local network to a `local_only` webhook**. Only a disallowed method gets 405 (https://www.home-assistant.io/triggers/webhook/, "Good to know", read 2026-12-11). HA's code agrees: "Always respond successfully to not give away if a hook exists or not", and handler exceptions are logged and answered with 200 (`homeassistant/components/webhook/__init__.py`, `dev` branch, read 2026-12-11). **Consequence:** for a webhook notifier, exit 0 can't mean "HA ran the automation" or "the phone received it". It means only that a host answered 200 at that URL. A wrong webhook ID, or a non-local request to a `local_only` webhook, looks like success. What a webhook notifier *can* detect is a host that doesn't answer (DNS failure, connection refused, timeout) or answers with an error status.
- **HA's REST API** (`POST /api/services/notify/<service>` with a long-lived access token) returns real errors (401 for a bad token, 400 for a bad service call). *Assumption (high)*: standard HA REST behaviour, not re-read today. A long-lived token carries the full rights of the user who created it, so anyone who reads it from the trigger machine can control everything that user can in HA.
- **HA Companion push on Android** goes through Google's push service (Firebase), so a pushed title passes through Google's infrastructure: *assumption (high), not verified at the source today*. That matters for the titles vs counts choice.
- **ntfy:** dual Apache-2.0 / GPLv2, self-hostable; official Android app on Google Play and F-Droid. The F-Droid build uses no Firebase. ntfy.sh is free without sign-up; paid plans from $5/month (https://github.com/binwiederhier/ntfy, https://ntfy.sh/#pricing, https://docs.ntfy.sh/subscribe/phone/, read 2026-12-11). The latest release number couldn't be read from the fetched pages. The free tier's message limits weren't stated on the pages read.
- **Pushover:** $4.99 one-time per platform for personal use, up to 10,000 messages a month (https://pushover.net/pricing, read 2026-12-11).
- **ntfy publishing:** POST or PUT the message body to `https://<server>/<topic>`; title in the `X-Title` header (aliases `Title`, `t`), priority in `X-Priority` (1–5); access tokens as `Authorization: Bearer <token>`; the answer is JSON with the message `id`; a message over 4,096 bytes (the default `message-size-limit`) is sent as an attachment instead (https://docs.ntfy.sh/publish/, read 2026-12-11). A self-hosted server can run with `auth-default-access: deny-all` and per-user topic rights in `auth-access`; tokens have no scopes, they carry the user's full rights (https://docs.ntfy.sh/config/, read 2026-12-11). The HTTP status for a refused token isn't stated on the pages read: *assumption (high)*: 401/403, so unlike HA's webhook, a refused publish is a visible failure.
- **ntfy on iOS with a self-hosted server:** Apple delivers pushes only through its own service, so a self-hosted server forwards a poll request **carrying only the message ID** to an upstream server (`upstream-base-url`, default `https://ntfy.sh`), which wakes the app; the app then fetches the message from the self-hosted server. Without it, delivery "can take hours" (https://docs.ntfy.sh/config/, iOS section, read 2026-12-11, partly from a summary of the page).
- **Dead man's switches:** Healthchecks (BSD-3, self-hostable; hosted free plan monitors 20 jobs; https://healthchecks.io/docs/self_hosted/, https://healthchecks.io/pricing/) and Uptime Kuma (MIT, a "Push" monitor type; https://github.com/louislam/uptime-kuma) alert when an expected ping stops. How Uptime Kuma's push monitor takes the ping (method, parameters) wasn't read. An HA webhook automation can do the same with a timestamp and a stale rule.
- **Apprise:** a BSD-2 library and CLI (Python, `pip install apprise`) that sends to 100+ services by URL, including `hassio://`, `ntfy://`, `pover://` (Pushover), `gotify://`, Telegram, email, and local desktop notifications `macosx://` (needs `terminal-notifier`) and `windows://` (needs `pywin32`) on the same machine (https://github.com/caronc/apprise and its wiki, read 2026-12-11). Whether `hassio://` reaches the phone or only creates a notification inside HA wasn't verified.

**Which devices each channel reaches** (read 2026-12-11; ✅ native app, ⚠️ web app or browser only, ❌ none):

| Channel | Android | iPhone | macOS | Windows | Source |
|---|---|---|---|---|---|
| ntfy (hosted or self-hosted) | ✅ (F-Droid build without Firebase) | ✅ (self-hosted: needs the upstream poll relay above) | ⚠️ installable web app (Chrome, Safari 14+) | ⚠️ installable web app (Chrome, Edge) | docs.ntfy.sh (phone, PWA, web) |
| Home Assistant Companion | ✅ | ✅ | not listed on the Companion site | ❌ | companion.home-assistant.io |
| Pushover | ✅ | ✅ | ✅ (native on newer macOS after registering in Safari) | ⚠️ browser client | pushover.net/clients |
| Gotify | ✅ | ❌ | ⚠️ web UI | ⚠️ web UI | gotify.net |

ntfy's web push needs the browser (or the installed web app) running in the background and pauses after a week if the app isn't opened (https://docs.ntfy.sh/subscribe/web/). **Windows as a place to run cg:** cg can't start extension binaries on Windows yet ([consigliere#239](https://github.com/mnemcik/consigliere/issues/239), `reminders/README.md:156`), so a Windows user can receive notifications but not run the trigger there.
- **cg on an always-on machine:** cg 2.5.6 publishes `linux_arm64` and `linux_amd64` builds next to the macOS ones (consigliere release v2.5.6, 2026-12-10), so a trigger can run on a small Linux server, not only on the laptop the workspace is edited on.
- **Laptop schedulers:** macOS `launchd` `StartCalendarInterval` runs a job missed during sleep on the next wake, while cron skips it. A job with nobody at the keyboard can't unlock an SSH agent that needs the user (e.g. a password manager's agent), so its `git fetch` may fail. *Assumption (high)*: commonly documented `launchd` behaviour, not re-checked today.

**Related open item:** #96 collects hardening follow-ups to `cg remind notify` from the 0.3.0 review (scratch files reopened by path, pgid reuse, ACLs, test resolution). One of them touches this item: **two overlapping runs for the same day can both send** (no lock). A trigger that serialises its runs (e.g. a systemd timer, which doesn't start a unit that is still running) avoids it. Fixing the lock belongs to #96, not here.

**Recon checked:**
- this repo (`45e190a`): `reminders/` README, CHANGELOG, `cg-extension.json`, tests mention a fake notifier (`reminders/tests/run.sh`); `.github/workflows/validate.yml:215` installs a pinned cg for the notify tests. No notifier extension, and no `notify send` outside `reminders/`.
- `cg-extensions-registry` (`origin/main`): `index.json` lists `reminders`. No notifier.
- issues #82 (body, triage comments, the comment announcing the published interface) and #96; consigliere#138 is referenced as the origin. No other notifier issue was found.
- cg release assets (v2.5.6).
- external: HA webhook trigger docs and webhook code, ntfy (repo, pricing, phone, PWA, web, publish and config docs), Pushover (pricing, clients), Gotify, HA Companion, Healthchecks, Uptime Kuma, Apprise (repo and wiki).

## Validity

| Question | Answer | Evidence |
|---|---|---|
| Does the problem exist? | Yes. No extension declares `notify send`, so `cg remind notify` delivers nothing anywhere | `reminders/README.md:97`; repo and registry search above |
| Is the expected behaviour right? | Yes, with two corrections. The notice isn't always for a phone: the owner and other users want iPhone, macOS and Windows too, which is a property of the channel, not of the contract. And no channel confirms that the device showed the push; a webhook into HA doesn't even confirm acceptance (HA answers 200 even for an unknown ID). So a dead or misconfigured path is caught by a heartbeat, not by the send's exit code. The criteria say so | contract `reminders/README.md:130`; HA webhook docs, "Good to know" (read 2026-12-11) |
| Is it still current? | Yes. The interface was published after the issue was filed (0.3.0), which unblocks it; nothing implements it | issue comment on 0.3.0; CHANGELOG 0.3.0 |
| Is it the right problem? | Yes. The need is "the owner learns what's due on days without a session". The phone is the channel, and the notifier is the piece the agreed design (consigliere#138) leaves out of `cg/reminders` on purpose | issue body; `reminders/README.md:86` |

**Verdict:** valid.

## Options

### Recommended: one generic notifier (`notifier`) with a shared runner and pluggable destinations, starting with ntfy and a plain webhook

- **What:** a new extension `notifier` in this repository, published to the registry. It is the workspace's one notifier (the contract allows one), and it splits what every channel needs from what each channel does:
  - **Shared, written once:**
    - **`cg notify send`:** reads the `cg-notify` v1 payload, refuses an unknown `interface` or an unsupported `version` (exit 1), refuses a `titles` payload when the detail is configured as `counts` (exit 1, so nothing is recorded and a direct `cg remind notify` can't leak titles), and hands the payload to the configured destination. It exits with the destination's result, within a 30 s timeout that keeps it inside the sender's 60 s limit.
    - **`cg notify run`, the trigger's entry point:**
      1. With `--pull`, fetch the landing branch from `origin` **and fast-forward the checkout to it** (`git pull --ff-only`), refusing when the checkout has local changes or isn't on the landing branch. Fetching alone would update the landed ref reminders reads (`origin/<branch>` unless the workspace lands locally, `reminders/bin/cg-remind:483–487`), but not the checkout's `.cg.json` and `.cg/ext/` ledger, which pin the installed extensions and their versions (cg extension docs, "install ledger"); fast-forwarding makes an extension update landed elsewhere reach the trigger machine on its next run. Then restore an extension tree missing for the recorded commit; cg documents `cg init` as what restores a missing tree. The restore **must leave the checkout clean** (re-installing writes CLAUDE.md sections, notes, settings and `.gitignore` blocks; any difference from what's committed would make every later `--pull` refuse). A restore that fails or leaves `git status` dirty counts as a failed run, **skips the rest** (as a failed pull does) and is reported on stderr with the files it changed, so the stale or failure alert fires instead of a silent daily refusal. *Assumption (med)*: `cg init` restores a tree without changing committed files when the committed state is already its output; confirm while building. If it doesn't hold, restoring only the tree without re-applying contributions would need a new cg capability (cg documents none: `cg init`, `install` and `update` all re-apply). With local landing the trigger runs on that machine without `--pull`. A failed pull skips the rest and counts as a failed run.
      2. Read `due`: the number of entries in the JSON array `cg remind today --json` prints (due today and overdue, `reminders/README.md:41`). `today` reads the landed state plus the checkout's own changes, `notify` the landed state only (`reminders/README.md:134`), so the counts match on a trigger checkout with no local changes, which is what the examples set up. If it fails, the run counts as failed (so no heartbeat is sent), but step 3 still runs: the push matters more than the count.
      3. Run `cg --no-auto-update remind notify` (plus `--counts` when configured).
      4. The run is **ok** when every step succeeded, `cg remind notify` exited 0 and didn't print `no notifier installed` (a documented string, `reminders/README.md:97`). Any other exit (1, 2, 129, 130, 143) or that string makes it **failed**. `run` doesn't parse the other output lines, which aren't part of the contract.
      5. **On ok**, POST a heartbeat to the heartbeat URL, when one is configured: `{"interface":"cg-notify-heartbeat","version":1,"date":…,"due":N,"exit":0,"output":"<last line of cg remind notify's stdout>"}`. A dead man's switch (Healthchecks, Uptime Kuma, an HA webhook automation) alerts when the pings stop, so a dead trigger, a failed pull, a failed send and a broken destination all show the same way, with no channel-specific code. **On failed**, send no heartbeat; when a failure-ping URL is configured, send it one **empty POST** (e.g. Healthchecks' `<check URL>/fail`, which accepts HEAD, GET or POST, https://healthchecks.io/docs/http_api/; an HA webhook takes only POST and PUT by default), so the switch can alert without waiting for its grace period. It is sent on **every** failed run, so it repeats hourly while a fault lasts; a receiver that alerts on each ping (an HA automation) should alert once per date. **The failure ping is meant for always-on triggers:** a laptop trigger fails routinely (started on wake before the network is up), so its examples leave the failure-ping URL unset and rely on the all-day stale rule. A failed failure ping is reported on stderr; it can't prove anything when it succeeds (Healthchecks' UUID form answers 200 even for an unknown check). Nothing goes to the destination: a failure notice there would need its own shape, would repeat every hour, and could carry reminder detail from error output. The failure ping carries no content and has the same 30 s timeout.
      6. Exit 0 only when the run was ok and the heartbeat (if configured) got a 2xx; otherwise 1.
    - **Settings**, each from an environment variable or else a file under `~/.config/cg-notifier/` (files must be mode 600 and the user's own, otherwise refused), never from the repository or `.cg.json`: the destination kind (`ntfy` or `webhook`), its URL, its token if any, the detail (`titles` or `counts`), the heartbeat URL and the optional failure-ping URL. URLs and tokens are never printed and never passed on a command line: `curl` gets them through a config on stdin (`curl -K -`), with the body in a mode-600 `mktemp` file named by `data-binary`, so they don't show in `ps`.
  - **Destinations**, one small function each:
    - **`ntfy`:** POSTs to `https://<server>/<topic>` with the payload's `title` as `X-Title` and its `text` as the body. The body stays under 4,096 bytes so ntfy doesn't turn it into an attachment: when the full list is longer, it is cut at **whole lines** (one reminder each, overdue first as the payload orders them) and ends with `+N more (cg remind today)`, so no summary is cut in half and overdue reminders come first; room for the `+N more` line is reserved before lines are added, with an optional Bearer token. Works with ntfy.sh or a self-hosted server. Reaches Android and iPhone natively, macOS and Windows through ntfy's installable web app (table above). A refused token is a visible failure (*assumption (high)* on the status code).
    - **`webhook`:** POSTs the payload unchanged as JSON to any URL: a Home Assistant webhook automation, n8n, Node-RED, a user's own script. The receiver turns it into a push. Exit 0 on 2xx. For HA, the README states that HA answers 200 even for an unknown ID, so exit 0 proves nothing there and the heartbeat carries failure detection.
    - **Later, without changing the shared part:** `apprise` (calls the Apprise CLI when installed: Pushover, Telegram, email, local `macosx://` / `windows://` notifications and 100+ more). Not in the first build.
  - **Docs and examples, not installed by the extension:**
    - **an always-on Linux server recipe:** install cg from the release tarball (Linux arm64/amd64) after checking it against `checksums.txt`; clone the workspace with a read-only deploy key; run `cg notify run --pull` from a systemd timer; keep cg current with `cg update upgrade` on a weekly timer (the v2.5.6 release has tarballs, zips and `checksums.txt` but no Linux package such as a `.deb`; cg's docs mention a Homebrew cask, which is a macOS install). Extensions need no separate update there: they follow the versions the workspace pins, updated with `cg extension update` in a normal session.
    - a systemd user timer and a `launchd` plist running `cg notify run` hourly in a daytime window (e.g. 07:00–21:00), working directory the workspace root (how cg resolves the workspace when `CG_WORKSPACE` is unset). The once-a-day record turns later runs into no-ops, so a failed delivery is retried within the hour.
    - ntfy setup: subscribing on Android, iPhone and the desktop web app; for a self-hosted server, `auth-default-access: deny-all`, a publish-only user and token for the notifier, and `upstream-base-url` for iPhones (only message IDs leave the server).
    - heartbeat and failure-ping setup for Healthchecks (hosted or self-hosted: the check URL and `<check URL>/fail`) and for an HA webhook automation: one `mode: queued` automation that tells the three requests apart by body (`interface: cg-notify` → push branch, the only one that updates "last pushed"; `interface: cg-notify-heartbeat` → heartbeat branch; an empty body → failure-ping branch, alerting once per date). The HA example uses `mode: queued` and, when HA is also the destination, a "last pushed" check: the push branch stores the payload's `date` after its push call succeeds, and the heartbeat branch alerts once per date when `due` > 0 and "last pushed" isn't that date.
    - the stale rule: for an always-on trigger, alert when no heartbeat came for ~2 h inside the window; for a laptop trigger, only when none came all day.
- **Trade-off:** a little more code than a single-channel notifier (a destination switch and two destinations instead of one), in exchange for: every user gets the runner, the heartbeat and the security handling; adding a channel is one function; and the owner's choice of channel (hosted, self-hosted, HA) is a setting, not a different extension. Failure detection needs a dead man's switch the user sets up; without one, a dead trigger stays silent.
- **Wrong choice when:** the user needs notices on several channels at once (one destination per workspace; a fan-out destination or Apprise would be the next step), or needs a desktop notice with no browser running and won't install Apprise later.
- **Rabbit holes:**
  - Building a fan-out (several destinations per run) now.
  - Our own phone app or push relay: on iOS only Apple's push service wakes an app, which is exactly what ntfy's relay does.
  - Formatting per channel beyond title and text; delivery receipts.
  - Installing timers from the extension.
  - Fixing #96's lock here.
- **Durability:** ntfy is dual Apache-2.0 / GPLv2, maintained by its author, self-hostable or hosted (ntfy.sh, free without sign-up; paid from $5/month) (https://github.com/binwiederhier/ntfy, https://ntfy.sh/#pricing, read 2026-12-11); Healthchecks is BSD-3, self-hostable, free hosted tier (20 jobs). Exit path: a destination is one function behind the shared part; dropping or replacing ntfy changes nothing in `cg/reminders` or in the runner.

### Alternative: `ha-notify`, a Home Assistant-only notifier (runner-up; the first draft's recommendation)

- **What:** the same runner, heartbeat and security handling, but HA's webhook is the only destination, and the heartbeat goes to the same HA automation.
- **Trade-off:** slightly less code, and fits a user who already pushes through HA. But it serves only HA users, reaches only Android and iPhone (no Windows app, macOS not listed), can't confirm even acceptance (HA's always-200 answer), and a non-HA user would need a second notifier that rebuilds the runner.
- **Wrong choice when:** anyone without HA, or a Windows or Mac desktop, should be served.
- **Wins instead if:** the extension should stay a personal tool for one HA setup, never used by others.

### Alternative: Apprise as the only destination

- **What:** the shared runner, with `send` calling the Apprise CLI for whatever Apprise URL the user configures.
- **Trade-off:** the widest reach (100+ services, local desktop notices on macOS and Windows) for the least destination code. But it adds a Python dependency to a bash extension, ties every user to Apprise's behaviour and releases, and whether its HA target reaches a phone is unverified.
- **Wrong choice when:** a user wants no Python on the trigger machine, or the first build should be testable without third-party code.
- **Wins instead if:** desktop notices without a browser, or a channel ntfy and webhooks can't reach (Telegram, email, Pushover), are needed from day one.

### Alternative: smallest thing that works, a scheduled script outside the extension system

- **What:** no extension; a cron or `launchd` job runs `git fetch && cg remind list --due-before tomorrow --json` and pipes it to `curl`.
- **Trade-off:** an hour of work, but it bypasses the notify interface (no once-a-day record, so retries send duplicates; no `--counts`), and the interface still has no implementation, one of the issue's reasons.
- **Wins instead if:** only one person's phone should be fed this week, with a throwaway script.

"Do nothing" isn't credible: the session agenda can't reach anyone on days without a session.

## Acceptance criteria

For the recommended option (`notifier`); tests use a local HTTP listener in place of ntfy, the webhook receiver and the heartbeat service, and fake `cg`/`curl` on `PATH` where argv must be checked:

- WHEN the destination is `webhook` and `cg remind notify` runs on a day with due reminders, THEN the listener receives one POST whose body is the `cg-notify` v1 payload byte for byte, and `cg remind notify` exits 0 and records the day.
- WHEN the destination is `ntfy`, THEN the listener receives one POST to `/<topic>` with `X-Title` equal to the payload's `title`, a body equal to its `text`, and `Authorization: Bearer <token>` when a token is configured. WHEN the text is over 4,096 bytes, THEN the body keeps whole lines from the start, ends with `+N more (cg remind today)` where N is the number of lines left out, and stays under 4,096 bytes including that line.
- WHEN the destination answers non-2xx, doesn't answer within 30 s, or can't be reached, THEN `cg notify send` exits 1, `cg remind notify` exits 1 and records nothing, and a second run the same day sends again.
- WHEN the payload's `interface` isn't `cg-notify` or its `version` isn't supported, THEN `cg notify send` exits 1 without a request.
- WHEN the detail is `counts`, THEN `cg notify run` passes `--counts` and no request body or header carries a reminder title; and WHEN `cg remind notify` is run directly without `--counts`, THEN `cg notify send` refuses the `titles` payload (exit 1, no request).
- WHEN a required setting is missing, or a settings file isn't mode 600 or isn't the user's own, THEN `cg notify send` exits 1 with a message naming the setting but not its value.
- WHEN any command of the extension runs, THEN no URL or token appears in any process's argument list or in its output; the temp body file is mode 600 and gone after exit. (Fake `curl` records argv, its stdin config and the file's mode; grep all output for the values.)
- WHEN `cg notify run` runs and `cg remind notify` exits 0 without printing `no notifier installed`, THEN one heartbeat POST reaches the heartbeat URL with `due` equal to the number of entries in `cg remind today --json`, `exit: 0` and the last output line, and `cg notify run` exits 0.
- WHEN `cg remind notify` prints `no notifier installed`, or exits 1, 2, 129, 130 or 143, or `--pull` fails, or `cg remind today --json` fails, THEN no heartbeat is sent, one empty POST goes to the failure-ping URL when one is configured (and nothing to the destination), a failed failure ping is reported on stderr, and `cg notify run` exits 1; after a failed pull or a failed or dirtying restore `cg remind notify` isn't called, after a failed `today --json` it still is.
- WHEN the heartbeat POST fails, THEN `cg notify run` exits 1. WHEN no heartbeat URL is configured, THEN `run` exits by the run's result alone and says once on stderr that failures won't be noticed.
- WHEN `cg notify run` calls cg, THEN it passes `--no-auto-update`.
- WHEN `cg notify run --pull` runs in a clean checkout of the landing branch that is behind `origin`, THEN the checkout is fast-forwarded (its `.cg.json` matches `origin`'s) before `cg remind notify` runs; WHEN the checkout has local changes or is on another branch, THEN the pull is refused, no notice is sent and the run fails. WHEN the pull moves an extension to a commit whose tree isn't on the machine, THEN after the run the tree exists and `git status` is clean; WHEN the restore fails or leaves the checkout dirty, THEN the run fails, the changed files are named on stderr, and no heartbeat is sent.
- WHEN the extension is installed, THEN its manifest declares exactly `notify send` and `notify run`, and the registry entry passes the registry's validation.
- WHEN the README is followed, THEN it gives: the always-on Linux server recipe (checksum-verified cg install, deploy-key clone, systemd timer with `--pull`, weekly `cg update upgrade`) and the `launchd` plist, both with the workspace root as working directory; ntfy subscription on Android, iPhone, macOS and Windows (web app), with the self-hosted settings (`deny-all`, a publish-only token, `upstream-base-url` for iPhones); heartbeat and failure-ping setup for Healthchecks and for an HA automation (`mode: queued`, the "last pushed" check, both stale rules, the failure ping for always-on triggers only); the HA webhook's always-200 caveat; and Windows as receive-only until cg runs extensions there. (Manual check.)
- **Unchanged:** `reminders/` isn't modified; `reminders/tests/run.sh` passes unchanged; a workspace without the extension still gets `no notifier installed`.

**Change size:** M: one new extension (two commands, a shared runner, two small destinations, tests against a local listener, docs with examples); nothing in `cg/reminders` changes. Confirmed (triage: M), at its upper end compared with the single-channel draft.

## Hidden constraints

- **Reversibility:** `cg extension uninstall notifier` brings back `no notifier installed`; timers are removed by hand. Switching destination is a settings change.
- **Failure mid-operation:** a request either got a 2xx or not. A 2xx after the 60 s limit may cause a second notice the next hour (`reminders/README.md:99`); the 30 s timeout keeps that rare. **Silent loss:** a webhook into HA with a wrong ID, or a receiver that fails after answering 200, records the day as delivered; only the heartbeat path shows it (stale alert, or the HA "last pushed" check), and the notice isn't resent that day unless the user runs `cg remind notify --force`. ntfy refuses a wrong token visibly.
- **Data and privacy:**
  - With `titles`, summaries and project names go to the destination. On ntfy.sh they pass through the public service; on a self-hosted ntfy server they stay there, and for iPhones only the message ID goes upstream. On Android, the Google Play build of the ntfy app uses Firebase only for ntfy.sh, the F-Droid build never.
  - On ntfy.sh, a notice to an iPhone or to the Google Play build of the Android app passes through Apple's or Google's push service: *assumption (high)*, from how the relay and the Play build are described, not stated for message content on the pages read. A self-hosted server sends only message IDs upstream.
  - `counts` keeps titles off every channel and is enforced by `send`.
- **Security:**
  - Credentials (URLs, the ntfy token, the heartbeat and failure-ping URLs) live in mode-600 files or the trigger's environment, never in the repo, `.cg.json`, logs or argv.
  - ntfy tokens carry the user's full rights (no scopes), so the notifier should get its own publish-only user on a self-hosted server.
  - Anyone with the webhook URL can push fake notices; with the heartbeat or failure-ping URL, fake "all is well" or "failed" pings.
  - Unattended `git pull` needs read-only repository credentials that need no user (a deploy key), not the owner's interactive agent.
- **Operations:**
  - Without a heartbeat URL a dead trigger is invisible; the README says so and `run` warns.
  - A self-hosted ntfy server is one more service to run and keep reachable from the phones (from outside the home network too, for a phone that leaves it).
  - The trigger machine's clock and time zone decide which day `date` is.
- **Dependencies:** cg 2.0+ (manifest v2), bash 3.2+, `curl`; an extension version pulled onto the trigger machine may need a newer cg than it runs (`requires.cg`): `cg init` then refuses to restore it and the runs fail, visibly, until cg is upgraded, so the server recipe runs `cg update upgrade` when a restore refuses for that reason, not only weekly; on the trigger machine cg and git (Linux arm64/amd64 builds exist, v2.5.6). With local landing the trigger runs on the machine holding the landing branch. Windows can't run the trigger until consigliere#239.
- **Performance:** at most one notice a day plus one heartbeat an hour, negligible.
- **Who else is affected:** only workspaces that install it. One notifier per workspace, so a user wanting two channels needs a fan-out destination later.

## Open decisions

| # | Decision | Recommended answer | Status |
|---|---|---|---|
| 1 | Shape of the first notifier and its channels | One generic notifier with a shared runner; destinations `ntfy` and `webhook` in the first build; `apprise` later | answered: yes (owner, 2026-12-11) |
| 2 | Publish it in this repository and the registry, or keep it in the owner's setup with only the interface published | Publish it here as a reusable extension: the interface's first implementation | answered: yes (owner, 2026-12-11) |
| 3 | How failures are noticed | A heartbeat to any dead man's switch on every ok run, none on failure, plus an optional content-free failure ping (e.g. Healthchecks `/fail`) for always-on triggers only; documented setups for Healthchecks and HA | answered: yes (owner, 2026-12-11) |
| 4 | Default detail: titles or counts | Titles by default (the full day's list, cut at whole reminders with `+N more` when too long); `counts` as a setting `send` enforces | answered: yes (owner, 2026-12-11) |
| 5 | Where the daily trigger lives | Not installed by the extension: `cg notify run --pull` plus an always-on Linux server recipe (systemd timer, deploy-key clone, checksum-verified cg install, weekly `cg update upgrade`) and a `launchd` plist, hourly in a daytime window; a published container image and an install command later if wanted | answered: yes (owner, 2026-12-11) |
| 6 | Self-closing reminders (a reminder that ticks itself when data shows it done) | Out of scope here; a separate issue on `cg/reminders` if wanted | answered: out of scope; a separate issue drafted for the owner to file (owner, 2026-12-11) |
| 7 | Publish this analysis: commit `analysis.md` and push the branch `gh-82-reminders-phone-notifier` | Yes, after the review of this revision is clean and the private-context check passes on the final content | answered: yes, after a review round on the decision 4–5 changes (owner, 2026-12-11) |

## Review

**Review 1** — `specs/gh-82-reminders-phone-notifier/analysis.md` @ content hash `34a5a38` (uncommitted, branch based on `45e190a`) · 2026-12-11
- Reviewers: doc-reviewer (builder check, claim check, missed option, hidden constraints, governing rules, acceptance criteria, private context)
- Tests: not applicable (document)
- Findings: 1 blocker, 4 should-fix, 2 nit → fixed (in content hash `a2298ba`): HA answers 200 even for unknown IDs and non-local requests, now stated as verified, with "delivered" redefined and the heartbeat as the failure signal, plus the REST-token variant weighed; the heartbeat maps only exit code + the documented `no notifier installed` string (`ok`/`failed`); `counts` enforced by `send` and its setting located; URL kept off argv (`curl -K -`); unattended runs (working directory, `--no-auto-update`); the issue doesn't name HA; stale threshold ~2 h inside the window. Owner's: none; rejected: none; dropped in validation: none
- Builder questions: 5 answered (delivery meaning, heartbeat mapping, counts setting, working directory and `--fetch`: all in the recommendation now), 1 minor (my call: push and heartbeat share one webhook and one automation, so the heartbeat proves both), 0 owner's
- Verified true: contract statements and line numbers (`reminders/README.md:97–136`); discovery only by `notify send` (`cg-remind:1498`); sibling commands in one namespace allowed by cg's ownership rules; #96's no-lock item; no notifier in the registry; HA webhook defaults; issue #82's pieces and open questions all addressed; no private context; size M fits
- Not verified: v2.5.6 asset list (page didn't load for the reviewer; checked with `gh release view`), ntfy/Pushover pricing, HA Companion push via Firebase, launchd catch-up

**Review 2** — same path @ content hash `a2298ba` (delta from `34a5a38`) · 2026-12-11
- Reviewers: doc-reviewer (delta: regression check of review 1, builder check, claim check, governing rules, acceptance criteria, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 1 should-fix, 3 nit → fixed (in content hash `f768fc6`): the heartbeat didn't prove the push branch, so the push branch now records "last pushed" and the heartbeat carries `due` (from `cg remind today --json`) for an HA check; the payload goes through a mode-600 temp file named in the stdin curl config; the stale rule is split by trigger kind (always-on vs laptop); the review record cites content hashes. Owner's: none; rejected: none; dropped in validation: none
- Regression: review 1's findings 1–7 all resolved (1 narrowed further by this round's should-fix)
- Builder questions: 2 answered (push-branch detection, payload transport: both in the recommendation now), 0 minor, 0 owner's
- Verified true: HA webhook always 200 (docs and `dev` code); working directory decides the workspace when `CG_WORKSPACE` is unset (cg extension docs); `--no-auto-update` before a subcommand; landed-ref logic; the exit codes and `--force` exist
- Not verified: HA REST error codes (tagged assumption); whether HA treats a VPN source address as local (now stated as not verified in the analysis)

**Review 3** — same path @ content hash `f768fc6` (delta from `a2298ba`) · 2026-12-11
- Reviewers: doc-reviewer (delta: regression check of review 2, builder check, claim check, acceptance criteria, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 1 should-fix, 2 nit → fixed (in content hash `749e4e9`): the sample automation uses `mode: queued` (HA's default `single` drops a heartbeat that arrives during the push; `parallel` races the check); the "last pushed" alert fires once per date; `due` is read after the fetch, and a failing `today --json` gives `due: null` and `result: failed`, with a criterion. Owner's: none; rejected: none; dropped in validation: none
- Regression: review 2's findings 1–4 all resolved
- Builder questions: 2 answered (automation mode, `due` on failure: both in the recommendation now), 0 minor, 0 owner's
- Verified true: `cg remind today --json` = `list --due-before tomorrow --json`, needs-action only, the payload's rule (`cg-remind:1301–1311`); `today` reads landed + local, `notify` landed only (`cg-remind:590–604`, `1743`); HA stops a run at a failing step unless `continue_on_error`; HA's default mode is `single`; no private context
- Not verified: whether HA answers the webhook before the automation finishes (the design doesn't depend on it with `mode: queued`)

**Review 4** — same path @ content hash `749e4e9` (delta from `f768fc6`) · 2026-12-11 · **clean**
- Reviewers: doc-reviewer (delta: regression check of review 3, builder check, claim check, acceptance criteria, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 0 should-fix, 2 nit → fixed as wording after the round (not re-reviewed, no design change): when `today --json` fails, the send still runs (criterion extended); `due` is read before the send (step order). Owner's: none; rejected: none; dropped in validation: none
- Regression: review 3's findings 1–3 all resolved
- Builder questions: 1 answered (the send after a failed `today --json`: it still runs), 0 minor, 0 owner's
- Verified true: HA `queued` runs in start order after earlier runs finish, default `max` 10, so the hourly push + heartbeat stay far below it; the `single`/`parallel` descriptions match HA's docs; review 3's record is accurate; no private context; size still M
- Not verified: whether HA queues the push's run before answering its webhook (what orders the push run before the heartbeat run)

**Review 5** — same path @ content hash `8aeecf5` (revision after the owner's answer to decision 1: generic notifier, ntfy + webhook; delta from `749e4e9`, new sections reviewed in full) · 2026-12-11
- Reviewers: doc-reviewer (builder check, claim check, missed option, hidden constraints, governing rules incl. contract fit, acceptance criteria, private context; regression check of rounds 1–4)
- Tests: not applicable (document)
- Findings: 0 blocker, 1 should-fix, 2 nit → fixed (in content hash `49747cc`): the failure notice through the destination (no shape, repeated hourly, could leak detail, could fool HA's "last pushed" check) replaced by an optional content-free failure ping; dead `due: null` text removed; hosted ntfy privacy via Apple/Google push added (assumption). Owner's: none; rejected: none; dropped in validation: none
- Regression: rounds 1–4's fixes all still in place
- Builder questions: 2 answered (failure notice content and repetition: removed; its timeout: the failure ping has the 30 s timeout), 0 minor, 0 owner's
- Verified true: contract fit (exit codes, `no notifier installed`, `--counts`, the notifier owns failure reporting; line numbers 97–156); ntfy attachment rule and header encoding; ntfy web push needs the browser, pauses after a week; HA Companion platforms; no simpler generic shape found, ntfy best self-hostable cover of the four platforms; no private context; size M
- Not verified: ntfy auth-refusal status code (assumption); ntfy iOS section, Healthchecks pricing, Apprise wiki, Pushover clients not re-fetched this round

**Review 6** — same path @ content hash `49747cc` (delta from `8aeecf5`) · 2026-12-11
- Reviewers: doc-reviewer (delta: regression check of review 5, builder check, claim check, acceptance criteria, consistency, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 1 should-fix, 1 nit → fixed (in content hash `93f97da`): the failure ping is for always-on triggers only (a laptop's routine wake-time failures would defeat its quiet stale rule), is an empty POST, repeats hourly (an HA receiver alerts once per date), and a failed failure ping goes to stderr; the failure-ping URL added to the docs bullet, the README criterion and the credential list. Owner's: none; rejected: none; dropped in validation: none
- Regression: review 5's findings 1–3 resolved
- Builder questions: 2 answered (method: empty POST; a failed failure ping: stderr), 0 minor, 0 owner's
- Verified true: Healthchecks `/fail` (UUID and slug forms, HEAD/GET/POST, optional body; https://healthchecks.io/docs/http_api/); a self-hosted ntfy server sends only the message ID and a topic hash upstream for iOS; no leftover destination failure notice; no private context; size M
- Not verified: whether Healthchecks marks a check down immediately on `/fail` (the text now says "can alert without waiting"); the second half of the ntfy config page

**Review 7** — same path @ content hash `93f97da` (delta from `49747cc`) · 2026-12-11 · **clean**
- Reviewers: doc-reviewer (delta: regression check of review 6, builder check, claim check, acceptance criteria, consistency, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 0 should-fix, 3 nit → fixed as wording after the round (not re-reviewed, no design change): the failure-ping criterion says empty POST and checks stderr on a failed ping; decision 3 says always-on triggers only; "POST and PUT by default". Owner's: none; rejected: none; dropped in validation: none
- Regression: review 6's findings resolved
- Builder questions: 1 minor (my call: the HA example tells push, heartbeat and failure ping apart by body: `cg-notify`, `cg-notify-heartbeat`, empty; only the push branch updates "last pushed")
- Verified true: Healthchecks `/fail` accepts HEAD/GET/POST and answers 200 for an unknown UUID; "can alert without waiting" matches its docs; HA webhook methods POST/PUT by default, GET/HEAD configurable; review 6's record accurate; no private context; size M
- Not verified: Uptime Kuma's push method (stated in the analysis)

**Review 8** — same path @ content hash `844d936` (delta from `93f97da`: the owner's answers to decisions 2–7, the whole-line cut, `--pull` and the server recipe) · 2026-12-11
- Reviewers: doc-reviewer (delta: regression check of review 7, builder check, claim check, hidden constraints, acceptance criteria, consistency, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 3 should-fix, 2 nit → fixed (in content hash `bbd96e7`): packaging claim corrected (no Linux package; cg's docs mention a macOS Homebrew cask); the restore after `--pull` must leave the checkout clean, a failed or dirtying restore fails the run, with a criterion; verdict no longer says decisions are open; the Bearer-token clause stands on its own in the ntfy criterion; overdue reminders "come first", with room reserved for `+N more`. Owner's: none; rejected: none; dropped in validation: none
- Regression: review 7's nits resolved
- Builder questions: 1 answered (a failed or dirtying restore fails the run), 1 minor (my call: room for the `+N more` line is reserved)
- Verified true: fast-forward needed for the ledger to reach the trigger machine, fetch alone isn't enough; `cg init` restores a missing tree and re-installs; the once-a-day record is in the git common dir, so `notify` doesn't dirty the checkout; v2.5.6 assets; `text` is one line per reminder, overdue first; no leftover `--fetch`; no private context; size M
- Not verified: `cg update upgrade` behaviour unattended; what dispatch does when a tree is missing; the Homebrew cask itself (`brew info --cask cg` finds none in the default taps)

**Review 9** — same path @ content hash `bbd96e7` (delta from `844d936`) · 2026-12-11 · **clean**
- Reviewers: doc-reviewer (delta: regression check of review 8, builder check, claim check, hidden constraints, acceptance criteria, private context)
- Tests: not applicable (document)
- Findings: 0 blocker, 0 should-fix, 3 nit → fixed as wording after the round (not re-reviewed, no design change beyond the order stated): a failed or dirtying restore skips the rest, in the text and the criterion; the tree-only fallback marked as needing a new cg capability; `requires.cg` on a pulled extension added to Dependencies, with an upgrade when a restore refuses for it. Owner's: none; rejected: none; dropped in validation: none
- Regression: review 8's findings 1–5 resolved
- Builder questions: 1 answered (after a failed restore, the rest is skipped)
- Verified true: cg's docs hint `brew upgrade --cask cg`; v2.5.6 assets have no `.deb`; `cg init` re-installs a missing extension and restores recorded trees; re-installing writes CLAUDE.md sections, settings hooks and `.gitignore` blocks; no private context; size M
- Not verified: whether `cg init` leaves a checkout byte-clean when committed files already match its output (an assumption in the analysis, to confirm while building)

## Verdict

proceed: the problem is valid; the revised recommendation (one generic `notifier` with a shared runner, heartbeat to any dead man's switch, destinations ntfy and webhook) survived review rounds 5–9 after the owner's answer to decision 1 (rounds 7 and 9 clean); no unverified assumption could flip it (the open ones concern the ntfy auth status code, hosted-ntfy privacy via Apple/Google push, and HA's handling of VPN addresses); size M confirmed, at its upper end. The owner answered all seven decisions (Q→A log); the changes from decisions 4 and 5 were reviewed in round 8.

## Q→A log

- 2026-12-11 — Q: Decision 1, the channel: Home Assistant webhook as recommended? → A: HA suits the owner's own setup, but the interface should be generic and extensible, so other mechanisms (and users without HA) can plug in; asked for alternatives, including ones to build or host ourselves.
- 2026-12-11 — Q: (owner) Are iPhone, macOS and Windows covered? → A: (analysis) by the channel, not the contract; ntfy covers Android and iPhone natively and macOS/Windows through its web app; Windows can't run the trigger yet (consigliere#239). Owner: self-hosting is fine for them.
- 2026-12-11 — Q: Revise to one generic notifier with ntfy and webhook destinations? → A: yes. Analysis revised; decision 1 answered.
- 2026-12-11 — Q: Decision 2, publish the notifier in this repository and the registry? → A: yes.
- 2026-12-11 — Q: Decision 3, failure detection by heartbeat on success, optional failure ping, nothing to the destination? → A: yes.
- 2026-12-11 — Q: Decision 4, titles or counts by default? → A: the owner wants the day's full list on the phone, or a truncated version when too long: titles by default, `counts` as an enforced setting, and a too-long list cut at whole reminders with `+N more` (the cut rule added to the ntfy destination and its criterion).
- 2026-12-11 — Q: Decision 5, where the trigger lives? → A: the owner will run it on an always-on home server, pulling the workspace and sending the reminders, and asked for version management of what's installed there. Answer: `cg notify run` plus examples, with a complete always-on Linux server recipe; `--fetch` became `--pull` (fast-forward the checkout) so extension updates pinned in the workspace reach the server; cg itself updated with `cg update upgrade` (no OS packages exist); a container image and OS packages can follow separately.
- 2026-12-11 — Q: Decision 6, self-closing reminders? → A: out of scope here; a separate issue on `cg/reminders`, describing the problem only, drafted for the owner to review before filing.
- 2026-12-11 — Q: Decision 7, publish this analysis (commit and push the branch, no PR, no issue comment)? → A: yes, after one more review round on the changes from decisions 4 and 5.
