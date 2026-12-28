#!/usr/bin/env bash
# Test suite for bin/cg-notify, against a local HTTP listener, scratch
# repositories, a real cg and a temporary configuration folder; never touches
# the caller's workspace, settings or cg store.
#
#   tests/run.sh             all groups, at the same time
#   tests/run.sh GROUP...    only these: send settings runs pull refusals environment signals
#
# Needs cg 2.0+, git, curl, jq and python3 (for the listener). The names A1-A20
# are the acceptance criteria of specs/gh-82-reminders-phone-notifier/spec.md.

set -u
here=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$here/.." && pwd)
NOTIFY="$SRC/bin/cg-notify"
for t in cg git curl jq python3; do command -v "$t" >/dev/null 2>&1 || { echo "the tests need $t on PATH" >&2; exit 1; }; done
REAL_CG=$(command -v cg) REAL_GIT=$(command -v git) REAL_CURL=$(command -v curl)

# With no group, or several, each runs as a process of its own, in its own temp
# folder, and its output is shown when it is done.
if [ "$#" -ne 1 ]; then
  [ "$#" -gt 0 ] || set -- send settings runs pull refusals environment signals
  D=$(mktemp -d "${TMPDIR:-/tmp}/cg-notify-tests.XXXXXX") || exit 1
  trap 'rm -rf "$D"' EXIT
  pids="" rc=0
  for g in "$@"; do "$0" "$g" </dev/null >"$D/$g" 2>&1 & pids="$pids $g:$!"; done
  for p in $pids; do wait "${p#*:}" || { rc=1; echo "group ${p%%:*} failed" >&2; }; cat "$D/${p%%:*}"; done
  exit "$rc"
fi
GROUP=$1
case "$GROUP" in send | settings | runs | pull | refusals | environment | signals) ;; *) echo "unknown group $GROUP" >&2; exit 2 ;; esac

T=$(mktemp -d "${TMPDIR:-/tmp}/cg-notify-test.XXXXXX") && [ -n "$T" ] && T=$(cd "$T" && pwd -P) && [ -n "$T" ] ||
  { echo "cannot create a temp directory" >&2; exit 1; }
LISTENER=""
trap '[ -z "$LISTENER" ] || { kill "$LISTENER"; wait "$LISTENER"; } 2>/dev/null; chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$*" >&2; }
# expect NAME WANT_EXIT CMD...: stdout and stderr in $out, kept for the A8 check.
expect() {
  local name=$1 want=$2 got; shift 2
  out=$("$@" 2>&1); got=$?
  printf '%s\n' "$out" >>"$T/all-output"
  if [ "$got" -eq "$want" ]; then ok; else bad "$name: exit $got, want $want; output: $out"; fi
}
contains() { case "$out" in *"$2"*) ok ;; *) bad "$1: output lacks '$2'; output: $out" ;; esac; }
same()     { if [ "$2" = "$3" ]; then ok; else bad "$1: got '$2', want '$3'"; fi; }
yes()      { local name=$1; shift; if "$@"; then ok; else bad "$name"; fi; }
no()       { local name=$1; shift; if "$@"; then bad "$name"; else ok; fi; }

# ---------------------------------------------------------------- the listener
LOG=$T/requests; mkdir "$LOG"
python3 "$here/listener.py" "$LOG" "$T/port" & LISTENER=$!
for _ in $(seq 600); do [ -s "$T/port" ] || ! kill -0 "$LISTENER" 2>/dev/null && break; sleep 0.1; done
[ -s "$T/port" ] || { echo "the listener didn't start" >&2; exit 1; }
HOST=127.0.0.1:$(cat "$T/port")
# s3cr3t and t0k3n must never show in an argument or in any output (A8)
BASE=http://$HOST/s3cr3t
TOKEN=t0k3n-abc
clear_log() { rm -f "${LOG:?}"/*; }
# reqs [PATH_END]: how many requests came, to paths ending so
reqs() {
  local n=0 f
  for f in "$LOG"/*.json; do [ -e "$f" ] || continue; case "$(jq -r .path "$f")" in *"${1-}") n=$((n + 1)) ;; esac; done
  echo "$n"
}
# req PATH_END: the file (without its ending) of the first request to it
req() {
  local f
  for f in "$LOG"/*.json; do [ -e "$f" ] || continue; case "$(jq -r .path "$f")" in *"$1") printf '%s\n' "${f%.json}"; return ;; esac; done
  printf '%s\n' "$T/no-such-request"
}
header() { jq -r --arg h "$2" '.headers[$h] // "none"' "$(req "$1").json"; }

# ---------------------------------------------------------------- environment
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 CONSIGLIERE_AUTO_UPDATE=0 CG_REMIND_TODAY=2026-12-02 CG_REMIND_NOW=12:00
unset CG_WORKSPACE CG_EXTENSION_WORKSPACE CG_SESSION_WORKTREE CG_SESSION_ID CLAUDE_CODE_SESSION_ID CG_COMMAND
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_SSH GIT_SSH_COMMAND http_proxy HTTP_PROXY all_proxy ALL_PROXY
for v in DESTINATION URL TOKEN DETAIL HEARTBEAT_URL FAILURE_URL TEST_LIMIT; do unset "CG_NOTIFIER_$v"; done
export HOME=$T/home TMPDIR=$T/tmp
mkdir -p "$HOME" "$TMPDIR" "$T/bin"

# every curl call's arguments are recorded
cat >"$T/bin/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$@" >>"$T/curl-args"
env >"$T/curl-env"
exec "$REAL_CURL" "\$@"
EOF
chmod +x "$T/bin/curl"
PATH=$T/bin:$PATH

# The extensions, in a repository of their own; probe is one that has nothing
# to do with reminders.
EXT=$T/ext; mkdir "$EXT"
cp -R "$SRC" "$EXT/notifier"; cp -R "$SRC/../reminders" "$EXT/reminders"
probe_version() { # VERSION [REQUIRED_CG]
  mkdir -p "$EXT/probe/bin"
  jq -n --arg v "$1" --arg cg "${2-}" '{manifest: 2, name: "probe", version: $v, description: "A probe for the tests",
    contributes: {commands: [{command: "probe", binary: "probe"}]}} + (if $cg == "" then {} else {requires: {cg: $cg}} end)' >"$EXT/probe/cg-extension.json"
  printf '#!/bin/sh\necho probe %s\n' "$1" >"$EXT/probe/bin/probe"; chmod +x "$EXT/probe/bin/probe"
  git -C "$EXT" add -A && git -C "$EXT" commit -q -m "probe $1"
}
git init -q -b main "$EXT"; probe_version 0.0.1

# machine NAME: this shell is now on that machine (its own cg store and settings)
machine() { export XDG_CONFIG_HOME=$T/$1/config; mkdir -p "$XDG_CONFIG_HOME"; }
# new_ws DIR EXTENSION...
new_ws() {
  local dir=$1 e; shift
  git init -q -b main "$dir" && cd "$dir" && cg init </dev/null >/dev/null 2>&1 || bad "setup: cg init in $dir"
  for e in "$@"; do cg extension install "$EXT" --path "$e" </dev/null >"$T/install.log" 2>&1 || bad "setup: installing $e: $(cat "$T/install.log")"; done
  git add -A && git commit -q -m init
}
# remind SUMMARY DUE: one landed reminder
remind() { cg remind add "$1" --due "$2" --project project-a >/dev/null && git add reminders && git commit -q -m "remind $1" || bad "setup: remind $1"; }
fresh_day() { rm -f "$(git rev-parse --git-common-dir)"/cg-reminders/notified-* "$(git rev-parse --git-common-dir)"/cg-reminders/prompted-*; clear_log; }
sent_mark() { [ -e "$(git rev-parse --git-common-dir)/cg-reminders/notified-$CG_REMIND_TODAY" ]; }
# set_file NAME VALUE: a settings file
set_file() { ( umask 077; mkdir -p "$XDG_CONFIG_HOME/cg-notifier"; printf '%s\n' "$2" >"$XDG_CONFIG_HOME/cg-notifier/$1" ); }
no_files() { rm -rf "$XDG_CONFIG_HOME/cg-notifier"; }
# standard settings: webhook, heartbeat, failure
use_webhook() {
  no_files; set_file destination webhook; set_file url "$BASE/push"
  set_file heartbeat-url "$BASE/alive"; set_file failure-url "$BASE/fail"
}
no_temp() { [ -z "$(ls -A "$TMPDIR")" ]; }

# one_workspace: WS, with two reminders due and one later
one_workspace() {
  machine one; CONFD=$XDG_CONFIG_HOME/cg-notifier
  WS=$T/ws; new_ws "$WS" reminders notifier
  [ "${1-}" = empty ] || three_reminders
}
three_reminders() {
  remind "Delete the rollback copy" 2026-11-30
  remind "Water the \"tall\" plants" 2026-12-02
  remind "Later" 2026-12-20
}
PAYLOAD='{"interface":"cg-notify","version":1,"sender":"reminders","date":"2026-12-02","title":"1 reminder for 2026-12-02","text":"due today  Water the plants","items":[],"detail":"titles","later":1}'
send() { printf '%s' "$1" | "$NOTIFY" send; }

# failed NAME PUSHES: the last run sent PUSHES notices, one empty report, no heartbeat
failed() {
  same "A10 $1: requests" "push $(reqs /push) fail $(reqs /fail) alive $(reqs /alive) all $(reqs)" "push $2 fail 1 alive 0 all $((1 + $2))"
  same "A10 $1: empty report" "$(bytes "$(req /fail).body")" 0
}
bytes() { wc -c <"$1" | tr -d ' '; }

if [ "$GROUP" = send ]; then
# ================================================================ A9 nothing due
one_workspace empty
use_webhook; clear_log
expect "A9 nothing due" 0 cg notify run
contains "A9 nothing due: says so" "nothing due on 2026-12-02"
same "A9 nothing due: only the heartbeat" "$(reqs) $(reqs /alive)" "1 1"
same "A9 heartbeat body" "$(cat "$(req /alive).body")" '{"interface":"cg-notify-heartbeat","version":1,"date":"2026-12-02","due":0}'
same "A9 heartbeat type" "$(header /alive content-type)" application/json

three_reminders

# ================================================================ A1 webhook
clear_log
expect "A1 send" 0 cg remind notify
same "A1 one POST" "$(reqs) $(reqs /push)" "1 1"
B=$(req /push)
yes "A1 the payload" jq -e '.interface == "cg-notify" and .detail == "titles" and (.items | length) == 2 and .items[1].summary == "Water the \"tall\" plants"' "$B.body" >/dev/null
same "A1 type" "$(header /push content-type)" application/json
same "A1 no token" "$(header /push authorization)" none
expect "A1 second run" 0 cg remind notify
contains "A1 second run: says so" "already sent for 2026-12-02"
same "A1 second run sends nothing" "$(reqs)" 1
# a prompt at a time (#105): from cg remind notify, once the day's notice was sent
cg remind add "Evening reading" --due 2026-12-02 --time 19:00 --project project-a >/dev/null && git add reminders && git commit -q -m timed || bad "setup: a timed reminder"
clear_log
expect "#105 prompt: webhook" 0 env CG_REMIND_NOW=19:00 cg notify run
contains "#105 prompt: the run says so" "sent a prompt for 2026-12-02 to notifier (1 reminder at 19:00)"
same "#105 prompt: one push, one sign of life" "$(reqs) $(reqs /push) $(reqs /alive)" "2 1 1"
yes "#105 prompt: the payload" jq -e '.kind == "prompt" and .title == "1 reminder at 19:00" and .items[0].time == "19:00" and (.items | length) == 1' "$(req /push).body" >/dev/null
use_webhook; set_file destination ntfy; set_file url "$BASE/topic"
rm -f "$(git rev-parse --git-common-dir)"/cg-reminders/prompted-*; clear_log
expect "#105 prompt: ntfy" 0 env CG_REMIND_NOW=19:00 cg remind notify
same "#105 prompt: ntfy title" "$(header /topic x-title)" "1 reminder at 19:00"
same "#105 prompt: ntfy text" "$(cat "$(req /topic).body")" "19:00 Evening reading  (project-a)"
set_file detail counts; rm -f "$(git rev-parse --git-common-dir)"/cg-reminders/prompted-*; clear_log
expect "#105 prompt: counts" 0 env CG_REMIND_NOW=19:00 cg notify run
same "#105 prompt: counts give no time" "$(header /topic x-title) $(cat "$(req /topic).body")" "1 reminder now 1 due"
# a notice before a deadline (#117): in the day's notice, and counted by the sign of life
set_file detail titles; cg remind add "Renew the passport" --due 2027-06-30 --notice 7m --project project-a >/dev/null && git add reminders && git commit -q -m notice || bad "setup: a reminder with a notice"
fresh_day
expect "#117 notice: ntfy" 0 cg notify run
same "#117 notice: ntfy title" "$(header /topic x-title)" "4 reminders for 2026-12-02 (1 overdue, 1 coming up)"
contains_file() { if grep -qF -- "$3" "$2"; then ok; else bad "$1: $(cat "$2")"; fi; }
contains_file "#117 notice: ntfy text" "$(req /topic).body" "due in 210d  Renew the passport  (project-a)"
contains_file "#117 notice: the sign of life counts it" "$(req /alive).body" '"due":4}'
use_webhook; fresh_day
expect "#117 notice: webhook" 0 cg notify run
yes "#117 notice: the payload" jq -e '.items[3].due_in_days == 210 and .items[3].overdue_days == 0 and (.items | length) == 4' "$(req /push).body" >/dev/null
contains_file "#117 notice: webhook, the same count" "$(req /alive).body" '"due":4}'
git rm -q reminders/*renew-the-passport* && git commit -q -m "notice: gone" || bad "setup: remove the reminder with a notice"
use_webhook; git rm -q reminders/*evening-reading* && git commit -q -m "timed: gone" || bad "setup: remove the timed reminder"
# byte for byte, also with a final newline, DEL and multi-byte characters
clear_log
printf '{"interface":"cg-notify","version":1,"date":"d","title":"t","text":"a\177 \303\251 \\u0007"}  \n\n' >"$T/odd"
expect "A1 bytes" 0 "$NOTIFY" send <"$T/odd"
yes "A1 byte for byte" cmp -s "$T/odd" "$(req /push).body"

# curl asks for a 100-continue only for a body over 1 MB
clear_log; jq -nc '{interface: "cg-notify", version: 1, date: "d", title: "t", text: ("x" * 1100000)}' >"$T/big"
expect "N7 a big payload" 0 "$NOTIFY" send <"$T/big"
same "N7 no Expect header" "$(header /push expect)" none
yes "N7 a big payload: byte for byte" cmp -s "$T/big" "$(req /push).body"

# ================================================================ A9, A11 run
fresh_day
expect "A9 sent" 0 cg notify run
contains "A9 passes the output on" "sent the reminders for 2026-12-02 to notifier"
same "A9 sent: push and heartbeat" "$(reqs) $(reqs /push) $(reqs /alive)" "2 1 1"
yes "A9 four fields" jq -e '. == {interface: "cg-notify-heartbeat", version: 1, date: "2026-12-02", due: 2}' "$(req /alive).body" >/dev/null
clear_log
expect "A9 already sent" 0 cg notify run
same "A9 already sent: heartbeat only" "$(reqs) $(reqs /alive)" "1 1"
same "A9 already sent: due" "$(jq .due "$(req /alive).body")" 2
clear_log; set_file heartbeat-url "$BASE/alive/code/500"
expect "A11 heartbeat fails" 1 cg notify run
contains "A11 heartbeat fails: says so" "the sign of life failed: HTTP 500"
same "A11 no failure report" "$(reqs) $(reqs /fail)" "1 0"
clear_log; rm "$XDG_CONFIG_HOME/cg-notifier/heartbeat-url"
expect "A11 no heartbeat URL" 0 cg notify run
contains "A11 no heartbeat URL: says so" "nobody will notice when these runs stop"
fresh_day; set_file url "$BASE/push/code/500"
expect "A11 no heartbeat URL, failed run" 1 cg notify run

# ================================================================ A2 ntfy
use_webhook; set_file destination ntfy; set_file url "$BASE/topic"; set_file token "$TOKEN"; fresh_day
expect "A2 ntfy" 0 cg remind notify
same "A2 one POST" "$(reqs) $(reqs /s3cr3t/topic)" "1 1"
same "A2 title" "$(header /topic x-title)" "2 reminders for 2026-12-02 (1 overdue)"
same "A2 token" "$(header /topic authorization)" "Bearer $TOKEN"
same "A2 text" "$(cat "$(req /topic).body")" "$(printf 'overdue 2d  Delete the rollback copy  (project-a)\ndue today  Water the "tall" plants  (project-a)')"
rm "$XDG_CONFIG_HOME/cg-notifier/token"; clear_log
P=$(jq -nc '{interface: "cg-notify", version: 1, date: "d", title: "a \"b\" \\ c\r\nX-Injected: 1 é", text: "x\n"}')
expect "A2 odd title" 0 send "$P"
same "A2 odd title: escaped" "$(header /topic x-title)" 'a "b" \ c  X-Injected: 1 é'
same "A2 no injected header" "$(header /topic x-injected)" none
same "A2 no token" "$(header /topic authorization)" none
same "A2 final newline kept" "$(od -An -tx1 <"$(req /topic).body" | tr -d ' \n')" 780a

# ================================================================ A3 the cut
# cut TEXT_AS_JQ_FILTER: sends it, the body in $T/body
cut_text() {
  clear_log
  jq -nc "{interface: \"cg-notify\", version: 1, date: \"d\", title: \"t\", text: ($1)}" >"$T/p"
  jq -j .text "$T/p" >"$T/text"
  expect "A3 $1" 0 "$NOTIFY" send <"$T/p"
  cp "$(req /topic).body" "$T/body"
}
check_cut() { # NAME: whole lines from the start, right count, and as many as fit
  python3 - "$T/text" "$T/body" <<'PY' && ok || bad "A3 $1"
import sys
text, body = (open(p, "rb").read() for p in sys.argv[1:])
lines, got = text.split(b"\n"), body.split(b"\n")
kept = got[:-1]
tail = lambda n: b"+%d more (cg remind today)" % n
assert len(body) <= 4096 and kept == lines[:len(kept)]
assert got[-1] == tail(len(lines) - len(kept)), got[-1]
more = lines[:len(kept) + 1] + [tail(len(lines) - len(kept) - 1)]
assert len(b"\n".join(more)) > 4096
PY
}
cut_text '"x" * 4096'; yes "A3 exactly 4096 whole" cmp -s "$T/text" "$T/body"; same "A3 4096" "$(bytes "$T/body")" 4096
cut_text '("é" * 1024 + "\n") * 2 | .[0:-3] + "zz"'; yes "A3 multi-byte whole" cmp -s "$T/text" "$T/body"
cut_text '[range(200) | "overdue \(.)d  Reminder number \(.)"] | join("\n")'; check_cut "ascii lines"
for n in 0 1 2 3; do cut_text "[range(400) | \"é€😀 \\(.)\" + \"y\" * $n] | join(\"\\n\")"; check_cut "multi-byte lines $n"; done
cut_text '[range(2100) | "z"] | join("\n")'; check_cut "many short lines"
cut_text '"x" * 4097'; same "A3 one long line" "$(cat "$T/body")" "+1 more (cg remind today)"
cut_text '"x" * 5000 + "\nshort"'; same "A3 first line too long" "$(cat "$T/body")" "+2 more (cg remind today)"

# ================================================================ A4 failed deliveries
use_webhook
for c in 302 403 500; do
  fresh_day; set_file url "$BASE/push/code/$c"
  expect "A4 $c" 1 cg remind notify
  contains "A4 $c: says so" "HTTP $c"
  same "A4 $c: one request" "$(reqs)" 1
  no "A4 $c: not recorded" sent_mark
done
set_file url "$BASE/push/slow"; clear_log
expect "A4 no answer in time" 1 env CG_NOTIFIER_TEST_LIMIT=1 cg remind notify
contains "A4 no answer: says so" "no finished answer within 1 seconds"
no "A4 no answer: not recorded" sent_mark
set_file url "http://127.0.0.1:1/s3cr3t"
expect "A4 refused connection" 1 cg remind notify
contains "A4 refused connection: says so" "the connection failed (curl exit 7)"
case "$out" in *127.0.0.1*) bad "A4 names the host" ;; *) ok ;; esac
set_file url "$BASE/push"; clear_log
expect "A4 the next run sends" 0 cg remind notify
same "A4 the next run: one POST" "$(reqs /push)" 1

# ================================================================ A5 bad payloads
clear_log
expect "A5 empty" 1 send ""
expect "A5 not JSON" 1 send "hello"
expect "A5 cut off" 1 send "${PAYLOAD%?}"
expect "A5 two objects" 1 send "$PAYLOAD $PAYLOAD"
expect "A5 an array" 1 send "[$PAYLOAD]"
expect "A5 other interface" 1 send "$(printf '%s' "$PAYLOAD" | jq -c '.interface = "other"')"
expect "A5 version 2" 1 send "$(printf '%s' "$PAYLOAD" | jq -c '.version = 2')"
for k in date title text; do
  expect "A5 no $k" 1 send "$(printf '%s' "$PAYLOAD" | jq -c "del(.$k)")"
  expect "A5 $k a number" 1 send "$(printf '%s' "$PAYLOAD" | jq -c ".$k = 1")"
done
printf '%s\0' "$PAYLOAD" >"$T/nul"
expect "A5 a NUL byte" 1 "$NOTIFY" send <"$T/nul"
contains "A5 says so" "refused"
same "A5 no request" "$(reqs)" 0
expect "send with an argument" 2 "$NOTIFY" send x

# ================================================================ A6 counts
set_file detail counts; fresh_day
expect "A6 titles by hand" 1 cg remind notify
contains "A6 titles by hand: says why" "use cg remind notify --counts"
same "A6 titles by hand: no request" "$(reqs)" 0
expect "A6 run" 0 cg notify run
same "A6 text" "$(jq -r '.text + "|" + .detail' "$(req /push).body")" "2 due, 1 overdue|counts"
no "A6 no title left" grep -rqi 'rollback\|plants' "$LOG"

fi
if [ "$GROUP" = settings ]; then
# ================================================================ A7 settings
one_workspace
# refused NAME MESSAGE: send and run both refuse, with no request but run's report
refused() {
  clear_log
  expect "A7 $1: send" 1 send "$PAYLOAD"; contains "A7 $1: send names it" "$2"
  same "A7 $1: send makes no request" "$(reqs)" 0
  expect "A7 $1: run" 1 "${RUN[@]}"; contains "A7 $1: run names it" "$2"
  same "A7 $1: run makes no other request" "$(reqs)" "$(reqs /fail)"
}
RUN=(cg notify run)
use_webhook; rm "$CONFD/destination"; refused "no destination" "setting destination (CG_NOTIFIER_DESTINATION) is missing"
use_webhook; rm "$CONFD/url"; refused "no url" "setting url (CG_NOTIFIER_URL) is missing"
no_files; refused "no folder" "setting destination"
use_webhook; set_file destination email; refused "unknown destination" "setting destination"
use_webhook; set_file detail all; refused "unknown detail" "setting detail"
for v in "ftp://$HOST/s3cr3t" "s3cr3t" "https://" "$BASE/a b" "$BASE/\"x" "$BASE/\\x" "$(printf '%s/\033x' "$BASE")"; do
  use_webhook; set_file url "$v"; refused "url $v" "setting url"
  use_webhook; set_file heartbeat-url "$v"; refused "heartbeat-url $v" "setting heartbeat-url"
done
use_webhook; set_file failure-url "s3cr3t"; refused "failure-url" "setting failure-url"
for v in 't0k3n x' 't0k3n"' 't0k3n\x'; do use_webhook; set_file token "$v"; refused "token $v" "setting token"; done
use_webhook; set_file url "$(printf '%s/push\n%s/other' "$BASE" "$BASE")"; refused "two lines" "must hold one line"
use_webhook; ( umask 077; printf '%s/push\0' "$BASE" >"$CONFD/url" ); refused "a NUL byte" "setting url"
use_webhook; chmod 640 "$CONFD/url"; refused "file mode 640" "setting url: the file is refused"
use_webhook; chmod 604 "$CONFD/url"; refused "file mode 604" "setting url: the file is refused"
use_webhook; mv "$CONFD/url" "$T/elsewhere"; ln -s "$T/elsewhere" "$CONFD/url"; refused "file a link" "setting url: the file is refused"
use_webhook; rm "$CONFD/url"; mkdir -m 700 "$CONFD/url"; refused "file a folder" "setting url: the file is refused"
use_webhook; chmod 770 "$CONFD"; refused "folder mode 770" "the settings folder cg-notifier is refused"
use_webhook; chmod 702 "$CONFD"; refused "folder mode 702" "the settings folder cg-notifier is refused"
use_webhook; mv "$CONFD" "$T/confd"; ln -s "$T/confd" "$CONFD"; refused "folder a link" "the settings folder cg-notifier is refused"
rm "$CONFD"; rm -rf "$T/confd"; printf x >"$CONFD"; refused "folder a file" "the settings folder cg-notifier is refused"; rm "$CONFD"
# another user's: a fake id says that this user is someone else
mkdir "$T/other-id"; printf '#!/bin/sh\necho 4242\n' >"$T/other-id/id"; chmod +x "$T/other-id/id"
use_webhook; RUN=(env PATH="$T/other-id:$PATH" cg notify run)
expect "A7 another user's folder" 1 "${RUN[@]}"; contains "A7 another user's folder: named" "the settings folder cg-notifier is refused"
# a folder that can't be looked up or read is refused, also when variables give the
# rest: detail must not fall back to titles without a word (root may read it all)
if [ "$(id -u)" != 0 ]; then
  RUN=(env CG_EXTENSION_WORKSPACE="$PWD" "$NOTIFY" run)
  export CG_NOTIFIER_DESTINATION=webhook CG_NOTIFIER_URL="$BASE/push"
  for m in 000 400 600 100; do
    use_webhook; set_file detail counts; chmod "$m" "$CONFD"; refused "folder mode $m" "the settings folder cg-notifier is refused"; chmod 700 "$CONFD"
  done
  use_webhook; set_file detail counts; chmod 600 "$XDG_CONFIG_HOME"; refused "a folder above it" "a folder above it can't be searched"; chmod 700 "$XDG_CONFIG_HOME"
  mkdir "$T/shut"; mv "$XDG_CONFIG_HOME" "$T/shut/conf"; ln -s "$T/shut/conf" "$XDG_CONFIG_HOME"; chmod 600 "$T/shut"
  refused "a link above it into a closed folder" "a folder above it can't be searched"
  chmod 700 "$T/shut"; rm "$XDG_CONFIG_HOME"; mv "$T/shut/conf" "$XDG_CONFIG_HOME"
  unset CG_NOTIFIER_DESTINATION CG_NOTIFIER_URL; RUN=(cg notify run)
fi
# without the folder the variables are enough, and with a file of CRLF one line
no_files; fresh_day
expect "S3 no folder, variables" 0 env CG_NOTIFIER_DESTINATION=webhook CG_NOTIFIER_URL="$BASE/var" cg notify run
same "S3 no folder: sent" "$(reqs /var)" 1
use_webhook; set_file url "$(printf '%s/crlf\r' "$BASE")"; clear_log
expect "S2 CRLF" 0 send "$PAYLOAD"; same "S2 CRLF: path" "$(reqs /crlf)" 1

fi
if [ "$GROUP" = runs ]; then
# ================================================================ A10 failed runs
one_workspace
use_webhook; set_file url "$BASE/code/500"; fresh_day
expect "A10 notify fails" 1 cg notify run
same "A10 notify fails: requests" "$(reqs /fail) $(reqs /alive) $(reqs)" "1 0 2"
use_webhook; set_file token 'a b'; clear_log
expect "A10 bad token" 1 cg notify run; failed "bad token" 0
use_webhook; set_file url nonsense; clear_log
expect "A10 bad url" 1 cg notify run; failed "bad url" 0
use_webhook; clear_log; chmod 755 "$CONFD"; expect "folder readable by others is fine" 0 cg notify run
# fake cg: FAKE_TODAY and FAKE_NOTIFY replace the output of those two commands
mkdir "$T/fake"
cat >"$T/fake/cg" <<EOF
#!/bin/sh
case "\$*" in
  "remind today --json") [ -z "\${FAKE_TODAY+x}" ] || { printf '%s' "\$FAKE_TODAY"; exit "\${FAKE_RC:-0}"; } ;;
  "remind notify"*) [ -z "\${FAKE_NOTIFY+x}" ] || { echo "\$FAKE_NOTIFY"; exit 0; } ;;
esac
exec "$REAL_CG" "\$@"
EOF
chmod +x "$T/fake/cg"
run_fake() { env PATH="$T/fake:$PATH" CG_EXTENSION_WORKSPACE="$WS" "$@" "$NOTIFY" run; }
clear_log
expect "A10 no notifier" 1 run_fake FAKE_NOTIFY="no notifier installed"
contains "A10 no notifier: says so" "nothing was sent"; failed "no notifier" 0
for t in "" "[] []" "{}" "null" "No reminders."; do
  fresh_day; expect "A10 today prints '$t'" 1 run_fake FAKE_TODAY="$t"; failed "today prints '$t'" 1
done
fresh_day; expect "A10 today fails" 1 run_fake FAKE_TODAY="[]" FAKE_RC=1; failed "today fails" 1
# a missing tool: a PATH that has everything but it
for tool in cg git jq; do
  rm -rf "$T/less"; mkdir "$T/less"
  for t in bash sh env cat tr find id date mktemp rm grep sleep curl cg git jq; do
    [ "$t" = "$tool" ] || ln -s "$(command -v "$t")" "$T/less/$t"
  done
  clear_log
  expect "A10 no $tool" 1 env PATH="$T/less" CG_EXTENSION_WORKSPACE="$WS" "$NOTIFY" run
  contains "A10 no $tool: named" "$tool not found on PATH"; failed "no $tool" 0
done
use_webhook; set_file failure-url "$BASE/fail/code/500"; set_file url "$BASE/code/500"; fresh_day
expect "R8 the report fails" 1 cg notify run; contains "R8 says so" "the failure report failed: HTTP 500"

# ================================================================ A17, A18
use_webhook; fresh_day
printf 'proxy = "http://127.0.0.1:1"\n' >"$HOME/.curlrc"
expect "A17 .curlrc" 0 cg notify run; same "A17 .curlrc: no effect" "$(reqs)" 2
rm "$HOME/.curlrc"
set_file url "$BASE/[1-3]{a,b}"; clear_log
expect "A17 brackets" 0 send "$PAYLOAD"
same "A17 brackets: one request" "$(reqs) $(jq -r .path "$LOG"/*.json)" "1 /s3cr3t/[1-3]{a,b}"
use_webhook
new_ws "$T/ws2" reminders notifier; remind "Of the other workspace" 2026-12-02; cd "$WS" || exit 1
fresh_day
# cg itself picks the serving workspace; the calls a run makes must stay in it
expect "A17 another CG_WORKSPACE" 0 env CG_WORKSPACE="$T/ws2" CG_EXTENSION_WORKSPACE="$WS" "$NOTIFY" run
yes "A17 another CG_WORKSPACE: its own list" grep -q rollback "$(req /push).body"
same "A17 another CG_WORKSPACE: its own count" "$(jq .due "$(req /alive).body")" 2
set_file token "$TOKEN"; clear_log
printf '#!/bin/sh\nenv >>"%s"\nexec "%s" "$@"\n' "$T/child-env" "$REAL_CG" >"$T/fake/cg"
expect "A8 names the caller exports" 0 env payload=x title=x body=x URL=x TOKEN=x HEARTBEAT_URL=x FAILURE_URL=x PATH="$T/fake:$PATH" CG_EXTENSION_WORKSPACE="$WS" "$NOTIFY" run
printf '%s' "$PAYLOAD" >"$T/p"
expect "A8 names the caller exports: send" 0 env payload=x title=x body=x "$NOTIFY" send <"$T/p"
no "A8 no payload in curl's environment" grep -q 'Water the' "$T/curl-env"
expect "A8 names the caller exports: ntfy" 0 env payload=x title=x body=x CG_NOTIFIER_DESTINATION=ntfy "$NOTIFY" send <"$T/p"
no "A8 no title or text in curl's environment" grep -q 'Water the\|1 reminder for' "$T/curl-env"
no "A8 no setting in a child's environment" grep -q 's3cr3t\|t0k3n' "$T/child-env"
fresh_day
expect "A18 empty variables win" 0 env CG_NOTIFIER_TOKEN= CG_NOTIFIER_HEARTBEAT_URL= cg notify run
same "A18 no token, no heartbeat" "$(header /push authorization) $(reqs /alive)" "none 0"
no_files; mkdir -p .config/cg-notifier cg-notifier; chmod 700 .config/cg-notifier cg-notifier
for d in .config/cg-notifier cg-notifier; do echo webhook >$d/destination; echo "$BASE/ws" >$d/url; chmod 600 $d/*; done
cp .cg.json "$T/cg.json"
jq --arg u "$BASE/ws" '. + {notifier: {destination: "webhook", url: $u}, CG_NOTIFIER_URL: $u}' "$T/cg.json" >.cg.json
fresh_day
expect "A18 settings in the workspace" 1 cg notify run
expect "A18 a relative XDG_CONFIG_HOME" 1 env XDG_CONFIG_HOME=. CG_EXTENSION_WORKSPACE="$WS" "$NOTIFY" run
same "A18 settings in the workspace: no request" "$(reqs)" 0
rm -rf .config cg-notifier; cp "$T/cg.json" .cg.json
expect "A18 unknown argument" 2 cg notify run --pul
expect "A18 unknown command" 2 "$NOTIFY" sned

fi

# ================================================================ --pull: two machines
use_webhook_on() { machine "$1"; use_webhook; CONFD=$XDG_CONFIG_HOME/cg-notifier; }
two_machines() {
ORIGIN=$T/origin.git; git init -q --bare -b main "$ORIGIN"
machine dev; DEV=$T/dev/ws; new_ws "$DEV" reminders notifier probe
remind "Delete the rollback copy" 2026-11-30
git remote add origin "$ORIGIN"; git push -q -u origin main
use_webhook_on trig; TRIG=$T/trig/ws
git clone -q "$ORIGIN" "$TRIG"
# the README's first-time restore: in a throwaway clone, as the pull does it
git clone -q "$TRIG" "$T/restore" && ( cd "$T/restore" && cg init --force ) </dev/null >"$T/restore.log" 2>&1 || bad "setup: restore: $(cat "$T/restore.log")"
rm -rf "$T/restore"
}
land() { git add -A && git commit -q --no-verify --allow-empty -m land && git push -q origin main; }
on_dev() { machine dev; cd "$DEV" || exit 1; }
on_trig() { machine trig; cd "$TRIG" || exit 1; }
at_origin() { [ "$(git rev-parse HEAD)" = "$(git -C "$ORIGIN" rev-parse main)" ]; }
clean() { [ -z "$(git status --porcelain)" ]; }

if [ "$GROUP" = pull ]; then
two_machines
on_trig; clear_log
expect "A12 up to date" 0 cg notify run --pull; same "A12 up to date: sent" "$(reqs /push) $(reqs /alive)" "1 1"
on_dev; remind "Pulled reminder" 2026-12-02; git push -q origin main
on_trig; fresh_day
expect "A12 behind" 0 cg notify run --pull
yes "A12 fast-forwarded" at_origin; yes "A12 clean" clean
yes "A12 the new reminder is in the notice" grep -q "Pulled reminder" "$(req /push).body"
same "A12 due" "$(jq .due "$(req /alive).body")" 2

# ---------------------------------------------------------------- A13
probe_version 0.0.2
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; land
on_trig; same "A13 before" "$(cg probe)" "probe 0.0.1"; fresh_day
expect "A13 a newer extension" 0 cg notify run --pull
yes "A13 at the commit" at_origin; yes "A13 clean" clean; yes "A13 no temp folder" no_temp
same "A13 the new version runs" "$(cg probe)" "probe 0.0.2"
same "A13 requests" "$(reqs /push) $(reqs /alive) $(reqs)" "1 1 2"

# cg init gets .cg.json as the check parsed it: here without the doubled key
mkdir "$T/seeinit"; printf '#!/bin/sh\n[ "$1" != init ] || cp .cg.json "%s"\nexec "%s" "$@"\n' "$T/seen.json" "$REAL_CG" >"$T/seeinit/cg"; chmod +x "$T/seeinit/cg"
on_dev; cp .cg.json "$T/plain.json"; sed '1s/{/{"zz": 1, "zz": 2,/' "$T/plain.json" >.cg.json; land
on_trig; expect "A13 a doubled key" 0 env PATH="$T/seeinit:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
same "A13 a doubled key: once for cg init" "$(grep -o '"zz"' "$T/seen.json" | wc -l | tr -d ' ')" 1
on_dev; cp "$T/plain.json" .cg.json; land; on_trig; expect "A13 a doubled key: undone" 0 cg notify run --pull

# hooks from the user's own git config don't run in the checkout or in the clone
mkdir "$T/hooks"; printf '#!/bin/sh\necho "$0 $(pwd) ${GIT_DIR-}" >>"%s"\n' "$T/hooks-ran" >"$T/hooks/post-checkout"; chmod +x "$T/hooks/post-checkout"
for h in reference-transaction post-merge post-index-change; do cp "$T/hooks/post-checkout" "$T/hooks/$h"; done
printf '[core]\n\thooksPath = %s\n' "$T/hooks" >"$T/hooks.conf"
GIT_CONFIG_GLOBAL="$T/hooks.conf" git clone -q "$ORIGIN" "$T/hooked"; yes "A13 hooks: they work" [ -s "$T/hooks-ran" ]; rm -rf "$T/hooked" "$T/hooks-ran"
probe_version 0.0.201
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; land
on_trig; expect "A13 hooks" 0 env GIT_CONFIG_GLOBAL="$T/hooks.conf" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$T/hooks" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; yes "A13 hooks: at the commit" at_origin
no "A13 hooks: none ran" [ -e "$T/hooks-ran" ]
# the same for hooks defined in the config itself, which git knows since 2.54
rm -f "$T/hooks-ran"; { printf '[hook "my.own"]\n\tcommand = %s\n' "$T/hooks/post-checkout"; printf '\tevent = %s\n' post-checkout reference-transaction post-merge post-index-change; } >"$T/hooks.conf"
GIT_CONFIG_GLOBAL="$T/hooks.conf" git clone -q "$ORIGIN" "$T/hooked"; rm -rf "$T/hooked"
[ -s "$T/hooks-ran" ] || echo "note: this git has no hooks in its config" >&2
rm -f "$T/hooks-ran"; probe_version 0.0.202
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; land
on_trig; expect "A13 config hooks" 0 env GIT_CONFIG_GLOBAL="$T/hooks.conf" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=a.b GIT_CONFIG_VALUE_0=c CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; yes "A13 config hooks: at the commit" at_origin
no "A13 config hooks: none ran" [ -e "$T/hooks-ran" ]
# a file system monitor doesn't run either; and a count written as git accepts it
printf '#!/bin/sh\n: >"%s"\n' "$T/monitor-ran" >"$T/monitor"; chmod +x "$T/monitor"; printf '[core]\n\tfsmonitor = %s\n' "$T/monitor" >"$T/hooks.conf"
GIT_CONFIG_GLOBAL="$T/hooks.conf" git status >/dev/null 2>&1; yes "A13 monitor: it works" [ -e "$T/monitor-ran" ]
for n in 01 " 1" +1 008; do
  rm -f "$T/monitor-ran" "$T/hooks-ran"
  expect "A13 count '$n'" 0 env GIT_CONFIG_GLOBAL="$T/hooks.conf" GIT_CONFIG_COUNT="$n" $(for i in 0 1 2 3 4 5 6 7; do echo "GIT_CONFIG_KEY_$i=core.hooksPath GIT_CONFIG_VALUE_$i=$T/hooks"; done) CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
  no "A13 count '$n': no monitor" [ -e "$T/monitor-ran" ]; no "A13 count '$n': no hook" [ -e "$T/hooks-ran" ]
done

# a linked folder: the restore doesn't write through it
mkdir "$T/outside"
on_dev; note=$(ls notes | head -1); mv notes/* "$T/outside/"; rmdir notes; ln -s "$T/outside" notes; land
on_trig; expect "A13 linked folder: set-up" 0 cg notify run --pull; rm "$T/outside/$note"
probe_version 0.0.21
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; rm -f "$T/outside/$note"; land
on_trig; expect "A13 linked folder" 0 cg notify run --pull; yes "A13 linked folder: at the commit" at_origin
no "A13 linked folder: nothing written through it" [ -e "$T/outside/$note" ]
on_dev; rm notes; mkdir notes; cp "$T/outside"/* notes/; land; on_trig; expect "A13 linked folder: undone" 0 cg notify run --pull

# ---------------------------------------------------------------- A14
# stays NAME: the checkout didn't move, a notice went out once, and the run failed
stays() {
  same "A14 $1: the checkout stays" "$(git rev-parse HEAD)" "$OLD"; yes "A14 $1: clean" clean; yes "A14 $1: no temp folder" no_temp
  failed "$1" 1
  yes "A14 $1: the fetched reminders" grep -q "$2" "$(req /push).body"
}
probe_version 0.0.3
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; remind "With version three" 2026-12-02; land
on_trig; fresh_day; OLD=$(git rev-parse HEAD); mv "$EXT" "$EXT.away"
expect "A14 unreachable" 1 cg notify run --pull; stays unreachable "With version three"
contains "A14 unreachable: says so" "restoring the extension versions"
clear_log
expect "A14 unreachable again" 1 cg notify run --pull; same "A14 sent once" "$(reqs /push) $(reqs /fail)" "0 1"
mv "$EXT.away" "$EXT"; clear_log
expect "A14 the cause is gone" 0 cg notify run --pull
yes "A14 the cause is gone: at the commit" at_origin; same "A14 the cause is gone: version" "$(cg probe)" "probe 0.0.3"
same "A14 the cause is gone: heartbeat" "$(reqs /alive) $(reqs)" "1 1"
# a version that needs a newer cg: its commit is written into .cg.json by hand
good=$(jq -r '.extensions[] | select(.name == "probe") | .commit' .cg.json)
set_commit() { jq "(.extensions[] | select(.name == \"probe\")) |= $1" .cg.json >"$T/cg.json" && cp "$T/cg.json" .cg.json; }
probe_version 0.0.4 99.0.0; needs_new=$(git -C "$EXT" rev-parse HEAD)
on_dev; set_commit "(.commit = \"$needs_new\" | .version = \"0.0.4\")"; land
on_trig; fresh_day; OLD=$(git rev-parse HEAD)
expect "A14 needs a newer cg" 1 cg notify run --pull; stays "needs a newer cg" "With version three"
contains "A14 needs a newer cg: says so" "99.0.0"
on_dev; set_commit "(.commit = \"$good\" | .version = \"0.0.3\")"; land
on_trig; clear_log; expect "A14 no newer cg needed" 0 cg notify run --pull; yes "A14 no newer cg needed: at the commit" at_origin
same "A14 no newer cg needed: heartbeat" "$(reqs /alive) $(reqs)" "1 1"; OLD=$(git rev-parse HEAD)
# an entry without a commit, or without a full one, in any form cg would read: cg init must not run
mkdir "$T/noinit"; printf '#!/bin/sh\n[ "$1" != init ] || : >"%s"\nexec "%s" "$@"\n' "$T/init-ran" "$REAL_CG" >"$T/noinit/cg"; chmod +x "$T/noinit/cg"
on_dev; set_commit "del(.commit)"; land
on_trig; fresh_day
expect "A14 no commit" 1 env PATH="$T/noinit:$PATH" cg notify run --pull; stays "no commit" "With version three"
contains "A14 no commit: names it and the fix" "run cg extension update probe"
cp "$DEV/.cg.json" "$T/unpinned.json"
for n in 'x; touch y' '--all' $'probe\nprobe'; do
  on_dev; jq --arg n "$n" '(.extensions[] | select(.name == "probe")).name = $n' "$T/unpinned.json" >.cg.json; land
  on_trig; clear_log; expect "A14 name $n" 1 env PATH="$T/noinit:$PATH" cg notify run --pull; contains "A14 name $n: says so" "without a valid name"
  case "$out" in *"cg extension update"*) bad "A14 name $n: in a command" ;; *) ok ;; esac
done
for e in 'del(.commit) | .name = ""' '.commit = ""' '.commit = "main"' '.commit = 1' '.commit = "'"$good"'0"' '.commit = "'"$good"'" | .Commit = "main"' '.commit += "\n"' '.Commit = "main"'; do
  on_dev; cp "$T/unpinned.json" .cg.json; set_commit "($e)"; land
  on_trig; clear_log; expect "A14 no commit: $e" 1 env PATH="$T/noinit:$PATH" cg notify run --pull; contains "A14 no commit: $e: says so" "has no recorded commit"
done
for k in Extensions exten$'\305\277'ions; do
  on_dev; jq --arg k "$k" 'with_entries(if .key == "extensions" then .key = $k else . end)' "$T/unpinned.json" >.cg.json; land
  on_trig; clear_log; expect "A14 no commit: key $k" 1 env PATH="$T/noinit:$PATH" cg notify run --pull; contains "A14 key $k: says so" "rename it to extensions"
done
on_dev; cp "$T/unpinned.json" .cg.json; land; on_trig
no "A14 no commit: cg init didn't run" [ -e "$T/init-ran" ]
on_dev; set_commit "(.commit = \"$good\" | .version = \"0.0.3\")"; cp .cg.json "$T/good.json"; jq '.worktree.landingBranch = "other"' "$T/good.json" >.cg.json; land
on_trig; fresh_day; OLD=$(git rev-parse HEAD); expect "A12 another landing branch" 1 cg notify run --pull; failed "another landing branch" 0
contains "A12 another landing branch: says so" "names another landing branch"; same "A12 another landing branch: the checkout stays" "$(git rev-parse HEAD)" "$OLD"
# the README's way back, for a branch made after the clone; then back to main
git -C "$ORIGIN" branch other main
expect "A12 the way to the new branch" 0 sh -c 'git fetch -q origin && git switch -q other && git merge -q --ff-only origin/other'
clear_log; expect "A12 on the new branch" 0 cg notify run --pull; same "A12 on the new branch: sent" "$(reqs /push) $(reqs /alive)" "1 1"
git switch -q main; git branch -q -D other; git -C "$ORIGIN" branch -q -D other; git fetch -q --prune origin
on_dev; cp "$T/good.json" .cg.json; land
on_trig; clear_log; expect "A14 back to good" 0 cg notify run --pull; yes "A14 back to good: at the commit" at_origin
# a workspace that lands locally: its list is the checkout's, so nothing is sent
on_dev; jq '.worktree = {landingStrategy: "local"}' .cg.json >"$T/cg.json" && cp "$T/cg.json" .cg.json; land
on_trig; clear_log; expect "A14 local: set-up" 0 cg notify run --pull
probe_version 0.0.5
on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; land
on_trig; fresh_day; mv "$EXT" "$EXT.away"
expect "A14 local" 1 cg notify run --pull; failed "lands locally" 0
no "A14 local: not recorded" sent_mark
mv "$EXT.away" "$EXT"; clear_log
expect "A14 local: then it works" 0 cg notify run --pull; same "A14 local: sent" "$(reqs /push) $(reqs /alive)" "1 1"
on_dev; jq 'del(.worktree)' .cg.json >"$T/cg.json" && cp "$T/cg.json" .cg.json; land
on_trig; expect "A14 local: undone" 0 cg notify run --pull
fi

if [ "$GROUP" = refusals ]; then
two_machines
# ---------------------------------------------------------------- A15 refusals (and a failed fetch)
on_dev; remind "Waits to be pulled" 2026-12-02; git push -q origin main
on_trig; fresh_day
unpulled() { # NAME MESSAGE
  local head; head=$(git rev-parse HEAD); clear_log
  git status --porcelain >"$T/before"
  expect "A15 $1" 1 env CG_EXTENSION_WORKSPACE="$PWD" "$NOTIFY" run --pull; contains "A15 $1: reason" "$2"
  same "A15 $1: the checkout stays" "$(git rev-parse HEAD)" "$head"
  git status --porcelain | cmp -s - "$T/before" && ok || bad "A15 $1: the checkout changed"
  failed "$1" 0
}
echo x >>CLAUDE.md; unpulled "local change" "local changes or untracked files"; git checkout -q CLAUDE.md
echo x >new-file; unpulled "untracked file" "local changes or untracked files"; rm new-file
git checkout -q -b side; unpulled "another branch" "not on the landing branch main"; git checkout -q main; git branch -q -D side
git checkout -q --detach; unpulled "no branch" "not on the landing branch main"; git checkout -q main
git commit -q --allow-empty -m local; unpulled "local commit" "has commits that origin/main doesn't"; git reset -q --hard HEAD^
git remote rename origin up 2>/dev/null; unpulled "no origin" "no remote origin"; git remote rename up origin 2>/dev/null
git remote set-url origin "$T/nowhere"; unpulled "failed fetch" "the fetch from origin failed"; git remote set-url origin "$ORIGIN"
cp .cg.json "$T/cg.json"
for b in '-x' 'a b' 'a..b' '$(id)'; do
  jq --arg b "$b" '.worktree.landingBranch = $b' "$T/cg.json" >.cg.json; git commit -q -am "branch $b"
  unpulled "landing branch $b" "not a plain branch name"; git reset -q --hard HEAD^
done
jq '.worktree.landingBranch = 1' "$T/cg.json" >.cg.json; git commit -q -am number; unpulled "landing branch a number" "worktree.landingBranch"; git reset -q --hard HEAD^
git clone -q --depth 1 "file://$ORIGIN" "$T/trig/shallow"; cd "$T/trig/shallow" || exit 1; unpulled "shallow" "shallow clone"

# ---------------------------------------------------------------- A19 the environment of cg and git
fi
# behind: the trigger machine is one commit behind, which records a new version of probe
behind() {
  two_machines; probe_version 0.0.2
  on_dev; cg extension update probe </dev/null >/dev/null 2>&1 || bad "setup: update probe"; land
  on_trig; fresh_day; start=$(git rev-parse HEAD)
}
again() { git reset -q --hard "$start"; rm -f "$T/spied"; fresh_day; }
if [ "$GROUP" = environment ]; then
behind; mkdir "$T/spy"
spy() { # NAME REAL PATTERN
  cat >"$T/spy/$1" <<EOF
#!/bin/sh
case " \$* " in $3)
  printf '%s|stdin=%s|auto=%s|prompt=%s|ssh=%s|%s\n' "$1" "\$(wc -c | tr -d ' ')" "\$CONSIGLIERE_AUTO_UPDATE" "\$GIT_TERMINAL_PROMPT\${GIT_ASKPASS-unset}\${SSH_ASKPASS-},\${SSH_ASKPASS_REQUIRE-}" "\${GIT_SSH_COMMAND-unset}" "\${GIT_SSH-unset}" >>"$T/spied" ;;
esac
exec "$2" "\$@"
EOF
  chmod +x "$T/spy/$1"
}
spy cg "$REAL_CG" '*" remind today "*|*" remind notify "*|*" init "*'
spy git "$REAL_GIT" '*" fetch "*|*" clone "*|*" checkout "*|*" merge "*'
# spied NAME: every recorded call had an empty stdin, no auto-update and no prompt
spied() {
  same "A19 $1: calls" "$(cut -d'|' -f1 "$T/spied" | sort -u | tr '\n' ' ')" "cg git "
  same "A19 $1: stdin, update, prompt" "$(cut -d'|' -f2-4 "$T/spied" | sort -u)" "stdin=0|auto=0|prompt=0,never"
}
unset CONSIGLIERE_AUTO_UPDATE; export SSH_ASKPASS=/x/askpass
expect "A19 plain" 0 env PATH="$T/spy:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; spied plain
yes "A19 plain: batch mode" grep -q '^git.*ssh=ssh -o BatchMode=yes|unset$' "$T/spied"
again; expect "A19 GIT_SSH_COMMAND" 0 env GIT_SSH_COMMAND="my ssh" PATH="$T/spy:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; spied GIT_SSH_COMMAND
same "A19 GIT_SSH_COMMAND: kept" "$(cut -d'|' -f5- "$T/spied" | sort -u)" "ssh=my ssh|unset"
again; expect "A19 GIT_SSH" 0 env GIT_SSH=my-ssh PATH="$T/spy:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; spied GIT_SSH
same "A19 GIT_SSH: kept" "$(cut -d'|' -f5- "$T/spied" | sort -u)" "ssh=unset|my-ssh"
again; printf '[core]\n\tsshCommand = my ssh\n' >"$T/gitconfig"
expect "A19 core.sshCommand" 0 env GIT_CONFIG_GLOBAL="$T/gitconfig" PATH="$T/spy:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull; spied core.sshCommand
same "A19 core.sshCommand: kept" "$(cut -d'|' -f5- "$T/spied" | sort -u)" "ssh=unset|unset"
export CONSIGLIERE_AUTO_UPDATE=0
# a remote that wants a password: no askpass program is called, however it is set
printf '#!/bin/sh\n: >"%s"\necho x\n' "$T/asked" >"$T/askpass"; chmod +x "$T/askpass"
printf '[core]\n\taskPass = %s\n' "$T/askpass" >"$T/gitconfig"
git remote set-url origin "$BASE/repo"; fresh_day
expect "A19 askpass" 1 env GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_ASKPASS="$T/askpass" SSH_ASKPASS="$T/askpass" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
contains "A19 askpass: the fetch fails" "the fetch from origin failed"; no "A19 askpass: not called" [ -e "$T/asked" ]
fi

if [ "$GROUP" = signals ]; then
behind
# ---------------------------------------------------------------- A16 signals
# start CMD...: in a process group of its own; pid in $PID. A background job, and all
# it starts, may have inherited an ignored SIGINT, which bash can't undo: python does.
start() {
  set -m
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
    "$@" >"$T/sig-out" 2>&1 &
  PID=$!
  set +m
}
# until_ CONDITION...: waits for it at most 15 seconds
until_() { local i=0; until "$@"; do i=$((i + 1)); [ "$i" -lt 150 ] || return 1; sleep 0.1; done; }
ended() { # NAME WANT_EXIT
  local rc; wait "$PID" 2>/dev/null; rc=$?; cat "$T/sig-out" >>"$T/all-output"
  same "A16 $1: exit" "$rc" "$2"; yes "A16 $1: no temp folder" no_temp
}
mkdir "$T/slow" "$T/slow-git"
cat >"$T/slow/cg" <<EOF
#!/bin/sh
if [ "\$1" = init ]; then sleep 60 & echo "\$\$ \$!" >"$T/init-pids.tmp"; mv "$T/init-pids.tmp" "$T/init-pids"; wait; fi
exec "$REAL_CG" "\$@"
EOF
cat >"$T/slow-git/git" <<EOF
#!/bin/sh
case " \$* " in
  *" merge --quiet"*) echo "\$\$" >"$T/merging.tmp"; mv "$T/merging.tmp" "$T/merging"; sleep 2 ;;
  *" fetch --quiet"*) [ -z "\${SLOW_FETCH-}" ] || { : >"$T/fetching"; sleep 60; } ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$T/slow/cg" "$T/slow-git/git"
gone() { local p; for p in $(cat "$T/init-pids"); do ! kill -0 "$p" 2>/dev/null || return 1; done; }
for sig in TERM INT HUP; do
  again; rm -f "$T/init-pids"
  start env PATH="$T/slow:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
  until_ [ -e "$T/init-pids" ] || bad "A16 $sig: the restore didn't start: $(cat "$T/sig-out")"
  case "$sig" in
    TERM) kill -TERM "$PID"; ended "TERM in the restore" 143 ;;
    INT) kill -INT -- "-$PID"; ended "INT in the restore" 130 ;;
    HUP) kill -HUP "$PID"; ended "HUP in the restore" 129 ;;
  esac
  until_ gone && ok || bad "A16 $sig: cg init still runs"
  same "A16 $sig in the restore: no request" "$(reqs)" 0
  same "A16 $sig in the restore: the checkout stays" "$(git rev-parse HEAD)" "$start"; yes "A16 $sig in the restore: clean" clean
done
again; set_file url "$BASE/push/slow"
start env CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run
arrived() { [ "$(reqs)" -gt 0 ]; }
until_ arrived || bad "A16 the notice didn't start"
kill -TERM "$PID"; ended "TERM in the notice" 143
same "A16 TERM in the notice: only the notice" "$(reqs /slow) $(reqs)" "1 1"; no "A16 TERM in the notice: not recorded" sent_mark
use_webhook; again; set_file heartbeat-url "$BASE/alive/slow"
start env CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run
alive() { [ "$(reqs /slow)" -gt 0 ]; }
until_ alive || bad "A16 the sign of life didn't start"
kill -TERM "$PID"; ended "TERM in the sign of life" 143
same "A16 TERM in the sign of life: nothing after it" "$(reqs /push) $(reqs /slow) $(reqs)" "1 1 2"; yes "A16 TERM in the sign of life: the notice is recorded" sent_mark
use_webhook; again
start env SLOW_FETCH=1 PATH="$T/slow-git:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
until_ [ -e "$T/fetching" ] || bad "A16 the fetch didn't start: $(cat "$T/sig-out")"
t0=$SECONDS; kill -TERM "$PID"; ended "TERM in the fetch" 143
yes "A16 TERM in the fetch: stopped, not waited for" [ $((SECONDS - t0)) -lt 30 ]
same "A16 TERM in the fetch: no request" "$(reqs)" 0
again; rm -f "$T/merging"
start env PATH="$T/slow-git:$PATH" CG_EXTENSION_WORKSPACE="$TRIG" "$NOTIFY" run --pull
until_ [ -e "$T/merging" ] || bad "A16 the fast-forward didn't start: $(cat "$T/sig-out")"
kill -TERM -- "-$PID" "$(cat "$T/merging")"; ended "TERM in the fast-forward" 143
yes "A16 TERM in the fast-forward: completed" at_origin; yes "A16 TERM in the fast-forward: clean" clean
same "A16 TERM in the fast-forward: no request" "$(reqs)" 0

fi

# ================================================================ A8, A20 (after every group)
yes "A8 curl ran through the recorder" grep -q -- --globoff "$T/curl-args"
no "A8 a URL or token in curl's arguments" grep -q 's3cr3t\|t0k3n\|127\.0\.0\.1' "$T/curl-args"
if grep -n 's3cr3t\|t0k3n' "$T/all-output" >&2; then bad "A8 a URL or token in the output"; else ok; fi
yes "A8 no temp file left" no_temp
no "A8 a here-document in the script" grep -q '<<' "$NOTIFY"
same "A20 the commands" "$(jq -c '[.contributes | to_entries[] | .key, (.value[] | .command, .binary)]' "$SRC/cg-extension.json")" \
  '["commands","notify send","cg-notify","notify run","cg-notify"]'

printf '%s: %s passed, %s failed\n' "$GROUP (${SECONDS}s)" "$pass" "$fail"
[ "$fail" -eq 0 ]
