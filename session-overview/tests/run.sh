#!/usr/bin/env bash
# Test suite for bin/cg-overview (criteria 8-16 of the spec). Fake `cg` and
# `claude` executables on PATH print fixture JSON chosen by environment
# variables; a scratch git workspace with a linked worktree stands in for a
# real one. Never calls the real cg or claude, never reads a real workspace.
#
#   tests/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
OV="$here/../bin/cg-overview"
MANIFEST="$here/../cg-extension.json"

T=$(mktemp -d "${TMPDIR:-/tmp}/cg-overview-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
P=$(cd -P "$T" && pwd -P) # physical path: on macOS $TMPDIR is under /var -> /private/var
mkdir -p "$P/tmp"
export TMPDIR="$P/tmp" # the script's own temp directories, checked at the end

pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$*" >&2; }
expect() {
  local name=$1 want=$2; shift 2
  out=$("$@" 2>"$T/stderr"); local got=$?
  err=$(cat "$T/stderr")
  if [ "$got" -eq "$want" ]; then ok; else bad "$name: exit $got, want $want; stdout: $out; stderr: $err"; fi
}
contains() { case "$2" in *"$3"*) ok ;; *) bad "$1: lacks '$3' in: $2" ;; esac; }
# A process that exists and isn't a zombie (kill -0 also succeeds for an unreaped one).
alive() { kill -0 "$1" 2>/dev/null && ! ps -o stat= -p "$1" 2>/dev/null | grep -q Z; }
lacks() { case "$2" in *"$3"*) bad "$1: has '$3' in: $2" ;; *) ok ;; esac; }
# The lines of group $2 in output $1 (from its header to the next blank line).
group() { printf '%s\n' "$1" | awk -v g="$2" '$0 == g {on = 1; next} on && $0 == "" {exit} on {print}'; }
# The group headers of output $1, in order, one per line.
headers() { printf '%s\n' "$1" | grep -E '^(Waiting on you|Turn ended|Working|Ended|Claim only|Agent status unknown|Paused)$'; }
# RFC 3339 time $1 seconds ago, in UTC (Z) or, with $2 = +01:00, at that offset.
ago() {
  local e=$(($(date +%s) - $1)) off=${2:-}
  [ "$off" = "+01:00" ] && e=$((e + 3600))
  local s
  s=$(date -u -r "$e" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -u -d "@$e" +%Y-%m-%dT%H:%M:%S)
  if [ -n "$off" ]; then printf '%s%s' "$s" "$off"; else printf '%sZ' "$s"; fi
}

# --- fakes ---
mkdir -p "$T/bin"
cat >"$T/bin/cg" <<'C'
#!/usr/bin/env bash
printf 'pwd=%s\nCG_WORKSPACE=%s\n' "$(pwd -P)" "${CG_WORKSPACE-unset}" >"$FAKE_CG_LOG"
[ "$*" = "active --all --json" ] || { echo "fake cg: unexpected args: $*" >&2; exit 64; }
if [ -n "${FAKE_CG_WAIT:-}" ]; then # wait until this file exists (at most 5 s)
  i=0; while [ ! -e "$FAKE_CG_WAIT" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
fi
case "${FAKE_CG_MODE:-ok}" in
  oldflag) printf 'Error: unknown flag: --all\nUsage:\n  cg active [flags]\n\nFlags:\n  -h, --help   help for active\n' >&2; exit 1 ;;
  fail) echo "Error: not in a Consigliere workspace (no .cg.json found)" >&2; exit 1 ;;
  hang) sleep 30 & echo $! >"$FAKE_HANG_PID"; wait; exit 0 ;;
  failesc) printf 'Error: bad \033[31mname\342\200\256x\tend\n' >&2; exit 1 ;;
esac
cat "$FAKE_ACTIVE"
C
cat >"$T/bin/claude" <<'C'
#!/usr/bin/env bash
[ "$*" = "agents --json --all" ] || { echo "fake claude: unexpected args: $*" >&2; exit 64; }
[ -n "${FAKE_FD3:-}" ] && [ -e /dev/fd/3 ] && echo open >"$FAKE_FD3"
case "${FAKE_CLAUDE_MODE:-ok}" in
  fail) echo boom >&2; exit 3 ;;
  nonjson) echo 'not json'; exit 0 ;;
  object) echo '{"a":1}'; exit 0 ;;
  two) echo '5 []'; exit 0 ;;
  rc124) exit 124 ;;
  stubborn) trap '' TERM; echo $$ >"$FAKE_HANG_PID.self"; sleep 30 & echo $! >"$FAKE_HANG_PID"; while :; do wait; sleep 0.1; done ;; # ignores SIGTERM
  hang) bash -c 'sleep 30 & echo $! >"$FAKE_HANG_PID"; wait' & wait; exit 0 ;; # the sleep is a grandchild
  seq)
    n=$(cat "$FAKE_SEQ/n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" >"$FAKE_SEQ/n"
    f="$FAKE_SEQ/$n.json"; [ -f "$f" ] || f="$FAKE_SEQ/last.json"
    cat "$f"; exit 0 ;;
esac
cat "$FAKE_AGENTS"
C
# A git wrapper that logs where each `worktree list` runs and whether GIT_DIR leaked in.
real_git=$(command -v git)
cat >"$T/bin/git" <<C
#!/usr/bin/env bash
case "\$*" in *"worktree list"*) printf 'git %s GIT_DIR=%s\n' "\$*" "\${GIT_DIR-unset}" >>"\$FAKE_GIT_LOG" ;; esac
case "\$*" in *"worktree list"*) [ -n "\${FAKE_GIT_FAIL:-}" ] && [ -e "\$FAKE_GIT_FAIL" ] && exit 128 ;; esac
exec "$real_git" "\$@"
C
# A jq wrapper, on PATH only for the tests that use it (in $T/jqbin), that while the
# file named by FAKE_JQ_FAIL exists writes only part of the list when it is written
# out: and fails ("fail"), exits 0 as jq before 1.7 does after a short write ("short"),
# or also turns the list file into a directory, so any message written there would
# fail too ("dir"); with "wshort" it cuts the waiting record short and exits 0.
real_jq=$(command -v jq)
mkdir -p "$T/jqbin"
cat >"$T/jqbin/jq" <<C
#!/usr/bin/env bash
if [ -n "\${FAKE_JQ_FAIL:-}" ] && [ -e "\$FAKE_JQ_FAIL" ]; then
  mode=\$(cat "\$FAKE_JQ_FAIL")
  if [ "\$mode" = wshort ]; then
    [ "\$1 \$2" = "-c .waiting" ] && printf '{"x":1' && exit 0
  elif [ "\$1 \$2" = "-r .text[]" ]; then
    echo PARTIAL
    case "\$mode" in
      short) exit 0 ;;
      dir) rm -f "\${3%/result}/out" && mkdir "\${3%/result}/out" ;;
    esac
    exit 1
  fi
fi
exec "$real_jq" "\$@"
C
chmod +x "$T/bin/cg" "$T/bin/claude" "$T/bin/git" "$T/jqbin/jq"
export PATH="$T/bin:$PATH" FAKE_CG_LOG="$T/cg.log" FAKE_GIT_LOG="$T/git.log"
unset CG_EXTENSION_WORKSPACE CG_WORKSPACE CG_SESSION_ID CLAUDE_CODE_SESSION_ID GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR

# --- a scratch workspace W with a linked worktree, a sibling and another repo ---
mkworkspace() {
  mkdir -p "$1" && (cd "$1" && git init -q && echo '{}' >.cg.json && git add .cg.json \
    && git -c user.email=t@example.com -c user.name=T commit -qm init) || { echo "setup failed" >&2; exit 1; }
}
mkworkspace "$P/W"
git -C "$P/W" worktree add -q "$P/W--wt" 2>/dev/null || git -C "$P/W" worktree add "$P/W--wt" >/dev/null
mkdir -p "$P/W/sub/deep" "$P/W-other" "$P/elsewhere"
mkworkspace "$P/X"
ln -s "$P/W" "$P/W-link" # a symlink to the main checkout
export CG_EXTENSION_WORKSPACE="$P/W" HOME="$P/home"
mkdir -p "$HOME"

# --- fixtures ---
cat >"$T/active.json" <<EOF
[
  {"project": "alpha", "area": "home", "dirty": false, "mtime": "x", "session_id": "bbbbbbbb-claim-live", "state": "live", "mtime_rfc3339": "$(ago 330 +01:00)", "worktree": "$P/W--wt"},
  {"project": "beta", "area": "", "dirty": false, "mtime": "x", "session_id": "cccccccc-claim-stale", "state": "stale", "mtime_rfc3339": "$(ago 90000)", "worktree": ""},
  {"project": "gamma", "area": "work", "dirty": true, "mtime": "x", "session_id": "dddddddd-joined-stale", "state": "stale", "mtime_rfc3339": "$(ago 86400)", "worktree": ""},
  {"project": "delta", "area": "home", "dirty": false, "mtime": "x", "session_id": "eeeeeeee-paused-joined", "state": "paused", "mtime_rfc3339": "$(ago 600)", "worktree": "$P/W--wt"},
  {"project": "eps", "area": "", "dirty": false, "mtime": "x", "session_id": "", "state": "paused", "mtime_rfc3339": "$(ago 3690)", "worktree": ""},
  {"project": "zeta", "area": "home", "dirty": false, "mtime": "x", "session_id": "ffffffff-me", "state": "live", "mtime_rfc3339": "$(ago 60)", "worktree": ""}
]
EOF
export FAKE_ACTIVE="$T/active.json"

cat >"$T/agents.json" <<EOF
[
  {"pid": 1, "kind": "interactive", "sessionId": "11111111-perm", "name": "perm", "status": "waiting", "waitingFor": "permission prompt", "cwd": "$P/W"},
  {"pid": 2, "kind": "interactive", "sessionId": "22222222-input", "name": "input", "status": "waiting", "waitingFor": "input needed", "cwd": "$P/W"},
  {"pid": 3, "kind": "interactive", "sessionId": "33333333-dialog", "name": "dialog", "status": "waiting", "waitingFor": "dialog open", "cwd": "$P/W"},
  {"pid": 4, "kind": "interactive", "sessionId": "44444444-idle", "name": "idler", "status": "idle", "cwd": "$P/W"},
  {"pid": 5, "kind": "interactive", "sessionId": "55555555-busy", "name": "busy", "status": "busy", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-blk", "sessionId": "66666666-blocked", "name": "bblocked", "state": "blocked", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-done", "sessionId": "77777777-done", "name": "bdone", "state": "done", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-work", "sessionId": "88888888-working", "name": "bworking", "state": "working", "status": "idle", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-fail", "sessionId": "99999999-failed", "name": "bfailed", "state": "failed", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-stop", "sessionId": "aaaaaaaa-stopped", "name": "bstopped", "state": "stopped", "cwd": "$P/W"},
  {"kind": "interactive", "sessionId": "abcdef01-odd", "name": "odd", "status": "thinking", "cwd": "$P/W"},
  {"kind": "interactive", "sessionId": "abcdef02-nostatus", "name": "nostatus", "cwd": "$P/W"},
  {"kind": "interactive", "sessionId": "dddddddd-joined-stale", "status": "busy", "cwd": "/somewhere/not/here"},
  {"kind": "interactive", "sessionId": "eeeeeeee-paused-joined", "name": "pj", "status": "idle", "cwd": "/somewhere/not/here"},
  {"kind": "interactive", "sessionId": "ffffffff-me", "name": "me", "status": "busy", "cwd": "$P/W"},
  {"kind": "background", "id": "bg-noid", "state": "working", "cwd": "$P/W/sub/deep"},
  {"kind": "interactive", "sessionId": "12121212-wt", "status": "idle", "cwd": "$P/W--wt"},
  {"kind": "interactive", "sessionId": "13131313-link", "status": "idle", "cwd": "$P/W-link/sub"},
  {"kind": "interactive", "sessionId": "14141414-sibling", "name": "sibling", "status": "idle", "cwd": "$P/W-other"},
  {"kind": "interactive", "sessionId": "15151515-other", "name": "otherrepo", "status": "busy", "cwd": "$P/X"},
  {"kind": "interactive", "sessionId": "16161616-esc", "name": "e\u001b[31mvil\u202ex\u200by\u2066z\ufeffq\u200f1\u20282\u20293\u20694\u061c5\u20606\udb40\udc417\u00ad8\ufffb9\u2064A\u206fB\ufff9C\udb40\udc00D\udb40\udc7fE\u034fF\u3164G\uffa0H\u2065I\ud834\udd73J\ud834\udd7aK\ud82f\udca0L\ud80d\udc30M\ud80d\udc3fN\u115fO\u17b4P\ufff0Q\udb40\udc80R\udb40\uddf0S\udb43\udfffT\u200dj\u200ck\u2010l\u2070m\ufffco\udb40\udd00p\ufe0fq\udb40\udd00r\u180bs", "status": "busy", "cwd": "$P/W"}
]
EOF
export FAKE_AGENTS="$T/agents.json" CG_SESSION_ID="ffffffff-me"

# --- 16: manifest ---
[ "$(jq -r '.manifest' "$MANIFEST")" = 2 ] && ok || bad "manifest is not v2"
[ "$(jq -c '[.contributes.commands[].command]' "$MANIFEST")" = '["overview"]' ] && ok || bad "manifest commands: $(jq -c .contributes.commands "$MANIFEST")"
[ "$(jq -r '.requires.cg' "$MANIFEST")" = 2.2.0 ] && ok || bad "manifest requires.cg: $(jq -c .requires "$MANIFEST")"
[ "$(jq -r '.contributes | keys | join(",")' "$MANIFEST")" = commands ] && ok || bad "manifest contributes more than commands"
grep -q 'NEEDS_CG="2.2.0"' "$OV" && ok || bad "script's NEEDS_CG doesn't match requires.cg"

# --- 8, 9: groups and order ---
expect "full" 0 "$OV"
full=$out
[ "$(headers "$full" | tr '\n' '|')" = "Waiting on you|Turn ended|Working|Ended|Claim only|Paused|" ] && ok || bad "group order: $(headers "$full" | tr '\n' '|')"
w=$(group "$full" "Waiting on you"); t=$(group "$full" "Turn ended"); k=$(group "$full" "Working")
e=$(group "$full" "Ended"); c=$(group "$full" "Claim only"); p=$(group "$full" "Paused")
contains "waiting perm" "$w" "perm"; contains "waiting perm reason" "$w" "permission prompt"
contains "waiting input" "$w" "input needed"; contains "waiting dialog" "$w" "dialog open"
contains "turn ended idle" "$t" "idler"; contains "working busy" "$k" "busy"
contains "bg blocked" "$w" "bblocked"; contains "bg done" "$t" "bdone"; contains "bg working" "$k" "bworking"
contains "bg failed" "$e" "bfailed"; contains "bg stopped" "$e" "bstopped"
contains "bg detail" "$(printf '%s\n' "$e" | grep bfailed)" "background"
# 9: background working + status idle -> Working; blocked without a status -> waiting, no reason.
lacks "bg working not in turn ended" "$t" "bworking"
line=$(printf '%s\n' "$w" | grep bblocked)
lacks "bg blocked no reason" "$line" "prompt"; lacks "bg blocked no reason (input)" "$line" "input"
contains "odd status working" "$(printf '%s\n' "$k" | grep ' odd ')" "status unknown"
contains "missing status working" "$(printf '%s\n' "$k" | grep nostatus)" "status unknown"
lacks "odd status not idle" "$t" "odd"
# One-shot: no waiting duration.
lacks "one-shot no duration" "$w" "waiting "

# --- 10: claim only ---
contains "claim live" "$c" "bbbbbbbb"
contains "claim live project" "$(printf '%s\n' "$c" | grep bbbbbbbb)" "alpha (home)"
contains "claim live worktree" "$(printf '%s\n' "$c" | grep bbbbbbbb)" "$P/W--wt"
contains "claim live age" "$(printf '%s\n' "$c" | grep bbbbbbbb)" "5m ago"
lacks "claim stale hidden" "$full" "cccccccc"
contains "stale joined in working" "$(printf '%s\n' "$k" | grep dddddddd)" "stale"
contains "stale joined project" "$(printf '%s\n' "$k" | grep dddddddd)" "gamma (work)"
lacks "stale joined not in claim" "$c" "dddddddd"
expect "stale flag" 0 "$OV" --stale
contains "claim stale shown" "$(group "$out" "Claim only" | grep cccccccc)" "stale"
contains "claim stale age" "$(group "$out" "Claim only" | grep cccccccc)" "1d1h ago"
contains "claim stale empty area left out" "$(group "$out" "Claim only" | grep cccccccc)" "beta "
lacks "claim stale empty area left out (no parens)" "$(group "$out" "Claim only" | grep cccccccc)" "beta ()"

# --- 11: paused ---
contains "paused joined badge" "$p" "eeeeeeee"
contains "paused joined also in turn ended" "$(printf '%s\n' "$t" | grep ' pj ')" "paused"
contains "paused joined worktree" "$(printf '%s\n' "$t" | grep ' pj ')" "$P/W--wt"
contains "paused without badge labelled by project" "$(printf '%s\n' "$p" | grep '^  eps')" "eps"
pe=$(printf '%s\n' "$p" | grep '^  eps')
lacks "paused without badge empty area" "$pe" "()"
lacks "paused without badge no project text" "$pe" "no project"
contains "paused without badge age" "$pe" "1h1m ago"
lacks "paused without badge not this session" "$pe" "this session"

# --- 12: which sessions ---
contains "subdir of main kept (bg, id label)" "$k" "bg-noid"
contains "bg without sessionId labelled by id" "$(printf '%s\n' "$k" | grep bg-noid)" "background"
contains "linked worktree kept" "$t" "12121212"
contains "symlinked path kept" "$t" "13131313"
lacks "sibling left out" "$full" "sibling"
lacks "other repo left out" "$full" "otherrepo"
contains "left-out count" "$full" "2 other Claude Code sessions not shown (cg overview --everywhere lists them)"
expect "everywhere" 0 "$OV" --everywhere
contains "everywhere sibling" "$out" "sibling"; contains "everywhere other" "$out" "otherrepo"
lacks "everywhere no count" "$out" "not shown"
# A joined session is kept even outside the workspace (dddddddd's cwd is elsewhere): checked above.

# B11: HOME with a trailing slash still gives ~.
expect "home trailing slash" 0 env HOME="$P/" "$OV"
contains "home trailing slash" "$out" "~/W--wt"

# --- 14 (B11): control characters ---
contains "escape replaced" "$k" "e?[31mvil?x?y?z?q?1?2?3?4?5?6?7?8?9?A?B?C?D?E?F?G?H?I?J?K?L?M?N?O?P?Q?R?S?T"
# Kept: ZWJ, ZWNJ, neighbours just outside the ranges (U+2010, U+2070, U+FFFC,
# U+E0100), the variation selectors (U+FE0F, U+E0100) and a Mongolian free
# variation selector (U+180B).
contains "joiners kept" "$k" "T"$'\342\200\215'"j"$'\342\200\214'"k"$'\342\200\220'"l"$'\342\201\260'"m"$'\357\277\274'"o"$'\363\240\204\200'"p"$'\357\270\217'"q"$'\363\240\204\200'"r"$'\341\240\213'"s"
case "$full" in *$'\342\200\256'*|*$'\342\200\213'*|*$'\342\201\246'*|*$'\357\273\277'*) bad "bidi or zero-width character printed" ;; *) ok ;; esac
case "$full" in *$'\033'*) bad "escape sequence printed" ;; *) ok ;; esac

# --- 15: this session, arguments ---
contains "this session" "$(printf '%s\n' "$k" | grep ' me ')" "this session"
lacks "this session only once" "$(printf '%s\n' "$full" | grep -v ' me ')" "this session"
expect "unknown arg" 2 "$OV" --bogus
contains "unknown arg usage" "$err" "usage: cg overview"
expect "-h is unknown" 2 "$OV" -h
expect "help" 0 "$OV" --help
contains "help usage" "$out" "usage: cg overview [--everywhere] [--stale] [--watch [SECONDS]]"
# A --watch argument error that regressed would start watching: limit each to 5 s.
expect_quick() { # name, want, cg-overview args...
  local name=$1 want=$2 i=0 epid rc
  shift 2
  "$OV" "$@" >/dev/null 2>"$T/stderr" &
  epid=$!
  while alive "$epid" && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  if alive "$epid"; then kill -TERM "$epid"; wait "$epid" 2>/dev/null; bad "$name: still running after 5 s"; return; fi
  wait "$epid"; rc=$?
  [ "$rc" -eq "$want" ] && ok || bad "$name: exit $rc, want $want"
}
expect_quick "watch 1" 2 --watch 1
expect_quick "watch 3601" 2 --watch 3601
expect_quick "watch 0" 2 --watch 0
expect_quick "watch 1 then 5" 2 --watch 1 --watch 5
expect_quick "watch 5 then 1" 2 --watch 5 --watch 1
expect_quick "help after a bad operand" 0 --watch 1 --help
expect "positional" 2 "$OV" extra
# Caller ID from CLAUDE_CODE_SESSION_ID when CG_SESSION_ID is unset.
out=$(env -u CG_SESSION_ID CLAUDE_CODE_SESSION_ID=55555555-busy "$OV")
contains "claude code session id" "$(printf '%s\n' "$out" | grep ' busy ')" "this session"
# No caller ID: nothing is marked, the paused entry without a badge included.
out=$(env -u CG_SESSION_ID -u CLAUDE_CODE_SESSION_ID "$OV")
lacks "no caller no mark" "$out" "this session"

# 15: the workspace root (Terms, B3).
mkdir -p "$P/X/inner" "$P/nowhere"
rm -f "$T/git.log"
(cd "$P/X/inner" && env -u CG_EXTENSION_WORKSPACE CG_WORKSPACE="$P/W" GIT_DIR=/nonexistent "$OV" >/dev/null 2>"$T/stderr")
rc=$?
[ $rc -eq 0 ] && ok || bad "inside X: exit $rc: $(cat "$T/stderr")"
contains "inside X: cg ran in X" "$(cat "$T/cg.log")" "pwd=$P/X"
contains "inside X: cg without CG_WORKSPACE" "$(cat "$T/cg.log")" "CG_WORKSPACE=unset"
contains "inside X: worktree list in X" "$(cat "$T/git.log")" "-C $P/X worktree list"
contains "inside X: GIT_DIR unset for git" "$(cat "$T/git.log")" "GIT_DIR=unset"
expect "nowhere, no CG_WORKSPACE" 1 env -u CG_EXTENSION_WORKSPACE -u CG_WORKSPACE sh -c 'cd "$1" && exec "$2"' _ "$P/nowhere" "$OV"
contains "nowhere message" "$err" "cg overview: not in a Consigliere workspace"
expect "nowhere, relative CG_WORKSPACE" 1 env -u CG_EXTENSION_WORKSPACE CG_WORKSPACE=W sh -c 'cd "$1" && exec "$2"' _ "$P" "$OV"
expect "nowhere, CG_WORKSPACE without .cg.json" 1 env -u CG_EXTENSION_WORKSPACE CG_WORKSPACE="$P/elsewhere" sh -c 'cd "$1" && exec "$2"' _ "$P/nowhere" "$OV"
rm -f "$T/git.log"
expect "nowhere, CG_WORKSPACE=W" 0 env -u CG_EXTENSION_WORKSPACE CG_WORKSPACE="$P/W" sh -c 'cd "$1" && exec "$2"' _ "$P/nowhere" "$OV"
contains "CG_WORKSPACE=W: cg ran in W" "$(cat "$T/cg.log")" "pwd=$P/W"$'\n'
contains "CG_WORKSPACE=W: cg without CG_WORKSPACE" "$(cat "$T/cg.log")" "CG_WORKSPACE=unset"
contains "CG_WORKSPACE=W: worktree list in W" "$(cat "$T/git.log")" "-C $P/W worktree list"
# CG_EXTENSION_WORKSPACE wins over the current directory and CG_WORKSPACE.
expect "extension workspace wins" 0 env CG_WORKSPACE="$P/X" sh -c 'cd "$1" && exec "$2"' _ "$P/X" "$OV"
contains "extension workspace: cg ran in W" "$(cat "$T/cg.log")" "pwd=$P/W"$'\n'

# --- 13: agent status unavailable, cg failures ---
for mode in fail nonjson object two; do
  expect "claude $mode" 0 env FAKE_CLAUDE_MODE=$mode "$OV"
  [ "$(printf '%s\n' "$out" | head -1 | cut -c1-26)" = "agent status unavailable: " ] && ok || bad "claude $mode first line: $out"
  [ "$(headers "$out" | tr '\n' '|')" = "Agent status unknown|Paused|" ] && ok || bad "claude $mode groups: $(headers "$out" | tr '\n' '|')"
  u=$(group "$out" "Agent status unknown")
  contains "claude $mode live badge" "$u" "bbbbbbbb"
  contains "claude $mode state" "$(printf '%s\n' "$u" | grep bbbbbbbb)" "live"
  contains "claude $mode age" "$(printf '%s\n' "$u" | grep bbbbbbbb)" "ago"
  lacks "claude $mode stale hidden" "$u" "cccccccc"
  lacks "claude $mode paused not here" "$u" "eeeeeeee"
done
# A PATH with cg, git and jq but no claude (the real one may be installed in a usual place).
mkdir -p "$T/nocl"
for b in cg git; do ln -sf "$T/bin/$b" "$T/nocl/$b"; done
for b in jq bash env sh sed grep sort mktemp rm mv cp cat date sleep awk tr; do
  src=$(command -v "$b") && [ ! -e "$T/nocl/$b" ] && ln -s "$src" "$T/nocl/$b"
done
expect "claude exits 124" 0 env FAKE_CLAUDE_MODE=rc124 "$OV"
contains "claude exits 124" "$out" "agent status unavailable: claude agents exited with status 124"
rm -f "$T/fd3"
expect "no fd 3 in claude" 0 env FAKE_FD3="$T/fd3" "$OV"
[ ! -e "$T/fd3" ] && ok || bad "claude inherited fd 3"
expect "claude missing" 0 env PATH="$T/nocl" "$OV"
contains "claude missing" "$out" "agent status unavailable: claude not found on PATH"
expect "claude timeout" 0 env FAKE_CLAUDE_MODE=hang FAKE_HANG_PID="$T/hang.pid" CG_OVERVIEW_AGENT_TIMEOUT=1 "$OV"
contains "claude timeout" "$out" "agent status unavailable: claude agents timed out after 1 s"
[ -z "$err" ] && ok || bad "claude timeout: stderr not empty: $err"
sleep 0.5
if [ -s "$T/hang.pid" ] && alive "$(cat "$T/hang.pid")"; then
  bad "claude timeout: the agent call's child is still running"; kill "$(cat "$T/hang.pid")"
else ok; fi
# One that ignores SIGTERM is killed after the grace: the run still ends within the limit.
s0=$(date +%s)
expect "claude ignores SIGTERM" 0 env FAKE_CLAUDE_MODE=stubborn FAKE_HANG_PID="$T/hang2.pid" CG_OVERVIEW_AGENT_TIMEOUT=1 "$OV"
contains "claude ignores SIGTERM" "$out" "agent status unavailable: claude agents timed out after 1 s"
[ $(($(date +%s) - s0)) -le 6 ] && ok || bad "claude ignores SIGTERM: took $(($(date +%s) - s0)) s"
sleep 0.3
[ -s "$T/hang2.pid" ] && alive "$(cat "$T/hang2.pid")" && { bad "stubborn child still running"; kill -9 "$(cat "$T/hang2.pid")"; } || ok
[ -s "$T/hang2.pid.self" ] && alive "$(cat "$T/hang2.pid.self")" && { bad "stubborn claude still running"; kill -9 "$(cat "$T/hang2.pid.self")"; } || ok
# A leading zero is decimal, not octal.
expect "timeout 08" 0 env FAKE_CLAUDE_MODE=fail CG_OVERVIEW_AGENT_TIMEOUT=08 "$OV"
contains "timeout 08" "$out" "agent status unavailable: claude agents exited with status 3"
expect "timeout 02" 0 env FAKE_CLAUDE_MODE=hang FAKE_HANG_PID="$T/hang3.pid" CG_OVERVIEW_AGENT_TIMEOUT=02 "$OV"
contains "timeout 02" "$out" "agent status unavailable: claude agents timed out after 2 s"
expect "claude fail with --stale" 0 env FAKE_CLAUDE_MODE=fail "$OV" --stale
contains "unavailable stale shown" "$(group "$out" "Agent status unknown" | grep cccccccc)" "stale"
expect "old cg" 1 env FAKE_CG_MODE=oldflag "$OV"
[ "$err" = "cg overview needs cg 2.2.0 or later (cg active --all)" ] && ok || bad "old cg message: $err"
[ -z "$out" ] && ok || bad "old cg stdout: $out"
expect "cg fails" 1 env FAKE_CG_MODE=fail "$OV"
[ "$err" = "Error: not in a Consigliere workspace (no .cg.json found)" ] && ok || bad "cg fails stderr: $err"
expect "cg fails with an escape" 1 env FAKE_CG_MODE=failesc "$OV"
[ "$err" = "Error: bad ?[31mname?x"$'\t'"end" ] && ok || bad "cg stderr escape: $err"
# cg active has the same time limit (a stalled filesystem under the badges).
expect "cg timeout" 1 env FAKE_CG_MODE=hang FAKE_HANG_PID="$T/hang5.pid" CG_OVERVIEW_AGENT_TIMEOUT=1 "$OV"
[ "$err" = "cg overview: cg active --all --json timed out after 1 s" ] && ok || bad "cg timeout message: $err"
sleep 0.5
if [ -s "$T/hang5.pid" ] && alive "$(cat "$T/hang5.pid")"; then bad "cg timeout: cg's child still running"; kill "$(cat "$T/hang5.pid")"; else ok; fi
# Badge fields go through the same filter: project, area, worktree.
echo '[{"project":"p\u202eq","area":"a\u2069b","dirty":false,"mtime":"x","session_id":"r1234567","state":"live","mtime_rfc3339":"2026-12-04T10:00:00Z","worktree":"/w\u200bt"}]' >"$T/bidiactive.json"
expect "bidi in badge fields" 0 env FAKE_ACTIVE="$T/bidiactive.json" "$OV"
contains "bidi in badge project and area" "$out" "p?q (a?b)"
contains "bidi in badge worktree" "$out" "/w?t"
# A worktree that isn't a string prints as text; it doesn't break the draw.
echo '[{"project":"n","area":"","dirty":false,"mtime":"x","session_id":"w1234567","state":"live","mtime_rfc3339":"2026-12-04T10:00:00Z","worktree":5}]' >"$T/numwt.json"
expect "numeric worktree" 0 env FAKE_ACTIVE="$T/numwt.json" "$OV"
contains "numeric worktree row" "$(printf '%s\n' "$out" | grep w1234567)" "  5"
# A home directory with an invisible character still shortens to ~ (~ first, then the filter).
echo '[{"project":"h","area":"","dirty":false,"mtime":"x","session_id":"h1234567","state":"live","mtime_rfc3339":"2026-12-04T10:00:00Z","worktree":"/home/a\u00adb/w"}]' >"$T/shyhome.json"
expect "home with soft hyphen" 0 env FAKE_ACTIVE="$T/shyhome.json" HOME=$'/home/a\302\255b' "$OV"
contains "home with soft hyphen" "$out" "~/w"
echo '5 []' >"$T/two.json"
expect "cg prints two values" 1 env FAKE_ACTIVE="$T/two.json" "$OV"
contains "cg two values message" "$err" "cg active --all --json failed"
echo '[{"project":"p","area":"","dirty":false,"mtime":"x","session_id":"n1234567","state":"live","mtime_rfc3339":5,"worktree":""}]' >"$T/numtime.json"
# A malformed element of cg's array and an impossible date don't fail the draw.
echo '[5, null, {"project":"p","area":"","dirty":false,"mtime":"x","session_id":"m1234567","state":"live","mtime_rfc3339":"2026-13-45T10:00:00Z","worktree":""}]' >"$T/badactive.json"
echo '[]' >"$T/empty.json"
expect "malformed badges" 0 env FAKE_ACTIVE="$T/badactive.json" FAKE_AGENTS="$T/empty.json" "$OV"
lacks "malformed badges: agents read" "$out" "agent status unavailable"
contains "malformed badges listed" "$out" "m1234567"
lacks "impossible date no age" "$(printf '%s\n' "$out" | grep m1234567)" "ago"
expect "numeric mtime_rfc3339" 0 env FAKE_ACTIVE="$T/numtime.json" FAKE_AGENTS="$T/empty.json" "$OV"
lacks "numeric mtime_rfc3339: agents read" "$out" "agent status unavailable"
contains "numeric mtime_rfc3339 listed" "$out" "n1234567"

# --- B9: nothing listed ---
echo '[]' >"$T/empty.json"
expect "no sessions" 0 env FAKE_ACTIVE="$T/empty.json" FAKE_AGENTS="$T/empty.json" "$OV"
[ "$out" = "No sessions." ] && ok || bad "no sessions: $out"

# --- 14: watch ---
# Background jobs of a script ignore SIGINT unless job control is on; with it on, the
# watch runs get SIGINT the way a Ctrl-C in a terminal delivers it.
set -m
mkdir -p "$T/seq"
busy='[{"kind":"interactive","sessionId":"wwwwwwww-1","name":"watched","status":"busy","cwd":"'"$P/W"'"},
        {"kind":"interactive","name":"anon","status":"waiting","waitingFor":"input needed","cwd":"'"$P/W"'"},
        {"kind":"background","id":"bg-wait","state":"blocked","cwd":"'"$P/W"'"}]'
waiting='[{"kind":"interactive","sessionId":"wwwwwwww-1","name":"watched","status":"waiting","waitingFor":"permission prompt","cwd":"'"$P/W"'"},
           {"kind":"interactive","name":"anon","status":"waiting","waitingFor":"input needed","cwd":"'"$P/W"'"},
        {"kind":"background","id":"bg-wait","state":"blocked","cwd":"'"$P/W"'"}]'
printf '%s' "$busy" >"$T/seq/1.json"
printf '%s' "$waiting" >"$T/seq/2.json"
printf '%s' "$waiting" >"$T/seq/3.json"
printf '%s' "$waiting" >"$T/seq/4.json"
printf '%s' "$busy" >"$T/seq/5.json"
printf '%s' "$waiting" >"$T/seq/6.json"
printf '%s' "$waiting" >"$T/seq/last.json"
FAKE_CLAUDE_MODE=seq FAKE_SEQ="$T/seq" FAKE_ACTIVE="$T/empty.json" "$OV" --watch 2 >"$T/watch.out" 2>&1 &
wpid=$!
# Six draws, two seconds apart: the seventh call starts only after the sixth draw printed.
i=0
while [ "$(cat "$T/seq/n" 2>/dev/null || echo 0)" -lt 7 ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
kill -INT "$wpid"
wait "$wpid"; rc=$?
[ $rc -eq 0 ] && ok || bad "watch Ctrl-C exit $rc"
# Split the output into draws at each clear-screen sequence.
# (In the shell, not awk: a multi-character RS isn't POSIX.)
split_draws() {
  local clr=$'\033[H\033[2J\033[3J' rest n=0
  rest=$(cat "$1")
  while case $rest in *"$clr"*) true ;; *) false ;; esac; do
    rest=${rest#*"$clr"}
    n=$((n + 1))
    printf '%s\n' "${rest%%"$clr"*}" >"$T/draw.$n"
  done
}
split_draws "$T/watch.out"
d() { cat "$T/draw.$1" 2>/dev/null; }
# Seconds of the "waiting <n>s" detail on the row matching $2 in draw $1, or "none".
secs() { d "$1" | grep -- "$2" | sed -n 's/.*waiting \([0-9][0-9]*\)s.*/\1/p' | grep . || echo none; }
lacks "watch draw1 busy" "$(group "$(d 1)" "Waiting on you")" "watched"
[ "$(secs 2 ' watched ')" = 0 ] && ok || bad "watch draw2: want waiting 0s, got $(secs 2 ' watched ')"
s3=$(secs 3 ' watched '); s4=$(secs 4 ' watched ')
[ "$s3" != none ] && [ "$s3" -ge 2 ] && ok || bad "watch draw3: want waiting >= 2s, got $s3"
[ "$s4" != none ] && [ "$s3" != none ] && [ "$s4" -gt "$s3" ] && ok || bad "watch draw4: want more than $s3 s, got $s4"
contains "watch draw5 left group" "$(group "$(d 5)" "Working")" "watched"
[ "$(secs 6 ' watched ')" = 0 ] && ok || bad "watch draw6: want the count restarted at 0s, got $(secs 6 ' watched ')"
for n in 1 2 3 4 5 6; do [ "$(secs $n ' anon ')" = none ] && ok || bad "watch draw$n: anon shows a duration"; done
contains "watch draw anon listed" "$(d 3)" "anon"
# A background session without sessionId is keyed on its id: always waiting, so its count grows.
[ "$(secs 1 bg-wait)" = 0 ] && ok || bad "watch bg id draw1: $(secs 1 bg-wait)"
b3=$(secs 3 bg-wait)
[ "$b3" != none ] && [ "$b3" -ge 4 ] && ok || bad "watch bg id draw3: want >= 4s, got $b3"
# --watch --stale uses the default interval (5 s): only one draw within 3 s.
rm -f "$T/seq/n"
FAKE_CLAUDE_MODE=seq FAKE_SEQ="$T/seq" FAKE_ACTIVE="$T/empty.json" "$OV" --watch --stale >"$T/watch2.out" 2>&1 &
wpid=$!
# From the first draw, wait 3 s: a 2 s interval would draw again, the 5 s default doesn't.
i=0
while [ ! -s "$T/seq/n" ] && [ $i -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
sleep 3
kill -INT "$wpid"; wait "$wpid"; rc=$?
[ $rc -eq 0 ] && ok || bad "watch --stale exit $rc"
[ "$(cat "$T/seq/n")" = 1 ] && ok || bad "watch --stale drew $(cat "$T/seq/n") times in 3 s after the first, want 1 (default 5 s)"
# B16: a failing draw doesn't end watch mode.
FAKE_CG_MODE=fail "$OV" --watch 2 >"$T/watch3.out" 2>&1 &
wpid=$!
i=0
while [ "$(cat "$T/watch3.out" 2>/dev/null | grep -c 'not in a Consigliere workspace')" -lt 2 ] && [ $i -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
kill -0 "$wpid" 2>/dev/null && ok || bad "watch exited on a failing draw"
kill -INT "$wpid"; wait "$wpid"
[ "$(grep -c 'not in a Consigliere workspace' "$T/watch3.out")" -ge 2 ] && ok || bad "watch didn't retry: $(cat "$T/watch3.out")"
# Failed agent calls leave no files behind in watch mode.
FAKE_CLAUDE_MODE=nonjson "$OV" --watch 2 >"$T/watch4.out" 2>&1 &
wpid=$!
i=0
while [ "$(cat "$T/watch4.out" 2>/dev/null | grep -c 'agent status unavailable')" -lt 3 ] && [ $i -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
n=$(ls "$TMPDIR"/cg-overview.*/ 2>/dev/null | grep -Ec '^(agents|checkouts|canon)\.[0-9]')
kill -INT "$wpid"; wait "$wpid"
[ "$n" -le 1 ] && ok || bad "failed agent calls left $n files behind (one may belong to the draw in progress)"

# git failing to list the worktrees: a notice says sessions may be missing. In watch mode
# a session hidden only by that keeps its waiting count: it shows up later with the count
# from the first draw, not restarted.
touch "$T/gitfail"
expect "git worktree list fails" 0 env FAKE_GIT_FAIL="$T/gitfail" "$OV"
contains "git fails: notice" "$out" "some paths could not be resolved (worktrees or session directories): sessions there may be missing"
lacks "no notice normally" "$full" "could not be resolved"
expect "git fails, --everywhere" 0 env FAKE_GIT_FAIL="$T/gitfail" "$OV" --everywhere
lacks "git fails, --everywhere: no notice" "$out" "could not be resolved"
# The agent status unavailable: the rows don't depend on paths, so no notice.
expect "git fails, agents fail" 0 env FAKE_GIT_FAIL="$T/gitfail" FAKE_CLAUDE_MODE=fail "$OV"
lacks "git fails, agents fail: no notice" "$out" "could not be resolved"
# A workspace without its own .git gets no notice when git fails: it may not be in a
# repository at all.
mkdir -p "$P/nogit" "$P/W/sub" && echo '{}' >"$P/nogit/.cg.json" && echo '{}' >"$P/W/sub/.cg.json"
expect "non-git workspace" 0 env CG_EXTENSION_WORKSPACE="$P/nogit" FAKE_GIT_FAIL="$T/gitfail" "$OV"
lacks "non-git workspace: no notice" "$out" "could not be resolved"
cat >"$T/wtwait.json" <<J
[{"kind": "interactive", "sessionId": "77777777-wtwait", "name": "wtwait", "status": "waiting", "waitingFor": "input needed", "cwd": "$P/W--wt"}]
J
# Inside another repository, git's list counts (spec, Terms): W's linked worktree is kept.
expect "workspace inside another repo" 0 env CG_EXTENSION_WORKSPACE="$P/W/sub" FAKE_AGENTS="$T/wtwait.json" FAKE_ACTIVE="$T/empty.json" "$OV"
contains "workspace inside another repo: git's list kept" "$out" "wtwait"
lacks "workspace inside another repo: no notice" "$out" "could not be resolved"
: >"$T/watch7.out"
FAKE_GIT_FAIL="$T/gitfail" FAKE_AGENTS="$T/wtwait.json" FAKE_ACTIVE="$T/empty.json" "$OV" --watch 2 >"$T/watch7.out" 2>&1 &
wpid=$!
i=0
while [ "$(grep -c 'could not be resolved' "$T/watch7.out")" -lt 2 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
rm -f "$T/gitfail"
i=0
while ! grep -q 'wtwait' "$T/watch7.out" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -INT "$wpid"; wait "$wpid"
w7=$(grep 'wtwait' "$T/watch7.out" | head -1 | sed -n 's/.*waiting \([0-9][0-9]*\)s.*/\1/p')
[ -n "$w7" ] && [ "$w7" -ge 2 ] && ok || bad "hidden waiting session: want its count kept (>= 2s) when it shows up, got '$w7'"

# Ctrl-C twice while a call that ignores SIGTERM runs: the cleanup still kills it and
# removes the temp directory.
rm -f "$T/hang4.pid" "$T/hang4.pid.self"
FAKE_CLAUDE_MODE=stubborn FAKE_HANG_PID="$T/hang4.pid" "$OV" --watch 2 >/dev/null 2>&1 &
wpid=$!
i=0
while [ ! -s "$T/hang4.pid.self" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$T/hang4.pid.self" ] && ok || bad "double Ctrl-C: the stubborn claude never started"
kill -INT "$wpid"; sleep 0.3; kill -INT "$wpid" 2>/dev/null
wait "$wpid"; rc=$?
[ $rc -eq 0 ] && ok || bad "double Ctrl-C exit $rc"
sleep 0.3
for f in "$T/hang4.pid" "$T/hang4.pid.self"; do
  if [ -s "$f" ] && alive "$(cat "$f")"; then bad "double Ctrl-C left $(basename "$f") running"; kill -9 "$(cat "$f")"; else ok; fi
done
[ "$(ls -d "$TMPDIR"/cg-overview.* 2>/dev/null | wc -l | tr -d ' ')" = 0 ] && ok || bad "double Ctrl-C left a temp directory"
# Ctrl-\ (SIGQUIT) also removes the temp directory; bash skips the EXIT trap on an untrapped one.
"$OV" --watch 2 >"$T/watch5.out" 2>&1 &
wpid=$!
i=0
while ! grep -q 'Working' "$T/watch5.out" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -QUIT "$wpid"; wait "$wpid"; rc=$?
[ $rc -eq 131 ] && ok || bad "SIGQUIT exit $rc"
[ "$(ls -d "$TMPDIR"/cg-overview.* 2>/dev/null | wc -l | tr -d ' ')" = 0 ] && ok || bad "SIGQUIT left a temp directory"
# One-shot SIGQUIT during a slow agent call: exit 131, temp directory removed.
rm -f "$T/hang6.pid"
FAKE_CLAUDE_MODE=hang FAKE_HANG_PID="$T/hang6.pid" CG_OVERVIEW_AGENT_TIMEOUT=30 "$OV" >/dev/null 2>&1 &
opid=$!
i=0
while [ ! -s "$T/hang6.pid" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$T/hang6.pid" ] && ok || bad "one-shot SIGQUIT: the agent call never started"
kill -QUIT "$opid"; wait "$opid"; rc=$?
[ $rc -eq 131 ] && ok || bad "one-shot SIGQUIT exit $rc"
sleep 0.5
if [ -s "$T/hang6.pid" ] && alive "$(cat "$T/hang6.pid")"; then bad "one-shot SIGQUIT left the agent call running"; kill "$(cat "$T/hang6.pid")"; else ok; fi
[ "$(ls -d "$TMPDIR"/cg-overview.* 2>/dev/null | wc -l | tr -d ' ')" = 0 ] && ok || bad "one-shot SIGQUIT left a temp directory"
# A closed output pipe ends the run quietly and removes the temp directory: watch
# mode at the next redraw, also with SIGPIPE ignored on entry, where the PIPE trap
# can't fire. Each case runs in the background with a 10 s limit, so a regression
# fails instead of hanging the suite.
pipe_case() { # name, ignore-SIGPIPE (0|1), cg-overview args...
  local name=$1 ign=$2 i=0 bpid
  shift 2
  rm -f "$T/pipe.rc" "$T/pipe.err"
  (
    [ "$ign" = 1 ] && trap '' PIPE
    "$OV" "$@" 2>"$T/pipe.err" | head -c 1 >/dev/null
    echo "${PIPESTATUS[0]}" >"$T/pipe.rc"
  ) &
  bpid=$!
  while [ ! -s "$T/pipe.rc" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  if [ -s "$T/pipe.rc" ]; then ok; else bad "$name: still running"; pkill -f "$OV $*"; fi
  wait "$bpid" 2>/dev/null
  [ "$(cat "$T/pipe.rc" 2>/dev/null)" = 141 ] && ok || bad "$name: exit $(cat "$T/pipe.rc" 2>/dev/null)"
  [ "$(ls -d "$TMPDIR"/cg-overview.* 2>/dev/null | wc -l | tr -d ' ')" = 0 ] && ok || bad "$name: left a temp directory"
  [ ! -s "$T/pipe.err" ] && ok || bad "$name: printed: $(cat "$T/pipe.err")"
}
pipe_case "watch closed pipe" 0 --watch 2
pipe_case "watch closed pipe, SIGPIPE ignored" 1 --watch 2
# One-shot: the reader closes the pipe before cg answers, so the write fails for sure.
rm -f "$T/closed"
FAKE_CG_WAIT="$T/closed" "$OV" 2>"$T/pipe3.err" | { exec 0<&-; touch "$T/closed"; }
rc=${PIPESTATUS[0]}
[ $rc -eq 141 ] && ok || bad "one-shot closed pipe exit $rc"
[ ! -s "$T/pipe3.err" ] && ok || bad "one-shot closed pipe printed: $(cat "$T/pipe3.err")"
rm -f "$T/closed"
FAKE_CG_WAIT="$T/closed" bash -c 'trap "" PIPE; exec "$0"' "$OV" 2>"$T/pipe4.err" | { exec 0<&-; touch "$T/closed"; }
rc=${PIPESTATUS[0]}
[ $rc -eq 141 ] && ok || bad "one-shot closed pipe, SIGPIPE ignored: exit $rc"
[ ! -s "$T/pipe4.err" ] && ok || bad "one-shot closed pipe, SIGPIPE ignored: printed: $(cat "$T/pipe4.err")"
# Another write error (here stdout opened read-only, so writes fail; a closed fd 1
# would be reused by the next file the script opens) is reported: one-shot exits 1,
# watch mode goes on.
expect "unwritable stdout" 1 sh -c 'exec "$0" 1</dev/null' "$OV"
[ "$err" = "cg overview: could not write the output" ] && ok || bad "unwritable stdout: message: $err"
"$OV" --watch 2 1</dev/null 2>"$T/watch6.err" &
wpid=$!
i=0
while [ "$(cat "$T/watch6.err" 2>/dev/null | grep -c "could not write")" -lt 2 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
alive "$wpid" && ok || bad "watch ended on an unwritable stdout"
kill -INT "$wpid"; wait "$wpid"; rc=$?
[ $rc -eq 0 ] && ok || bad "watch unwritable stdout: Ctrl-C exit $rc"
[ "$(grep -c "^cg overview: could not write the output$" "$T/watch6.err")" -ge 2 ] && ok || bad "watch unwritable stdout: write errors not reported: $(cat "$T/watch6.err")"
# The list can't be written to the temp directory (a failing write, a short write jq
# doesn't report, and with dir a message written there would fail too): the message
# goes to stderr and nothing of the partial list is shown.
for mode in fail short dir; do
  echo "$mode" >"$T/jqfail"
  expect "list not written ($mode)" 1 env PATH="$T/jqbin:$PATH" FAKE_JQ_FAIL="$T/jqfail" "$OV"
  [ "$err" = "cg overview: could not write the list to the temp directory" ] && ok || bad "list not written ($mode): stderr: $err"
  lacks "list not written ($mode): stdout" "$out" "PARTIAL"
done
rm -f "$T/jqfail"
# In watch mode the failure starts after a good screen: the next screens show the
# message, never the partial list or the old list as if it were current (fail; short
# and dir leave part of the list in the file).
for mode in fail short dir; do
  PATH="$T/jqbin:$PATH" FAKE_JQ_FAIL="$T/jqfail" "$OV" --watch 2 >"$T/watch8.out" 2>"$T/watch8.err" &
  wpid=$!
  i=0
  while [ "$(cat "$T/watch8.out" 2>/dev/null | grep -c "Working")" -lt 1 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  echo "$mode" >"$T/jqfail"
  i=0
  while [ "$(cat "$T/watch8.out" 2>/dev/null | grep -c "could not write the list")" -lt 2 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  alive "$wpid" && ok || bad "watch ended when the list couldn't be written"
  kill -INT "$wpid"; wait "$wpid"; rc=$?
  rm -f "$T/jqfail"
  [ $rc -eq 0 ] && ok || bad "watch list not written ($mode): Ctrl-C exit $rc"
  rm -f "$T"/draw.*
  split_draws "$T/watch8.out"
  # The screens before the flag was set are lists, every one after it the message.
  msg="cg overview: could not write the list to the temp directory"
  n=1
  while [ -e "$T/draw.$n" ] && [ "$(d $n)" != "$msg" ]; do n=$((n + 1)); done
  [ "$n" -ge 2 ] && contains "watch list not written ($mode): good screen first" "$(d 1)" "Working" || bad "watch list not written ($mode): no good screen first"
  m=$n; while [ -e "$T/draw.$m" ] && [ "$(d $m)" = "$msg" ]; do m=$((m + 1)); done
  [ $((m - n)) -ge 2 ] && [ ! -e "$T/draw.$m" ] && ok || bad "watch list not written ($mode): screens after the failure: $(cat "$T/watch8.out")"
  lacks "watch list not written ($mode): stdout" "$(cat "$T/watch8.out")" "PARTIAL"
  [ ! -s "$T/watch8.err" ] && ok || bad "watch list not written ($mode): stderr: $(cat "$T/watch8.err")"
done
# A waiting record cut short isn't kept: the next draws still read theirs.
echo wshort >"$T/jqfail"
PATH="$T/jqbin:$PATH" FAKE_JQ_FAIL="$T/jqfail" "$OV" --watch 2 >"$T/watch9.out" 2>"$T/watch9.err" &
wpid=$!
i=0
while [ "$(cat "$T/watch9.out" 2>/dev/null | grep -c "Working")" -lt 3 ] && ! grep -q "could not" "$T/watch9.out" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -INT "$wpid"; wait "$wpid"
rm -f "$T/jqfail"
[ "$(grep -c "Working" "$T/watch9.out")" -ge 3 ] && ok || bad "watch short waiting record: $(cat "$T/watch9.out")"
lacks "watch short waiting record: failure" "$(cat "$T/watch9.out")" "could not"
set +m

# --- no temp files left behind ---
leftover=$(ls -d "$TMPDIR"/cg-overview.* 2>/dev/null | wc -l | tr -d ' ')
[ "$leftover" = 0 ] && ok || bad "temp dirs left behind: $leftover"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
