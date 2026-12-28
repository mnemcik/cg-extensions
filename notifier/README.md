# notifier

A Consigliere extension that sends the day's due reminders to your phone once a day, and those with a time of day again when it comes, through [ntfy](https://ntfy.sh) or any webhook. It is a notifier for [`reminders`](../reminders/).

## Problem

`reminders` shows what is due when you open a session. On a day you open none, nothing tells you. And a push that fails silently is worse than none: you believe nothing is due.

## Mechanism

A scheduler you set up runs `cg notify run` every hour from 07:00 to 21:00. Each run:

1. checks the settings and tools, and with `--pull` updates the checkout from `origin`;
2. counts what is due (with `reminders` 0.7.0, also what has a [notice before its deadline](../reminders/README.md#a-notice-before-a-deadline)), and calls `cg remind notify`, which hands the day's list to `cg notify send` once a day: the first run that works sends the notice, and later ones find the day already sent, or send a [prompt](#prompts-at-a-time) for a reminder whose time has come;
3. when all of it worked, sends a **sign of life**, so a monitoring service can warn you when the runs stop. When something failed it sends none, and calls the failure URL if you set one.

| Contribution | What |
|---|---|
| `commands` | `cg notify send` and `cg notify run` (`bin/cg-notify`, bash) |

No hook, no CLAUDE.md section, and no scheduler is installed: nothing runs unless you type it or schedule it.

| Command | What | Exit codes |
|---|---|---|
| `cg notify run [--pull]` | One run, as above | 0: the run worked, and so did its sign of life; 1: something failed, and stderr says what; 2: usage; 130, 129, 143: stopped by Ctrl-C, `SIGHUP`, `SIGTERM` |
| `cg notify send` | One [`cg-notify`](../reminders/README.md#notify-interface) payload on stdin, one request | 0: the destination answered 2xx; 1: anything else |

A request takes at most 30 seconds, and redirects aren't followed. A run stopped while a request is under way may still have delivered it, and the notice then comes again with the next run.

## Install

```sh
cg extension install cg/reminders   # 0.3.0 or later; prompts at a time need 0.6.0
cg extension install cg/notifier
```

Needs cg 2.0 or later, `git`, `curl` and `jq`, on macOS or Linux. Windows can receive (see [ntfy](#ntfy)) but not run it.

## Settings

Each setting is a file in `~/.config/cg-notifier/` (or `$XDG_CONFIG_HOME/cg-notifier/`) with the value on one line, or an environment variable. A variable that is set wins over the file, also when it is empty; empty means not configured.

| File | Variable | Value |
|---|---|---|
| `destination` | `CG_NOTIFIER_DESTINATION` | `ntfy` or `webhook`. Required |
| `url` | `CG_NOTIFIER_URL` | `ntfy`: the topic's URL, `https://ntfy.sh/<topic>`. `webhook`: the address to call. Required |
| `token` | `CG_NOTIFIER_TOKEN` | Sent to `url` as `Authorization: Bearer <token>` |
| `detail` | `CG_NOTIFIER_DETAIL` | `titles` (default), or `counts`: only how many are due |
| `heartbeat-url` | `CG_NOTIFIER_HEARTBEAT_URL` | Where the sign of life goes. Without it every run says that nobody will notice when the runs stop |
| `failure-url` | `CG_NOTIFIER_FAILURE_URL` | Where a failed run is reported, on every failed run |

```sh
( umask 077; mkdir -p ~/.config/cg-notifier && cd ~/.config/cg-notifier &&
  echo ntfy >destination &&
  echo 'https://ntfy.sh/<topic>' >url )
```

- **Private files only.** A file must be your own, a regular file (no link), with no permission for group or others (`chmod 600`); the folder must be your own, no link, and not writable by group or others (`chmod 700`). Anything else is refused, also a folder that can't be read.
- **Never from the workspace,** so a pulled commit can't redirect your notices.
- A URL starts with `http://` or `https://`. Over `http://` the notice and the token travel unencrypted, so use it only within your own network. A space, a control character, `"` or `\` in any value is refused.
- URLs and the token never appear in the process list or in a message.

**Try it** without waiting for a reminder:

```sh
echo '{"interface":"cg-notify","version":1,"date":"2026-01-01","title":"A test","text":"It works","detail":"counts"}' | cg notify send
```

`cg remind notify --force` sends today's list again, if anything is due.

## Destinations

### ntfy

One POST to the topic: the title as `X-Title`, the list as the message. ntfy turns a message over 4,096 bytes into an attachment, so a longer list is cut at whole lines, overdue ones kept first, and ends with `+N more (cg remind today)`.

**Subscribe** to the topic:
- **Android, iPhone:** the ntfy app from the phone's store.
- **macOS, Windows:** the web app, <https://ntfy.sh/app> or your own server's address. Turn on background notifications in its settings. Chrome, Edge and Firefox deliver them only while the browser runs.

On ntfy.sh, a topic's name is its only protection: use a long random one (`openssl rand -hex 24`), or reserve it and set a `token`.

**Your own server.** In `server.yml`:

```yaml
base-url: "https://ntfy.example.com"
auth-file: "/var/lib/ntfy/user.db"
auth-default-access: "deny-all"
upstream-base-url: "https://ntfy.sh"   # only for iPhones: they get no instant push without it
```

Then a user that can only publish to the topic, whose token goes into `token`, and one that can only read it, for the apps:

```sh
ntfy user add notifier && ntfy access notifier <topic> write-only && ntfy token add notifier
ntfy user add phone    && ntfy access phone    <topic> read-only
```

A token can do whatever its user can, so don't use an admin's.

### webhook

One POST of the payload, unchanged, as `application/json`: `title` and `text` are ready to show, `items` has the reminders one by one (not with `counts`). The fields are in the [notify interface](../reminders/README.md#notify-interface). For Home Assistant, see [below](#home-assistant).

## What goes where

- **The destination** gets, with `titles`, the summaries and project names of what is due; with `counts`, only the date and the numbers. With `counts`, a payload that isn't marked `counts` is refused, also when you run `cg remind notify` by hand.
- **ntfy.sh** is a public service: the list passes through it, and anyone who knows the topic's name can read it. On **your own server** the list stays there; to wake an iPhone, the server sends only a message ID and a hash of the topic's address to the upstream.
- **The monitoring service** gets the day and the number due: `{"interface":"cg-notify-heartbeat","version":1,"date":"2026-01-01","due":3}`.
- **The failure URL** gets an empty POST.

## Set it up on a Linux server

For a server that is always on. The workspace needs a remote; the server only reads it. Everything below runs as an ordinary user, except the last step.

1. **cg.** Download the installer, read it, run it with its default folder. It checks the release's checksums. A cg somewhere else, `/usr/local` above all, isn't kept current by step 5.

   ```sh
   curl -fsSL --proto '=https' --proto-redir '=https' -o install.sh https://raw.githubusercontent.com/mnemcik/consigliere/main/install.sh
   less install.sh
   bash install.sh
   export PATH="$HOME/.local/bin:$PATH"
   ```

2. **The workspace.** Give the server a deploy key that can only read (`ssh-keygen -t ed25519`, no passphrase; add the public half to the repository without write access), then clone it, in full: a shallow clone is refused.

   ```sh
   git clone git@github.com:<you>/<workspace>.git ~/workspace
   ```

3. **Its extensions.** cg keeps them outside the workspace, in a store shared by the machine. Restore them in a throwaway clone, because `cg init --force` also writes to the workspace it runs in, and every later pull would then be refused:

   ```sh
   cd ~/workspace
   git show HEAD:.cg.json | jq -e 'all(.extensions[]?; .commit // "" | test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z"))' &&
   ( t=$(mktemp -d) && git clone -q --shared -c core.symlinks=false . "$t/ws" && cd "$t/ws" &&
     git ls-files -s | awk -F'\t' '/^120000/ { print $2 }' | xargs -r -d '\n' rm -f -- &&
     cg init --force; rm -rf "$t" )
   ```

   If the first line prints anything but `true`, nothing is restored: an extension in `.cg.json` has no recorded `commit`, and `cg init` would install whatever its latest version is. Run `cg extension update <name>` in a normal session, land it, and pull. The clone leaves out the links the workspace tracks, because `cg init` would write through them.

   An extension from a private repository needs credentials here too. A run asks for none: over https they must come from a git credential helper, since askpass programs aren't called.

4. **The settings,** as [above](#settings), then a first run by hand:

   ```sh
   cd ~/workspace && cg notify run --pull
   ```

5. **The timers.** Copy [`examples/`](examples/)`cg-notify.service`, `cg-notify.timer`, `cg-upgrade.service` and `cg-upgrade.timer` to `/etc/systemd/system/`, replace the user and the paths in them, and:

   ```sh
   sudo systemctl daemon-reload
   sudo systemctl enable --now cg-notify.timer cg-upgrade.timer
   sudo systemctl start cg-notify.service; journalctl -u cg-notify.service
   ```

   The hours are in the server's time zone (`timedatectl`), and so is the day. The weekly upgrade also installs new major versions of cg; leave its timer out if you'd rather do that by hand (`cg update upgrade`).

**`--pull`** refuses, and nothing is sent, when the checkout has local changes, untracked files or commits of its own, is on another branch than the landing branch (also when the new commit names another one), has no `origin`, or is shallow. When the new commit records other extension versions, they are restored first, in a throwaway clone, and only then does the checkout move. If that fails (a repository can't be reached, or a version needs a newer cg), the checkout stays where it was, the day's notice still goes out with the current list, and the run counts as failed, so you hear about it; the next run tries again. In a workspace that lands locally (`worktree.landingStrategy` `local`) nothing is sent then, because its list is the checkout's. An update runs none of your git hooks, with two exceptions: in cg's store with git before 2.31, and a hook your git config includes only for cg's store or the temp folder.

**Who can push to the landing branch can run code on this server**, as on every machine that uses the workspace: the extensions the workspace names run there, unattended.

**When something is wrong:**
- **An extension needs a newer cg:** `cg update upgrade`.
- **An extension has no recorded commit:** run `cg extension update <name>` in a normal session, and land it.
- **You pulled by hand, or cg's store is lost** (`~/.config/consigliere/extensions`): repeat step 3. Better, never pull by hand: a run restores only what its own pull brings.
- **"local changes" that nobody made:** a power loss, a reboot or the 10-minute limit hit in the middle of an update. In a checkout nobody works in, once no git runs there (`pgrep -a git`):

  ```sh
  cd ~/workspace
  find .git -name '*.lock' -type f -delete
  git reset --hard origin/<branch> && git clean -fd   # deletes every local change
  ```

  `<branch>` is the landing branch: `main`, unless `.cg.json` sets `worktree.landingBranch`.

  Then repeat step 3.
- **The landing branch changed:** switch the checkout to the new one, then repeat step 3.

  ```sh
  cd ~/workspace
  git fetch origin && git switch <branch> && git merge --ff-only origin/<branch>
  ```

- **The runs end silently** after someone removed `notifier` from the workspace: the missing sign of life shows it.

## Set it up on a Mac

Copy [`examples/cg-notify.plist`](examples/cg-notify.plist) to `~/Library/LaunchAgents/`, replace the paths (the first is what `command -v cg` prints; its folder also goes into `PATH`), and:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/cg-notify.plist
launchctl kickstart gui/$(id -u)/cg-notify
tail -F ~/Library/Logs/cg-notify.log   # Ctrl-C when the run has reported
```

- **Without `--pull`,** when you work in the workspace there: a run reads what has landed as this machine knows it (`origin/<branch>` as last fetched), and a checkout in use would be refused anyway.
- **On a laptop, set no failure URL.** It often wakes before the network is up, and the next run succeeds.
- A Mac that sleeps misses runs, so give the monitoring service a whole day before it warns.

## Prompts at a time

A reminder with a time of day (`cg remind add … --time 19:00`) is in the day's notice, and is sent again in a prompt when its time has come. There is no prompt for a time that had already come when the notice was sent, nor for an overdue one-off reminder or an overdue series that counts from completion: those are only in the notice. With a notice before its deadline (`--notice`), a reminder is in the day's notice every day until it is done or snoozed, without a prompt before the deadline, and a snooze past the deadline ends with a prompt on its day. This needs `reminders` 0.6.0 or later, and nothing here has to be set.

**A prompt comes with the first run after its time.** With the hourly examples that is up to an hour late, and a time after the last run (21:00) gets no prompt. For closer times, run every 5 minutes from 07:00 to 23:55:

- **systemd:** in `cg-notify.timer`, `OnCalendar=*-*-* 07..23:00/5`.
- **launchd** has no ranges. In `cg-notify.plist`, replace the entries of `StartCalendarInterval` with twelve that have only a minute, so it starts every 5 minutes all day, and `ProgramArguments` with a command that does nothing before 07:00:

  ```xml
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>[ "$(date +%H)" -lt 7 ] || exec /Users/you/.local/bin/cg notify run</string>
  </array>
  ```
  ```xml
  <key>StartCalendarInterval</key>
  <array>
    <dict><key>Minute</key><integer>0</integer></dict>
    <dict><key>Minute</key><integer>5</integer></dict>
    <!-- … 10 to 50 the same way … -->
    <dict><key>Minute</key><integer>55</integer></dict>
  </array>
  ```

- **The monitoring** has to know the new window: with Healthchecks the cron schedule `*/5 7-23 * * *`, in the Home Assistant example `21:10` in the second automation becomes `23:59`. The time to wait before a warning can stay.
- **Don't start at midnight.** The first run of the day sends the day's notice, so it would arrive in the night.

## Notice when it stops

"Nothing arrived" also means "nothing is due", so set `heartbeat-url`. How long to wait before a warning: on a server about 2 hours within the day's window, on a laptop a whole day.

### Healthchecks

With [Healthchecks](https://healthchecks.io) (hosted or your own), create a check with a **cron** schedule that matches the timer, `0 7-21 * * *` in the server's time zone, and a grace time of 2 hours. For a laptop, use a simple schedule with a period of 1 day instead. Then:

| Setting | Value |
|---|---|
| `heartbeat-url` | the check's ping URL, `https://hc-ping.com/<uuid>` |
| `failure-url` | the same with `/fail` |

Healthchecks answers 200 for an unknown check too: after the first run, look at the check and see that the ping arrived.

### Home Assistant

[`examples/home-assistant.yaml`](examples/home-assistant.yaml) makes Home Assistant both the destination and the monitor. One queued automation tells the requests apart: the notice and the sign of life by their `interface`, a failure by a webhook ID of its own. It pushes the notice and remembers the day, and warns once a day when something was due and nothing was pushed (in a checkout you work in, see [Limits](#limits)), or when a run failed. A second automation warns when the signs of life stay away.

Home Assistant answers 200 **even for a wrong webhook ID**, so a delivery there proves nothing. The check for a due day without a push does. It can't see a wrong ID in `heartbeat-url` itself; the second automation does.

If Home Assistant is down, nothing warns you: use a monitor that runs elsewhere if that matters.

## Limits

- One destination at a time.
- One notice a day. A reminder that lands after it was sent comes the next day, unless it has a time that day: then the next run after that time sends a prompt.
- A prompt's time is the local time of the machine that runs `cg notify run`. One missed on its day (the machine was off) isn't sent later.
- A delivery is confirmed by the destination, not by the phone.
- The number in the sign of life is what `cg remind today` shows in this checkout: what has landed, plus this checkout's own changes. The notice has only what has landed. So in a checkout you work in, a reminder you haven't landed (or ticked off without landing it) makes the two differ, and the Home Assistant example may warn that nothing was pushed. With `--pull` they are the same, since the checkout is clean.
- Two runs at the same time can both send ([#96](https://github.com/mnemcik/cg-extensions/issues/96)). The examples never overlap.
- Old extension versions stay in cg's store.

## Tests

`tests/run.sh` runs both commands against a local HTTP listener, with scratch repositories, a real cg and a temporary configuration folder: both destinations and their exact requests, the cut at whole lines, failed answers, bad payloads, every settings refusal, the sign of life and the failure report, `--pull` between two "machines" (newer, unreachable and too new extension versions, every refusal), the environment cg and git run in, and signals in the middle of each long step. It needs `cg`, `git`, `curl`, `jq` and `python3`.
