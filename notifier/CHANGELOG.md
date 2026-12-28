# Changelog

## 0.1.2

- **Changed:** texts only, for reminders with a notice before their deadline (`reminders` 0.7.0): the usage text, the README, and the warning in the Home Assistant example, which now says "due or coming up".

## 0.1.1

- **Documented:** prompts at a reminder's time, which `reminders` 0.6.0 sends through this notifier: how late they come with the hourly examples, and what to change for a run every 5 minutes. No change to the commands or the default schedule.

## 0.1.0

- **Added:** `cg notify send`, the notifier side of `cg/reminders`' [notify interface](../reminders/README.md#notify-interface): delivers one `cg-notify` version 1 payload to an [ntfy](https://ntfy.sh) topic (title and text; cut at whole lines to 4,096 bytes with a `+N more` line) or to any webhook (the JSON, unchanged). Exit 0 only on a 2xx answer.
- **Added:** `cg notify run [--pull]`, for a scheduler you set up: sends the day's notice once, then a sign of life to a monitoring service, or a report without content when the run failed. `--pull` first updates the checkout from `origin`, and restores the extension versions the new commit records before the checkout moves.
- **Added:** six settings, from the environment or from private files in `~/.config/cg-notifier/`, never from the workspace; `detail` `counts` keeps titles on your machine.
- **Added:** examples for systemd, `launchd` and Home Assistant. Needs `reminders` 0.3.0 or later, `git`, `curl` and `jq`; macOS and Linux.
